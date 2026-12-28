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
import Starscream
import xxHash_Swift

enum WalletNetworkOperationFactoryError: Error {
    case invalidAmount
    case invalidAsset
    case invalidChain
    case invalidReceiver
    case invalidContext
    case invalidFee
    case insufficientBalance
    /// The node's answer to a storage read left this key out: nothing is known about it.
    case storageNotAnswered
    /// A dry run of the signed call failed for this reason, so the call was not sent.
    case refusedByDryRun(String)
}

extension WalletNetworkOperationFactory: WalletNetworkOperationFactoryProtocol {
    func getPoolsDetails() throws -> CompoundOperationWrapper<[PoolDetails]> {
        CompoundOperationWrapper(targetOperation: .init())
    }

    func fetchBalanceOperation(_ assets: [String]) -> CompoundOperationWrapper<[BalanceData]?> {
        return CompoundOperationWrapper<[BalanceData]?>.createWithResult(nil)
    }

    func fetchTransactionHistoryOperation(_ filter: WalletHistoryRequest,
                                          pagination: Pagination)
        -> CompoundOperationWrapper<AssetTransactionPageData?> {
        let operation = ClosureOperation<AssetTransactionPageData?> {
            nil
        }

        return CompoundOperationWrapper(targetOperation: operation)
    }

    func transferMetadataOperation(_ info: TransferMetadataInfo) -> CompoundOperationWrapper<TransferMetaData?> {
        guard let asset = accountSettings.assets.first(where: { $0.identifier == info.assetId }) else {
            let error = WalletNetworkOperationFactoryError.invalidAsset
            return createCompoundOperation(result: .failure(error))
        }

        let chain = asset.chain

        guard let amount = Decimal(1.0).toSubstrateAmount(precision: asset.precision) else {
            let error = WalletNetworkOperationFactoryError.invalidAmount
            return createCompoundOperation(result: .failure(error))
        }

        guard let receiver = try? Data(hexStringSSF: info.receiver) else {
            let error = WalletNetworkOperationFactoryError.invalidReceiver
            return createCompoundOperation(result: .failure(error))
        }

        let feeAsset = accountSettings.assets.first(where: { $0.isFeeAsset }) ?? asset

        let compoundReceiver = createAccountInfoFetchOperation(receiver)

        let feeOperation = createExtrinsicFeeServiceOperation(asset: asset.identifier,
                                                              amount: amount,
                                                              receiver: info.receiver,
                                                              chain: chain)

        let mapOperation: ClosureOperation<TransferMetaData?> = ClosureOperation {
            let fee = try feeOperation.extractResultData(throwing: BaseOperationError.parentOperationCancelled)
            
            guard let bigIntFee = BigUInt(fee) else {
                return nil
            }

            let decimalFee = Decimal.fromSubstrateAmount(bigIntFee, precision: feeAsset.precision) ?? 0

            let amount = AmountDecimal(value: decimalFee)

            let feeDescription = FeeDescription(identifier: feeAsset.identifier,
                                                assetId: feeAsset.identifier,
                                                type: FeeType.fixed.rawValue,
                                                parameters: [amount])

            if let receiverInfo = try compoundReceiver.targetOperation
                .extractResultData(throwing: BaseOperationError.parentOperationCancelled) {
                let context = TransferMetadataContext(data: receiverInfo.data,
                                                      precision: asset.precision).toContext()
                return TransferMetaData(feeDescriptions: [feeDescription], context: context)
            } else {
                return TransferMetaData(feeDescriptions: [feeDescription])
            }
        }

        let dependencies = [feeOperation] /* + compoundInfo.allOperations */ + compoundReceiver.allOperations

        dependencies.forEach { mapOperation.addDependency($0) }

        return CompoundOperationWrapper(targetOperation: mapOperation, dependencies: dependencies)
    }

