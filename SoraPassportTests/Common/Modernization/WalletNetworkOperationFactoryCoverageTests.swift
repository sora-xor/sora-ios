// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import RobinHood
import SoraFoundation
import SSFModels
import SSFUtils
import SSFStorageQueryKitFixed
import SoraUIKit
import XCTest
@testable import SoraPassport

extension WalletNetworkOperationFactoryCoverageTests {
    private func pendingHistory(_ info: TransferInfo, sender: String = "bound-history-owner",
                                swapPrecisions: SwapAssetPrecisions? = SwapAssetPrecisions(source: 18, destination: 18)) throws -> TransactionHistoryItem {
        try TransactionHistoryItem.createFromTransferInfo(info, transactionHash: Data([1, 2, 3]), senderAddress: sender,
            networkType: 69, addressFactory: SS58AddressFactory(), swapPrecisions: swapPrecisions)
    }
    private func pendingCall<T: Decodable>(_ item: TransactionHistoryItem, as type: T.Type) throws -> T {
        try JSONDecoder.scaleCompatible(snakeCase: false).decode(type, from: XCTUnwrap(item.call))
    }
    func testPendingSwapHistoryKeepsTheReviewedAmountsAndMarket() throws {
        let history = try pendingHistory(product(.swap))
        let call = try JSONDecoder.scaleCompatible(snakeCase: true).decode(RuntimeCall<SwapCall>.self, from: XCTUnwrap(history.call))
        XCTAssertEqual(call.args.inputAssetId.value, xor); XCTAssertEqual(call.args.outputAssetId.value, val)
        XCTAssertEqual(call.args.amount[.desiredInput]?.desired, BigUInt("1000000000000000000"))
        XCTAssertEqual(call.args.amount[.desiredInput]?.slip, BigUInt("1990000000000000000"))
        XCTAssertEqual(call.args.liquiditySourceType, [["XYKPool", nil]])
        XCTAssertEqual(history.sender, "bound-history-owner"); XCTAssertEqual(history.receiver, val)
        XCTAssertEqual(history.txHash, "0x010203"); XCTAssertEqual(history.status, .pending)
        XCTAssertNil(history.blockNumber); XCTAssertNil(history.txIndex)
    }
    func testPendingSwapHistoryRejectsIncompleteOrInconsistentReviewContext() {
        for changes in [[TransactionContextKeys.marketType: "unknown"], [TransactionContextKeys.desire: "invalid"],
                        [TransactionContextKeys.minMaxValue: "1"], [TransactionContextKeys.slippage: "invalid"]] {
            XCTAssertThrowsError(try pendingHistory(product(.swap, changes: changes)))
        }
    }
    func testPendingClaimHistoryKeepsBothAssetsRewardAssetAndFarmFlag() throws {
        for farm in ["0", "1"] {
            let history = try pendingHistory(product(.demeterClaimReward, changes: [TransactionContextKeys.isFarm: farm]))
            let call = try pendingCall(history, as: RuntimeCall<DemeterFarmingClaimRewardCall>.self)
            XCTAssertEqual(call.callName, "get_rewards"); XCTAssertEqual(call.args.baseAssetId.value, xor)
            XCTAssertEqual(call.args.targetAssetId.value, val); XCTAssertEqual(call.args.rewardAssetId.value, WalletAssetId.pswap.rawValue)
            XCTAssertEqual(call.args.isFarm, farm == "1")
        }
    }
    func testPendingFarmDepositKeepsEveryAtomicUnit() throws {
        let history = try pendingHistory(product(.demeterDeposit, amount: Decimal(string: "1.234567890123456789")!))
        let call = try pendingCall(history, as: RuntimeCall<DemeterFarmingDepositLiquidityCall>.self)
        XCTAssertEqual(call.callName, "deposit"); XCTAssertEqual(call.args.amount, BigUInt("1234567890123456789"))
        XCTAssertEqual(call.args.baseAssetId.value, xor); XCTAssertEqual(call.args.targetAssetId.value, val)
        XCTAssertTrue(call.args.isFarm)
    }
    func testPendingFarmWithdrawalKeepsOneAtomicUnitAndNonFarmFlag() throws {
        let history = try pendingHistory(product(.demeterWithdraw, amount: Decimal(string: "0.000000000000000001")!, changes: [TransactionContextKeys.isFarm: "0"]))
        let call = try pendingCall(history, as: RuntimeCall<DemeterFarmingWithdrawLiquidityCall>.self)
        XCTAssertEqual(call.callName, "withdraw"); XCTAssertEqual(call.args.amount, 1); XCTAssertFalse(call.args.isFarm)
        XCTAssertEqual(call.args.rewardAssetId.value, WalletAssetId.pswap.rawValue)
    }
    func testPendingFarmHistoryCannotInventMissingPairOrRewardContext() {
        for type in [TransactionType.demeterDeposit, .demeterWithdraw, .demeterClaimReward] {
            for info in [product(type, source: ""), product(type, destination: ""),
                         product(type, changes: [TransactionContextKeys.rewardAsset: ""]),
                         product(type, changes: [TransactionContextKeys.isFarm: "true"])] {
                XCTAssertThrowsError(try pendingHistory(info))
            }
        }
    }
    func testPendingFarmHistoryRejectsNonpositiveAndSubAtomicAmounts() {
        for type in [TransactionType.demeterDeposit, .demeterWithdraw] {
            for amount in [Decimal.zero, -1, Decimal(string: "0.0000000000000000001")!] {
                XCTAssertThrowsError(try pendingHistory(product(type, amount: amount)))
            }
        }
    }
    func testPendingTransferHistoryRequiresSenderAssetAndPositiveAtomicAmount() {
        XCTAssertThrowsError(try pendingHistory(transfer(), sender: ""))
        XCTAssertThrowsError(try pendingHistory(transfer(asset: "")))
        for amount in [Decimal.zero, -1, Decimal(string: "0.0000000000000000001")!] {
            XCTAssertThrowsError(try pendingHistory(transfer(amount: amount)))
        }
    }
    func testPendingHistoryUsesOnlyTheNetworkFeeAndConvertsItExactly() throws {
        let original = transfer()
        let fees = [Fee(value: AmountDecimal(value: 99), feeDescription: FeeDescription(identifier: "provider", assetId: xor, type: "provider", parameters: [])),
                    Fee(value: AmountDecimal(string: "0.000000000000000007")!, feeDescription: FeeDescription(identifier: "network", assetId: xor, type: "fee", parameters: []))]
        let info = TransferInfo(source: original.source, destination: original.destination, amount: original.amount,
            asset: original.asset, details: original.details, fees: fees, context: original.context)
        XCTAssertEqual(try pendingHistory(info).fee, "7")
        XCTAssertEqual(try pendingHistory(original).fee, "0")
    }
}

/// Runs the production factory and call constructors with an in-memory service boundary.
/// The recording service executes each builder closure; it never signs or contacts a node.
@MainActor
final class WalletNetworkOperationFactoryCoverageTests: XCTestCase {
    private let xor = WalletAssetId.xor.rawValue
    private let val = WalletAssetId.val.rawValue
    /// A listed but not predefined token with 6 decimals. Predefined assets
    /// always sign with the runtime's 18 decimals, whatever their settings say.
    private let token6 = "0x0003b1dbee890acfb1b3bc12d1bb3b4295f52755423f84d1751b2545cebf000b"
    private let receiver = String(repeating: "03", count: 32)
    private let queue = OperationQueue()
    private var previousSelectedAccount: AccountItem?
    override func setUp() { super.setUp(); previousSelectedAccount = SelectedWalletSettings.shared.currentAccount }
    override func tearDown() { SelectedWalletSettings.shared.commitInternalValue(previousSelectedAccount); super.tearDown() }

