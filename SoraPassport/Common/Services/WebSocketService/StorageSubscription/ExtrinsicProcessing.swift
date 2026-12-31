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
import BigInt
import IrohaCrypto

struct ExtrinsicProcessingResult {
    let extrinsic: Extrinsic
    let callPath: CallCodingPath
    let fee: BigUInt?
    let peerId: AccountAddress?
    let isSuccess: Bool
    /// The wallet's own account signed it: `peerId` is who it was sent to, not who it came from.
    var isSentByAccount = true
}

protocol ExtrinsicProcessing {
    func process(
        extrinsicIndex: UInt32,
        extrinsic: Extrinsic,
        eventRecords: [EventRecord],
        coderFactory: RuntimeCoderFactoryProtocol
    ) -> ExtrinsicProcessingResult?
    
    func process(
        extrinsicIndex: UInt32,
        extrinsicData: Data,
        eventRecords: [EventRecord],
        coderFactory: RuntimeCoderFactoryProtocol
    ) -> ExtrinsicProcessingResult?
}

/// Only retain events for the submitted positions in this block. Repeated
/// outcomes are ambiguous, even when both say "success".
struct ExtrinsicEvents {
    private(set) var success: Bool?
    private var sawOutcome = false
    private var hasWithdrawals = false
    private var feeParts: [JSON] = []

    static func collect(
        for indices: some Sequence<UInt32>,
        from records: [EventRecord],
        metadata: RuntimeMetadata
    ) -> [UInt32: Self] {
        var events: [UInt32: Self] = [:]
        for index in indices { events[index] = Self() }
        // Most blocks have one pending transfer. Avoid a dictionary mutation
        // for every unrelated record in that case.
        if events.count == 1, let index = events.keys.first {
            var own = Self()
            for record in records where record.extrinsicIndex == index {
                own.record(record.event, metadata: metadata)
            }
            events[index] = own
            return events
        }
        for record in records {
            guard let index = record.extrinsicIndex, events.index(forKey: index) != nil else { continue }
            events[index]?.record(record.event, metadata: metadata)
        }
        return events
    }

    private mutating func record(_ event: Event, metadata: RuntimeMetadata) {
        guard let path = metadata.createEventCodingPath(from: event) else { return }
        switch path {
        case .extrinsicSuccess, .extrinsicFailed:
            success = sawOutcome ? nil : path == .extrinsicSuccess
            sawOutcome = true
        case .feeWitdrawn:
            // A dedicated fee supersedes all deposits, even if it is malformed.
            if !hasWithdrawals {
                feeParts.removeAll(keepingCapacity: true)
                hasWithdrawals = true
            }
            feeParts.append(event.data)
        case .balanceDeposit where !hasWithdrawals:
            feeParts.append(event.data)
        default:
            break
        }
    }

    var fee: BigUInt? {
        guard !feeParts.isEmpty else { return nil }
        var sum = BigUInt(0)
        for part in feeParts {
            if hasWithdrawals {
                guard let text = part.arrayValue?.last?.stringValue, let amount = BigUInt(text) else { return nil }
                sum += amount
            } else {
                guard let deposit = try? part.map(to: BalanceDepositEvent.self) else { return nil }
                sum += deposit.amount
            }
        }
        return sum
    }
}

final class ExtrinsicProcessor: ExtrinsicProcessing {
    let account: Data?
    private let addressFactory: SS58AddressFactoryProtocol
    private let addressType: SNAddressType

    convenience init(accountId: AccountAddress) {
        self.init(accountId: Data(storageHex: accountId, count: 32),
                  addressFactory: SS58AddressFactory(), addressType: SNAddressType(chain: .sora))
    }

    init(accountId: Data?, addressFactory: SS58AddressFactoryProtocol, addressType: SNAddressType) {
        account = accountId?.count == 32 ? accountId : nil
        self.addressFactory = addressFactory
        self.addressType = addressType
    }

    func process(
        extrinsicIndex: UInt32,
        extrinsicData: Data,
        eventRecords: [EventRecord],
        coderFactory: RuntimeCoderFactoryProtocol
    ) -> ExtrinsicProcessingResult? {
        do {
            let decoder = try coderFactory.createDecoder(from: extrinsicData)
            let extrinsic: Extrinsic = try decoder.read(of: GenericType.extrinsic.name)
            guard decoder.remained == 0 else { return nil }
            return process(
                extrinsicIndex: extrinsicIndex,
                extrinsic: extrinsic,
                eventRecords: eventRecords,
                coderFactory: coderFactory
            )
        } catch {
            return nil
        }
    }

    func process(
        extrinsicIndex: UInt32,
        extrinsic: Extrinsic,
        eventRecords: [EventRecord],
        coderFactory: RuntimeCoderFactoryProtocol
    ) -> ExtrinsicProcessingResult? {
        let events = ExtrinsicEvents.collect(for: [extrinsicIndex], from: eventRecords, metadata: coderFactory.metadata)
        guard let own = events[extrinsicIndex] else { return nil }
        return process(extrinsic: extrinsic, events: own)
    }

    func process(extrinsic: Extrinsic, events: ExtrinsicEvents) -> ExtrinsicProcessingResult? {
        guard let success = events.success, let owner = account,
              let signature = extrinsic.signature, let author = Self.signerId(signature.address) else { return nil }

        // RuntimeCall encodes [module, [method, arguments]]. Inspect that envelope
        // once. Only a Utility batch can give its signature and outcome to inner calls.
        let sent = owner == author
        var calls = [extrinsic.call]
        while let call = calls.popLast() {
            guard let outer = call.arrayValue, outer.count == 2,
                  let module = outer[0].stringValue, let inner = outer[1].arrayValue, inner.count == 2,
                  let method = inner[0].stringValue, let args = inner[1].dictValue else { continue }
            let path = CallCodingPath(moduleName: module, callName: method)
            if path.isUtilityBatch || (module == KnowRuntimeModule.Utitlity.name && method == "batchAll") {
                guard let nested = args["calls"]?.arrayValue else { continue }
                calls.append(contentsOf: nested.reversed())
                continue
            }

            var peer: AccountAddress?
            if path.isTransfer {
                guard let transfer = try? inner[1].map(to: SoraTransferCall.self),
                      transfer.receiver.count == 32,
                      // AssetId decodes the 32-byte code to prefixed hex, or "-" for a missing code.
                      transfer.assetId.value.utf8.count == 66,
                      sent || transfer.receiver == owner else { continue }
                guard let address = try? addressFactory.address(
                    fromAccountId: sent ? transfer.receiver : author, type: addressType
                ) else { return nil }
                peer = address
            } else {
                guard sent else { continue }
                if path.isMigration, (try? inner[1].map(to: MigrateCall.self)) == nil { continue }
            }
            return ExtrinsicProcessingResult(
                extrinsic: Extrinsic(signature: signature, call: call),
                callPath: path,
                fee: path.isMigration ? nil : events.fee,
                peerId: peer,
                isSuccess: success,
                isSentByAccount: sent
            )
        }
        return nil
    }

    // SSF encodes a MultiAddress as [variant, payload]. Only these two
    // variants identify a 32-byte account directly on this chain.
    private static func signerId(_ address: JSON) -> Data? {
        guard let parts = address.arrayValue, parts.count == 2,
              let kind = parts[0].stringValue, kind == "Id" || kind == "Address32",
              let bytes = parts[1].arrayValue, bytes.count == 32 else { return nil }
        var result = Data(capacity: bytes.count)
        for byte in bytes {
            guard let text = byte.stringValue, let value = UInt8(text) else { return nil }
            result.append(value)
        }
        return result
    }
}