    func transferOperation(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        do {
            try Sora2LegacyTransferAdmission.requirePreparedPath(for: info.type)
        } catch {
            return createCompoundOperation(result: .failure(error))
        }
        switch info.type {
        case .swap:
            return swapOperationWrapper(info)
        case .liquidityAdd,
             .liquidityAddNewPool,
             .liquidityAddToExistingPoolFirstTime,
             .liquidityRemoval:
            return liquidityOperationWrapper(info)
        case .demeterClaimReward:
            return claimRewardDemeterOperationWrapper(info)
        case .demeterDeposit:
            return depositDemeterOperationWrapper(info)
        case .demeterWithdraw:
            return withdrawDemeterOperationWrapper(info)
        case .outgoing:
            return createCompoundOperation(
                result: .failure(WalletNetworkOperationFactoryError.invalidContext)
            )
        case .incoming, .slash, .reward, .extrinsic, .referral, .migration:
            return transferOperationWrapper(info)
        }
    }

    func estimateTransferFee(for info: TransferInfo) async throws -> Decimal {
        try Task.checkCancellation()
        guard info.type == .outgoing else {
            throw WalletNetworkOperationFactoryError.invalidContext
        }
        let closure = try exactTransferBuilderClosure(for: info)
        let service = extrinsicService
        let rawFee: String = try await withCheckedThrowingContinuation {
            continuation in
            service.estimateFee(closure, runningIn: .main) { result in
                continuation.resume(with: result)
            }
        }

        try Task.checkCancellation()
        let feeAssets = accountSettings.assets.filter {
            $0.identifier == WalletAssetId.xor.rawValue && $0.isFeeAsset
        }
        guard feeAssets.count == 1 else {
            throw WalletNetworkOperationFactoryError.invalidFee
        }
        return try Decimal.exactTransferFee(rawFee)
    }