    private func asset(_ id: String, precision: Int16 = 18) -> WalletAsset {
        WalletAsset(identifier: id, name: LocalizableResource { _ in id }, symbol: id, precision: precision)
    }
    private func make(assets: [WalletAsset]? = nil, accountSigner: SigningWrapperProtocol? = nil, engine: JSONRPCEngine? = nil, runtime: SoraPassport.RuntimeCodingServiceProtocol? = nil, storage: AnyDataProviderRepository<ChainStorageItem>? = nil) throws -> (WalletNetworkOperationFactory, FactoryExtrinsics) {
        let service = FactoryExtrinsics()
        let signer = accountSigner ?? FactoryNoSigner()
        return (WalletNetworkOperationFactory(
            engine: engine ?? FactoryNoEngine(),
            requestFactory: StorageRequestFactory(remoteFactory: StorageKeyFactory(), operationManager: OperationManager()),
            runtimeService: runtime ?? FactoryNoRuntime(),
            accountSettings: WalletAccountSettings(accountId: receiver, assets: assets ?? [asset(xor), asset(val, precision: 6), asset(token6, precision: 6)]),
            cryptoType: .sr25519, accountSigner: signer, extrinsicService: service, dummySigner: signer,
            chainStorage: storage ?? AnyDataProviderRepository(FactoryEmptyStorage()),
            localStorageIdFactory: try ChainStorageIdFactory(chain: .sora)), service)
    }
    private func transfer(amount: Decimal = 1, asset: String? = nil, destination: String? = nil,
                          type: TransactionType = .outgoing) -> TransferInfo {
        TransferInfo(source: "sender", destination: destination ?? receiver, amount: AmountDecimal(value: amount),
                     asset: asset ?? val, details: "", fees: [],
                     context: [TransactionContextKeys.transactionType: type.rawValue,
                               TransactionContextKeys.sourcePrecision: asset == token6 ? "6" : "18"])
    }
    private func liquidity(_ type: TransactionType = .liquidityAdd, changes: [String: String] = [:],
                           source: String? = nil, destination: String? = nil, omitting: String? = nil) -> TransferInfo {
        let base = source ?? xor
        let target = destination ?? token6
        var context = [TransactionContextKeys.transactionType: type.rawValue,
                       TransactionContextKeys.sourcePrecision: base == token6 ? "6" : "18",
                       TransactionContextKeys.destinationPrecision: target == token6 ? "6" : "18",
                       TransactionContextKeys.firstAssetAmount: "1.234567890123456789",
                       TransactionContextKeys.secondAssetAmount: "2.345678",
                       TransactionContextKeys.slippage: "0.5", TransactionContextKeys.dex: "0",
                       TransactionContextKeys.firstReserves: "10", TransactionContextKeys.totalIssuances: "30"]
        context.merge(changes) { _, new in new }
        if let omitting { context.removeValue(forKey: omitting) }
        let amount = AmountDecimal(string: context[TransactionContextKeys.firstAssetAmount] ?? "") ?? AmountDecimal(value: 1)
        return TransferInfo(source: base, destination: target,
                            amount: amount, asset: base, details: "", fees: [], context: context)
    }
    private func run<T>(_ wrapper: CompoundOperationWrapper<T>) async throws -> T {
        let done = expectation(description: "factory operation completed")
        wrapper.targetOperation.completionBlock = { done.fulfill() }
        wrapper.allOperations.forEach { queue.addOperation($0) }
        await fulfillment(of: [done], timeout: 3)
        return try XCTUnwrap(wrapper.targetOperation.result).get()
    }
    private func expectFailure<T>(_ expected: WalletNetworkOperationFactoryError,
                                  _ operation: () async throws -> T,
                                  file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await operation(); XCTFail("Expected \(expected)", file: file, line: line) }
        catch let error as WalletNetworkOperationFactoryError {
            XCTAssertEqual(String(describing: error), String(describing: expected), file: file, line: line)
        } catch { XCTFail("Unexpected \(error)", file: file, line: line) }
    }

    func testTransferRequiresTheReviewedPrecisionBeforeFeeEstimationOrSigning() async throws {
        let (factory, service) = try make(assets: [asset(xor), asset(token6, precision: 6)])
        let original = transfer(amount: Decimal(string: "1.25")!, asset: token6)
        for precision: String? in [nil, "2", "7", "-1", "6.0", "invalid", ""] {
            var context = try XCTUnwrap(original.context)
            context[TransactionContextKeys.sourcePrecision] = precision
            let info = TransferInfo(source: original.source, destination: original.destination,
                                    amount: original.amount, asset: original.asset, details: "", fees: [], context: context)
            await expectFailure(.invalidContext) { try await factory.estimateTransferFee(for: info) }
            await expectFailure(.invalidContext) { try await factory.prepareTransferSubmission(for: info) {} }
        }
        XCTAssertEqual(service.estimateCount, 0)
        XCTAssertEqual(service.prepareCount, 0)
    }

    func testTransferRejectsPartialUnitsAndOverflowBeforeFeeEstimationOrSigning() async throws {
        let (factory, service) = try make(assets: [asset(xor), asset(token6, precision: 6)])
        for text in ["1.2345679", "1e33"] {
            let info = transfer(amount: try XCTUnwrap(Decimal(string: text)), asset: token6)
            await expectFailure(.invalidAmount) { try await factory.estimateTransferFee(for: info) }
            await expectFailure(.invalidAmount) { try await factory.prepareTransferSubmission(for: info) {} }
        }
        XCTAssertEqual(service.estimateCount, 0)
        XCTAssertEqual(service.prepareCount, 0)
    }

    func testTransferRejectsOutOfRangeFeesAndDiscardsPreparedBytes() async throws {
        let (factory, service) = try make()
        service.rawFee = String(BigUInt(1) << 128)
        await expectFailure(.invalidFee) { try await factory.estimateTransferFee(for: transfer()) }
        await expectFailure(.invalidFee) { try await factory.prepareTransferSubmission(for: transfer()) {} }
        let prepared = try XCTUnwrap(service.prepared)
        XCTAssertThrowsError(try prepared.consumeForTransport())
    }

    func testTransferFeeAlwaysUsesTheFixedXorPrecision() async throws {
        let (factory, _) = try make(assets: [asset(xor, precision: 6), asset(val)])
        let estimated = try await factory.estimateTransferFee(for: transfer())
        let prepared = try await factory.prepareTransferSubmission(for: transfer()) {}
        defer { prepared.discard() }
        XCTAssertEqual(estimated, Decimal(string: "0.000000000000000007"))
        XCTAssertEqual(prepared.fee, estimated)
        XCTAssertEqual(prepared.rawFee, "7")
    }

    func testTransferFeeUsesTheAssetPrecisionAndCanonicalXorFee() async throws {
        let (factory, service) = try make(assets: [asset(xor), asset(token6, precision: 6)])
        let fee = try await factory.estimateTransferFee(for: transfer(amount: Decimal(string: "1.234567")!, asset: token6))
        XCTAssertEqual(fee, Decimal(string: "0.000000000000000007"))
        let call = try XCTUnwrap(service.builders.first?.calls.first).map(to: RuntimeCall<SoraTransferCall>.self)
        XCTAssertEqual(call.callName, "transfer")
        XCTAssertEqual(call.args.amount, 1_234_567)
        XCTAssertEqual(call.args.receiver, Data(repeating: 3, count: 32))
        XCTAssertEqual(call.args.assetId.value, token6)
        XCTAssertEqual(service.estimateCount, 1)
    }
    /// VAL's settings below claim 6 decimals, as a node could make them. The
    /// signed amount still uses the runtime's 18.
    func testPredefinedAssetsSignWithTheRuntimeDecimalsWhateverTheirSettingsSay() async throws {
        let (factory, service) = try make()
        _ = try await factory.estimateTransferFee(for: transfer(amount: Decimal(string: "1.234567")!))
        let call = try XCTUnwrap(service.builders.first?.calls.first).map(to: RuntimeCall<SoraTransferCall>.self)
        XCTAssertEqual(call.args.amount, 1_234_567_000_000_000_000)
        XCTAssertEqual(call.args.assetId.value, val)
    }
    func testTransferFeeRejectsZeroNegativeAndSubAtomicAmountsBeforeService() async throws {
        for amount in [Decimal.zero, Decimal(-1), Decimal(string: "0.0000001")!] {
            let (factory, service) = try make(assets: [asset(xor), asset(token6, precision: 6)])
            await expectFailure(.invalidAmount) { try await factory.estimateTransferFee(for: transfer(amount: amount, asset: token6)) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testTransferFeeRejectsUnknownAssetOrMissingReceiverBeforeService() async throws {
        for info in [transfer(asset: "unknown"), transfer(destination: "")] {
            let (factory, service) = try make()
            await expectFailure(.invalidAsset) { try await factory.estimateTransferFee(for: info) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testMalformedReceiverFailsWhileConstructingTheExactCall() async throws {
        let (factory, service) = try make()
        do { _ = try await factory.estimateTransferFee(for: transfer(destination: "not-hex")); XCTFail("Invalid destination accepted") }
        catch { XCTAssertEqual(service.estimateCount, 1); XCTAssertTrue(service.builders.isEmpty) }
    }
    func testTransferFeeDoesNotAcceptAnotherTransactionType() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidContext) { try await factory.estimateTransferFee(for: transfer(type: .swap)) }
        XCTAssertEqual(service.estimateCount, 0)
    }
    func testTransferFeeRejectsMalformedZeroOrNegativeNodeFees() async throws {
        for raw in ["", "invalid", "0", "-1", "1.2"] {
            let (factory, service) = try make(); service.rawFee = raw
            await expectFailure(.invalidFee) { try await factory.estimateTransferFee(for: transfer()) }
        }
    }
    func testTransferFeeRequiresExactlyOneCanonicalFeeAsset() async throws {
        for assets in [[asset(val)], [asset(xor), asset(xor), asset(val)]] {
            let (factory, _) = try make(assets: assets)
            await expectFailure(.invalidFee) { try await factory.estimateTransferFee(for: transfer()) }
        }
    }
    func testTransferFeePropagatesServiceFailure() async throws {
        let (factory, service) = try make(); service.failure = FactoryBoundaryError.offline
        do { _ = try await factory.estimateTransferFee(for: transfer()); XCTFail("Expected offline") }
        catch { XCTAssertTrue(error is FactoryBoundaryError) }
    }
    func testOrdinaryTransferCannotUseLegacySubmission() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidContext) { try await run(factory.transferOperation(transfer())) }
        XCTAssertEqual(service.submitCount, 0)
    }

    private func rejectsLiquidityBeforeService(_ info: TransferInfo, error: WalletNetworkOperationFactoryError,
                                                assets: [WalletAsset]? = nil, file: StaticString = #filePath,
                                                line: UInt = #line) async throws {
        let (factory, service) = try make(assets: assets)
        await expectFailure(error, { try await factory.estimateLiquidityFee(for: info) }, file: file, line: line)
        await expectFailure(error, { try await factory.prepareLiquiditySubmission(for: info) {} }, file: file, line: line)
        XCTAssertEqual(service.estimateCount, 0, file: file, line: line)
        XCTAssertEqual(service.prepareCount, 0, file: file, line: line)
    }

    func testLiquidityRequiresBothCanonicalReviewedPrecisionsBeforeEstimatingOrSigning() async throws {
        for type in [TransactionType.liquidityAdd, .liquidityRemoval] {
            for (key, invalid) in [(TransactionContextKeys.sourcePrecision, "018"),
                                   (TransactionContextKeys.destinationPrecision, "06")] {
                try await rejectsLiquidityBeforeService(liquidity(type, omitting: key), error: .invalidContext)
                for value in [invalid, "7"] {
                    try await rejectsLiquidityBeforeService(liquidity(type, changes: [key: value]), error: .invalidContext)
                }
            }
        }
    }

    func testLiquidityRejectsDuplicateBaseOrTargetRowsBeforeSigning() async throws {
        let base = asset(xor), target = asset(token6, precision: 6)
        for type in [TransactionType.liquidityAdd, .liquidityRemoval] {
            for duplicate in [base, target] {
                try await rejectsLiquidityBeforeService(liquidity(type), error: .invalidAsset,
                                                       assets: [base, target, duplicate])
            }
        }
    }

    func testLiquidityRejectsFractionalDepositUnitsAndU128Overflow() async throws {
        let first = TransactionContextKeys.firstAssetAmount
        let second = TransactionContextKeys.secondAssetAmount
        for changes in [[first: "1.0000000000000000001"], [second: "2.3456789"], [first: "1e21"]] {
            try await rejectsLiquidityBeforeService(liquidity(changes: changes), error: .invalidAmount)
        }
        let overflow = liquidity(.liquidityRemoval, changes: [first: "2",
            TransactionContextKeys.firstReserves: "1", TransactionContextKeys.totalIssuances: "2e20"])
        try await rejectsLiquidityBeforeService(overflow, error: .invalidAmount)
    }

    func testLiquidityRejectsU128FeeOverflowAndDiscardsPreparedBytes() async throws {
        let (factory, service) = try make()
        service.rawFee = String(BigUInt(1) << 128)
        await expectFailure(.invalidFee) { try await factory.estimateLiquidityFee(for: liquidity()) }
        await expectFailure(.invalidFee) { try await factory.prepareLiquiditySubmission(for: liquidity()) {} }
        let bytes = try XCTUnwrap(service.prepared)
        XCTAssertThrowsError(try bytes.consumeForTransport())
    }

    func testLiquidityRemovalMultipliesBeforeDividingAndAllowsFractionalOutputs() async throws {
        let (factory, service) = try make()
        let info = liquidity(.liquidityRemoval, changes: [
            TransactionContextKeys.firstAssetAmount: "1", TransactionContextKeys.secondAssetAmount: "2.3456789",
            TransactionContextKeys.firstReserves: "3", TransactionContextKeys.totalIssuances: "3"])
        _ = try await factory.estimateLiquidityFee(for: info)
        let prepared = try await factory.prepareLiquiditySubmission(for: info) {}
        defer { prepared.discard() }
        XCTAssertEqual(service.builders.count, 2)
        for builder in service.builders {
            let args = try XCTUnwrap(builder.calls.first).map(to: RuntimeCall<WithdrawLiquidityCall>.self).args
            XCTAssertEqual(args.assetDesired, BigUInt(10).power(18))
            XCTAssertEqual(args.minA, BigUInt("995000000000000000"))
            XCTAssertEqual(args.minB, 2_333_950)
        }
    }

    func testLiquidityDepositHonorsPinnedScaleAndOneUnitMinimums() async throws {
        let (factory, service) = try make()
        let info = liquidity(changes: [TransactionContextKeys.firstAssetAmount: "0.000000000000000002",
                                       TransactionContextKeys.secondAssetAmount: "0.000000000000000002"], destination: val)
        _ = try await factory.estimateLiquidityFee(for: info)
        let args = try XCTUnwrap(service.builders.first?.calls.first).map(to: RuntimeCall<DepositLiquidityCall>.self).args
        XCTAssertEqual(args.desiredA, 2)
        XCTAssertEqual(args.desiredB, 2)
        XCTAssertEqual(args.minA, 1)
        XCTAssertEqual(args.minB, 1)
    }

    func testWithdrawalFloorsBurnAndMinimaAtZeroAndOneDecimals() async throws {
        let base = "0x" + String(repeating: "aa", count: 32)
        let target = "0x" + String(repeating: "bb", count: 32)
        let assets = [asset(xor), asset(base, precision: 0), asset(target, precision: 1)]
        let (factory, service) = try make(assets: assets)
        let values = [TransactionContextKeys.firstAssetAmount: "2.25", TransactionContextKeys.secondAssetAmount: "4.125",
                      TransactionContextKeys.sourcePrecision: "0", TransactionContextKeys.destinationPrecision: "1",
                      TransactionContextKeys.firstReserves: "3", TransactionContextKeys.totalIssuances: "3"]
        let info = liquidity(.liquidityRemoval, changes: values, source: base, destination: target)
        _ = try await factory.estimateLiquidityFee(for: info)
        let args = try XCTUnwrap(service.builders.first?.calls.first).map(to: RuntimeCall<WithdrawLiquidityCall>.self).args
        XCTAssertEqual(args.assetDesired, 2)
        XCTAssertEqual(args.minA, 2)
        XCTAssertEqual(args.minB, 41)
        var dust = values
        dust[TransactionContextKeys.totalIssuances] = "1"
        let tinyBurn = liquidity(.liquidityRemoval, changes: dust, source: base, destination: target)
        try await rejectsLiquidityBeforeService(tinyBurn, error: .invalidAmount, assets: assets)
    }

    func testLiquidityDepositPreservesIndependentAssetPrecisionAndFloorsMinimums() async throws {
        let (factory, service) = try make()
        let fee = try await factory.estimateLiquidityFee(for: liquidity())
        XCTAssertEqual(fee, Decimal(string: "0.000000000000000007"))
        let call = try XCTUnwrap(service.builders.first?.calls.first).map(to: RuntimeCall<DepositLiquidityCall>.self)
        XCTAssertEqual(call.callName, "deposit_liquidity")
        XCTAssertEqual(call.args.dexId, "0")
        XCTAssertEqual(call.args.desiredA, BigUInt("1234567890123456789"))
        XCTAssertEqual(call.args.desiredB, 2_345_678)
        XCTAssertEqual(call.args.minA, BigUInt("1228395050672839505"))
        XCTAssertEqual(call.args.minB, 2_333_949)
        XCTAssertEqual(call.args.assetA.value, xor)
        XCTAssertEqual(call.args.assetB.value, token6)
    }
    func testFirstDepositIntoAnExistingPairUsesAtomicInitializeThenDeposit() async throws {
        let (factory, service) = try make()
        _ = try await factory.estimateLiquidityFee(for: liquidity(.liquidityAddToExistingPoolFirstTime))
        let builder = try XCTUnwrap(service.builders.first)
        XCTAssertEqual(builder.atomicSelections, [true]); XCTAssertEqual(builder.calls.count, 2)
        XCTAssertEqual(try builder.calls[0].map(to: RuntimeCall<InitializePoolCall>.self).callName, "initialize_pool")
        XCTAssertEqual(try builder.calls[1].map(to: RuntimeCall<DepositLiquidityCall>.self).callName, "deposit_liquidity")
    }
    func testNewPairDepositUsesAtomicRegisterInitializeDepositOrdering() async throws {
        let (factory, service) = try make()
        _ = try await factory.estimateLiquidityFee(for: liquidity(.liquidityAddNewPool))
        let builder = try XCTUnwrap(service.builders.first)
        XCTAssertEqual(builder.atomicSelections, [true]); XCTAssertEqual(builder.calls.count, 3)
        XCTAssertEqual(try builder.calls[0].map(to: RuntimeCall<PairRegisterCall>.self).callName, "register")
        XCTAssertEqual(try builder.calls[1].map(to: RuntimeCall<InitializePoolCall>.self).callName, "initialize_pool")
        XCTAssertEqual(try builder.calls[2].map(to: RuntimeCall<DepositLiquidityCall>.self).callName, "deposit_liquidity")
    }
    func testLiquidityRemovalUsesReserveShareAndFlooredTokenMinimums() async throws {
        let (factory, service) = try make()
        _ = try await factory.estimateLiquidityFee(for: liquidity(.liquidityRemoval,
            changes: [TransactionContextKeys.firstAssetAmount: "2", TransactionContextKeys.secondAssetAmount: "4.123456"]))
        let call = try XCTUnwrap(service.builders.first?.calls.first).map(to: RuntimeCall<WithdrawLiquidityCall>.self)
        XCTAssertEqual(call.callName, "withdraw_liquidity")
        XCTAssertEqual(call.args.assetDesired, BigUInt("6000000000000000000"))
        XCTAssertEqual(call.args.minA, BigUInt("1990000000000000000"))
        XCTAssertEqual(call.args.minB, 4_102_838)
    }
    func testLiquidityRejectsMissingOrIdenticalAssetsBeforeService() async throws {
        for info in [liquidity(source: "unknown"), liquidity(destination: "unknown"), liquidity(destination: xor)] {
            let (factory, service) = try make()
            await expectFailure(.invalidAsset) { try await factory.estimateLiquidityFee(for: info) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testLiquidityRejectsUnsupportedTransactionTypes() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidContext) { try await factory.estimateLiquidityFee(for: liquidity(.swap)) }
        XCTAssertEqual(service.estimateCount, 0)
    }
    func testLiquidityDepositRejectsPartialDecimalStrings() async throws {
        for key in [TransactionContextKeys.firstAssetAmount, TransactionContextKeys.secondAssetAmount] {
            let (factory, service) = try make()
            await expectFailure(.invalidContext) { try await factory.estimateLiquidityFee(for: liquidity(changes: [key: "2trailing"])) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testLiquidityRemovalRejectsPartialDecimalAmountStrings() async throws {
        for key in [TransactionContextKeys.firstAssetAmount, TransactionContextKeys.secondAssetAmount] {
            let (factory, service) = try make()
            await expectFailure(.invalidContext) { try await factory.estimateLiquidityFee(for: liquidity(.liquidityRemoval, changes: [key: "2trailing"])) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testLiquidityRemovalRejectsPartialDecimalReserveStrings() async throws {
        for key in [TransactionContextKeys.firstReserves, TransactionContextKeys.totalIssuances] {
            let (factory, service) = try make()
            await expectFailure(.invalidContext) { try await factory.estimateLiquidityFee(for: liquidity(.liquidityRemoval, changes: [key: "20trailing"])) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testLiquidityRejectsInvalidSlippageBeforeService() async throws {
        for raw in ["0", "10.01", "-1", "0.5junk"] {
            let (factory, service) = try make()
            await expectFailure(.invalidContext) { try await factory.estimateLiquidityFee(for: liquidity(changes: [TransactionContextKeys.slippage: raw])) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testLiquidityRejectsZeroOrNegativeInputsBeforeService() async throws {
        for type in [TransactionType.liquidityAdd, .liquidityRemoval] {
            for raw in ["0", "-1"] {
                let (factory, service) = try make()
                await expectFailure(.invalidAmount) { try await factory.estimateLiquidityFee(for: liquidity(type, changes: [TransactionContextKeys.firstAssetAmount: raw])) }
                XCTAssertEqual(service.estimateCount, 0)
            }
        }
    }
    func testLiquidityRemovalRejectsZeroReservesAndIssuance() async throws {
        for key in [TransactionContextKeys.firstReserves, TransactionContextKeys.totalIssuances] {
            let (factory, service) = try make()
            await expectFailure(.invalidAmount) { try await factory.estimateLiquidityFee(for: liquidity(.liquidityRemoval, changes: [key: "0"])) }
            XCTAssertEqual(service.estimateCount, 0)
        }
    }
    func testLiquidityRejectsAmountsWhoseMinimumRoundsToZero() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidAmount) { try await factory.estimateLiquidityFee(for: liquidity(changes: [TransactionContextKeys.secondAssetAmount: "0.000001"])) }
        XCTAssertEqual(service.estimateCount, 0)
    }
    func testLiquidityFeeRequiresAnUnambiguousCanonicalFeeAsset() async throws {
        let (factory, _) = try make(assets: [asset(xor), asset(xor), asset(val), asset(token6, precision: 6)])
        await expectFailure(.invalidFee) { try await factory.estimateLiquidityFee(for: liquidity(source: val)) }
    }
    func testLiquidityFeeRejectsMalformedAndZeroFees() async throws {
        for raw in ["0", "-1", "bad", "1.5"] {
            let (factory, service) = try make(); service.rawFee = raw
            await expectFailure(.invalidFee) { try await factory.estimateLiquidityFee(for: liquidity()) }
        }
    }

    func testPrepareTransferPreservesExactFeeHashAndCall() async throws {
        let (factory, service) = try make(assets: [asset(xor), asset(token6, precision: 6)]); var validations = 0
        let prepared = try await factory.prepareTransferSubmission(for: transfer(amount: 2, asset: token6)) { validations += 1 }
        XCTAssertEqual(validations, 1); XCTAssertEqual(service.prepareCount, 1)
        XCTAssertEqual(prepared.rawFee, "7"); XCTAssertEqual(prepared.transactionHash, service.prepared?.hash)
        XCTAssertEqual(prepared.fee, Decimal(string: "0.000000000000000007"))
        XCTAssertEqual(try service.builders[0].calls[0].map(to: RuntimeCall<SoraTransferCall>.self).args.amount, 2_000_000)
        XCTAssertNoThrow(try prepared.preparedExtrinsic.consumeForTransport())
        XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testPrepareLiquidityPreservesExactBatchAndFee() async throws {
        let (factory, service) = try make(); var validations = 0
        let prepared = try await factory.prepareLiquiditySubmission(for: liquidity(.liquidityAddNewPool)) { validations += 1 }
        XCTAssertEqual(validations, 1); XCTAssertEqual(service.prepareCount, 1)
        XCTAssertEqual(service.builders[0].calls.count, 3); XCTAssertEqual(service.builders[0].atomicSelections, [true])
        XCTAssertEqual(prepared.rawFee, "7"); XCTAssertEqual(prepared.transactionHash, service.prepared?.hash)
        XCTAssertEqual(prepared.fee, Decimal(string: "0.000000000000000007"))
        prepared.discard(); XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testPrepareTransferRequiresFeeAssetBeforeSigning() async throws {
        let (factory, service) = try make(assets: [asset(val)])
        await expectFailure(.invalidFee) { try await factory.prepareTransferSubmission(for: transfer()) {} }
        XCTAssertEqual(service.prepareCount, 0)
    }
    func testPrepareLiquidityRejectsDuplicateFeeAssetsBeforeSigning() async throws {
        let (factory, service) = try make(assets: [asset(xor), asset(xor), asset(val), asset(token6, precision: 6)])
        await expectFailure(.invalidFee) { try await factory.prepareLiquiditySubmission(for: liquidity(source: val)) {} }
        XCTAssertEqual(service.prepareCount, 0)
    }
    func testPrepareTransferDoesNotAcceptSwapContext() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidContext) { try await factory.prepareTransferSubmission(for: transfer(type: .swap)) {} }
        XCTAssertEqual(service.prepareCount, 0)
    }
    func testFailedPreSigningValidationStopsPreparation() async throws {
        let (factory, service) = try make()
        do { _ = try await factory.prepareTransferSubmission(for: transfer()) { throw FactoryBoundaryError.offline }; XCTFail("Expected validation failure") }
        catch { XCTAssertTrue(error is FactoryBoundaryError); XCTAssertNil(service.prepared) }
    }
    func testInvalidTransferFeeDiscardsPreparedBytes() async throws {
        let (factory, service) = try make(); service.rawFee = "0"
        await expectFailure(.invalidFee) { try await factory.prepareTransferSubmission(for: transfer()) {} }
        let prepared = try XCTUnwrap(service.prepared)
        XCTAssertThrowsError(try prepared.consumeForTransport())
    }
    func testInvalidLiquidityFeeDiscardsPreparedBytes() async throws {
        let (factory, service) = try make(); service.rawFee = "invalid"
        await expectFailure(.invalidFee) { try await factory.prepareLiquiditySubmission(for: liquidity()) {} }
        let prepared = try XCTUnwrap(service.prepared)
        XCTAssertThrowsError(try prepared.consumeForTransport())
    }
    func testCancellationAfterTransferPreparationDiscardsBytesAndCancelsCall() async throws {
        let (factory, service) = try make(); service.cancelAfterPrepare = true
        let task = Task { try await factory.prepareTransferSubmission(for: transfer()) {} }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(service.call.cancelled)
        XCTAssertThrowsError(try XCTUnwrap(service.prepared).consumeForTransport())
    }
    func testCancellationAfterLiquidityPreparationDiscardsBytesAndCancelsCall() async throws {
        let (factory, service) = try make(); service.cancelAfterPrepare = true
        let task = Task { try await factory.prepareLiquiditySubmission(for: liquidity()) {} }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(service.call.cancelled)
        XCTAssertThrowsError(try XCTUnwrap(service.prepared).consumeForTransport())
    }
    func testAlreadyCancelledTransferDoesNotReachFeeService() async throws {
        let (factory, service) = try make()
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await factory.estimateTransferFee(for: transfer()) }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(service.estimateCount, 0)
    }
    func testPreparedTransferRejectsNonLifecycleSignerBeforeTransportAndDiscardsBytes() async throws {
        let (factory, service) = try make()
        let prepared = try await factory.prepareTransferSubmission(for: transfer()) {}
        do { _ = try await factory.submitPreparedTransfer(prepared, info: transfer(), preTransportValidation: {}); XCTFail("Expected signer rejection") }
        catch { guard case PreparedExtrinsicTransportError.failedBeforeTransport = error else { return XCTFail("Unexpected \(error)") } }
        XCTAssertEqual(service.preparedSubmitCount, 0); XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testPreparedLiquidityRejectsNonLifecycleSignerBeforeTransportAndDiscardsBytes() async throws {
        let (factory, service) = try make()
        let prepared = try await factory.prepareLiquiditySubmission(for: liquidity()) {}
        do { _ = try await factory.submitPreparedLiquidity(prepared, info: liquidity(), preTransportValidation: {}); XCTFail("Expected signer rejection") }
        catch { guard case PreparedExtrinsicTransportError.failedBeforeTransport = error else { return XCTFail("Unexpected \(error)") } }
        XCTAssertEqual(service.preparedSubmitCount, 0); XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testCancelledPreparedTransferFailsBeforeTransportAndDiscardsBytes() async throws {
        let (factory, service) = try make()
        let prepared = try await factory.prepareTransferSubmission(for: transfer()) {}
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await factory.submitPreparedTransfer(prepared, info: transfer(), preTransportValidation: {}) }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { guard case PreparedExtrinsicTransportError.failedBeforeTransport = error else { return XCTFail("Unexpected \(error)") } }
        XCTAssertEqual(service.preparedSubmitCount, 0); XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testCancelledPreparedLiquidityFailsBeforeTransportAndDiscardsBytes() async throws {
        let (factory, service) = try make()
        let prepared = try await factory.prepareLiquiditySubmission(for: liquidity()) {}
        let task = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await factory.submitPreparedLiquidity(prepared, info: liquidity(), preTransportValidation: {}) }
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { guard case PreparedExtrinsicTransportError.failedBeforeTransport = error else { return XCTFail("Unexpected \(error)") } }
        XCTAssertEqual(service.preparedSubmitCount, 0); XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    private func product(_ type: TransactionType, amount: Decimal = 1, changes: [String: String] = [:],
                         source: String? = nil, destination: String? = nil) -> TransferInfo {
        var context = [TransactionContextKeys.transactionType: type.rawValue,
                       TransactionContextKeys.rewardAsset: WalletAssetId.pswap.rawValue,
                       TransactionContextKeys.isFarm: "1", TransactionContextKeys.dex: "0",
                       TransactionContextKeys.desire: SwapVariant.desiredInput.rawValue,
                       TransactionContextKeys.estimatedAmount: "2", TransactionContextKeys.minMaxValue: "1.99",
                       // A swap's review scaled both amounts by 18 decimals unless a test says otherwise.
                       TransactionContextKeys.sourcePrecision: "18", TransactionContextKeys.destinationPrecision: "18",
                       TransactionContextKeys.slippage: "0.5", TransactionContextKeys.marketType: LiquiditySourceType.xyk.rawValue]
        context.merge(changes) { _, new in new }
        return TransferInfo(source: source ?? xor, destination: destination ?? val, amount: AmountDecimal(value: amount),
                            asset: source ?? xor, details: "", fees: [], context: context)
    }
    func testLegacyLiquidityProductUsesTheSameExactDepositCall() async throws {
        let (factory, service) = try make()
        let result = try await run(factory.transferOperation(liquidity(.liquidityAddNewPool)))
        XCTAssertEqual(result, Data(repeating: 10, count: 32)); XCTAssertEqual(service.submitCount, 1)
        let builder = try XCTUnwrap(service.builders.first)
        XCTAssertEqual(builder.atomicSelections, [true]); XCTAssertEqual(builder.calls.count, 3)
        let call = try builder.calls[2].map(to: RuntimeCall<DepositLiquidityCall>.self)
        XCTAssertEqual(call.args.desiredB, 2_345_678); XCTAssertEqual(call.args.minB, 2_333_949)
    }
    func testLegacyLiquidityRejectsMalformedContextWithoutSubmitting() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidContext) { try await run(factory.transferOperation(liquidity(changes: [TransactionContextKeys.slippage: "bad"]))) }
        XCTAssertEqual(service.submitCount, 0)
    }
    func testSwapProductPreservesPairSourceFilterAndSlippage() async throws {
        let (factory, service) = try make()
        let result = try await run(factory.transferOperation(product(.swap)))
        XCTAssertEqual(result, Data(repeating: 10, count: 32))
        let call = try service.builders[0].calls[0].map(to: RuntimeCall<SwapCall>.self)
        XCTAssertEqual(call.callName, "swap"); XCTAssertEqual(call.args.dexId, "0")
        XCTAssertEqual(call.args.inputAssetId.value, xor); XCTAssertEqual(call.args.outputAssetId.value, val)
        XCTAssertEqual(call.args.amount[.desiredInput]?.desired, BigUInt("1000000000000000000"))
        XCTAssertEqual(call.args.amount[.desiredInput]?.slip, BigUInt("1990000000000000000"))
        XCTAssertEqual(call.args.liquiditySourceType, [["XYKPool", nil]])
        XCTAssertEqual(call.args.filterMode.name, "AllowSelected")
    }
    func testSwapSmartRouteDoesNotAccidentallyKeepThePreviousSourceFilter() async throws {
        let (factory, service) = try make()
        _ = try await run(factory.transferOperation(product(.swap, changes: [TransactionContextKeys.marketType: ""])))
        let call = try service.builders[0].calls[0].map(to: RuntimeCall<SwapCall>.self)
        XCTAssertTrue(call.args.liquiditySourceType.isEmpty); XCTAssertEqual(call.args.filterMode.name, "Disabled")
    }
    func testSwapRejectsUnknownOrIdenticalAssetsBeforeSubmitting() async throws {
        for info in [product(.swap, source: "unknown"), product(.swap, destination: "unknown"), product(.swap, destination: xor)] {
            let (factory, service) = try make()
            await expectFailure(.invalidAsset) { try await run(factory.transferOperation(info)) }
            XCTAssertEqual(service.submitCount, 0)
        }
    }
    func testSwapRejectsInvalidMarketOrInconsistentSlippageBeforeSubmitting() async throws {
        for changes in [[TransactionContextKeys.marketType: "made-up"], [TransactionContextKeys.minMaxValue: "1.9"],
                        [TransactionContextKeys.desire: "bad"], [TransactionContextKeys.estimatedAmount: "2junk"]] {
            let (factory, service) = try make()
            await expectFailure(.invalidContext) { try await run(factory.transferOperation(product(.swap, changes: changes))) }
            XCTAssertEqual(service.submitCount, 0)
        }
    }
    private func decodeDemeter<T: Decodable>(_ json: JSON, as type: T.Type) throws -> T {
        // These calls declare explicit snake_case keys, so automatic key conversion
        // would change the keys before the call's decoder can match them.
        let data = try JSONEncoder.scaleCompatible().encode(SoraPassport.JsonContainer(value: json))
        return try JSONDecoder.scaleCompatible(snakeCase: false).decode(FactoryCallEnvelope<T>.self, from: data).value
    }
    func testDemeterClaimPreservesRewardAssetAndFarmFlag() async throws {
        for farm in ["0", "1"] {
            let (factory, service) = try make()
            let result = try await run(factory.transferOperation(product(.demeterClaimReward, changes: [TransactionContextKeys.isFarm: farm])))
            XCTAssertEqual(result, Data(repeating: 10, count: 32))
            let call = try decodeDemeter(service.builders[0].calls[0], as: RuntimeCall<DemeterFarmingClaimRewardCall>.self)
            XCTAssertEqual(call.callName, "get_rewards")
            XCTAssertEqual(call.args.baseAssetId.value, xor); XCTAssertEqual(call.args.targetAssetId.value, val)
            XCTAssertEqual(call.args.rewardAssetId.value, WalletAssetId.pswap.rawValue)
            XCTAssertEqual(call.args.isFarm, farm == "1")
        }
    }
    func testDemeterDepositPreservesFullEighteenDecimalTokenAmount() async throws {
        let (factory, service) = try make()
        _ = try await run(factory.transferOperation(product(.demeterDeposit, amount: Decimal(string: "1.234567890123456789")!)))
        let call = try decodeDemeter(service.builders[0].calls[0], as: RuntimeCall<DemeterFarmingDepositLiquidityCall>.self)
        XCTAssertEqual(call.callName, "deposit")
        XCTAssertEqual(call.args.amount, BigUInt("1234567890123456789")); XCTAssertTrue(call.args.isFarm)
        XCTAssertEqual(call.args.baseAssetId.value, xor); XCTAssertEqual(call.args.targetAssetId.value, val)
    }
    func testDemeterWithdrawalPreservesFullTokenAmountAndNonFarmFlag() async throws {
        let (factory, service, _) = try transportFixture()
        let result = try await run(factory.transferOperation(product(.demeterWithdraw, amount: Decimal(string: "0.000000000000000001")!,
            changes: [TransactionContextKeys.isFarm: "0"])))
        // This node gives no dry run, which stops nothing.
        XCTAssertEqual(service.transportedHex, ["0x01020304"]); XCTAssertEqual(service.transportFees, ["7"])
        XCTAssertEqual(result, try Data([1, 2, 3, 4]).blake2b32())
        let call = try decodeDemeter(service.builders[0].calls[0], as: RuntimeCall<DemeterFarmingWithdrawLiquidityCall>.self)
        XCTAssertEqual(call.callName, "withdraw"); XCTAssertEqual(call.args.amount, 1); XCTAssertFalse(call.args.isFarm)
        XCTAssertEqual(call.args.rewardAssetId.value, WalletAssetId.pswap.rawValue)
    }
    func testAFarmWithdrawalIsSentOnlyWhenItsDryRunDoesNotFail() async throws {
        // Accepted; refused by the node before the chain (costs nothing); no answer; failed on the chain (costs the fee).
        let answers: [(answer: String?, sent: Bool)] = [("0x0000", true), ("0x010003", true), (nil, true), ("0x000102", false)]
        for (answer, sent) in answers {
            let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [FactoryDryRunNode.self]
            let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
            FactoryDryRunNode.answer = answer; FactoryDryRunNode.calls = []
            let engine = Sora2BoundedHTTPJSONRPCEngine(nodeURL: URL(string: "https://dry-run.invalid")!, session: session)
            let (factory, service, _) = try transportFixture(engine: engine, runtime: FactoryFailedRuntime())
            do {
                _ = try await run(factory.transferOperation(product(.demeterWithdraw))); XCTAssertTrue(sent)
            } catch {
                guard !sent, case WalletNetworkOperationFactoryError.refusedByDryRun("BadOrigin") = error else { return XCTFail("Unexpected error: \(error)") }
                XCTAssertThrowsError(try XCTUnwrap(service.prepared).consumeForTransport())
            }
            XCTAssertEqual(FactoryDryRunNode.calls, [["BlockBuilder_apply_extrinsic", "0x01020304"]])
            XCTAssertEqual(service.transportedHex, sent ? ["0x01020304"] : [])
        }
    }
    func testDemeterAllOperationsRejectUnvalidatedContextBeforeService() async throws {
        for type in [TransactionType.demeterClaimReward, .demeterDeposit, .demeterWithdraw] {
            for changes in [[TransactionContextKeys.isFarm: "true"], [TransactionContextKeys.isFarm: "2"], [TransactionContextKeys.rewardAsset: ""]] {
                let (factory, service) = try make()
                await expectFailure(.invalidContext) { try await run(factory.transferOperation(product(type, changes: changes))) }
                XCTAssertEqual(service.submitCount, 0)
            }
        }
    }
    func testDemeterRejectsEmptyPairAssetsBeforeService() async throws {
        for type in [TransactionType.demeterClaimReward, .demeterDeposit, .demeterWithdraw] {
            for info in [product(type, source: ""), product(type, destination: "")] {
                let (factory, service) = try make()
                await expectFailure(.invalidContext) { try await run(factory.transferOperation(info)) }
                XCTAssertEqual(service.submitCount, 0)
            }
        }
    }
    func testDemeterDepositAndWithdrawalRejectNonpositiveOrSubAtomicAmounts() async throws {
        for type in [TransactionType.demeterDeposit, .demeterWithdraw] {
            for amount in [Decimal.zero, -1, Decimal(string: "0.0000000000000000001")!] {
                let (factory, service) = try make()
                await expectFailure(.invalidAmount) { try await run(factory.transferOperation(product(type, amount: amount))) }
                XCTAssertEqual(service.submitCount, 0)
            }
        }
    }
    func testLegacyProductFailurePropagatesWithoutConvertingItToSuccess() async throws {
        let (factory, service) = try make(); service.failure = FactoryBoundaryError.offline
        do { _ = try await run(factory.transferOperation(product(.demeterDeposit))); XCTFail("Expected offline error") }
        catch { XCTAssertTrue(error is FactoryBoundaryError) }
        XCTAssertEqual(service.submitCount, 1)
    }
    func testTransferMetadataRejectsUnknownAssetWithoutFeeOrStorageReads() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidAsset) {
            try await run(factory.transferMetadataOperation(TransferMetadataInfo(assetId: "unknown", sender: "sender", receiver: receiver)))
        }
        XCTAssertEqual(service.estimateCount, 0)
    }
    func testTransferMetadataRejectsInvalidReceiverBeforeFeeOrStorageReads() async throws {
        let (factory, service) = try make()
        await expectFailure(.invalidReceiver) {
            try await run(factory.transferMetadataOperation(TransferMetadataInfo(assetId: val, sender: "sender", receiver: "not-hex")))
        }
        XCTAssertEqual(service.estimateCount, 0)
    }
    private func transportFixture(engine: JSONRPCEngine? = nil, runtime: SoraPassport.RuntimeCodingServiceProtocol? = nil) throws -> (WalletNetworkOperationFactory, FactoryExtrinsics, AccountItem) {
        let key = Data(repeating: 3, count: 32)
        let account = AccountItem(address: try SS58AddressFactory().addressFromAccountId(data: key, type: Chain.sora.addressType()), cryptoType: .sr25519, networkType: Chain.sora.addressType(), username: "Public transport fixture", publicKeyData: key, settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
        let (factory, service) = try make(accountSigner: FactoryLifecycleSigner(account: account), engine: engine, runtime: runtime)
        SelectedWalletSettings.shared.commitInternalValue(account)
        return (factory, service, account)
    }
    private func preparedBytes() throws -> PreparedExtrinsicSubmission {
        let data = Data([1, 2, 3, 4]); return PreparedExtrinsicSubmission(data: data, hash: try data.blake2b32().toHex(includePrefix: true))
    }
    private func submit(_ factory: WalletNetworkOperationFactory, prepared: PreparedExtrinsicSubmission,
                        liquidity: Bool, validate: @escaping () throws -> Void = {}) async throws -> Data {
        if liquidity {
            return try await factory.submitPreparedLiquidity(PreparedLiquiditySubmission(fee: 1, rawFee: "7", preparedExtrinsic: prepared), info: self.liquidity(), preTransportValidation: validate)
        }
        return try await factory.submitPreparedTransfer(PreparedSora2TransferSubmission(fee: 1, rawFee: "7", preparedExtrinsic: prepared), info: transfer(), preTransportValidation: validate)
    }
    func testPreparedTransferForwardsExactSignedBytesAndReviewedFee() async throws {
        let (factory, service, _) = try transportFixture(), prepared = try preparedBytes(); var checks = 0
        let result = try await submit(factory, prepared: prepared, liquidity: false) { checks += 1 }
        XCTAssertEqual(result, try Data(hexStringSSF: prepared.hash)); XCTAssertEqual(service.transportedHex, ["0x01020304"])
        XCTAssertEqual(service.transportFees, ["7"]); XCTAssertEqual(service.transportWitnesses, [false]); XCTAssertEqual(checks, 1)
        XCTAssertThrowsError(try prepared.consumeForTransport())
    }
    func testPreparedLiquidityForwardsExactSignedBytesAndReviewedFee() async throws {
        let (factory, service, _) = try transportFixture(), prepared = try preparedBytes(); var checks = 0
        let result = try await submit(factory, prepared: prepared, liquidity: true) { checks += 1 }
        XCTAssertEqual(result, try Data(hexStringSSF: prepared.hash)); XCTAssertEqual(service.transportedHex, ["0x01020304"])
        XCTAssertEqual(service.transportFees, ["7"]); XCTAssertEqual(service.transportWitnesses, [false]); XCTAssertEqual(checks, 1)
    }
    func testPreparedSubmissionRequiresTheBoundWalletAtTransportTime() async throws {
        for liquidity in [false, true] {
            let (factory, service, _) = try transportFixture(); SelectedWalletSettings.shared.commitInternalValue(nil)
            do { _ = try await submit(factory, prepared: preparedBytes(), liquidity: liquidity); XCTFail("Missing wallet reached transport") }
            catch { XCTAssertTrue(error is PreparedExtrinsicTransportError) }
            XCTAssertTrue(service.transportedHex.isEmpty)
        }
    }
    func testPreparedSubmissionRejectsEveryChangedIdentityField() async throws {
        for liquidity in [false, true] {
            for changed in ["address", "key", "crypto", "network", "selected"] {
                let (factory, service, account) = try transportFixture()
                let selected = AccountItem(address: changed == "address" ? "another-wallet" : account.address,
                    cryptoType: changed == "crypto" ? .ed25519 : account.cryptoType,
                    networkType: changed == "network" ? 42 : account.networkType,
                    username: account.username, publicKeyData: changed == "key" ? Data(repeating: 4, count: 32) : account.publicKeyData,
                    settings: account.settings, order: account.order, isSelected: changed != "selected")
                SelectedWalletSettings.shared.commitInternalValue(selected)
                do { _ = try await submit(factory, prepared: preparedBytes(), liquidity: liquidity); XCTFail("Changed \(changed) reached transport") }
                catch { XCTAssertTrue(error is PreparedExtrinsicTransportError) }
                XCTAssertTrue(service.transportedHex.isEmpty)
            }
        }
    }
    func testWalletChangeInsideFinalValidationCannotEscapeTheIdentityCheck() async throws {
        for liquidity in [false, true] {
            let (factory, service, _) = try transportFixture()
            do { _ = try await submit(factory, prepared: preparedBytes(), liquidity: liquidity) { SelectedWalletSettings.shared.commitInternalValue(nil) }; XCTFail("Changed selection reached transport") }
            catch { XCTAssertTrue(error is PreparedExtrinsicTransportError) }
            XCTAssertTrue(service.transportedHex.isEmpty)
        }
    }
    func testFailedFinalReviewCannotConsumeSignedBytesForTransport() async throws {
        for liquidity in [false, true] {
            let (factory, service, _) = try transportFixture()
            do { _ = try await submit(factory, prepared: preparedBytes(), liquidity: liquidity) { throw FactoryBoundaryError.offline }; XCTFail("Failed review reached transport") }
            catch { XCTAssertTrue(error is PreparedExtrinsicTransportError) }
            XCTAssertTrue(service.transportedHex.isEmpty)
        }
    }
    func testPreparedSubmissionRequiresALifecycleBoundSigner() async throws {
        for liquidity in [false, true] {
            let (factory, service) = try make(), prepared = try preparedBytes()
            do { _ = try await submit(factory, prepared: prepared, liquidity: liquidity); XCTFail("Unbound signer admitted") }
            catch { XCTAssertTrue(error is PreparedExtrinsicTransportError) }
            XCTAssertEqual(service.preparedSubmitCount, 0); XCTAssertThrowsError(try prepared.consumeForTransport())
        }
    }
    func testReturnedHashMismatchIsReportedAsUnknownWithTheLocalHash() async throws {
        for liquidity in [false, true] {
            let (factory, service, _) = try transportFixture(), prepared = try preparedBytes()
            service.returnedTransportHash = "0x" + String(repeating: "ab", count: 32)
            do { _ = try await submit(factory, prepared: prepared, liquidity: liquidity); XCTFail("Mismatched hash accepted") }
            catch let error as PreparedExtrinsicTransportError {
                guard case .submissionUnknown = error else { return XCTFail("Wrong classification: \(error)") }
                XCTAssertEqual(error.submissionUnknownLocalHash, Sora2PendingSubmissionStore.normalizedHash(prepared.hash))
            }
            catch { XCTFail("Wrong classification: \(error)") }
            XCTAssertEqual(service.transportedHex.count, 1)
        }
    }
    func testEquivalentUppercaseHashIsAdmittedWithoutChangingItsBytes() async throws {
        for liquidity in [false, true] {
            let (factory, service, _) = try transportFixture(), prepared = try preparedBytes()
            service.returnedTransportHash = "0x" + prepared.hash.dropFirst(2).uppercased()
            let result = try await submit(factory, prepared: prepared, liquidity: liquidity)
            XCTAssertEqual(result, try Data(hexStringSSF: prepared.hash))
        }
    }
    func testTransportFailureDoesNotBecomeASuccessfulHash() async throws {
        for liquidity in [false, true] {
            let (factory, service, _) = try transportFixture()
            service.transportFailure = PreparedExtrinsicTransportError.submissionUnknown(localHash: "0x" + String(repeating: "ab", count: 32), error: FactoryBoundaryError.offline)
            do { _ = try await submit(factory, prepared: preparedBytes(), liquidity: liquidity); XCTFail("Transport failure ignored") }
            catch { XCTAssertTrue(error is PreparedExtrinsicTransportError) }
        }
    }
    func testCancellationBeforeSubmissionDiscardsPreparedBytesWithoutTransport() async throws {
        for liquidity in [false, true] {
            let (factory, service, _) = try transportFixture(), prepared = try preparedBytes()
            let task = Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await self.submit(factory, prepared: prepared, liquidity: liquidity)
            }
            do { _ = try await task.value; XCTFail("Cancelled submission succeeded") }
            catch { XCTAssertTrue(error is PreparedExtrinsicTransportError) }
            XCTAssertEqual(service.preparedSubmitCount, 0); XCTAssertThrowsError(try prepared.consumeForTransport())
        }
    }
}

private enum FactoryBoundaryError: Error { case offline, unexpected }
private final class FactoryCall: CancellableCall {
    var cancelled = false
    func cancel() { cancelled = true }
}
private final class FactoryExtrinsics: ExtrinsicServiceProtocol {
    var rawFee = "7"
    var failure: Error?
    var builders: [FactoryBuilder] = []
    var estimateCount = 0
    var prepareCount = 0
    var submitCount = 0
    var preparedSubmitCount = 0
    var transportFees: [String] = [], transportedHex: [String] = [], transportWitnesses: [Bool] = []
    var returnedTransportHash: String?, transportFailure: Error?
    var cancelAfterPrepare = false
    var prepared: PreparedExtrinsicSubmission?
    let call = FactoryCall()
    private func record(_ closure: ExtrinsicBuilderClosure) throws {
        let builder = FactoryBuilder(); _ = try closure(builder); builders.append(builder)
        if let failure { throw failure }
    }
    func estimateFee(_ closure: @escaping ExtrinsicBuilderClosure, runningIn queue: DispatchQueue, completion: @escaping EstimateFeeClosure) {
        estimateCount += 1
        do { try record(closure); completion(.success(rawFee)) } catch { completion(.failure(error)) }
    }
    func prepareAndEstimateFee(_ closure: @escaping ExtrinsicBuilderClosure, signer: SigningWrapperProtocol,
                               preSigningValidation: @escaping () throws -> Void, runningIn queue: DispatchQueue,
                               completion: @escaping (Result<PreparedExtrinsicFeeQualification, Error>) -> Void) -> CancellableCall {
        prepareCount += 1
        do {
            try preSigningValidation(); try record(closure)
            let bytes = Data([1, 2, 3, 4])
            let result = PreparedExtrinsicSubmission(data: bytes, hash: try bytes.blake2b32().toHex(includePrefix: true))
            prepared = result
            if cancelAfterPrepare { withUnsafeCurrentTask { $0?.cancel() } }
            completion(.success(PreparedExtrinsicFeeQualification(prepared: result, rawFee: rawFee)))
        } catch { completion(.failure(error)) }
        return call
    }
    func prepareAndEstimateFee(_ closure: @escaping ExtrinsicBuilderClosure, signer: SigningWrapperProtocol,
        lifecycleLease: WalletLifecycleLease?, runtimeValidation: ((RuntimeCoderFactoryProtocol) throws -> Void)?,
        finalizedHeadValidation: ((String) throws -> Void)?, preSigningValidation: @escaping () throws -> Void,
        runningIn queue: DispatchQueue, completion: @escaping (Result<PreparedExtrinsicFeeQualification, Error>) -> Void) -> CancellableCall {
        XCTFail("Unexpected lifecycle preparation"); completion(.failure(FactoryBoundaryError.unexpected)); return call
    }
    func submit(_ closure: @escaping ExtrinsicBuilderClosure, signer: SigningWrapperProtocol, runningIn queue: DispatchQueue,
                completion: @escaping ExtrinsicSubmitClosure) {
        submitCount += 1
        do { try record(closure); completion(.success("0x" + String(repeating: "0a", count: 32)), "0x" + String(repeating: "0a", count: 32), nil) }
        catch { completion(.failure(error), nil, nil) }
    }
    func submit(_ closure: @escaping ExtrinsicBuilderClosure, signer: SigningWrapperProtocol, lifecycleLease: WalletLifecycleLease?,
                runningIn queue: DispatchQueue, completion: @escaping ExtrinsicSubmitClosure) {
        XCTFail("Unexpected lifecycle submission"); completion(.failure(FactoryBoundaryError.unexpected), nil, nil)
    }
    func prepare(_ closure: @escaping ExtrinsicBuilderClosure, signer: SigningWrapperProtocol, runningIn queue: DispatchQueue,
                 completion: @escaping (Result<PreparedExtrinsicSubmission, Error>) -> Void) {
        XCTFail("Unexpected unqualified preparation"); completion(.failure(FactoryBoundaryError.unexpected))
    }
    func prepare(_ closure: @escaping ExtrinsicBuilderClosure, signer: SigningWrapperProtocol, lifecycleLease: WalletLifecycleLease?,
        runtimeValidation: ((RuntimeCoderFactoryProtocol) throws -> Void)?, preSigningValidation: (() throws -> Void)?,
        runningIn queue: DispatchQueue, completion: @escaping (Result<PreparedExtrinsicSubmission, Error>) -> Void) {
        XCTFail("Unexpected lifecycle preparation"); completion(.failure(FactoryBoundaryError.unexpected))
    }
    func submitPrepared(_ prepared: PreparedExtrinsicSubmission, retainingTransportWitness: Bool, expectedRawFee: String,
        preTransportValidation: @escaping () throws -> Void, runningIn queue: DispatchQueue,
        completion: @escaping (Result<String, Error>) -> Void) -> CancellableCall {
        preparedSubmitCount += 1; transportFees.append(expectedRawFee); transportWitnesses.append(retainingTransportWitness)
        do {
            try preTransportValidation()
            let payload = try prepared.consumeForTransport()
            transportedHex.append(try payload.consumeHexForTransport())
            if let transportFailure { completion(.failure(transportFailure)) }
            else { completion(.success(returnedTransportHash ?? prepared.hash)) }
        } catch { completion(.failure(PreparedExtrinsicTransportError.failedBeforeTransport(error))) }
        return call
    }
}
private final class FactoryBuilder: SoraPassport.ExtrinsicBuilderProtocol {
    var calls: [JSON] = []
    var atomicSelections: [Bool] = []
    func with<A: Codable>(address: A) throws -> Self { XCTFail("Unexpected address binding"); return self }
    func with(nonce: UInt32) -> Self { XCTFail("Unexpected nonce"); return self }
    func with(era: Era, blockHash: String) -> Self { XCTFail("Unexpected era"); return self }
    func with(tip: BigUInt) -> Self { XCTFail("Unexpected tip"); return self }
    func with(shouldUseAtomicBatch: Bool) -> Self { atomicSelections.append(shouldUseAtomicBatch); return self }
    func adding<T: RuntimeCallable>(call: T) throws -> Self { let encoded = try JSONEncoder.scaleCompatible().encode(SoraPassport.EncodingContainer(value: call)); calls.append(try JSONDecoder.scaleCompatible(snakeCase: false).decode(SoraPassport.JsonContainer.self, from: encoded).value); return self }
    func adding(rawCall: Data) throws -> Self { XCTFail("Unexpected raw call"); throw FactoryBoundaryError.unexpected }
    func signing(by signer: (Data) throws -> Data, of type: SoraPassport.CryptoType, using encoder: DynamicScaleEncoding,
                 metadata: RuntimeMetadata) throws -> Self { XCTFail("Unexpected signing"); throw FactoryBoundaryError.unexpected }
    func buildExtrinsic(metadata: RuntimeMetadata) throws -> Extrinsic { XCTFail("Unexpected extrinsic build"); throw FactoryBoundaryError.unexpected }
    func build(encodingBy encoder: DynamicScaleEncoding, metadata: RuntimeMetadata) throws -> Data { throw FactoryBoundaryError.unexpected }
    func buildSignature(encodingBy encoder: DynamicScaleEncoding, metadata: RuntimeMetadata) throws -> Data { throw FactoryBoundaryError.unexpected }
}
private final class FactoryNoSigner: SigningWrapperProtocol {
    func sign(_ originalData: Data) throws -> IRSignatureProtocol { XCTFail("No signing is permitted in these factory tests"); throw FactoryBoundaryError.unexpected }
}
private final class FactoryNoRuntime: SoraPassport.RuntimeCodingServiceProtocol {
    func fetchCoderFactoryOperation(with timeout: TimeInterval, closure: SoraPassport.RuntimeMetadataClosure?) -> BaseOperation<RuntimeCoderFactoryProtocol> {
        ClosureOperation { XCTFail("Unexpected runtime read"); throw FactoryBoundaryError.unexpected }
    }
}
private final class FactoryNoEngine: JSONRPCEngine {
    var url: URL?; var pendingEngineRequests: [JSONRPCRequest] { [] }
    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions,
        completion closure: ((Result<T, Error>) -> Void)?) throws -> UInt16 { XCTFail("Unexpected network request"); throw FactoryBoundaryError.unexpected }
    func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void,
        failureClosure: @escaping (Error, Bool) -> Void) throws -> UInt16 { XCTFail("Unexpected subscription"); throw FactoryBoundaryError.unexpected }
    func cancelForIdentifier(_ identifier: UInt16) {}
    func generateRequestId() -> UInt16 { 1 }
    func addSubscription(_ subscription: JSONRPCSubscribing) {}
    func connectIfNeeded() {}
    func disconnectIfNeeded() {}
    func unsubsribe(_ identifier: UInt16) throws {}
}
private final class FactoryDryRunNode: URLProtocol {
    static var answer: String?
    static var calls: [[String]] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        do {
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable { let count = stream.read(&bytes, maxLength: bytes.count); if count <= 0 { break }; body.append(bytes, count: count) }
            }
            let call = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(call["method"] as? String, "state_call"); Self.calls.append(call["params"] as? [String] ?? [])
            var reply: [String: Any] = ["id": call["id"] ?? 1, "jsonrpc": "2.0"]
            if let answer = Self.answer { reply["result"] = answer } else { reply["error"] = ["code": -32601, "message": "Method not found"] }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: reply)); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
}
private struct FactoryEmptyStorage: DataProviderRepositoryProtocol {
    typealias Model = ChainStorageItem
    func fetchAllOperation(with options: RepositoryFetchOptions) -> BaseOperation<[Model]> { ClosureOperation { [] } }
    func fetchOperation(by ids: @escaping () throws -> [String], options: RepositoryFetchOptions) -> BaseOperation<[Model]> { ClosureOperation { [] } }
    func fetchOperation(by id: @escaping () throws -> String, options: RepositoryFetchOptions) -> BaseOperation<Model?> { ClosureOperation { nil } }
    func fetchOperation(by request: RepositorySliceRequest, options: RepositoryFetchOptions) -> BaseOperation<[Model]> { ClosureOperation { [] } }
    func saveOperation(_ updates: @escaping () throws -> [Model], _ deletes: @escaping () throws -> [String]) -> BaseOperation<Void> { ClosureOperation { throw FactoryBoundaryError.unexpected } }
    func saveBatchOperation(_ updates: @escaping () throws -> [Model], _ deletes: @escaping () throws -> [String]) -> BaseOperation<Void> { saveOperation(updates, deletes) }
    func replaceOperation(_ models: @escaping () throws -> [Model]) -> BaseOperation<Void> { ClosureOperation { throw FactoryBoundaryError.unexpected } }
    func deleteAllOperation() -> BaseOperation<Void> { ClosureOperation { throw FactoryBoundaryError.unexpected } }
    func fetchCountOperation() -> BaseOperation<Int> { ClosureOperation { 0 } }
}

private struct FactoryCallEnvelope<T: Decodable>: Decodable { let value: T }

private final class FactoryLifecycleSigner: LifecycleSigningWrapperProtocol {
    let signingAccount: AccountItem
    init(account: AccountItem) { signingAccount = account }
    func sign(_ originalData: Data) throws -> IRSignatureProtocol { XCTFail("No real signing in factory transport tests"); throw FactoryBoundaryError.unexpected }
    func sign(_ originalData: Data, lifecycleLease: WalletLifecycleLease) throws -> IRSignatureProtocol { XCTFail("No real signing in factory transport tests"); throw FactoryBoundaryError.unexpected }
}

extension WalletNetworkOperationFactoryCoverageTests {
    func testGenesisReadRequestsTheCanonicalZeroBlock() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        engine.response = #""0xgenesis-fixture""#
        let result = try await run(CompoundOperationWrapper(targetOperation: factory.createGenesisHashOperation()))
        XCTAssertEqual(result, "0xgenesis-fixture")
        XCTAssertEqual(engine.methods, [SoraPassport.RPCMethod.getBlockHash])
        XCTAssertEqual(engine.parameters, [["0x00000000"]])
    }
    func testBlockHashReadPreservesEveryBigEndianHeightByte() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        engine.response = #""0xblock-fixture""#
        for height: UInt32 in [0x01020304, UInt32.max] {
            _ = try await run(CompoundOperationWrapper(targetOperation: factory.createBlockHashOperation(height)))
        }
        XCTAssertEqual(engine.parameters, [["0x01020304"], ["0xffffffff"]])
    }
    func testFreeBalanceReadPreservesValuesAboveFloatingPointPrecision() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        engine.response = #"{"balance":"900719925474099312345678901"}"#
        let result = try await run(CompoundOperationWrapper(targetOperation: factory.createFreeBalanceOperation(accountId: "bound-account", assetId: val)))
        XCTAssertEqual(result.balance, BigUInt("900719925474099312345678901"))
        XCTAssertEqual(engine.methods, [SoraPassport.RPCMethod.freeBalance])
        XCTAssertEqual(engine.parameters, [["bound-account", val]])
    }
    func testFreeBalanceReadFailureDoesNotBecomeAZeroBalance() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        engine.failure = FactoryBoundaryError.offline
        do {
            _ = try await run(CompoundOperationWrapper(targetOperation: factory.createFreeBalanceOperation(accountId: "account", assetId: xor)))
            XCTFail("A failed read must remain unavailable")
        } catch { guard case FactoryBoundaryError.offline = error else { return XCTFail("Unexpected error: \(error)") } }
    }
    func testNonceReadUsesTheBoundAccountWhenNoOverrideIsProvided() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        engine.response = "4294967295"
        let result = try await run(CompoundOperationWrapper(targetOperation: factory.createExtrinsicNonceFetchOperation(.sora)))
        XCTAssertEqual(result, UInt32.max)
        XCTAssertEqual(engine.methods, [SoraPassport.RPCMethod.getExtrinsicNonce])
        XCTAssertEqual(engine.parameters, [[try SS58AddressFactory().address(fromAccountId: Data(repeating: 3, count: 32), type: SNAddressType(chain: .sora))]])
    }
    func testNonceOverrideUsesTheExplicitPublicAccountInsteadOfTheBoundOne() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        engine.response = "17"
        let key = Data(repeating: 7, count: 32)
        let result = try await run(CompoundOperationWrapper(targetOperation: factory.createExtrinsicNonceFetchOperation(.sora, accountId: key)))
        XCTAssertEqual(result, 17)
        XCTAssertEqual(engine.parameters, [[try SS58AddressFactory().address(fromAccountId: key, type: SNAddressType(chain: .sora))]])
    }
    func testInvalidNonceAccountFailsBeforeAnyRPCRequest() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        for count in [0, 1, 3, 20, 31, 33] {
            do {
                _ = try await run(CompoundOperationWrapper(targetOperation:
                    factory.createExtrinsicNonceFetchOperation(.sora, accountId: Data(repeating: 1, count: count))))
                XCTFail("Malformed account bytes must not reach the node")
            } catch {
                guard case WalletNetworkOperationFactoryError.invalidContext = error else {
                    return XCTFail("Unexpected error: \(error)")
                }
                XCTAssertTrue(engine.methods.isEmpty)
            }
        }
    }
    func testCachedUpgradedFlagPreservesBothBooleanValues() async throws {
        let repository = InMemoryDataProviderRepository<ChainStorageItem>()
        let key = try ChainStorageIdFactory(chain: .sora).createIdentifier(for: StorageKeyFactory().updatedDualRefCount())
        let (factory, _) = try make(storage: AnyDataProviderRepository(repository))
        for value in [true, false] {
            let item = ChainStorageItem(identifier: key, data: Data([value ? 1 : 0]))
            _ = try await run(CompoundOperationWrapper(targetOperation: repository.saveOperation({ [item] }, { [] })))
            let result = try await run(factory.createUpgradedInfoFetchOperation())
            XCTAssertEqual(result, value)
        }
    }
    func testMissingCachedUpgradeFlagRemainsUnknown() async throws {
        let (factory, _) = try make()
        let result = try await run(factory.createUpgradedInfoFetchOperation())
        XCTAssertNil(result)
    }
    func testUnreadableCachedUpgradeFlagCannotBecomeTrue() async throws {
        let repository = InMemoryDataProviderRepository<ChainStorageItem>()
        let key = try ChainStorageIdFactory(chain: .sora).createIdentifier(for: StorageKeyFactory().updatedDualRefCount())
        let item = ChainStorageItem(identifier: key, data: Data())
        _ = try await run(CompoundOperationWrapper(targetOperation: repository.saveOperation({ [item] }, { [] })))
        let (factory, _) = try make(storage: AnyDataProviderRepository(repository))
        do { _ = try await run(factory.createUpgradedInfoFetchOperation()); XCTFail("Truncated SCALE storage is not an upgraded flag") }
        catch { XCTAssertNotNil(error) }
    }
    func testAccountInfoRuntimeFailureCannotStartAnUnqualifiedStorageRead() async throws {
        let engine = FactoryReadEngine(), runtime = FactoryFailedRuntime()
        let (factory, _) = try make(engine: engine, runtime: runtime)
        do { _ = try await run(factory.createAccountInfoFetchOperation(Data(repeating: 3, count: 32))); XCTFail("No coder factory means no account decoding") }
        catch { XCTAssertTrue(engine.methods.isEmpty); XCTAssertEqual(runtime.reads, 1) }
    }
    func testDirectFeeOperationBuildsTheReviewedTransferWithoutSigningOrSubmitting() async throws {
        let (factory, service) = try make()
        service.rawFee = "123456789012345678901"
        let operation = factory.createExtrinsicFeeServiceOperation(asset: val, amount: 9007199254740993, receiver: receiver, chain: .sora)
        let fee = try await run(CompoundOperationWrapper(targetOperation: operation))
        XCTAssertEqual(fee, service.rawFee)
        XCTAssertEqual(service.estimateCount, 1); XCTAssertEqual(service.submitCount, 0)
        XCTAssertEqual(service.builders.first?.calls.count, 1)
    }
    func testDirectFeeOperationPropagatesTheEstimatorFailureWithoutSubmitting() async throws {
        let (factory, service) = try make()
        service.failure = FactoryBoundaryError.offline
        let operation = factory.createExtrinsicFeeServiceOperation(asset: val, amount: 1, receiver: receiver, chain: .sora)
        do { _ = try await run(CompoundOperationWrapper(targetOperation: operation)); XCTFail("Failed estimate must not report a fee") }
        catch { guard case FactoryBoundaryError.offline = error else { return XCTFail("Unexpected error: \(error)") } }
        XCTAssertEqual(service.submitCount, 0)
    }
    func testDirectFeeOperationRejectsMalformedReceiverWithoutSigning() async throws {
        let (factory, service) = try make()
        let operation = factory.createExtrinsicFeeServiceOperation(asset: val, amount: 1, receiver: "not hex", chain: .sora)
        do { _ = try await run(CompoundOperationWrapper(targetOperation: operation)); XCTFail("Malformed receiver cannot produce a fee") }
        catch { XCTAssertTrue(service.builders.isEmpty); XCTAssertEqual(service.submitCount, 0) }
    }
    func testTokenStorageRejectsShortOrOverlongAccountBytesBeforeSendingRPC() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        for length in [0, 31, 33] {
            let key = Data(repeating: 1, count: length)
            let outcomes = try await run(factory.createTokenStorageOperation(publicKey: key, assetIds: [val, token6]))
            for id in [val, token6] {
                guard case .failure? = outcomes[id] else { return XCTFail("Unusable account accepted") }
            }
        }
        XCTAssertTrue(engine.methods.isEmpty)
    }
    func testTokenStorageRejectsInvalidAccountTextWithoutCrashingOrSendingRPC() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        for address in ["", "not an ss58 address", "0x03"] {
            let outcomes = try await run(factory.createTokenStorageOperation(accountId: address, assetIds: [xor, val]))
            XCTAssertEqual(Set(outcomes.keys), [xor, val])
            for id in [xor, val] {
                guard case .failure? = outcomes[id] else { return XCTFail("Invalid account accepted") }
            }
            XCTAssertTrue(engine.methods.isEmpty)
        }
    }
    func testTokenStorageReadsTheValidAssetsOfARequestThatAlsoNamesMalformedOnes() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        let account = Data(repeating: 3, count: 32)
        let address = try SS58AddressFactory().address(fromAccountId: account, type: 69)
        let key = try StorageKeyFactory().accountsKey(account: account, asset: Data.sora(hex: token6)).toHex(includePrefix: true)
        let block = "0x" + String(repeating: "ab", count: 32)
        engine.response = "[{\"block\":\"\(block)\",\"changes\":[[\"\(key)\",null]]}]"
        // The same id in upper case is the same key: one request key, the same outcome for both.
        let upper = "0x" + token6.dropFirst(2).uppercased()
        XCTAssertNotEqual(upper, token6)
        // 64 digits that are not plain hex digits (fullwidth zeroes) are not an asset id either.
        let fullwidth = "0x" + String(repeating: "\u{FF10}", count: 64)
        let malformed = ["0xzz", "0x01", fullwidth]
        let outcomes = try await run(factory.createTokenStorageOperation(accountId: address, assetIds: [token6] + malformed + [upper]))
        XCTAssertEqual(engine.methods, [SoraPassport.RPCMethod.queryStorageAt])
        XCTAssertEqual(engine.nested, [[[key]]], "exactly the one valid key reaches the node, once")
        XCTAssertEqual(Set(outcomes.keys), Set([token6, upper] + malformed))
        for id in [token6, upper] {
            guard case let .success(storage)? = outcomes[id] else { return XCTFail("The valid asset was not read: \(id)") }
            XCTAssertNil(storage.hex)
        }
        for id in malformed {
            guard case .failure? = outcomes[id] else { return XCTFail("Invalid asset accepted: \(id)") }
        }
    }
    func testANullTokenValueIsOnlyZeroInAnAnswerThatNamesItsBlock() async throws {
        let account = Data(repeating: 3, count: 32)
        let address = try SS58AddressFactory().address(fromAccountId: account, type: 69)
        let key = try StorageKeyFactory().accountsKey(account: account, asset: Data.sora(hex: token6)).toHex(includePrefix: true)
        let changes = "\"changes\":[[\"\(key)\",null]]"
        let answers = ["[{\(changes)}]", "[{\"block\":null,\(changes)}]", "[{\"block\":\"0x00\",\(changes)}]",
                       "[{\"block\":\"\(String(repeating: "ab", count: 32))\",\(changes)}]"]
        for answer in answers {
            let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
            engine.response = answer
            let outcomes = try await run(factory.createTokenStorageOperation(accountId: address, assetIds: [token6]))
            guard case let .failure(error)? = outcomes[token6] else { return XCTFail("An answer without a block hash was read: \(answer)") }
            XCTAssertTrue(error is DecodingError, "the node answered, and not with the read that was asked for")
        }
    }
    func testTokenStorageRejectsMalformedAssetsWithoutAnEmptyMethodRPC() async throws {
        let engine = FactoryReadEngine(), (factory, _) = try make(engine: engine)
        let address = try SS58AddressFactory().address(fromAccountId: Data(repeating: 3, count: 32), type: 69)
        // Not hex, and hex of the wrong length (a short id would otherwise be a key of its own, and
        // the node's "no such storage" a balance of zero for it).
        let malformed = ["0xzz", "0x01", String(val.dropLast(2))]
        let outcomes = try await run(factory.createTokenStorageOperation(accountId: address, assetIds: malformed))
        XCTAssertEqual(Set(outcomes.keys), Set(malformed))
        for id in malformed {
            guard case .failure? = outcomes[id] else { return XCTFail("Invalid asset accepted: \(id)") }
        }
        XCTAssertTrue(engine.methods.isEmpty)
    }
}

