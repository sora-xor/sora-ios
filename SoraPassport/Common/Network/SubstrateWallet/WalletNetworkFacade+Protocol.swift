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

import BigInt

import SSFUtils
import Foundation
import IrohaCrypto
import RobinHood
import SoraKeystore

extension WalletNetworkFacade: WalletNetworkOperationFactoryProtocol {

    /// The read behind every check made before signing. It answers for each asset asked for, also one
    /// the owner has not chosen to show in the wallet's list: a token left out would be taken for one
    /// whose balance cannot be read, and could never be sent or supplied.
    func fetchBalanceOperation(_ assets: [String]) -> CompoundOperationWrapper<[BalanceData]?> {
        return fetchBalanceOperation(assets, onlyVisible: false)
    }

    /// The assets a balance read asks for: each requested one the account has, once, in the order asked.
    static func balanceReadAssets(requested: [String], account: [WalletAsset], excluding: String?) -> [WalletAsset] {
        guard !requested.isEmpty else { return [] }
        if requested.count == 1 {
            guard let id = requested.first, id != excluding,
                  let asset = account.first(where: { $0.identifier == id }) else { return [] }
            return [asset]
        }
        var assets = Dictionary(account.lazy.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        return requested.compactMap { id in
            id == excluding ? nil : assets.removeValue(forKey: id)
        }
    }

    func fetchBalanceOperation(
        _ assets: [String],
        onlyVisible: Bool,
        markingUnavailable: Bool = false
    ) -> CompoundOperationWrapper<[BalanceData]?> {
        let userAssets = Self.balanceReadAssets(
            requested: assets,
            account: accountSettings.assets,
            excluding: totalPriceAssetId?.rawValue
        )
        let sortedAssets = assetManager.sortedAssets(userAssets, onlyVisible: onlyVisible)

        let balanceOperation = fetchBalanceInfoForAssets(
            sortedAssets,
            markingUnavailable: markingUnavailable
        )

        return balanceOperation
    }

    func fetchTransactionHistoryOperation(
        _ request: WalletHistoryRequest,
        pagination: Pagination
    ) -> CompoundOperationWrapper<AssetTransactionPageData?> {
        let filter = WalletHistoryFilter(string: request.filter)

        let historyContext = TransactionHistoryContext(context: pagination.context ?? [:])

        guard !historyContext.isComplete,
              let feeAsset = accountSettings.assets.first(where: { $0.isFeeAsset }),
              WalletAssetId(rawValue: feeAsset.identifier) != nil
        else {
            let pageData = AssetTransactionPageData(
                transactions: [],
                context: nil
            )

            let operation = BaseOperation<AssetTransactionPageData?>()
            operation.result = .success(pageData)
            return CompoundOperationWrapper(targetOperation: operation)
        }

        let remoteHistoryWrapper: CompoundOperationWrapper<WalletRemoteHistoryData>

        let remoteHistoryFactory = SubqueryHistoryOperationFactory(
            url: ConfigService.shared.config.subqueryURL,
            filter: filter
        )

        remoteHistoryWrapper = remoteHistoryFactory.createOperationWrapper(
            for: historyContext,
            address: address,
            count: pagination.count
        )

        var dependencies = remoteHistoryWrapper.allOperations

        let localFetchOperation: BaseOperation<[TransactionHistoryItem]>?
        let pendingFetchOperation: BaseOperation<[Sora2PendingSubmission]>?

        if pagination.context == nil {
            let operation = txStorage.fetchAllOperation(with: RepositoryFetchOptions())
            let pendingOperation: BaseOperation<[Sora2PendingSubmission]> =
                ClosureOperation {
                    try Sora2PendingSubmissionStore().all()
                }
            dependencies.append(operation)
            dependencies.append(pendingOperation)

            remoteHistoryWrapper.allOperations.forEach { operation.addDependency($0) }

            localFetchOperation = operation
            pendingFetchOperation = pendingOperation
        } else {
            localFetchOperation = nil
            pendingFetchOperation = nil
        }

        let mergeOperation = createHistoryMergeOperation(
            dependingOn: remoteHistoryWrapper.targetOperation,
            localOperation: localFetchOperation,
            pendingOperation: pendingFetchOperation,
            feeAsset: feeAsset,
            address: address
        )

        dependencies.forEach { mergeOperation.addDependency($0) }

        dependencies.append(mergeOperation)

        if pagination.context == nil {
            let clearOperation = txStorage.saveOperation({ [] }, {
                let mergeResult = try mergeOperation
                    .extractResultData(throwing: BaseOperationError.parentOperationCancelled)
                return mergeResult.identifiersToRemove
            })

            dependencies.append(clearOperation)
            clearOperation.addDependency(mergeOperation)
        }

        let mapOperation = createHistoryMapOperation(
            dependingOn: mergeOperation,
            remoteOperation: remoteHistoryWrapper.targetOperation
        )

        dependencies.forEach { mapOperation.addDependency($0) }

        return CompoundOperationWrapper(
            targetOperation: mapOperation,
            dependencies: dependencies
        )
    }

    func transferMetadataOperation(_ info: TransferMetadataInfo)
        -> CompoundOperationWrapper<TransferMetaData?> {
        nodeOperationFactory.transferMetadataOperation(info)
    }

    func transferOperation(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        do {
            try Sora2LegacyTransferAdmission.requirePreparedPath(for: info.type)
            let currentNetworkType = networkType
            let addressFactory = SS58AddressFactory()
            let contactSaveWrapper: CompoundOperationWrapper<Void> =
                .createWithResult(())

            let transferWrapper: CompoundOperationWrapper = nodeOperationFactory.transferOperation(info)
            // The saved swap call is scaled as the signed one was: by the
            // decimals of each asset in the account's settings.
            let swapPrecisions = info.type == .swap
                ? SwapAssetPrecisions(info: info, assets: accountSettings.assets)
                : nil

            let txSaveOperation = txStorage.saveOperation({
                let txHash = try Sora2LegacySubmissionProjection
                    .transactionHash(
                        from: transferWrapper.targetOperation.result
                    )
                let item = try TransactionHistoryItem.createFromTransferInfo(
                    info,
                    transactionHash: txHash,
                    senderAddress: self.address,
                    networkType: currentNetworkType,
                    addressFactory: addressFactory,
                    swapPrecisions: swapPrecisions
                )
                return [item]
            }, { [] })

            transferWrapper.allOperations.forEach { transaferOperation in
                txSaveOperation.addDependency(transaferOperation)

                contactSaveWrapper.allOperations.forEach { $0.addDependency(transaferOperation) }
            }

            let completionOperation: BaseOperation<Data> = ClosureOperation {
                try Sora2LegacySubmissionProjection.transactionHash(
                    from: transferWrapper.targetOperation.result
                )
            }

            let dependencies = [txSaveOperation] + contactSaveWrapper.allOperations + transferWrapper.allOperations

            // Local history/contact persistence is best-effort after a
            // successful transport result. It must never rewrite an accepted
            // transaction as failed and pressure the user into retrying it.
            completionOperation.addDependency(transferWrapper.targetOperation)

            return CompoundOperationWrapper(targetOperation: completionOperation,
                                            dependencies: dependencies)
        } catch {
            return CompoundOperationWrapper.createWithError(error)
        }
    }

    func estimateTransferFee(for info: TransferInfo) async throws -> Decimal {
        try await nodeOperationFactory.estimateTransferFee(for: info)
    }

    func prepareTransferSubmission(
        for info: TransferInfo,
        preSigningValidation: @escaping () throws -> Void
    ) async throws -> PreparedSora2TransferSubmission {
        try await nodeOperationFactory.prepareTransferSubmission(
            for: info,
            preSigningValidation: preSigningValidation
        )
    }

    func submitPreparedTransfer(
        _ submission: PreparedSora2TransferSubmission,
        info: TransferInfo,
        preTransportValidation: @escaping () throws -> Void
    ) async throws -> Data {
        let pending: TransactionHistoryItem
        do {
            guard let call = submission.preparedExtrinsic.call,
                  let hash = try? Data(hexStringSSF: submission.transactionHash),
                  hash.count == 32 else {
                throw WalletNetworkOperationFactoryError.invalidContext
            }
            guard info.fees.count == 1, let fee = info.fees.first,
                  fee.feeDescription.type == "fee",
                  fee.feeDescription.assetId == WalletAssetId.xor.rawValue,
                  fee.value.decimalValue == submission.fee,
                  try Decimal.exactTransferFee(submission.rawFee) == submission.fee else {
                throw WalletNetworkOperationFactoryError.invalidFee
            }
            pending = try TransactionHistoryItem.createFromPreparedTransfer(
                info,
                transactionHash: hash,
                senderAddress: address,
                rawFee: submission.rawFee,
                exactCall: call,
                assets: accountSettings.assets
            )
            // Persist the checked call and exact fee before starting transport.
            try await performLocalHistorySave(updates: [pending], deletes: [])
        } catch {
            submission.discard()
            throw error
        }

        do {
            return try await nodeOperationFactory.submitPreparedTransfer(
                submission,
                info: info,
                preTransportValidation: preTransportValidation
            )
        } catch let error as PreparedExtrinsicTransportError {
            if case .failedBeforeTransport = error {
                try? await performLocalHistorySave(
                    updates: [],
                    deletes: [pending.identifier]
                )
            }
            throw error
        } catch {
            throw PreparedExtrinsicTransportError.submissionUnknown(
                localHash:
                    Sora2PendingSubmissionStore.normalizedHash(
                        submission.transactionHash
                    ) ?? submission.transactionHash,
                error: error
            )
        }
    }

    func estimateLiquidityFee(for info: TransferInfo) async throws -> Decimal {
        try await nodeOperationFactory.estimateLiquidityFee(for: info)
    }

    func prepareLiquiditySubmission(
        for info: TransferInfo,
        preSigningValidation: @escaping () throws -> Void
    ) async throws -> PreparedLiquiditySubmission {
        try await nodeOperationFactory.prepareLiquiditySubmission(
            for: info,
            preSigningValidation: preSigningValidation
        )
    }

    func submitPreparedLiquidity(
        _ submission: PreparedLiquiditySubmission,
        info: TransferInfo,
        preTransportValidation: @escaping () throws -> Void
    ) async throws -> Data {
        guard
            let call = submission.preparedExtrinsic.call,
            let transactionHash = try? Data(
                hexStringSSF: submission.transactionHash
            )
        else {
            submission.discard()
            throw WalletNetworkOperationFactoryError.invalidContext
        }
        let pending = try TransactionHistoryItem
            .createFromPreparedLiquidity(
                info,
                transactionHash: transactionHash,
                senderAddress: address,
                rawFee: submission.rawFee,
                exactCall: call
            )

        // The exact-call overlay is durable before transport. A crash or an
        // ambiguous RPC result therefore cannot make the transaction vanish
        // or encourage rebuilding/retrying different signed bytes.
        try await performLocalHistorySave(
            updates: [pending],
            deletes: []
        )

        do {
            return try await nodeOperationFactory.submitPreparedLiquidity(
                submission,
                info: info,
                preTransportValidation: preTransportValidation
            )
        } catch let error as PreparedExtrinsicTransportError {
            if case .failedBeforeTransport = error {
                // Removal is best effort: a stale local pending row is safer
                // than deleting an ambiguously submitted transaction.
                try? await performLocalHistorySave(
                    updates: [],
                    deletes: [pending.identifier]
                )
            }
            throw error
        } catch {
            // Unknown error classes after the one-shot handoff are retained as
            // pending and reconciled. Never infer that transport did not run.
            throw PreparedExtrinsicTransportError.submissionUnknown(
                localHash:
                    Sora2PendingSubmissionStore.normalizedHash(
                        submission.transactionHash
                    ) ?? submission.transactionHash,
                error: error
            )
        }
    }

    private func performLocalHistorySave(
        updates: [TransactionHistoryItem],
        deletes: [String]
    ) async throws {
        let operation = txStorage.saveOperation(
            { updates },
            { deletes }
        )
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                operation.completionBlock = {
                    continuation.resume(
                        with: operation.result ??
                            .failure(
                                BaseOperationError.parentOperationCancelled
                            )
                    )
                }
                OperationManagerFacade.sharedDefaultQueue.addOperation(
                    operation
                )
            }
        }, onCancel: {
            operation.cancel()
        })
    }

    func searchOperation(_ searchString: String) -> CompoundOperationWrapper<[SearchData]?> {
        contactsOperation(matching: searchString.lowercased())
    }

    func contactsOperation() -> CompoundOperationWrapper<[SearchData]?> {
        contactsOperation(matching: "")
    }

    private func contactsOperation(matching query: String) -> CompoundOperationWrapper<[SearchData]?> {
        let currentNetworkType = networkType
        let targetAddress = address
        let accountsOperation = accountsRepository.fetchAllOperation(with: RepositoryFetchOptions())
        let contactsOperation = contactsOperationFactory.fetchContactsOperation()
        let mapOperation: BaseOperation<[SearchData]?> = ClosureOperation {
            let accounts = try accountsOperation
                .extractResultData(throwing: BaseOperationError.parentOperationCancelled)
            let contacts = try contactsOperation.targetOperation
                .extractResultData(throwing: BaseOperationError.parentOperationCancelled)

            // Only decode addresses that will be returned. Every match still goes
            // through the normal address and network checks in SearchData.
            func matches(_ address: String, _ name: String?) -> Bool {
                query.isEmpty || address.lowercased().contains(query) || name?.lowercased().contains(query) == true
            }

            let addressFactory = SS58AddressFactory()
            var results: [SearchData] = []
            if query.isEmpty { results.reserveCapacity(accounts.count + contacts.count) }
            var localAddresses = Set<String>()
            for account in accounts where account.networkType == currentNetworkType {
                // A remote alias must not shadow a local wallet, even on a name-only search.
                guard localAddresses.insert(account.address).inserted,
                      matches(account.address, account.username) else { continue }
                results.append(try SearchData.createFromAccountItem(account, addressFactory: addressFactory))
            }

            for contact in contacts where contact.targetAddress == targetAddress {
                guard !localAddresses.contains(contact.peerAddress),
                      matches(contact.peerAddress, contact.peerName) else { continue }
                results.append(try SearchData.createFromContactItem(contact,
                                                                   networkType: currentNetworkType,
                                                                   addressFactory: addressFactory))
            }
            return results
        }

        mapOperation.addDependency(contactsOperation.targetOperation)
        mapOperation.addDependency(accountsOperation)

        let dependencies = contactsOperation.allOperations + [accountsOperation]

        return CompoundOperationWrapper(targetOperation: mapOperation,
                                        dependencies: dependencies)
    }

    func withdrawalMetadataOperation(_ info: WithdrawMetadataInfo)
        -> CompoundOperationWrapper<WithdrawMetaData?> {
        nodeOperationFactory.withdrawalMetadataOperation(info)
    }

    func withdrawOperation(_ info: WithdrawInfo) -> CompoundOperationWrapper<Data> {
        nodeOperationFactory.withdrawOperation(info)
    }
}