    func prepareTransferSubmission(
        for info: TransferInfo,
        preSigningValidation: @escaping () throws -> Void
    ) async throws -> PreparedSora2TransferSubmission {
        try Task.checkCancellation()
        guard info.type == .outgoing else {
            throw WalletNetworkOperationFactoryError.invalidContext
        }
        let closure = try exactTransferBuilderClosure(for: info)
        let feeAssets = accountSettings.assets.filter {
            $0.identifier == WalletAssetId.xor.rawValue && $0.isFeeAsset
        }
        guard feeAssets.count == 1 else {
            throw WalletNetworkOperationFactoryError.invalidFee
        }

        let service = extrinsicService
        let signer = accountSigner
        let cancellable = CancellableCallRelay()
        let qualification: PreparedExtrinsicFeeQualification = try await
            withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { continuation in
                    let call = service.prepareAndEstimateFee(
                        closure,
                        signer: signer,
                        preSigningValidation: preSigningValidation,
                        runningIn: .main
                    ) { result in
                        continuation.resume(with: result)
                    }
                    cancellable.set(call)
                }
            }, onCancel: {
                cancellable.cancel()
            })

        do {
            try Task.checkCancellation()
            let exactFee = try Decimal.exactTransferFee(qualification.rawFee)
            return PreparedSora2TransferSubmission(
                fee: exactFee,
                rawFee: qualification.rawFee,
                preparedExtrinsic: qualification.prepared
            )
        } catch {
            qualification.prepared.discard()
            throw error
        }
    }

    func submitPreparedTransfer(
        _ submission: PreparedSora2TransferSubmission,
        info _: TransferInfo,
        preTransportValidation: @escaping () throws -> Void
    ) async throws -> Data {
        do {
            try Task.checkCancellation()
        } catch {
            submission.discard()
            throw PreparedExtrinsicTransportError.failedBeforeTransport(error)
        }
        guard let signer = accountSigner as? LifecycleSigningWrapperProtocol else {
            submission.discard()
            throw PreparedExtrinsicTransportError.failedBeforeTransport(
                ExtrinsicServiceError.lifecycleSignerRequired
            )
        }
        let boundAccount = signer.signingAccount
        let service = extrinsicService
        let cancellable = CancellableCallRelay()
        let returnedHash: String = try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation {
                    continuation in
                    let call = service.submitPrepared(
                        submission.preparedExtrinsic,
                        retainingTransportWitness: false,
                        expectedRawFee: submission.rawFee,
                        preTransportValidation: {
                            try preTransportValidation()
                            guard
                                let selected = SelectedWalletSettings.shared
                                    .currentAccount,
                                selected.isSelected,
                                selected.address == boundAccount.address,
                                selected.publicKeyData ==
                                    boundAccount.publicKeyData,
                                selected.cryptoType == boundAccount.cryptoType,
                                selected.networkType == boundAccount.networkType
                            else {
                                throw SigningWrapperError
                                    .missingSelectedAccount
                            }
                        },
                        runningIn: .main
                    ) { result in
                        continuation.resume(with: result)
                    }
                    cancellable.set(call)
                }
            },
            onCancel: {
                cancellable.cancel()
            }
        )
        guard
            Sora2PendingSubmissionStore.normalizedHash(returnedHash) ==
                Sora2PendingSubmissionStore.normalizedHash(
                    submission.transactionHash
                )
        else {
            throw PreparedExtrinsicTransportError.submissionUnknown(
                localHash:
                    Sora2PendingSubmissionStore.normalizedHash(
                        submission.transactionHash
                    ) ?? submission.transactionHash,
                error: ExtrinsicServiceError.invalidLocalHash
            )
        }
        return try Data(hexStringSSF: returnedHash)
    }

    func estimateLiquidityFee(for info: TransferInfo) async throws -> Decimal {
        try Task.checkCancellation()
        let closure = try exactLiquidityBuilderClosure(for: info)
        let service = extrinsicService
        let rawFee: String = try await withCheckedThrowingContinuation { continuation in
            service.estimateFee(closure, runningIn: .main) { result in
                continuation.resume(with: result)
            }
        }

        try Task.checkCancellation()
        let feeAssets = accountSettings.assets.filter {
            $0.identifier == WalletAssetId.xor.rawValue && $0.isFeeAsset
        }
        guard feeAssets.count == 1 else {
            throw WalletNetworkOperationFactoryError.invalidFee
        }
        return try Decimal.exactTransferFee(rawFee)
    }

    func prepareLiquiditySubmission(
        for info: TransferInfo,
        preSigningValidation: @escaping () throws -> Void
    ) async throws -> PreparedLiquiditySubmission {
        try Task.checkCancellation()
        let closure = try exactLiquidityBuilderClosure(for: info)
        let feeAssets = accountSettings.assets.filter {
            $0.identifier == WalletAssetId.xor.rawValue && $0.isFeeAsset
        }
        guard feeAssets.count == 1 else {
            throw WalletNetworkOperationFactoryError.invalidFee
        }

        let service = extrinsicService
        let signer = accountSigner
        let cancellable = CancellableCallRelay()
        let qualification: PreparedExtrinsicFeeQualification = try await
            withTaskCancellationHandler(operation: {
                try await withCheckedThrowingContinuation { continuation in
                    let call = service.prepareAndEstimateFee(
                        closure,
                        signer: signer,
                        preSigningValidation: preSigningValidation,
                        runningIn: .main
                    ) { result in
                        continuation.resume(with: result)
                    }
                    cancellable.set(call)
                }
            }, onCancel: {
                cancellable.cancel()
            })

        do {
            try Task.checkCancellation()
            let exactFee = try Decimal.exactTransferFee(qualification.rawFee)
            return PreparedLiquiditySubmission(
                fee: exactFee,
                rawFee: qualification.rawFee,
                preparedExtrinsic: qualification.prepared
            )
        } catch {
            qualification.prepared.discard()
            throw error
        }
    }

    func submitPreparedLiquidity(
        _ submission: PreparedLiquiditySubmission,
        info _: TransferInfo,
        preTransportValidation: @escaping () throws -> Void
    ) async throws -> Data {
        try await submitPrepared(
            submission.preparedExtrinsic,
            rawFee: submission.rawFee,
            preTransportValidation: preTransportValidation
        )
    }

    private func submitPrepared(
        _ prepared: PreparedExtrinsicSubmission,
        rawFee: String,
        preTransportValidation: @escaping () throws -> Void
    ) async throws -> Data {
        do {
            try Task.checkCancellation()
        } catch {
            prepared.discard()
            throw PreparedExtrinsicTransportError.failedBeforeTransport(error)
        }
        guard let signer = accountSigner as? LifecycleSigningWrapperProtocol else {
            prepared.discard()
            throw PreparedExtrinsicTransportError.failedBeforeTransport(
                ExtrinsicServiceError.lifecycleSignerRequired
            )
        }
        let boundAccount = signer.signingAccount
        let service = extrinsicService
        let cancellable = CancellableCallRelay()
        let returnedHash: String = try await withTaskCancellationHandler(
            operation: {
                try await withCheckedThrowingContinuation {
                    continuation in
                    let call = service.submitPrepared(
                        prepared,
                        retainingTransportWitness: false,
                        expectedRawFee: rawFee,
                        preTransportValidation: {
                            try preTransportValidation()
                            guard
                                let selected =
                                    SelectedWalletSettings.shared
                                        .currentAccount,
                                selected.isSelected,
                                selected.address == boundAccount.address,
                                selected.publicKeyData ==
                                    boundAccount.publicKeyData,
                                selected.cryptoType == boundAccount.cryptoType,
                                selected.networkType ==
                                    boundAccount.networkType
                            else {
                                throw SigningWrapperError
                                    .missingSelectedAccount
                            }
                        },
                        runningIn: .main
                    ) { result in
                        continuation.resume(with: result)
                    }
                    cancellable.set(call)
                }
            },
            onCancel: {
                cancellable.cancel()
            }
        )
        guard
            Sora2PendingSubmissionStore.normalizedHash(returnedHash) ==
                Sora2PendingSubmissionStore.normalizedHash(
                    prepared.hash
                )
        else {
            throw PreparedExtrinsicTransportError.submissionUnknown(
                localHash:
                    Sora2PendingSubmissionStore.normalizedHash(
                        prepared.hash
                    ) ?? prepared.hash,
                error: ExtrinsicServiceError.invalidLocalHash
            )
        }
        return try Data(hexStringSSF: returnedHash)
    }

    /// Signs the call and sends it unless a dry run of its bytes fails: a call that fails on the chain
    /// still costs its fee. Bytes the chain would not take at all cost nothing, so only a failed call
    /// stops here, and a node that gives no dry run stops nothing.
    private func createDryRunExtrinsicOperation(closure: @escaping ExtrinsicBuilderClosure) -> BaseOperation<Data> {
        AwaitOperation<Data> { [self] in
            try Task.checkCancellation()
            let service = extrinsicService
            let signer = accountSigner
            let signed: PreparedExtrinsicFeeQualification = try await withCheckedThrowingContinuation { continuation in
                service.prepareAndEstimateFee(closure, signer: signer, preSigningValidation: {}, runningIn: .main) {
                    continuation.resume(with: $0)
                }
            }
            let node = HashiBridgeSoraRPC(engine: engine, runtime: runtimeService)
            if let hex = try? signed.prepared.hexForPreflight(),
               case let .dispatchError(reason) = try? await node.dryRun(hex) {
                signed.prepared.discard()
                throw WalletNetworkOperationFactoryError.refusedByDryRun(reason)
            }
            return try await submitPrepared(signed.prepared, rawFee: signed.rawFee, preTransportValidation: {})
        }
    }

    private func liquidityOperationWrapper(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        do {
            let closure = try exactLiquidityBuilderClosure(for: info)
            let operation = createExtrinsicServiceOperation(closure: closure)
            let mapOperation: ClosureOperation<Data> = ClosureOperation {
                let hashString = try operation
                    .extractResultData(throwing: BaseOperationError.parentOperationCancelled)
                return try Data(hexStringSSF: hashString)
            }
            mapOperation.addDependency(operation)
            return CompoundOperationWrapper(targetOperation: mapOperation, dependencies: [operation])
        } catch {
            return createCompoundOperation(result: .failure(error))
        }
    }

    /// The sole liquidity call constructor used by both fee qualification and
    /// submission. Keeping parsing, rounding, and batch order here prevents a
    /// reviewed fee from describing a different extrinsic shape.
    private func exactLiquidityBuilderClosure(for info: TransferInfo) throws -> ExtrinsicBuilderClosure {
        let first = accountSettings.assets.filter { $0.identifier == info.source }
        let second = accountSettings.assets.filter { $0.identifier == info.destination }
        guard !info.source.isEmpty, !info.destination.isEmpty, info.source != info.destination,
              first.count == 1, let assetA = first.first,
              second.count == 1, let assetB = second.first,
              let precisionA = WalletAssetPrecision.signing(for: assetA),
              let precisionB = WalletAssetPrecision.signing(for: assetB) else {
            throw WalletNetworkOperationFactoryError.invalidAsset
        }
        guard info.asset == info.source,
              let context = info.context,
              context[TransactionContextKeys.sourcePrecision] == String(precisionA),
              context[TransactionContextKeys.destinationPrecision] == String(precisionB),
              let rawDesiredA = context[TransactionContextKeys.firstAssetAmount],
              let rawDesiredB = context[TransactionContextKeys.secondAssetAmount],
              let desiredA = AmountDecimal(string: rawDesiredA)?.decimalValue,
              let desiredB = AmountDecimal(string: rawDesiredB)?.decimalValue,
              let rawSlippage = context[TransactionContextKeys.slippage],
              let slippage = PolkaswapSlippage(contextValue: rawSlippage),
              let dexId = context[TransactionContextKeys.dex] else {
            throw WalletNetworkOperationFactoryError.invalidContext
        }
        guard let a = LiquidityQuantity(desiredA, precision: precisionA),
              let b = LiquidityQuantity(desiredB, precision: precisionB),
              let amountMinA = a.minimum(slippage),
              let amountMinB = b.minimum(slippage) else {
            throw WalletNetworkOperationFactoryError.invalidAmount
        }
        guard info.amount.decimalValue == desiredA else {
            throw WalletNetworkOperationFactoryError.invalidContext
        }

        switch info.type {
        case .liquidityAdd, .liquidityAddToExistingPoolFirstTime, .liquidityAddNewPool:
            guard let amountA = desiredA.exactTransferUnits(precision: precisionA),
                  let amountB = desiredB.exactTransferUnits(precision: precisionB) else {
                throw WalletNetworkOperationFactoryError.invalidAmount
            }

            let transactionType = info.type
            return { builder in
                let callFactory = SubstrateCallFactory()
                let depositCall = try callFactory.depositLiquidity(
                    dexId: dexId,
                    assetA: assetA.identifier,
                    assetB: assetB.identifier,
                    desiredA: amountA,
                    desiredB: amountB,
                    minA: amountMinA,
                    minB: amountMinB
                )

                switch transactionType {
                case .liquidityAdd:
                    return try builder.adding(call: depositCall)
                case .liquidityAddToExistingPoolFirstTime:
                    let initializeCall = try callFactory.initializePool(
                        dexId: dexId,
                        baseAssetId: assetA.identifier,
                        targetAssetId: assetB.identifier
                    )
                    return try builder
                        .with(shouldUseAtomicBatch: true)
                        .adding(call: initializeCall)
                        .adding(call: depositCall)
                case .liquidityAddNewPool:
                    let registerCall = try callFactory.register(
                        dexId: dexId,
                        baseAssetId: assetA.identifier,
                        targetAssetId: assetB.identifier
                    )
                    let initializeCall = try callFactory.initializePool(
                        dexId: dexId,
                        baseAssetId: assetA.identifier,
                        targetAssetId: assetB.identifier
                    )
                    return try builder
                        .with(shouldUseAtomicBatch: true)
                        .adding(call: registerCall)
                        .adding(call: initializeCall)
                        .adding(call: depositCall)
                default:
                    throw WalletNetworkOperationFactoryError.invalidContext
                }
            }

        case .liquidityRemoval:
            guard let rawFirstReserves = context[TransactionContextKeys.firstReserves],
                  let firstReserves = AmountDecimal(string: rawFirstReserves)?.decimalValue,
                  let rawTotalIssuances = context[TransactionContextKeys.totalIssuances],
                  let totalIssuances = AmountDecimal(string: rawTotalIssuances)?.decimalValue else {
                throw WalletNetworkOperationFactoryError.invalidContext
            }

            guard let reserve = firstReserves.exactTransferUnits(precision: precisionA),
                  let issued = totalIssuances.exactTransferUnits(precision: precisionA),
                  let assetDesired = a.burn(reserve: reserve, issuance: issued) else {
                throw WalletNetworkOperationFactoryError.invalidAmount
            }

            return { builder in
                let call = try SubstrateCallFactory().withdrawLiquidityCall(
                    dexId: dexId,
                    assetA: assetA.identifier,
                    assetB: assetB.identifier,
                    assetDesired: assetDesired,
                    minA: amountMinA,
                    minB: amountMinB
                )
                return try builder.adding(call: call)
            }

        default:
            throw WalletNetworkOperationFactoryError.invalidContext
        }
    }

    private func transferOperationWrapper(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        do {
            let closure = try exactTransferBuilderClosure(for: info)
            let transferOperation = createExtrinsicServiceOperation(
                closure: closure
            )
            let mapOperation: ClosureOperation<Data> = ClosureOperation {
                let hashString = try Sora2LegacySubmissionProjection
                    .transactionHash(from: transferOperation.result)
                return try Data(hexStringSSF: hashString)
            }
            mapOperation.addDependency(transferOperation)
            return CompoundOperationWrapper(
                targetOperation: mapOperation,
                dependencies: [transferOperation]
            )
        } catch {
            return createCompoundOperation(result: .failure(error))
        }
    }

    /// The only ordinary-transfer call constructor. Preview, exact signed fee
    /// qualification, history projection, and transport all retain this shape.
    private func exactTransferBuilderClosure(
        for info: TransferInfo
    ) throws -> ExtrinsicBuilderClosure {
        let transfer = try info.reviewedTransfer(assets: accountSettings.assets)
        return { builder in
            let transferCall = try SubstrateCallFactory().transfer(
                to: info.destination,
                asset: info.asset,
                amount: transfer.units
            )
            return try builder.adding(call: transferCall)
        }
    }

    private func swapOperationWrapper(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        // Each signed amount is scaled by the decimals of its own asset.
        // Predefined assets use the runtime's fixed value, never one a node
        // reported.
        guard info.asset != info.destination,
            let asset = accountSettings.assets.first(where: { $0.identifier == info.asset }),
            let precisions = SwapAssetPrecisions(info: info, assets: accountSettings.assets)
        else {
            let error = WalletNetworkOperationFactoryError.invalidAsset
            return createCompoundOperation(result: .failure(error))
        }

        guard let context = info.context else {
            let error = WalletNetworkOperationFactoryError.invalidContext
            return createCompoundOperation(result: .failure(error))
        }

        guard let amountCall = info.amountCall(
            sourcePrecision: precisions.source,
            destinationPrecision: precisions.destination
        ) else {
            let error = WalletNetworkOperationFactoryError.invalidContext
            return createCompoundOperation(result: .failure(error))
        }

        guard let sourceType = context[TransactionContextKeys.marketType],
              let marketType = LiquiditySourceType(rawValue: sourceType),
              let dexId = context[TransactionContextKeys.dex] else {
            return createCompoundOperation(result: .failure(WalletNetworkOperationFactoryError.invalidContext))
        }
        let marketCode = marketType.code
        let filter = marketType.filter

        let builderClosure: ExtrinsicBuilderClosure = { builder in
            let call = try SubstrateCallFactory().swap(
                from: asset.identifier,
                to: info.destination,
                dexId: dexId,
                amountCall: amountCall,
                type: marketCode,
                filter: filter
            )
            return try builder.adding(call: call)
        }

        let wrapper = createExtrinsicServiceOperation(closure: builderClosure)

        let mapOperation: ClosureOperation<Data> = ClosureOperation {
            let hashString = try wrapper
                .extractResultData(throwing: BaseOperationError.parentOperationCancelled)

            return try Data(hexStringSSF: hashString)
        }

        mapOperation.addDependency(wrapper)

        return CompoundOperationWrapper(targetOperation: mapOperation,
                                        dependencies: [wrapper])
    }

    func searchOperation(_ searchString: String) -> CompoundOperationWrapper<[SearchData]?> {
        return CompoundOperationWrapper<[SearchData]?>.createWithResult(nil)
    }

    func contactsOperation() -> CompoundOperationWrapper<[SearchData]?> {
        return CompoundOperationWrapper<[SearchData]?>.createWithResult(nil)
    }

    func withdrawalMetadataOperation(_ info: WithdrawMetadataInfo)
        -> CompoundOperationWrapper<WithdrawMetaData?> {
        return CompoundOperationWrapper<WithdrawMetaData?>.createWithResult(nil)
    }

    func withdrawOperation(_ info: WithdrawInfo) -> CompoundOperationWrapper<Data> {
        return CompoundOperationWrapper<Data>.createWithResult(Data())
    }
    
    private func claimRewardDemeterOperationWrapper(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        guard let demeterContext = validatedDemeterContext(info) else {
            return createCompoundOperation(result: .failure(WalletNetworkOperationFactoryError.invalidContext))
        }

        let closure: ExtrinsicBuilderClosure = { builder in
            let callFactory = SubstrateCallFactory()

            let demeterCall = try callFactory.claimRewardFromDemeterFarmCall(
                baseAssetId: info.source,
                targetAssetId: info.destination,
                rewardAssetId: demeterContext.rewardAsset,
                isFarm: demeterContext.isFarm
            )

            return try builder.adding(call: demeterCall)
        }

        let transferOperation = createExtrinsicServiceOperation(closure: closure)

        let mapOperation: ClosureOperation<Data> = ClosureOperation {
            let hashString = try transferOperation
                .extractResultData(throwing: BaseOperationError.parentOperationCancelled)

            return try Data(hexStringSSF: hashString)
        }

        mapOperation.addDependency(transferOperation)

        return CompoundOperationWrapper(targetOperation: mapOperation, dependencies: [transferOperation])
    }
    
    private func depositDemeterOperationWrapper(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        guard info.amount.decimalValue > 0,
              let amount = info.amount.decimalValue.toSubstrateAmount(precision: 18),
              amount > 0 else {
            let error = WalletNetworkOperationFactoryError.invalidAmount
            return createCompoundOperation(result: .failure(error))
        }

        guard let demeterContext = validatedDemeterContext(info) else {
            return createCompoundOperation(result: .failure(WalletNetworkOperationFactoryError.invalidContext))
        }

        let closure: ExtrinsicBuilderClosure = { builder in
            let callFactory = SubstrateCallFactory()

            let demeterCall = try callFactory.depositLiquidityToDemeterFarmCall(
                baseAssetId: info.source,
                targetAssetId: info.destination,
                rewardAssetId: demeterContext.rewardAsset,
                isFarm: demeterContext.isFarm,
                amount: amount
            )

            return try builder.adding(call: demeterCall)
        }

        let transferOperation = createExtrinsicServiceOperation(closure: closure)

        let mapOperation: ClosureOperation<Data> = ClosureOperation {
            let hashString = try transferOperation
                .extractResultData(throwing: BaseOperationError.parentOperationCancelled)

            return try Data(hexStringSSF: hashString)
        }

        mapOperation.addDependency(transferOperation)

        return CompoundOperationWrapper(targetOperation: mapOperation, dependencies: [transferOperation])
    }
    
    private func withdrawDemeterOperationWrapper(_ info: TransferInfo) -> CompoundOperationWrapper<Data> {
        guard info.amount.decimalValue > 0,
              let amount = info.amount.decimalValue.toSubstrateAmount(precision: 18),
              amount > 0 else {
            let error = WalletNetworkOperationFactoryError.invalidAmount
            return createCompoundOperation(result: .failure(error))
        }

        guard let demeterContext = validatedDemeterContext(info) else {
            return createCompoundOperation(result: .failure(WalletNetworkOperationFactoryError.invalidContext))
        }

        let closure: ExtrinsicBuilderClosure = { builder in
            let callFactory = SubstrateCallFactory()

            let demeterCall = try callFactory.withdrawLiquidityFromDemeterFarmCall(
                baseAssetId: info.source,
                targetAssetId: info.destination,
                rewardAssetId: demeterContext.rewardAsset,
                isFarm: demeterContext.isFarm,
                amount: amount
            )

            return try builder.adding(call: demeterCall)
        }

        return CompoundOperationWrapper(targetOperation: createDryRunExtrinsicOperation(closure: closure))
    }

    private func validatedDemeterContext(
        _ info: TransferInfo
    ) -> (rewardAsset: String, isFarm: Bool)? {
        guard !info.source.isEmpty,
              !info.destination.isEmpty,
              let context = info.context,
              let rewardAsset = context[TransactionContextKeys.rewardAsset],
              !rewardAsset.isEmpty,
              let rawIsFarm = context[TransactionContextKeys.isFarm],
              rawIsFarm == "0" || rawIsFarm == "1" else {
            return nil
        }
        return (rewardAsset, rawIsFarm == "1")
    }
}