private final class FactoryReadEngine: JSONRPCEngine {
    var url: URL? = URL(string: "wss://factory-read.test")
    var pendingEngineRequests: [JSONRPCRequest] { [] }
    var response = "null", failure: Error?
    private(set) var methods: [String] = [], parameters: [[String]] = [], nested: [[[String]]] = []
    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions, completion closure: ((Result<T, Error>) -> Void)?) throws -> UInt16 {
        methods.append(method); parameters.append(params as? [String] ?? [])
        if let keys = params as? [[String]] { nested.append(keys) }
        let result = Result<T, Error> { if let failure { throw failure }; return try JSONDecoder.scaleCompatible(snakeCase: false).decode(T.self, from: Data(response.utf8)) }
        closure?(result)
        return UInt16(methods.count)
    }
    func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void, failureClosure: @escaping (Error, Bool) -> Void) throws -> UInt16 { XCTFail("Read operations cannot subscribe"); throw FactoryBoundaryError.unexpected }
    func cancelForIdentifier(_ identifier: UInt16) {}
    func generateRequestId() -> UInt16 { 1 }
    func addSubscription(_ subscription: JSONRPCSubscribing) { XCTFail("Read operations cannot subscribe") }
    func connectIfNeeded() {}; func disconnectIfNeeded() {}; func unsubsribe(_ identifier: UInt16) throws {}
}
private final class FactoryFailedRuntime: SoraPassport.RuntimeCodingServiceProtocol {
    private(set) var reads = 0
    func fetchCoderFactoryOperation(with timeout: TimeInterval, closure: SoraPassport.RuntimeMetadataClosure?) -> BaseOperation<RuntimeCoderFactoryProtocol> {
        reads += 1
        return ClosureOperation { throw FactoryBoundaryError.offline }
    }
}

