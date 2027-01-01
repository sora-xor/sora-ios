// This file is part of the SORA network and Polkaswap app.

// Copyright (c) 2022, 2023, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import SSFUtils
import IrohaCrypto
import RobinHood
import BigInt

struct TransactionSubscriptionResult {
    let processingResult: ExtrinsicProcessingResult
    let extrinsicHash: Data
    let blockNumber: UInt64
    let txIndex: UInt16
}

struct TransactionExtrinsicInfo {
    let object: Extrinsic
    let hex: String

    // Submitted bytes and most node replies are already lower-case ASCII.
    private static func matchKey(_ hex: String) -> String {
        hex.utf8.contains { (65...70).contains($0) } ? hex.lowercased() : hex
    }

    /// Look up the wallet's submissions before decoding bytes. Positions refer
    /// to the complete block, including the entries we skipped.
    static func matches(in block: [String], pending: [Self]) throws -> [(index: UInt16, transaction: Self, data: Data)] {
        guard !pending.isEmpty else { return [] }
        var byHex = [String: Self](minimumCapacity: pending.count)
        for transaction in pending {
            byHex[matchKey(transaction.hex)] = transaction
        }
        var seen = Set<String>()
        var matches: [(UInt16, Self, Data)] = []
        for (index, hex) in block.enumerated() {
            guard let transaction = byHex[matchKey(hex)],
                  let data = Data(storageHex: hex) else { continue }
            // Two positions for one submission give conflicting event identities.
            guard seen.insert(transaction.hex).inserted else {
                throw BaseOperationError.unexpectedDependentResult
            }
            guard let position = UInt16(exactly: index) else { continue }
            matches.append((position, transaction, data))
        }
        return matches
    }
}

final class TransactionSubscription {
    private struct Confirmation {
        let pendingHex: String
        let item: TransactionSubscriptionResult
        let row: TransactionHistoryItem
    }

    let engine: JSONRPCEngine
    let address: String
    let chain: Chain
    let runtimeService: RuntimeCodingServiceProtocol
    let addressFactory: SS58AddressFactoryProtocol
    let txStorage: AnyDataProviderRepository<TransactionHistoryItem>
    let contactOperationFactory: WalletContactOperationFactoryProtocol
    let storageRequestFactory: StorageRequestFactoryProtocol
    let operationManager: OperationManagerProtocol
    let eventCenter: EventCenterProtocol
    let logger: LoggerProtocol
    private let pendingLock = NSLock()
    private var pendingTransactions: [TransactionExtrinsicInfo] = []
    var unhandledTransactions: [TransactionExtrinsicInfo] {
        get { pendingLock.lock(); defer { pendingLock.unlock() }; return pendingTransactions }
        set { pendingLock.lock(); defer { pendingLock.unlock() }; pendingTransactions = newValue }
    }

    init(
        engine: JSONRPCEngine,
        address: String,
        chain: Chain,
        addressFactory: SS58AddressFactoryProtocol,
        runtimeService: RuntimeCodingServiceProtocol,
        txStorage: AnyDataProviderRepository<TransactionHistoryItem>,
        contactOperationFactory: WalletContactOperationFactoryProtocol,
        storageRequestFactory: StorageRequestFactoryProtocol,
        operationManager: OperationManagerProtocol,
        eventCenter: EventCenterProtocol,
        logger: LoggerProtocol
    ) {
        self.engine = engine
        self.address = address
        self.chain = chain
        self.runtimeService = runtimeService
        self.contactOperationFactory = contactOperationFactory
        self.storageRequestFactory = storageRequestFactory
        self.txStorage = txStorage
        self.operationManager = operationManager
        self.eventCenter = eventCenter
        self.logger = logger
        self.addressFactory = addressFactory
        self.eventCenter.add(observer: self)
    }