extension Decimal {
    /// A transfer must be representable in both the review and the runtime Balance.
    func exactTransferUnits(precision: Int16) -> BigUInt? {
        guard (0...18).contains(precision),
              let units = exactSubstrateAmount(precision: precision),
              units.bitWidth <= 128 else { return nil }
        return units
    }

    /// XOR is always scaled by 18. Refuse a fee Foundation cannot reproduce exactly.
    static func exactTransferFee(_ raw: String) throws -> Decimal {
        guard let units = BigUInt(raw), units > 0, units.bitWidth <= 128,
              let fee = Decimal.fromSubstrateAmount(units, precision: 18),
              fee.exactTransferUnits(precision: 18) == units else {
            throw WalletNetworkOperationFactoryError.invalidFee
        }
        return fee
    }
}

extension TransferInfo {
    func reviewedTransfer(assets: [WalletAsset]) throws -> (precision: Int16, units: BigUInt) {
        let matches = assets.filter { $0.identifier == asset }
        guard !destination.isEmpty, !asset.isEmpty, matches.count == 1,
              let token = matches.first,
              let precision = WalletAssetPrecision.signing(for: token) else {
            throw WalletNetworkOperationFactoryError.invalidAsset
        }
        if type == .outgoing, context?[TransactionContextKeys.sourcePrecision] != String(precision) {
            throw WalletNetworkOperationFactoryError.invalidContext
        }
        guard let units = amount.decimalValue.exactTransferUnits(precision: precision) else {
            throw WalletNetworkOperationFactoryError.invalidAmount
        }
        return (precision, units)
    }
}