/// Swaps between two assets with different decimals. `tokenA` has 2 and
/// `tokenB` has 4, so an amount scaled by the other asset's decimals, or by
/// an assumed 18, cannot pass. Nothing is signed and no node is contacted.
extension WalletNetworkOperationFactoryCoverageTests {
    private var tokenA: String { "0x" + String(repeating: "0a", count: 32) }
    private var tokenB: String { "0x" + String(repeating: "0b", count: 32) }
    private func mixedAssets(tokenBPrecision: Int16 = 4) -> [WalletAsset] {
        [asset(xor), asset(tokenA, precision: 2), asset(tokenB, precision: tokenBPrecision)]
    }
    /// A swap as its review submits it: `tokenA` reviewed with 2 decimals, `tokenB` with 4, and the limit in whole units.
    private func mixedSwap(_ variant: SwapVariant, amount: String = "10.01", estimated: String = "2.5",
                           reviewed: (source: String, destination: String)? = ("2", "4")) -> TransferInfo {
        let slippage = PolkaswapSlippage.defaultValue
        let limit = variant == .desiredInput
            ? slippage.minimumAmount(for: Decimal(string: estimated)!, precision: 4)
            : slippage.maximumAmount(for: Decimal(string: amount)!, precision: 2)
        var info = product(.swap, amount: Decimal(string: amount)!, changes: [
            TransactionContextKeys.desire: variant.rawValue, TransactionContextKeys.estimatedAmount: estimated,
            TransactionContextKeys.minMaxValue: AmountDecimal(value: limit).stringValue,
            TransactionContextKeys.sourcePrecision: reviewed?.source ?? "", TransactionContextKeys.destinationPrecision: reviewed?.destination ?? ""
        ], source: tokenA, destination: tokenB)
        if reviewed == nil {
            var context = info.context ?? [:]
            context[TransactionContextKeys.sourcePrecision] = nil; context[TransactionContextKeys.destinationPrecision] = nil
            info = TransferInfo(source: info.source, destination: info.destination, amount: info.amount, asset: info.asset,
                                details: info.details, fees: info.fees, context: context)
        }
        return info
    }
    private func signedSwap(_ service: FactoryExtrinsics) throws -> SwapCall {
        try XCTUnwrap(service.builders.first?.calls.first).map(to: RuntimeCall<SwapCall>.self).args
    }