    func process(blockHash: Data) {
        do {
            logger.debug("Did start fetching block: \(blockHash.toHex(includePrefix: true))")

            let fetchBlockOperation: JSONRPCOperation<[String], SignedBlock> =
                JSONRPCOperation(
                    engine: engine,
                    method: RPCMethod.getChainBlock,
                    parameters: [blockHash.toHex(includePrefix: true)]
                )

            let coderFactoryOperation = runtimeService.fetchCoderFactoryOperation()

            let eventsKey = try StorageKeyFactory().key(from: .events)
            let eventsWrapper: CompoundOperationWrapper<[StorageResponse<[EventRecord]>]> =
                storageRequestFactory.queryItems(
                    engine: engine,
                    keys: { [eventsKey] },
                    factory: { try coderFactoryOperation.extractNoCancellableResultData() },
                    storagePath: .events,
                    at: blockHash
                )

            eventsWrapper.allOperations.forEach { $0.addDependency(coderFactoryOperation) }

            let parseOperation = createParseOperation(
                for: address,
                dependingOn: fetchBlockOperation,
                eventsOperation: eventsWrapper.targetOperation,
                coderOperation: coderFactoryOperation
            )

            parseOperation.addDependency(fetchBlockOperation)
            parseOperation.addDependency(eventsWrapper.targetOperation)

            let txSaveOperation = txStorage.saveOperation({
                try parseOperation.extractNoCancellableResultData().map(\.row)
            }, { [] })
            txSaveOperation.addDependency(parseOperation)

            let contactOperation = createContactSaveOperation(
                confirmations: parseOperation,
                after: txSaveOperation,
                contactOperationFactory: contactOperationFactory
            )

            txSaveOperation.completionBlock = { [weak self, weak txSaveOperation] in
                guard let self else { return }
                guard case .success = txSaveOperation?.result else {
                    self.logger.error("Transfer history persistence failed")
                    return
                }
                switch parseOperation.result {
                case let .success(confirmations):
                    self.logger.debug("Did complete block processing")
                    guard !confirmations.isEmpty else { return }
                    let resolved = Set(confirmations.map(\.pendingHex))
                    self.pendingLock.withLock {
                        self.pendingTransactions.removeAll { resolved.contains($0.hex) }
                    }
                    let items = confirmations.map(\.item)
                    DispatchQueue.main.async {
                        self.eventCenter.notify(with: WalletNewTransactionInserted(items: items))
                    }
                case .failure:
                    self.logger.error("Transfer block processing failed")
                case .none:
                    self.logger.error("Block processing cancelled")
                }
            }

            let operations: [Operation] = {
                var array = [Operation]()
                array.append(contentsOf: eventsWrapper.allOperations)
                array.append(contactOperation)
                array.append(fetchBlockOperation)
                array.append(coderFactoryOperation)
                array.append(parseOperation)
                array.append(txSaveOperation)
                return array
            }()

            operationManager.enqueue(operations: operations, in: .transient)
        } catch {
            logger.error("Transfer block processing failed")
        }
    }
}

extension TransactionSubscription {
    private func createContactSaveOperation(
        confirmations: BaseOperation<[Confirmation]>,
        after write: BaseOperation<Void>,
        contactOperationFactory: WalletContactOperationFactoryProtocol
    ) -> Operation {
        let saveOperation = OperationCombiningService<Void>(operationManager: operationManager) {
            _ = try write.extractNoCancellableResultData()
            // Only addresses the wallet sent to can become suggested recipients.
            let recipients = try confirmations.extractNoCancellableResultData().reduce(into: Set<String>()) {
                addresses, confirmation in
                let result = confirmation.item.processingResult
                if result.isSentByAccount, let peer = result.peerId {
                    addresses.insert(peer)
                }
            }
            return recipients.map { contactOperationFactory.saveByAddressOperation($0) }
        }.longrunOperation()

        saveOperation.addDependency(write)
        return saveOperation
    }

    private func createParseOperation(
        for address: AccountAddress,
        dependingOn fetchOperation: BaseOperation<SignedBlock>,
        eventsOperation: BaseOperation<[StorageResponse<[EventRecord]>]>,
        coderOperation: BaseOperation<RuntimeCoderFactoryProtocol>
    ) -> BaseOperation<[Confirmation]> {
        ClosureOperation<[Confirmation]> {
            let block = try fetchOperation
                .extractResultData(throwing: BaseOperationError.parentOperationCancelled)
                .block

            let eventRecords = try eventsOperation.extractNoCancellableResultData().first?.value ?? []

            guard let blockNumberData = BigUInt.fromHexString(block.header.number),
                  let blockNumber = UInt64(exactly: blockNumberData) else {
                throw BaseOperationError.unexpectedDependentResult
            }

            let coderFactory = try coderOperation.extractNoCancellableResultData()

            let matches = try TransactionExtrinsicInfo.matches(
                in: block.extrinsics, pending: self.unhandledTransactions
            )
            guard !matches.isEmpty else { return [] }
            let addressType = SNAddressType(chain: self.chain)
            let accountId = try self.addressFactory.accountId(fromAddress: address, type: addressType)
            let extrinsicProcessor = ExtrinsicProcessor(
                accountId: accountId, addressFactory: self.addressFactory, addressType: addressType
            )
            let events = ExtrinsicEvents.collect(
                for: matches.lazy.map { UInt32($0.index) },
                from: eventRecords,
                metadata: coderFactory.metadata
            )

            return try matches.compactMap { match in
                guard let own = events[UInt32(match.index)],
                      let processingResult = extrinsicProcessor.process(
                          extrinsic: match.transaction.object, events: own
                      ) else { return nil }
                let item = TransactionSubscriptionResult(
                    processingResult: processingResult,
                    extrinsicHash: try match.data.blake2b32(),
                    blockNumber: blockNumber,
                    txIndex: match.index
                )
                // Only a row included in the write can retire its pending submission.
                guard let row = TransactionHistoryItem.createFromSubscriptionResult(
                    item, address: address
                ) else { return nil }
                return Confirmation(pendingHex: match.transaction.hex, item: item, row: row)
            }
        }
    }
}

extension TransactionSubscription: EventVisitorProtocol {
    func processExtricsicSubmmited(event: ExtricsicSubmittedEvent) {
        pendingLock.lock()
        defer { pendingLock.unlock() }
        guard !pendingTransactions.contains(where: { $0.hex.caseInsensitiveCompare(event.extrinsicHex) == .orderedSame }) else { return }
        pendingTransactions.append(TransactionExtrinsicInfo(object: event.extrinsicInfo.object, hex: event.extrinsicHex))
    }
}