    func testFixedInputSwapSignsEachAmountInTheUnitsOfItsOwnAsset() async throws {
        let (factory, service) = try make(assets: mixedAssets())
        _ = try await run(factory.transferOperation(mixedSwap(.desiredInput)))
        let call = try signedSwap(service)
        XCTAssertEqual(call.inputAssetId.value, tokenA); XCTAssertEqual(call.outputAssetId.value, tokenB)
        XCTAssertEqual(call.amount.count, 1)
        // 10.01 of the source (2 decimals); at least 2.4875 of the destination (4 decimals).
        XCTAssertEqual(call.amount[.desiredInput]?.desired, 1001)
        XCTAssertEqual(call.amount[.desiredInput]?.slip, 24875)
    }
    func testFixedOutputSwapSignsEachAmountInTheUnitsOfItsOwnAsset() async throws {
        let (factory, service) = try make(assets: mixedAssets())
        _ = try await run(factory.transferOperation(mixedSwap(.desiredOutput)))
        let call = try signedSwap(service)
        XCTAssertEqual(call.inputAssetId.value, tokenA); XCTAssertEqual(call.outputAssetId.value, tokenB)
        XCTAssertEqual(call.amount.count, 1)
        // 2.5 of the destination (4 decimals); at most 10.06005 of the source,
        // which 2 decimals hold only rounded up.
        XCTAssertEqual(call.amount[.desiredOutput]?.desired, 25000)
        XCTAssertEqual(call.amount[.desiredOutput]?.slip, 1007)
    }
    /// VAL's settings claim 6 decimals, as a node could make them. Both sides
    /// of a swap still sign with the runtime's 18.
    func testSwapOfPredefinedAssetsSignsWithTheRuntimeDecimalsOnBothSides() async throws {
        let unit = BigUInt(10).power(18)
        let (factory, service) = try make()
        _ = try await run(factory.transferOperation(product(.swap, changes: [
            TransactionContextKeys.desire: SwapVariant.desiredOutput.rawValue, TransactionContextKeys.minMaxValue: "1.005"
        ], source: val, destination: xor)))
        let call = try signedSwap(service)
        XCTAssertEqual(call.inputAssetId.value, val); XCTAssertEqual(call.outputAssetId.value, xor)
        XCTAssertEqual(call.amount[.desiredOutput]?.desired, unit * 2)
        XCTAssertEqual(call.amount[.desiredOutput]?.slip, unit * 1005 / 1000)
    }
    func testSwapDoesNotSignAnAmountItsAssetCannotHoldExactly() async throws {
        for info in [mixedSwap(.desiredInput, amount: "10.015"), mixedSwap(.desiredOutput, estimated: "2.50001")] {
            let (factory, service) = try make(assets: mixedAssets())
            await expectFailure(.invalidContext) { try await run(factory.transferOperation(info)) }
            XCTAssertEqual(service.submitCount, 0)
        }
    }
    /// The signer's assets are a snapshot. The screens later read 2 decimals for `tokenA` where the snapshot has 4:
    /// 10.01 reviewed with 2 decimals would be signed as 100100 units of 4, a hundred times the reviewed amount.
    func testSwapIsNotSignedWhenTheSignerScalesByOtherDecimalsThanTheReview() async throws {
        for (signer, reviewed) in [([asset(xor), asset(tokenA, precision: 4), asset(tokenB, precision: 4)], ("2", "4")),
                                   (mixedAssets(), ("2", "6")), (mixedAssets(), ("18", "18"))] {
            for variant in [SwapVariant.desiredInput, .desiredOutput] {
                let (factory, service) = try make(assets: signer)
                await expectFailure(.invalidAsset) { try await run(factory.transferOperation(mixedSwap(variant, reviewed: reviewed))) }
                XCTAssertEqual(service.submitCount, 0)
            }
        }
    }
    func testSwapWithoutItsReviewedDecimalsIsNotSigned() async throws {
        let (factory, service) = try make(assets: mixedAssets())
        await expectFailure(.invalidAsset) { try await run(factory.transferOperation(mixedSwap(.desiredOutput, reviewed: nil))) }
        XCTAssertEqual(service.submitCount, 0)
        XCTAssertThrowsError(try pendingHistory(mixedSwap(.desiredOutput, reviewed: nil), swapPrecisions: SwapAssetPrecisions(info: mixedSwap(.desiredOutput, reviewed: nil), assets: mixedAssets())))
    }
    func testSwapDoesNotSignWithDecimalsTheRuntimeCannotHold() async throws {
        let (factory, service) = try make(assets: mixedAssets(tokenBPrecision: 19))
        await expectFailure(.invalidAsset) { try await run(factory.transferOperation(mixedSwap(.desiredInput))) }
        XCTAssertEqual(service.submitCount, 0)
    }
    func testPendingSwapHistoryHoldsTheAmountsThatWereSigned() async throws {
        for variant in [SwapVariant.desiredInput, .desiredOutput] {
            let info = mixedSwap(variant)
            let (factory, service) = try make(assets: mixedAssets())
            _ = try await run(factory.transferOperation(info))
            let signed = try XCTUnwrap(signedSwap(service).amount[variant])
            let history = try pendingHistory(info, swapPrecisions: SwapAssetPrecisions(info: info, assets: mixedAssets()))
            let saved = try JSONDecoder.scaleCompatible(snakeCase: true)
                .decode(RuntimeCall<SwapCall>.self, from: XCTUnwrap(history.call)).args
            XCTAssertEqual(saved.inputAssetId.value, tokenA); XCTAssertEqual(saved.outputAssetId.value, tokenB)
            XCTAssertEqual(saved.amount[variant]?.desired, signed.desired, variant.rawValue)
            XCTAssertEqual(saved.amount[variant]?.slip, signed.slip, variant.rawValue)
            // A swap whose decimals are unknown is not saved with assumed ones.
            XCTAssertThrowsError(try pendingHistory(info, swapPrecisions: nil))
        }
    }

    /// The whole path of a fixed-output swap: the node's raw quote, the review
    /// screen's model, the wallet service and the factory. The call holds the
    /// raw output the quote was asked for and the raw input it answered, plus
    /// slippage.
    func testReviewedFixedOutputQuoteReachesTheSignedCallUnchanged() async throws {
        let (factory, service) = try make(assets: mixedAssets())
        let review = try SwapSigningReview(.desiredOutput, entered: "25000", quoted: "1001", source: tokenA,
                                           destination: tokenB, factory: factory)
        XCTAssertEqual(review.model.firstAssetAmount, Decimal(string: "10.01"))
        XCTAssertEqual(review.model.secondAssetAmount, Decimal(string: "2.5"))
        // 10.01 with 0.5 % slippage is 10.06005; two decimals hold it only rounded up, and that is what is shown and signed.
        XCTAssertEqual(review.model.minMaxValue, Decimal(string: "10.07"))
        XCTAssertEqual(review.model.details.first?.assetAmountText.text, "10.07 AAA")

        let published = expectation(description: "pending swap published")
        review.events.published = { published.fulfill() }
        review.model.submit()
        await fulfillment(of: [published], timeout: 5)

        let call = try signedSwap(service)
        XCTAssertEqual(service.submitCount, 1)
        XCTAssertEqual(call.inputAssetId.value, tokenA); XCTAssertEqual(call.outputAssetId.value, tokenB)
        XCTAssertEqual(call.amount[.desiredOutput]?.desired, BigUInt("25000"))
        XCTAssertEqual(call.amount[.desiredOutput]?.slip, 1007)
        XCTAssertEqual(Decimal.fromSubstrateAmount(try XCTUnwrap(call.amount[.desiredOutput]?.slip), precision: 2), review.model.minMaxValue,
                       "The limit on the review screen is the limit in the call")
        let pending = try XCTUnwrap(review.events.transactions.first as? Swap)
        XCTAssertEqual(pending.base.status, .pending)
        XCTAssertEqual(pending.fromTokenId, tokenA); XCTAssertEqual(pending.fromAmount.decimalValue, Decimal(string: "10.01"))
        XCTAssertEqual(pending.toTokenId, tokenB); XCTAssertEqual(pending.toAmount.decimalValue, Decimal(string: "2.5"))
    }
    /// After the quote was decoded, the asset list the screens read gives the
    /// source asset other decimals. The review still writes each amount with
    /// the decimals the quote was decoded with, the ones it is signed with.
    func testReviewWritesEachAmountWithTheDecimalsOfItsQuote() async throws {
        let (factory, _) = try make(assets: mixedAssets())
        let review = try SwapSigningReview(.desiredOutput, entered: "25000", quoted: "1001", source: tokenA,
                                           destination: tokenB, factory: factory)
        var rows: [SoramitsuTableViewItemProtocol] = []
        review.model.setupItems = { rows = $0 }
        review.relist(tokenA, precision: 1)
        review.model.setupContent()
        let pair = try XCTUnwrap(rows.compactMap { $0 as? ConfirmAssetsItem }.first)
        // Written in the phone's locale, with the quote's two and four decimals.
        func written(_ value: String, decimals: UInt32) -> String? {
            NumberFormatter.inputedAmoutFormatter(with: decimals).string(from: Decimal(string: value)! as NSNumber)
        }
        XCTAssertEqual(pair.firstAssetImageModel.amountText, written("10.01", decimals: 2))
        XCTAssertEqual(pair.secondAssetImageModel.amountText, written("2.5", decimals: 4))
        XCTAssertNotEqual(written("10.01", decimals: 2), written("10.01", decimals: 1))
    }
    func testReviewedFixedInputQuoteReachesTheSignedCallUnchanged() async throws {
        let (factory, service) = try make(assets: mixedAssets())
        let review = try SwapSigningReview(.desiredInput, entered: "1001", quoted: "25000", source: tokenA,
                                           destination: tokenB, factory: factory)
        XCTAssertEqual(review.model.firstAssetAmount, Decimal(string: "10.01"))
        XCTAssertEqual(review.model.secondAssetAmount, Decimal(string: "2.5"))
        XCTAssertEqual(review.model.minMaxValue, Decimal(string: "2.4875"))

        let published = expectation(description: "pending swap published")
        review.events.published = { published.fulfill() }
        review.model.submit()
        await fulfillment(of: [published], timeout: 5)

        let call = try signedSwap(service)
        XCTAssertEqual(service.submitCount, 1)
        XCTAssertEqual(call.amount[.desiredInput]?.desired, BigUInt("1001"))
        XCTAssertEqual(call.amount[.desiredInput]?.slip, 24875)
        let pending = try XCTUnwrap(review.events.transactions.first as? Swap)
        XCTAssertEqual(pending.fromAmount.decimalValue, Decimal(string: "10.01"))
        XCTAssertEqual(pending.toAmount.decimalValue, Decimal(string: "2.5"))
    }
}

/// The review screen's model over the production quote decoding, wallet
/// service and operation factory. It starts as the swap screen opens it, and
/// then takes the same raw quote again as each new block delivers it.
@MainActor private final class SwapSigningReview {
    let model: ConfirmSwapViewModel
    let events = SwapSigningEvents()
    private let interactor = SwapSigningInteractor()
    private let balances: SwapSigningBalances
    private let manager: SwapSigningAssets

    init(_ variant: SwapVariant, entered: String, quoted: String, source: String, destination: String,
         factory: WalletNetworkOperationFactory) throws {
        let xor = WalletAssetId.xor.rawValue
        manager = SwapSigningAssets(assets: [
            AssetInfo(id: xor, symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "XOR", visible: true),
            AssetInfo(id: source, symbol: "AAA", chainId: "", precision: 2, icon: nil, displayName: "AAA", visible: true),
            AssetInfo(id: destination, symbol: "BBB", chainId: "", precision: 4, icon: nil, displayName: "BBB", visible: true)
        ])
        balances = SwapSigningBalances(values: [xor: 5, source: 100, destination: 0])
        let params = PolkaswapMainInteractorQuoteParams(fromAssetId: source, toAssetId: destination, amount: entered,
            swapVariant: variant, liquiditySources: [], filterMode: .disabled)
        let quote = SwapValues(amount: quoted, route: [source, destination])
        let amounts = try XCTUnwrap(SwapQuoteAmountsFactory().createAmounts(
            fromAsset: try XCTUnwrap(manager.assetInfo(for: source)), toAsset: try XCTUnwrap(manager.assetInfo(for: destination)),
            params: params, quote: quote))
        let slippage = PolkaswapSlippage.defaultValue
        model = ConfirmSwapViewModel(wireframe: nil, firstAssetId: source, secondAssetId: destination, assetManager: manager,
            eventCenter: events,
            firstAssetAmount: variant == .desiredInput ? amounts.fromAmount : amounts.toAmount,
            secondAssetAmount: variant == .desiredInput ? amounts.toAmount : amounts.fromAmount,
            slippageTolerance: slippage, details: [], market: .smart, amounts: amounts,
            walletService: WalletService(operationFactory: factory), fee: 1, swapVariant: variant,
            minMaxValue: variant == .desiredInput ? slippage.minimumAmount(for: amounts.toAmount) : slippage.maximumAmount(for: amounts.toAmount),
            dexId: 0, interactor: interactor, quoteParams: params, assetsProvider: balances, fiatData: [])
        model.viewDidLoad()
        model.didLoadQuote(quote, dexId: 0, params: params)
    }

    /// The asset list gives an asset other decimals, as a list refresh can.
    func relist(_ id: String, precision: UInt32) {
        manager.assets = manager.assets.map {
            $0.identifier == id
                ? AssetInfo(id: id, symbol: $0.symbol, chainId: "", precision: precision, icon: nil,
                            displayName: $0.symbol, visible: true)
                : $0
        }
    }
}
private final class SwapSigningEvents: EventCenterProtocol {
    var transactions = [Transaction](), published: (() -> Void)?
    func notify(with event: EventProtocol) {
        guard let value = event as? NewTransactionCreatedEvent else { return }
        transactions.append(value.item); published?()
    }
    func notify(with event: EventProtocol, completionOnMain: @escaping () -> Void) { notify(with: event); completionOnMain() }
    func add(observer: EventVisitorProtocol, dispatchIn queue: DispatchQueue?) {}
    func remove(observer: EventVisitorProtocol) {}
}
private final class SwapSigningBalances: AssetProviderProtocol {
    let values: [String: Decimal]; init(values: [String: Decimal]) { self.values = values }
    func getBalances(with assetIds: [String]) -> [BalanceData] {
        assetIds.compactMap { id in values[id].map { BalanceData(identifier: id, balance: AmountDecimal(value: $0)) } }
    }
    func add(observer: AssetProviderObserverProtocol) {}
    func remove(observer: AssetProviderObserverProtocol) {}
}
private final class SwapSigningAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    var assets: [AssetInfo]; init(assets: [AssetInfo]) { self.assets = assets }
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.identifier == identifier } }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { UInt(assets.count) }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private final class SwapSigningInteractor: PolkaswapMainInteractorInputProtocol {
    func networkFeeValue(completion: @escaping (Decimal) -> Void) { completion(1) }
    func checkIsPathAvailable(fromAssetId: String, toAssetId: String) {}
    func loadMarketSources(fromAssetId: String, toAssetId: String) {}
    func quote(params: PolkaswapMainInteractorQuoteParams) {}
    func loadBalance(asset: AssetInfo) {}
    func unsubscribePoolXYK() {}
    func unsubscribePoolTBC() {}
    func subscribePoolXYK(assetId1: String, assetId2: String) {}
    func subscribePoolTBC(assetId: String) {}
    func setup() {}
    func stop() {}
}
