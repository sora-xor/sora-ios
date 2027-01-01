// SPDX-License-Identifier: Apache-2.0
import BigInt
import Foundation
import sorawallet
import IrohaCrypto
import RobinHood
import SoraFoundation
import SSFUtils
import XCTest
@testable import SoraPassport

/// Exercises facade operations with public account fixtures and in-memory RPC/storage boundaries.
@MainActor
final class WalletFacadeFlowTests: XCTestCase {
    private func equal<T: Equatable>(_ value: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) { XCTAssertEqual(value, expected, file: file, line: line) }
    private func truth(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) { XCTAssertTrue(value, file: file, line: line) }
    private func falsehood(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) { XCTAssertFalse(value, file: file, line: line) }
    private let queue = OperationQueue()
    private func run<T>(_ wrapper: CompoundOperationWrapper<T>) async throws -> T {
        let done = expectation(description: "facade operation completes")
        wrapper.targetOperation.completionBlock = { done.fulfill() }
        wrapper.allOperations.forEach { queue.addOperation($0) }
        // Only stops a hang: pool reads run at utility priority and can wait seconds on a busy Mac.
        await fulfillment(of: [done], timeout: 60)
        return try XCTUnwrap(wrapper.targetOperation.result).get()
    }
    private func rows(_ f: FacadeFixture) async throws -> [TransactionHistoryItem] {
        try await run(.init(targetOperation: f.transactions.fetchAllOperation(with: RepositoryFetchOptions())))
    }
    private func seed(_ f: FacadeFixture, _ accounts: [AccountItem]) async throws {
        try await run(.init(targetOperation: f.accounts.replaceOperation { accounts }))
    }
    private func expectFailure<T>(_ block: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await block(); XCTFail("Expected failed read", file: file, line: line) } catch {}
    }
    func testContactsMergeLocalAccountsAndRemotePeers() async throws {
        let f = try FacadeFixture(); let account = try f.account(1, name: "Alice")
        try await seed(f, [account]); f.contacts.items = [try f.contact(2, name: "Bob")]
        let result = try await run(f.facade.contactsOperation())
        equal(result?.map(\.lastName), ["Alice", "Bob"])
        equal(result?.map(\.firstName), [account.address, try f.contact(2).peerAddress])
    }
    func testLocalAccountWinsOverDuplicateContact() async throws {
        let f = try FacadeFixture(); try await seed(f, [f.account(1, name: "Local")])
        f.contacts.items = [try f.contact(1, name: "Old remote name")]
        equal(try await run(f.facade.contactsOperation())?.map(\.lastName), ["Local"])
    }
    func testContactSearchMatchesNameCaseInsensitively() async throws {
        let f = try FacadeFixture(); f.contacts.items = [try f.contact(1, name: "ALIce"), try f.contact(2, name: "Bob")]
        equal(try await run(f.facade.searchOperation("ali"))?.map(\.lastName), ["ALIce"])
    }
    func testContactSearchMatchesAddressAndEmptyQuery() async throws {
        let f = try FacadeFixture(); let contact = try f.contact(1)
        f.contacts.items = [contact]
        equal(try await run(f.facade.searchOperation(contact.peerAddress))?.count, 1)
        equal(try await run(f.facade.searchOperation(""))?.count, 1)
        equal(try await run(f.facade.searchOperation("no match"))?.count, 0)
    }
    func testContactSearchOnlyDecodesMatchesAndStillRejectsMalformedResults() async throws {
        let f = try FacadeFixture()
        let peer = try f.contact(1, name: "Savings account")
        f.contacts.items = [
            .init(peerAddress: "bad", peerName: "Broken record", targetAddress: f.address, updatedAt: 0),
            peer
        ]
        equal(try await run(f.facade.searchOperation("SAVINGS"))?.map(\.firstName), [peer.peerAddress])
        await expectFailure { try await run(f.facade.searchOperation("Broken record")) }
        await expectFailure { try await run(f.facade.searchOperation("")) }
    }

    func testContactSearchKeepsLocalPriorityAndExcludesOtherWalletsPeers() async throws {
        let f = try FacadeFixture()
        let own = try f.account(1, name: "Shared wallet")
        let peer = try f.contact(2, name: "Shared peer")
        let other = try f.account(4, name: "Shared on another chain", network: 42)
        try await seed(f, [own, other])
        f.contacts.items = [
            try f.contact(1, name: "Old alias"),
            .init(peerAddress: try f.account(3).address, peerName: "Shared elsewhere",
                  targetAddress: own.address, updatedAt: 0),
            peer
        ]
        equal(try await run(f.facade.searchOperation("Old alias"))?.count, 0)
        equal(try await run(f.facade.searchOperation("shArED"))?.map(\.firstName), [own.address, peer.peerAddress])
        equal(try await run(f.facade.contactsOperation())?.map(\.lastName), ["Shared wallet", "Shared peer"])
    }

    func testContactReadFailurePropagatesThroughSearch() async throws {
        let f = try FacadeFixture(); f.contacts.failure = FacadeFailure.offline
        await expectFailure { try await run(f.facade.searchOperation("Alice")) }
    }
    func testMalformedContactAddressFailsInsteadOfPublishingWrongRecipient() async throws {
        let f = try FacadeFixture(); f.contacts.items = [.init(peerAddress: "bad", peerName: "Alice", targetAddress: f.address, updatedAt: 0)]
        await expectFailure { try await run(f.facade.contactsOperation()) }
    }
    func testEmptyContactsAreAnAuthoritativeEmptyResult() async throws {
        let f = try FacadeFixture()
        equal(try await run(f.facade.contactsOperation())?.count, 0)
    }
    func testUnmappedPriceDoesNotStartAnExternalRequest() async throws {
        let f = try FacadeFixture()
        let result = try await run(f.facade.fetchPriceOperation(.xor))
        XCTAssertNil(result); truth(f.prices.requests.isEmpty)
    }
    func testPriceUsesTokenIdAndConvertsPercentageToFraction() async throws {
        let f = try FacadeFixture(); f.prices.values = [.init(price: "2.125", usdDayChange: -12.5)]
        let result = try await run(f.facade.fetchPriceOperation(.xor, tokenId: "sora"))
        equal(result?.lastValue, Decimal(string: "2.125")); equal(result?.change, Decimal(string: "-0.125"))
        equal(f.prices.requests, [["sora"]])
    }
    func testPriceFailureDoesNotBecomeAZeroPrice() async throws {
        let f = try FacadeFixture(); f.prices.failure = FacadeFailure.offline
        await expectFailure { try await run(f.facade.fetchPriceOperation(.xor, tokenId: "sora")) }
    }
    func testMissingPriceDoesNotBecomeAZeroPrice() async throws {
        let f = try FacadeFixture(); f.prices.values = []
        await expectFailure { try await run(f.facade.fetchPriceOperation(.xor, tokenId: "sora")) }
    }
    func testMalformedPriceDoesNotPartiallyParse() async throws {
        let f = try FacadeFixture(); f.prices.values = [.init(price: "2trailing", usdDayChange: 0)]
        await expectFailure { try await run(f.facade.fetchPriceOperation(.xor, tokenId: "sora")) }
    }
    func testNegativePriceIsRejected() async throws {
        let f = try FacadeFixture(); f.prices.values = [.init(price: "-1", usdDayChange: 0)]
        await expectFailure { try await run(f.facade.fetchPriceOperation(.xor, tokenId: "sora")) }
    }
    /// The saved swap holds each amount in the units of its own asset, as the
    /// node factory signs it: 2 decimals for the source, 4 for the destination.
    func testSwapHistoryIsSavedWithTheDecimalsOfEachOfItsAssets() async throws {
        let source = "0x" + String(repeating: "0a", count: 32), destination = "0x" + String(repeating: "0b", count: 32)
        func asset(_ id: String, _ precision: Int16) -> WalletAsset { WalletAsset(identifier: id, name: LocalizableResource { _ in id }, symbol: id, precision: precision) }
        let f = try FacadeFixture(walletAssets: [asset(WalletAssetId.xor.rawValue, 18), asset(source, 2), asset(destination, 4)])
        f.node.transferClosure = { _ in .init(targetOperation: ClosureOperation { Data(repeating: 9, count: 32) }) }
        let info = TransferInfo(source: "", destination: destination, amount: AmountDecimal(string: "10.01")!, asset: source, details: "", fees: [], context: [
            TransactionContextKeys.transactionType: TransactionType.swap.rawValue, TransactionContextKeys.estimatedAmount: "2.5",
            TransactionContextKeys.marketType: LiquiditySourceType.smart.rawValue, TransactionContextKeys.slippage: "0.5",
            TransactionContextKeys.desire: SwapVariant.desiredOutput.rawValue, TransactionContextKeys.minMaxValue: "10.07",
            TransactionContextKeys.sourcePrecision: "2", TransactionContextKeys.destinationPrecision: "4",
            TransactionContextKeys.dex: "0"])
        equal(try await run(f.facade.transferOperation(info)), Data(repeating: 9, count: 32))
        var saved = [TransactionHistoryItem]()
        for _ in 0..<150 where saved.isEmpty { saved = try await rows(f); if saved.isEmpty { try await Task.sleep(nanoseconds: 20_000_000) } }
        let call = try JSONDecoder.scaleCompatible(snakeCase: true).decode(RuntimeCall<SwapCall>.self, from: XCTUnwrap(saved.first?.call)).args
        equal(call.inputAssetId.value, source); equal(call.outputAssetId.value, destination)
        equal(call.amount[.desiredOutput]?.desired, 25000); equal(call.amount[.desiredOutput]?.slip, 1007)
    }
    func testLegacyOrdinaryTransferDoesNotReachNodeOrWriteHistory() async throws {
        let f = try FacadeFixture(); var called = false
        f.node.transferClosure = { _ in called = true; return .init(targetOperation: ClosureOperation { Data() }) }
        await expectFailure { try await run(f.facade.transferOperation(f.transfer())) }
        falsehood(called); truth(try await rows(f).isEmpty)
    }
    func testPreparedTransferPersistsBeforeTransportAndReturnsExactHash() async throws {
        let f = try FacadeFixture(); let prepared = try f.prepared()
        var validationCalls = 0
        f.node.submitPreparedTransferClosure = { [self] _, _, validate in
            let pending = try await rows(f); equal(pending.count, 1)
            equal(pending.first?.txHash, prepared.transactionHash)
            try validate(); return Data(repeating: 8, count: 32)
        }
        let hash = try await f.facade.submitPreparedTransfer(prepared, info: f.transfer(), preTransportValidation: { validationCalls += 1 })
        equal(hash, Data(repeating: 8, count: 32)); equal(validationCalls, 1)
        equal(try await rows(f).count, 1)
    }
    func testMissingOrContradictoryTransferCallsAreDiscardedBeforeHistoryAndTransport() async throws {
        let f = try FacadeFixture()
        var reached = false
        f.node.submitPreparedTransferClosure = { _, _, _ in reached = true; return Data() }
        let rejected = try [
            f.prepared(includeCall: false), f.prepared(asset: f.xor), f.prepared(units: 1),
            f.prepared(receiver: String(repeating: "44", count: 32))
        ]
        for prepared in rejected {
            await expectFailure { try await f.facade.submitPreparedTransfer(prepared, info: f.transfer(), preTransportValidation: {}) }
            falsehood(reached)
            truth(try await rows(f).isEmpty)
            XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
        }
    }
    func testPreparedTransferRejectsDisagreementBetweenReviewedPreparedAndRawFees() async throws {
        let f = try FacadeFixture()
        var reached = false
        f.node.submitPreparedTransferClosure = { _, _, _ in reached = true; return Data() }
        let rejected = try [f.prepared(rawFee: "7"), f.prepared(fee: 2, rawFee: "2000000000000000000")]
        for prepared in rejected {
            do {
                _ = try await f.facade.submitPreparedTransfer(prepared, info: f.transfer(), preTransportValidation: {})
                XCTFail("Expected a fee mismatch")
            } catch WalletNetworkOperationFactoryError.invalidFee {}
            falsehood(reached)
            truth(try await rows(f).isEmpty)
            XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
        }
    }
    func testPreparedTransferRequiresTheAssetInTheFacadeSnapshot() async throws {
        let xor = WalletAsset(identifier: WalletAssetId.xor.rawValue, name: LocalizableResource { _ in "XOR" }, symbol: "XOR", precision: 18)
        let f = try FacadeFixture(walletAssets: [xor])
        let prepared = try f.prepared()
        var reached = false
        f.node.submitPreparedTransferClosure = { _, _, _ in reached = true; return Data() }
        await expectFailure { try await f.facade.submitPreparedTransfer(prepared, info: f.transfer(), preTransportValidation: {}) }
        falsehood(reached)
        truth(try await rows(f).isEmpty)
        XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testPreparedTransferPersistsTheSignedTokenUnitsAndRawXorFee() async throws {
        let token = "0x0003b1dbee890acfb1b3bc12d1bb3b4295f52755423f84d1751b2545cebf000b"
        let f = try FacadeFixture(walletAssets: [
            WalletAsset(identifier: WalletAssetId.xor.rawValue, name: LocalizableResource { _ in "XOR" }, symbol: "XOR", precision: 18),
            WalletAsset(identifier: token, name: LocalizableResource { _ in "Token" }, symbol: "T", precision: 6)
        ])
        let info = f.transfer(asset: token, precision: 6, amount: Decimal(string: "1.25")!)
        let prepared = try f.prepared(asset: token, units: 1_250_000)
        f.node.submitPreparedTransferClosure = { _, _, validate in try validate(); return Data(repeating: 8, count: 32) }
        _ = try await f.facade.submitPreparedTransfer(prepared, info: info, preTransportValidation: {})
        let saved = try await rows(f)
        equal(saved.count, 1)
        let row = try XCTUnwrap(saved.first)
        let call = try JSONDecoder.scaleCompatible().decode(RuntimeCall<SoraTransferCall>.self, from: row.call)
        equal(call.args.assetId.value, token)
        equal(call.args.amount, 1_250_000)
        equal(call.args.receiver.toHex(), info.destination)
        equal(row.fee, prepared.rawFee)
    }
    func testDefinitivePreTransportFailureRemovesPendingHistory() async throws {
        let f = try FacadeFixture(); f.node.submitPreparedTransferClosure = { _, _, _ in throw PreparedExtrinsicTransportError.failedBeforeTransport(FacadeFailure.offline) }
        await expectFailure { try await f.facade.submitPreparedTransfer(f.prepared(), info: f.transfer(), preTransportValidation: {}) }
        truth(try await rows(f).isEmpty)
    }
    func testAmbiguousTransportFailureRetainsPendingHistory() async throws {
        let f = try FacadeFixture(); f.node.submitPreparedTransferClosure = { _, _, _ in throw PreparedExtrinsicTransportError.submissionUnknown(FacadeFailure.offline) }
        await expectFailure { try await f.facade.submitPreparedTransfer(f.prepared(), info: f.transfer(), preTransportValidation: {}) }
        equal(try await rows(f).count, 1)
    }
    func testUnclassifiedTransportFailureIsWrappedWithExactLocalHash() async throws {
        let f = try FacadeFixture(); let prepared = try f.prepared()
        f.node.submitPreparedTransferClosure = { _, _, _ in throw FacadeFailure.offline }
        do { _ = try await f.facade.submitPreparedTransfer(prepared, info: f.transfer(), preTransportValidation: {}); XCTFail("Expected ambiguous failure") }
        catch let error as PreparedExtrinsicTransportError {
            guard case let .submissionUnknown(underlying) = error else { return XCTFail("Unexpected definitive failure") }
            equal(try (underlying as? Sora2SubmissionUnknownContext).map { try Data(hexStringSSF: $0.transactionHash) }, try Data(hexStringSSF: prepared.transactionHash))
        }
        equal(try await rows(f).count, 1)
    }
    func testInvalidPreparedHashIsDiscardedBeforeNodeOrHistory() async throws {
        let f = try FacadeFixture(); let prepared = try f.prepared(hash: "invalid")
        var reached = false; f.node.submitPreparedTransferClosure = { _, _, _ in reached = true; return Data() }
        await expectFailure { try await f.facade.submitPreparedTransfer(prepared, info: f.transfer(), preTransportValidation: {}) }
        falsehood(reached); truth(try await rows(f).isEmpty)
        XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testFeeEstimationDelegatesExactTransferAndError() async throws {
        let f = try FacadeFixture(); let info = f.transfer()
        f.node.transferFeeClosure = { value in self.equal(value.destination, info.destination); return Decimal(string: "0.003")! }
        equal(try await f.facade.estimateTransferFee(for: info), Decimal(string: "0.003"))
        f.node.transferFeeClosure = { _ in throw FacadeFailure.offline }
        await expectFailure { try await f.facade.estimateTransferFee(for: info) }
    }
    func testLiquidityFeeDelegatesExactTransfer() async throws {
        let f = try FacadeFixture(); f.node.liquidityFeeClosure = { value in self.equal(value.asset, WalletAssetId.val.rawValue); return 2 }
        equal(try await f.facade.estimateLiquidityFee(for: f.transfer()), 2)
    }
    func testTransferPreparationForwardsPreSigningValidation() async throws {
        let f = try FacadeFixture(); let prepared = try f.prepared(); var checked = 0
        f.node.prepareTransferClosure = { _, validate in try validate(); return prepared }
        let result = try await f.facade.prepareTransferSubmission(for: f.transfer(), preSigningValidation: { checked += 1 })
        truth(result === prepared); equal(checked, 1)
    }
    func testTransferPreparationPreservesValidationFailure() async throws {
        let f = try FacadeFixture(); f.node.prepareTransferClosure = { _, validate in try validate(); return try f.prepared() }
        await expectFailure { try await f.facade.prepareTransferSubmission(for: f.transfer(), preSigningValidation: { throw FacadeFailure.offline }) }
    }
    func testLiquidityPreparationForwardsPreSigningValidation() async throws {
        let f = try FacadeFixture(); let prepared = try f.preparedLiquidity(); var checked = 0
        f.node.prepareLiquidityClosure = { _, validate in try validate(); return prepared }
        let result = try await f.facade.prepareLiquiditySubmission(for: f.liquidity(), preSigningValidation: { checked += 1 })
        truth(result === prepared); equal(checked, 1)
    }
    func testPreparedLiquidityPersistsExactCallAndFeeBeforeTransport() async throws {
        let f = try FacadeFixture(); let prepared = try f.preparedLiquidity(); var checked = 0
        f.node.submitPreparedLiquidityClosure = { [self] _, _, validate in
            let allRows = try await rows(f)
            let pending = try XCTUnwrap(allRows.first)
            equal(pending.fee, "17"); equal(pending.callPath.moduleName, CallCodingPath.depositLiquidity.moduleName); equal(pending.callPath.callName, CallCodingPath.depositLiquidity.callName)
            let call = try JSONDecoder.scaleCompatible().decode(RuntimeCall<JSON>.self, from: pending.call)
            equal(call.args.dictValue?["amount"], .stringValue("123"))
            try validate(); return Data(repeating: 7, count: 32)
        }
        let result = try await f.facade.submitPreparedLiquidity(prepared, info: f.liquidity(), preTransportValidation: { checked += 1 })
        equal(result, Data(repeating: 7, count: 32)); equal(checked, 1); equal(try await rows(f).count, 1)
    }
    func testDefinitiveLiquidityFailureRemovesPendingHistory() async throws {
        let f = try FacadeFixture(); f.node.submitPreparedLiquidityClosure = { _, _, _ in throw PreparedExtrinsicTransportError.failedBeforeTransport(FacadeFailure.offline) }
        await expectFailure { try await f.facade.submitPreparedLiquidity(f.preparedLiquidity(), info: f.liquidity(), preTransportValidation: {}) }
        truth(try await rows(f).isEmpty)
    }
    func testAmbiguousLiquidityFailureKeepsPendingHistory() async throws {
        let f = try FacadeFixture(); f.node.submitPreparedLiquidityClosure = { _, _, _ in throw PreparedExtrinsicTransportError.submissionUnknown(FacadeFailure.offline) }
        await expectFailure { try await f.facade.submitPreparedLiquidity(f.preparedLiquidity(), info: f.liquidity(), preTransportValidation: {}) }
        equal(try await rows(f).count, 1)
    }
    func testUnknownLiquidityFailureRetainsExactLocalHash() async throws {
        let f = try FacadeFixture(); let prepared = try f.preparedLiquidity()
        f.node.submitPreparedLiquidityClosure = { _, _, _ in throw FacadeFailure.offline }
        do { _ = try await f.facade.submitPreparedLiquidity(prepared, info: f.liquidity(), preTransportValidation: {}); XCTFail("Expected failure") }
        catch let error as PreparedExtrinsicTransportError {
            guard case let .submissionUnknown(underlying) = error else { return XCTFail("Expected unknown submission") }
            equal(try (underlying as? Sora2SubmissionUnknownContext).map { try Data(hexStringSSF: $0.transactionHash) }, try Data(hexStringSSF: prepared.transactionHash))
        }
        equal(try await rows(f).count, 1)
    }
    func testLiquidityWithoutExactCallIsDiscardedBeforeNode() async throws {
        let f = try FacadeFixture(); let prepared = try f.preparedLiquidity(includeCall: false); var reached = false
        f.node.submitPreparedLiquidityClosure = { _, _, _ in reached = true; return Data() }
        await expectFailure { try await f.facade.submitPreparedLiquidity(prepared, info: f.liquidity(), preTransportValidation: {}) }
        falsehood(reached); truth(try await rows(f).isEmpty)
        XCTAssertThrowsError(try prepared.preparedExtrinsic.consumeForTransport())
    }
    func testLiquidityRejectsMismatchedCallBeforeTransport() async throws {
        let f = try FacadeFixture(); let prepared = try f.preparedLiquidity(callName: "withdraw_liquidity"); var reached = false
        f.node.submitPreparedLiquidityClosure = { _, _, _ in reached = true; return Data() }
        await expectFailure { try await f.facade.submitPreparedLiquidity(prepared, info: f.liquidity(), preTransportValidation: {}) }
        falsehood(reached); truth(try await rows(f).isEmpty)
    }
    func testPoolDetailsUsesProportionalReservesAndRealStorageKeys() async throws {
        let f = try FacadeFixture(); try f.pool()
        let result = try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val)
        equal(result.yourPoolShare, 25); equal(result.baseAssetPooledByAccount, 50)
        equal(result.targetAssetPooledByAccount, 100); equal(result.accountPoolBalance, 5)
        equal(result.totalIssuances, 20); truth(result.farms.isEmpty)
        equal(f.farms.reads.count, 1)
    }
    func testPoolDetailsUsesEachAssetPrecision() async throws {
        let f = try FacadeFixture(); f.assets.items[1].precision = 6
        try f.pool(targetRaw: 400_000_000)
        let result = try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val)
        equal(result.targetAssetPooledTotal, 400); equal(result.targetAssetPooledByAccount, 100)
    }
    func testZeroIssuanceProducesZeroSharesWithoutNaN() async throws {
        let f = try FacadeFixture(); try f.pool(issuance: 0)
        let result = try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val)
        equal(result.yourPoolShare, 0); equal(result.baseAssetPooledByAccount, 0)
        equal(result.targetAssetPooledByAccount, 0)
    }
    func testPoolBalanceReadFailureIsNotShownAsZeroHolding() async throws {
        let f = try FacadeFixture(); try f.pool(); f.engine.failures.insert(try f.providerKey())
        await expectFailure { try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val) }
    }
    func testPoolFarmingFailurePropagates() async throws {
        let f = try FacadeFixture(); try f.pool(); f.farms.failure = FacadeFailure.offline
        await expectFailure { try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val) }
    }
    func testPoolReservesFailurePropagates() async throws {
        let f = try FacadeFixture(); try f.pool(); f.engine.failures.insert(try f.reservesKey())
        await expectFailure { try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val) }
    }
    func testPoolIssuanceFailurePropagates() async throws {
        let f = try FacadeFixture(); try f.pool(); f.engine.failures.insert(try f.issuanceKey())
        await expectFailure { try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val) }
    }
    func testMissingPoolPropertiesCannotQueryEmptyStorageKey() async throws {
        let f = try FacadeFixture(); try f.pool(); f.engine.values[try f.propertiesKey()] = nil
        await expectFailure { try await f.facade.getPoolDetails(baseAsset: f.xor, targetAsset: f.val) }
        falsehood(f.engine.queries.contains([]))
    }
    func testAccountPoolListReadFailurePropagatesInsteadOfEmptyPortfolio() async throws {
        let f = try FacadeFixture(); f.engine.failAll = true
        await expectFailure { try await run(f.facade.getAccountPoolsDetails(baseAssetIds: f.bases)) }
    }
    func testEmptyAccountPoolListReturnsEmptyPortfolio() async throws {
        let f = try FacadeFixture()
        truth(try await run(f.facade.getAccountPoolsDetails(baseAssetIds: f.bases)).isEmpty)
    }
    func testAccountPoolListLoadsEveryPairAndSortsByBase() async throws {
        let f = try FacadeFixture(); try f.pool()
        let key = try StorageKeyFactory().accountPoolsKeyForId(f.publicKey, baseAssetId: Data(hexStringSSF: f.xor)).toHex(includePrefix: true)
        f.engine.values[key] = "0x04" + String(f.val.dropFirst(2))
        let result = try await run(f.facade.getAccountPoolsDetails(baseAssetIds: f.bases))
        equal(result.map(\.targetAsset), [f.val]); equal(result.map(\.baseAsset), [f.xor])
    }
    func testAccountPoolListReadsEachRequestedBaseWithItsOwnShareAndAmounts() async throws {
        let f = try FacadeFixture(); f.assets.add(f.kusd, "KUSD"); f.assets.add(f.vxor, "VXOR"); f.assets.items[1].precision = 6
        try f.pool(); try f.pool(base: f.kusd, account: 0x61, provider: 30, issuance: 40, baseRaw: 80, targetRaw: 4_000_000); try f.pool(base: f.vxor, target: f.kusd, account: 0x62, provider: 1, issuance: 10)
        try f.list([f.val], base: f.xor); try f.list([f.val], base: f.kusd); try f.list([f.kusd], base: f.vxor)
        let result = try await run(f.facade.getAccountPoolsDetails(baseAssetIds: [f.xor, f.xstusd, f.kusd, f.vxor]))
        equal(result.map(\.baseAsset), [f.xor, f.kusd, f.vxor]); equal(result.map(\.targetAsset), [f.val, f.val, f.kusd]); equal(result.map(\.yourPoolShare), [25, 75, 10])
        guard result.count == 3 else { return }
        equal(result[1].accountPoolBalance, 30); equal(result[1].baseAssetPooledByAccount, 60); equal(result[1].targetAssetPooledByAccount, 3); equal(result[1].baseAssetReserves, 80); equal(result[1].targetAssetReserves, 4)
        equal(result[2].baseAssetPooledByAccount, 20); equal(result[2].targetAssetPooledByAccount, 40)
        equal(try await run(f.facade.getAccountPoolsDetails(baseAssetIds: f.bases)).map(\.baseAsset), [f.xor])
    }
    func testFailedReadOfOneBaseFailsTheListInsteadOfShorteningIt() async throws {
        let f = try FacadeFixture(); try f.pool(); try f.list([f.val], base: f.xor); f.engine.failures.insert(try f.listKey(f.kusd))
        await expectFailure { try await run(f.facade.getAccountPoolsDetails(baseAssetIds: [f.xor, f.kusd])) }
    }
    func testReadFailsInsteadOfDroppingPoolsWhileTheAssetListIsEmpty() async throws {
        let f = try FacadeFixture(); f.assets.items = []; try f.list([f.val], base: f.kusd)
        await expectFailure { try await run(f.facade.getAccountPoolsDetails(baseAssetIds: [f.xor, f.kusd])) }
    }
    func testUnlistedTokenDoesNotTakeTheOtherPoolsOffTheListOnAnyDEX() async throws {
        let f = try FacadeFixture(), unlisted = "0x" + String(repeating: "77", count: 32), all = [f.xor, f.xstusd, f.kusd, f.vxor]
        f.assets.add(f.xstusd, "XSTUSD"); f.assets.add(f.kusd, "KUSD"); f.assets.add(f.vxor, "VXOR")
        for (index, base) in all.enumerated() { try f.pool(base: base, account: 0x61 + UInt8(index), provider: 5, issuance: 20) }
        for base in all {
            for other in all { try f.list(other == base ? [unlisted, f.val] : [f.val], base: other) }
            equal(try await run(f.facade.getAccountPoolsDetails(baseAssetIds: all)).map { [$0.baseAsset, $0.targetAsset] }, all.map { [$0, f.val] })
        }
        // Nothing but a pool that cannot be shown.
        for base in all { try f.list(base == f.xor ? [unlisted] : [], base: base) }
        truth(try await run(f.facade.getAccountPoolsDetails(baseAssetIds: all)).isEmpty)
    }
    func testPoolsOfADEXWithAnUnlistedBaseAreLeftOut() async throws {
        let f = try FacadeFixture(); try f.pool(); try f.list([f.val], base: f.xor); try f.list([f.val], base: f.vxor)
        equal(try await run(f.facade.getAccountPoolsDetails(baseAssetIds: [f.xor, f.vxor])).map(\.baseAsset), [f.xor])
    }
    func testReadOfAListedPoolStillFailsBesideAnUnlistedOne() async throws {
        let f = try FacadeFixture(); try f.list([f.val, "0x" + String(repeating: "77", count: 32)], base: f.xor)
        await expectFailure { try await run(f.facade.getAccountPoolsDetails(baseAssetIds: f.bases)) }
    }
    private func historyData(_ id: String, asset: String = WalletAssetId.xor.rawValue) -> AssetTransactionData {
        AssetTransactionData(transactionId: id, status: .commited, assetId: asset, peerId: "peer", peerFirstName: nil, peerLastName: nil, peerName: nil, details: "", amount: AmountDecimal(value: 1), fees: [], timestamp: 100, type: TransactionType.incoming.rawValue, reason: nil, context: nil)
    }
    private func completed<T>(_ value: T) -> BaseOperation<T> { let operation = BaseOperation<T>(); operation.result = .success(value); return operation }
    private func historyRemote(_ items: [WalletRemoteHistoryItemProtocol], cursor: Int? = 2, complete: Bool = false) -> BaseOperation<WalletRemoteHistoryData> {
        completed(WalletRemoteHistoryData(historyItems: items, context: TransactionHistoryContext(cursor: cursor, isComplete: complete)))
    }
    func testCompleteHistoryPageAvoidsSchedulingAnyReadOrMutation() async throws {
        let f = try FacadeFixture()
        let wrapper = f.facade.fetchTransactionHistoryOperation(WalletHistoryRequest(), pagination: Pagination(count: 10, context: [TransactionHistoryContext.isComplete: "true"]))
        XCTAssertEqual(wrapper.allOperations.count, 1)
        let page = try XCTUnwrap(try XCTUnwrap(wrapper.targetOperation.result).get())
        XCTAssertTrue(page.transactions.isEmpty); XCTAssertNil(page.context)
        truth(try await rows(f).isEmpty)
    }
    func testFirstHistoryPageAddsLocalAndPendingReadsBeforeMapping() throws {
        let f = try FacadeFixture()
        let first = f.facade.fetchTransactionHistoryOperation(WalletHistoryRequest(), pagination: Pagination(count: 10))
        let continuation = f.facade.fetchTransactionHistoryOperation(WalletHistoryRequest(), pagination: Pagination(count: 10, context: [TransactionHistoryContext.cursor: "2"]))
        XCTAssertEqual(first.allOperations.count, continuation.allOperations.count + 3)
        XCTAssertEqual(first.targetOperation.dependencies.count, first.allOperations.count - 1)
        XCTAssertEqual(continuation.targetOperation.dependencies.count, continuation.allOperations.count - 1)
        XCTAssertTrue(first.allOperations.allSatisfy { !$0.isExecuting && !$0.isFinished })
    }
    func testHistoryMergeConvertsRemoteRowsAndDiscardsUnprojectableRows() async throws {
        let f = try FacadeFixture(), expected = historyData("remote")
        let remote = historyRemote([FacadeRemoteHistory(id: "remote", transaction: expected), FacadeRemoteHistory(id: "unprojectable", transaction: nil)])
        let operation = f.facade.createHistoryMergeOperation(dependingOn: remote, localOperation: nil, pendingOperation: nil, feeAsset: f.facade.accountSettings.assets[0], address: f.address)
        let result = try await run(CompoundOperationWrapper(targetOperation: operation))
        equal(result.historyItems, [expected]); truth(result.identifiersToRemove.isEmpty)
    }
    func testHistoryMergeWithoutSourcesProducesAnEmptyPage() async throws {
        let f = try FacadeFixture()
        let operation = f.facade.createHistoryMergeOperation(dependingOn: nil, localOperation: nil, pendingOperation: nil, feeAsset: f.facade.accountSettings.assets[0], address: f.address)
        let result = try await run(CompoundOperationWrapper(targetOperation: operation))
        truth(result.historyItems.isEmpty); truth(result.identifiersToRemove.isEmpty)
    }
    func testHistoryMergeExcludesLocalRowsBelongingToOtherAccounts() async throws {
        let f = try FacadeFixture()
        let local = TransactionHistoryItem(sender: "other", receiver: "also-other", status: .pending, txHash: "0x1234", timestamp: 100, fee: "0", blockNumber: 1, txIndex: 0, callPath: CallCodingPath(moduleName: "System", callName: "remark"), call: Data())
        let operation = f.facade.createHistoryMergeOperation(dependingOn: historyRemote([]), localOperation: completed([local]), pendingOperation: completed([]), feeAsset: f.facade.accountSettings.assets[0], address: f.address)
        let result = try await run(CompoundOperationWrapper(targetOperation: operation)); truth(result.historyItems.isEmpty)
    }
    func testHistoryMergeIncludesIncomingAndOutgoingLocalRowsThroughTheMergeManager() async throws {
        let f = try FacadeFixture()
        let path = CallCodingPath(moduleName: "System", callName: "remark")
        let outgoing = TransactionHistoryItem(sender: f.address, receiver: "peer", status: .pending, txHash: "0x1111", timestamp: 101, fee: "0", blockNumber: 1, txIndex: 0, callPath: path, call: Data())
        let incoming = TransactionHistoryItem(sender: "peer", receiver: f.address, status: .pending, txHash: "0x2222", timestamp: 100, fee: "0", blockNumber: 1, txIndex: 1, callPath: path, call: Data())
        let operation = f.facade.createHistoryMergeOperation(dependingOn: historyRemote([]), localOperation: completed([incoming, outgoing]), pendingOperation: nil, feeAsset: f.facade.accountSettings.assets[0], address: f.address)
        let result = try await run(CompoundOperationWrapper(targetOperation: operation))
        equal(Set(result.historyItems.map(\.transactionId)), ["0x1111", "0x2222"])
        truth(result.historyItems.allSatisfy { $0.status == .pending })
    }
    func testHistoryMergePropagatesRemoteAndLocalReadErrors() async throws {
        let f = try FacadeFixture()
        let remote = BaseOperation<WalletRemoteHistoryData>(); remote.result = .failure(FacadeFailure.offline)
        await expectFailure { try await run(.init(targetOperation: f.facade.createHistoryMergeOperation(dependingOn: remote, localOperation: nil, pendingOperation: nil, feeAsset: f.facade.accountSettings.assets[0], address: f.address))) }
        let local = BaseOperation<[TransactionHistoryItem]>(); local.result = .failure(FacadeFailure.offline)
        await expectFailure { try await run(.init(targetOperation: f.facade.createHistoryMergeOperation(dependingOn: nil, localOperation: local, pendingOperation: nil, feeAsset: f.facade.accountSettings.assets[0], address: f.address))) }
    }
    func testHistoryMappingFiltersUnknownAssetsAndPreservesTheContinuation() async throws {
        let f = try FacadeFixture(), visible = historyData("known"), hidden = historyData("unknown", asset: "unknown")
        let merge = completed(TransactionHistoryMergeResult(historyItems: [hidden, visible], identifiersToRemove: []))
        let result = try await run(.init(targetOperation: f.facade.createHistoryMapOperation(dependingOn: merge, remoteOperation: historyRemote([], cursor: 7))))
        equal(result?.transactions, [visible]); equal(result?.context?[TransactionHistoryContext.cursor], "7"); equal(result?.context?[TransactionHistoryContext.isComplete], "false")
    }
    func testHistoryMappingClosesCompletedPagesAndDefaultsAMissingCursor() async throws {
        let f = try FacadeFixture(), merge = completed(TransactionHistoryMergeResult(historyItems: [], identifiersToRemove: []))
        let complete = try await run(.init(targetOperation: f.facade.createHistoryMapOperation(dependingOn: merge, remoteOperation: historyRemote([], complete: true))))
        XCTAssertNil(complete?.context)
        let partial = try await run(.init(targetOperation: f.facade.createHistoryMapOperation(dependingOn: merge, remoteOperation: historyRemote([], cursor: nil))))
        equal(partial?.context?[TransactionHistoryContext.cursor], "1")
    }
    private func decodePools(_ bytes: Data) throws -> [String]? {
        try JSONDecoder().decode(JSONScaleDecodable<AccountPools>.self, from: JSONEncoder().encode(bytes.toHex(includePrefix: true))).underlyingValue?.assetIds
    }
    func testPoolListDecoderSupportsCompactCountsLargerThan63() throws {
        let assets = (0..<64).map { Data(repeating: UInt8($0), count: 32) }
        let data = assets.reduce(into: Data([0x01, 0x01])) { $0.append($1) }
        equal(try decodePools(data), assets.map { $0.toHex(includePrefix: true) })
    }
    func testPoolListDecoderRejectsMissingDeclaredRows() {
        XCTAssertThrowsError(try decodePools(Data([0x08]) + Data(repeating: 1, count: 32)))
    }
    func testPoolListDecoderRejectsUndeclaredRows() {
        XCTAssertThrowsError(try decodePools(Data([0x00]) + Data(repeating: 1, count: 32)))
    }
    func testPoolListDecoderRejectsTrailingPartialAssetBytes() {
        XCTAssertThrowsError(try decodePools(Data([0x04]) + Data(repeating: 1, count: 33)))
    }
    func testPoolListDecoderAcceptsCanonicalEmptyVector() throws {
        equal(try decodePools(Data([0x00])), [])
    }
    func testPoolListDecoderRejectsOversizedCountWithoutAllocatingRows() {
        XCTAssertThrowsError(try decodePools(Data([0x03, 0xff, 0xff, 0xff, 0xff])))
    }

}

private enum FacadeFailure: Swift.Error { case offline }
private final class FacadeFixture {
    let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue
    let xstusd = WalletAssetId.xstusd.rawValue, kusd = WalletAssetId.kusd.rawValue, vxor = "0x006a271832f44c93bd8692584d85415f0f3dccef9748fecd129442c8edcb4361"
    var bases: [String] { [xor, xstusd] }
    let publicKey = Data(repeating: 0x42, count: 32)
    let reserveAccount = Data(repeating: 0x51, count: 32)
    let node = WalletNetworkOperationFactoryProtocolMock(), prices = FacadePrices(), contacts = FacadeContacts()
    let accounts = InMemoryDataProviderRepository<AccountItem>()
    let transactions = InMemoryDataProviderRepository<TransactionHistoryItem>()
    let chain = InMemoryDataProviderRepository<ChainStorageItem>()
    let assets = FacadeAssets(), farms = FacadeFarms(), engine = FacadeEngine()
    let address: String
    var facade: WalletNetworkFacade!
    init(walletAssets: [WalletAsset]? = nil) throws {
        address = try SS58AddressFactory().addressFromAccountId(data: publicKey, type: SoraPassport.Chain.sora.addressType())
        facade = WalletNetworkFacade(accountSettings: WalletAccountSettings(accountId: publicKey.toHex(), assets: walletAssets ?? [
            WalletAsset(identifier: WalletAssetId.xor.rawValue, name: LocalizableResource { _ in "XOR" }, symbol: "XOR", precision: 18),
            WalletAsset(identifier: WalletAssetId.val.rawValue, name: LocalizableResource { _ in "VAL" }, symbol: "VAL", precision: 18)
        ]),
          nodeOperationFactory: node, coingeckoOperationFactory: prices,
          polkaswapNetworkOperationFactory: PolkaswapNetworkOperationFactory(engine: engine),
          chainStorage: AnyDataProviderRepository(chain), localStorageIdFactory: try ChainStorageIdFactory(chain: .sora),
          txStorage: AnyDataProviderRepository(transactions), contactsOperationFactory: contacts,
          accountsRepository: AnyDataProviderRepository(accounts), address: address, networkType: SoraPassport.Chain.sora.addressType(),
          assetManager: assets, totalPriceAssetId: nil, runtimeService: FacadeRuntime(),
          requestFactory: StorageRequestFactory(remoteFactory: StorageKeyFactory(), operationManager: OperationManager()),
          engine: engine, demeterFarmingService: farms)
    }
    func account(_ value: UInt8, name: String = "Fixture",
                 network: SNAddressType = SoraPassport.Chain.sora.addressType()) throws -> AccountItem {
        let key = Data(repeating: value, count: 32)
        return AccountItem(address: try SS58AddressFactory().addressFromAccountId(data: key, type: network),
                           cryptoType: .sr25519, networkType: network, username: name, publicKeyData: key,
                           settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: false)
    }
    func contact(_ value: UInt8, name: String? = nil) throws -> ContactItem {
        ContactItem(peerAddress: try account(value).address, peerName: name, targetAddress: address, updatedAt: 0)
    }
    func transfer(asset: String? = nil, precision: Int16 = 18, amount: Decimal = 1) -> TransferInfo {
        let fee = Fee(value: AmountDecimal(value: 1),
                      feeDescription: FeeDescription(identifier: xor, assetId: xor, type: "fee", parameters: []))
        return TransferInfo(source: publicKey.toHex(), destination: String(repeating: "43", count: 32),
                     amount: AmountDecimal(value: amount), asset: asset ?? val, details: "", fees: [fee],
                     context: [TransactionContextKeys.transactionType: TransactionType.outgoing.rawValue,
                               TransactionContextKeys.sourcePrecision: String(precision)])
    }
    func prepared(hash: String? = nil, includeCall: Bool = true, asset: String? = nil,
                  units: BigUInt = BigUInt(10).power(18), receiver: String? = nil,
                  fee: Decimal = 1, rawFee: String = "1000000000000000000") throws -> PreparedSora2TransferSubmission {
        let bytes = Data([1, 2, 3, 4])
        let call = try SubstrateCallFactory().transfer(to: receiver ?? transfer().destination, asset: asset ?? val, amount: units)
        let encoded = try JSONEncoder.scaleCompatible().encode(SoraPassport.EncodingContainer(value: call))
        let json = try JSONDecoder.scaleCompatible(snakeCase: false).decode(SoraPassport.JsonContainer.self, from: encoded).value
        let payload = PreparedExtrinsicSubmission(data: bytes, hash: try hash ?? bytes.blake2b32().toHex(includePrefix: true),
                                                  call: includeCall ? json : nil)
        return PreparedSora2TransferSubmission(fee: fee, rawFee: rawFee, preparedExtrinsic: payload)
    }
    func liquidity() -> TransferInfo {
        TransferInfo(source: xor, destination: val, amount: AmountDecimal(value: 1), asset: xor, details: "", fees: [], context: [TransactionContextKeys.transactionType: TransactionType.liquidityAdd.rawValue])
    }
    func preparedLiquidity(includeCall: Bool = true, callName: String = "deposit_liquidity") throws -> PreparedLiquiditySubmission {
        let bytes = Data([5, 6, 7, 8])
        let call = RuntimeCall<JSON>(moduleName: CallCodingPath.depositLiquidity.moduleName, callName: callName, args: .dictionaryValue(["amount": .stringValue("123")]))
        let json = try JSONDecoder.scaleCompatible(snakeCase: false).decode(SoraPassport.JsonContainer.self, from: JSONEncoder.scaleCompatible().encode(SoraPassport.EncodingContainer(value: call))).value
        return PreparedLiquiditySubmission(fee: Decimal(string: "0.000000000000000017")!, rawFee: "17", preparedExtrinsic: PreparedExtrinsicSubmission(data: bytes, hash: try bytes.blake2b32().toHex(includePrefix: true), call: includeCall ? json : nil))
    }
    func propertiesKey() throws -> String { try StorageKeyFactory().poolPropertiesKey(baseAssetId: Data(hexStringSSF: xor), targetAssetId: Data(hexStringSSF: val)).toHex(includePrefix: true) }
    func providerKey() throws -> String { try StorageKeyFactory().poolProvidersKey(reservesAccountId: reserveAccount, accountId: publicKey).toHex(includePrefix: true) }
    func issuanceKey() throws -> String { try StorageKeyFactory().accountPoolTotalIssuancesKeyForId(reserveAccount).toHex(includePrefix: true) }
    func reservesKey() throws -> String { try StorageKeyFactory().poolReservesKey(baseAssetId: Data(hexStringSSF: xor), targetAssetId: Data(hexStringSSF: val)).toHex(includePrefix: true) }
    func pool(issuance: BigUInt = 20, targetRaw: BigUInt? = nil) throws {
        let unit = BigUInt(10).power(18)
        engine.values[try propertiesKey()] = (reserveAccount + Data(repeating: 0x52, count: 32)).toHex(includePrefix: true)
        engine.values[try providerKey()] = Self.u128(5 * unit).toHex(includePrefix: true)
        engine.values[try issuanceKey()] = Self.u128(issuance * unit).toHex(includePrefix: true)
        engine.values[try reservesKey()] = (Self.u128(200 * unit) + Self.u128(targetRaw ?? 400 * unit)).toHex(includePrefix: true)
    }
    /// A pool of any pair, with its own reserves account; whole units, `targetRaw` in the smallest ones.
    func pool(base: String, target: String? = nil, account: UInt8, provider: BigUInt, issuance: BigUInt, baseRaw: BigUInt = 200, targetRaw: BigUInt? = nil) throws {
        let unit = BigUInt(10).power(18), keys = StorageKeyFactory(), reserves = Data(repeating: account, count: 32)
        let first = try Data(hexStringSSF: base), second = try Data(hexStringSSF: target ?? val)
        engine.values[try keys.poolPropertiesKey(baseAssetId: first, targetAssetId: second).toHex(includePrefix: true)] = (reserves + reserves).toHex(includePrefix: true)
        engine.values[try keys.poolProvidersKey(reservesAccountId: reserves, accountId: publicKey).toHex(includePrefix: true)] = Self.u128(provider * unit).toHex(includePrefix: true)
        engine.values[try keys.accountPoolTotalIssuancesKeyForId(reserves).toHex(includePrefix: true)] = Self.u128(issuance * unit).toHex(includePrefix: true)
        engine.values[try keys.poolReservesKey(baseAssetId: first, targetAssetId: second).toHex(includePrefix: true)] = (Self.u128(baseRaw * unit) + Self.u128(targetRaw ?? 400 * unit)).toHex(includePrefix: true)
    }
    func listKey(_ base: String) throws -> String { try StorageKeyFactory().accountPoolsKeyForId(publicKey, baseAssetId: Data(hexStringSSF: base)).toHex(includePrefix: true) }
    func list(_ targets: [String], base: String) throws {
        engine.values[try listKey(base)] = "0x" + String(format: "%02x", targets.count << 2) + targets.map { String($0.dropFirst(2)) }.joined()
    }
    private static func u128(_ value: BigUInt) -> Data {
        let bytes = Array(value.serialize().reversed())
        return Data(bytes + Array(repeating: 0, count: 16 - bytes.count))
    }
}
private final class FacadePrices: CoingeckoOperationFactoryProtocol {
    var requests = [[String]](), values = [PriceData](), failure: Swift.Error?
    func fetchPriceOperation(for tokenIds: [String]) -> BaseOperation<[PriceData]> {
        requests.append(tokenIds)
        return ClosureOperation { if let failure = self.failure { throw failure }; return self.values }
    }
}
private final class FacadeContacts: WalletContactOperationFactoryProtocol {
    var items = [ContactItem](), failure: Swift.Error?
    func saveByAddressOperation(_ address: String) -> CompoundOperationWrapper<Void> { XCTFail("Unexpected contact mutation"); return .init(targetOperation: ClosureOperation { () }) }
    func fetchContactsOperation() -> CompoundOperationWrapper<[ContactItem]> {
        .init(targetOperation: ClosureOperation { if let failure = self.failure { throw failure }; return self.items })
    }
}
private final class FacadeAssets: AssetManagerProtocol {
    static var networkAssets = [AssetInfo]()
    var items = [(WalletAssetId.xor, "XOR"), (.val, "VAL")].map { AssetInfo(id: $0.0.rawValue, symbol: $0.1, chainId: "", precision: 18, icon: nil, displayName: $0.1, visible: true) }
    func add(_ id: String, _ symbol: String) { items.append(AssetInfo(id: id, symbol: symbol, chainId: "", precision: 18, icon: nil, displayName: symbol, visible: true)) }
    func assetInfo(for identifier: String) -> AssetInfo? { items.first { $0.identifier == identifier } }
    func getAssetList() -> [AssetInfo]? { items }
    func updateAssetList(_ list: [AssetInfo]) { items = list }
    func saveAssetList(_ list: [AssetInfo]) { items = list }
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { UInt(items.count) }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private final class FacadeFarms: DemeterFarmingServiceProtocol {
    var failure: Swift.Error?
    // The facade reads the farms of every pool at the same time.
    private let lock = NSLock(); private var accounts = [Data]()
    var reads: [Data] { lock.withLock { accounts } }
    func getUserFarmInfos(baseAssetId: String?, targetAssetId: String?) async -> [UserFarm] { [] }
    func loadUserFarmInfos(baseAssetId: String?, targetAssetId: String?, accountId: Data) async throws -> [UserFarm] { lock.withLock { accounts.append(accountId) }; if let failure { throw failure }; return [] }
    func getAllFarms() async throws -> [Farm] { [] }
    func getFarm(with id: String) -> Farm? { nil }
    func getFarmDetails(baseAssetId: String, poolAssetId: String, rewardAssetId: String) async throws -> [Farm] { [] }
    func getSingleSidedXorFarmedPools(completion: @escaping ([UserFarmInfo]) -> Void) { completion([]) }
}
private final class FacadeRuntime: SoraPassport.RuntimeCodingServiceProtocol {
    func fetchCoderFactoryOperation(with timeout: TimeInterval, closure: SoraPassport.RuntimeMetadataClosure?) -> BaseOperation<RuntimeCoderFactoryProtocol> {
        ClosureOperation { XCTFail("Unexpected runtime fetch"); throw FacadeFailure.offline }
    }
}
private final class FacadeEngine: JSONRPCEngine {
    var url: URL?; var pendingEngineRequests: [JSONRPCRequest] { [] }
    var values = [String: String](), failures = Set<String>(), failAll = false
    var pairEnabled = false, pairFailure = false, pairRequests = 0
    private let lock = NSLock(); private var records = [[String]]()
    var queries: [[String]] { lock.lock(); defer { lock.unlock() }; return records }
    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions, completion closure: ((Result<T, Swift.Error>) -> Void)?) throws -> UInt16 {
        if method == SoraPassport.RPCMethod.isPairEnabled {
            lock.lock(); pairRequests += 1; lock.unlock()
            let result = Result<T, Swift.Error> {
                if pairFailure { throw FacadeFailure.offline }
                return try JSONDecoder().decode(T.self, from: Data((pairEnabled ? "true" : "false").utf8))
            }
            DispatchQueue.global().async { closure?(result) }; return 1
        }
        let parameters = try JSONDecoder().decode([String].self, from: JSONEncoder().encode(params))
        lock.lock(); records.append(parameters); lock.unlock()
        let result = Result<T, Swift.Error> {
            if failAll || parameters.contains(where: { failures.contains($0) }) { throw FacadeFailure.offline }
            let value: Any = parameters.first.flatMap { values[$0] } ?? NSNull()
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]))
        }
        DispatchQueue.global().async { closure?(result) }; return 1
    }
    func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void, failureClosure: @escaping (Swift.Error, Bool) -> Void) throws -> UInt16 { XCTFail("Unexpected subscription"); throw FacadeFailure.offline }
    func cancelForIdentifier(_ identifier: UInt16) {}
    func generateRequestId() -> UInt16 { 1 }
    func addSubscription(_ subscription: JSONRPCSubscribing) {}
    func connectIfNeeded() {}
    func disconnectIfNeeded() {}
    func unsubsribe(_ identifier: UInt16) throws {}
}

private struct FacadeRemoteHistory: WalletRemoteHistoryItemProtocol {
    let id: String
    let transaction: AssetTransactionData?
    var identifier: String { id }; var itemBlockNumber: UInt64 { 1 }; var itemExtrinsicIndex: UInt16 { 0 }
    var extrinsicHash: String? { id }; var itemTimestamp: Int64 { 100 }; var label: WalletRemoteHistorySourceLabel { .extrinsics }
    func createTransactionForAddress(_ address: String, networkType: SNAddressType, asset: WalletAsset, addressFactory: SS58AddressFactoryProtocol) -> AssetTransactionData? { transaction }
}

final class HistoryFilterBoundaryTests: XCTestCase {
    private let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue
    private func row(_ path: KmmCallCodingPath, _ values: [String: String] = [:]) -> TxHistoryItem {
        TxHistoryItem(id: "0x" + String(repeating: "11", count: 32), blockHash: "0x" + String(repeating: "22", count: 32), module: path.moduleName,
            method: path.callName, timestamp: "100", networkFee: "7", success: true,
            data: values.map { TxHistoryItemParam(paramName: $0.key, paramValue: $0.value) }, nestedData: nil)
    }
    private func requestedFilter(asset: String?) throws -> HistoryService.HistoryFilter? {
        var captured: HistoryService.HistoryFilter?
        var received = false
        let done = expectation(description: "remote history request carries its asset predicate")
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: BoundaryHistoryStorage(), readRemote: { _, _, _, filter in
                captured = filter; received = true
                return .init(items: [], endReached: true)
            }, readJournal: { [] })
        service.getHistory(count: 10, assetId: asset) { result in
            switch result { case .success(let rows): XCTAssertTrue(rows.isEmpty); case .failure(let error): XCTFail("Unexpected fixture read failure: \(error)") }; done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertTrue(received)
        return captured
    }
    private func matches(_ asset: String, _ row: TxHistoryItem) throws -> Bool {
        try XCTUnwrap(requestedFilter(asset: asset))(row)
    }
    func testUnfilteredHistoryDoesNotInstallAnAssetPredicate() throws { XCTAssertNil(try requestedFilter(asset: nil)) }
    private func transferRow(success: Bool = true) -> TxHistoryItem {
        let tx = row(.transfer, ["assetId": val, "from": "fixture", "to": "peer", "amount": "1"])
        return TxHistoryItem(id: "0x" + String(repeating: "ab", count: 32), blockHash: tx.blockHash,
            module: tx.module, method: tx.method, timestamp: tx.timestamp, networkFee: tx.networkFee,
            success: success, data: tx.data, nestedData: nil)
    }
    private func pendingTransfer(hash: String) -> TransferTransaction {
        TransferTransaction(base: TransactionBase(txHash: hash, blockHash: "", fee: .init(value: 0),
            status: .pending, timestamp: "99"), amount: .init(value: 1), peer: "peer", transferType: .outcoming, tokenId: val)
    }
    func testAssetHistoryReadsTheJournalOnlyForUnlistedMatchingTransfers() async throws {
        let store = BoundaryHistoryStorage()
        let listed = transferRow()
        var reads = 0
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: store, readRemote: { _, _, _, filter in
                .init(items: filter?(listed) == false ? [] : [listed], endReached: true)
            }, readJournal: { reads += 1; return [] })
        store.transactions["fixture"] = [pendingTransfer(hash: String(repeating: "AB", count: 32))]
        _ = try await service.getHistory(count: 10, assetId: val)
        _ = try await service.getHistory(count: 10, assetId: xor)
        XCTAssertEqual(reads, 0)
        store.transactions["fixture"] = [pendingTransfer(hash: String(repeating: "12", count: 32))]
        _ = try await service.getHistory(count: 10, assetId: val)
        XCTAssertEqual(reads, 1)
        store.transactions = [:]
        _ = try await service.getHistory(count: 10, assetId: nil)
        XCTAssertEqual(reads, 2)
    }
    func testCancellationDuringJournalReadDoesNotPublishReceipts() async {
        let receipt = transferRow()
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: BoundaryHistoryStorage(), readRemote: { _, _, _, _ in
                .init(items: [receipt], endReached: true)
            }, readJournal: {
                withUnsafeCurrentTask { $0?.cancel() }
                return []
            })
        let request = Task { try await service.getHistory(count: 10, assetId: nil) }
        do {
            _ = try await request.value
            XCTFail("Cancelled history was returned")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertNil(service.getTransaction(by: receipt.id))
    }
    func testInvalidDuplicateCannotSupplyTheOutcomeForAValidJournalEntry() {
        let now = Date(timeIntervalSince1970: 100)
        let hash = String(repeating: "ab", count: 32)
        let pending = Sora2PendingSubmission(id: UUID(), account: "fixture", extrinsicHash: hash,
            createdAt: now, updatedAt: now, state: .submissionUnknown)
        var invalid = pending
        invalid.terminalResolution = .init(schemaVersion: 1, kind: .finalizedSuccess, blockNumber: 1,
            blockHash: String(repeating: "22", count: 32), finalizedHeight: 10)
        let result = SentTransactionJournalOverlay.apply(address: "fixture", journal: [pending, invalid],
            local: [pendingTransfer(hash: "0x" + hash)], listedHashes: [], listsJournalRows: true,
            oldestListedTimestamp: nil, endReached: true, now: now)
        XCTAssertEqual(result.local.first?.base.status, .pending)
        XCTAssertTrue(result.journalRows.isEmpty)
    }
    func testNonfiniteLocalTimestampsSortBehindRealDates() async throws {
        let store = BoundaryHistoryStorage()
        var invalid = pendingTransfer(hash: "bad-time")
        invalid.base = TransactionBase(txHash: "bad-time", blockHash: "", fee: .init(value: 0),
            status: .pending, timestamp: "nan")
        store.transactions["fixture"] = [invalid, pendingTransfer(hash: "valid-time")]
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: store, readRemote: { _, _, _, _ in .init(items: [], endReached: true) },
            readJournal: { [] })
        let rows = try await service.getHistory(count: 10, assetId: val)
        XCTAssertEqual(rows.map { $0.base.txHash }, ["valid-time", "bad-time"])
    }
    func testRecentHistoryAdvancesPastAnOmittedTransferWithoutRememberingIt() async throws {
        let omitted = row(.adarTransfer, ["assetId": val, "from": "sender", "to": "other", "amount": "3"])
        let payment = transferRow()
        for asset: String? in [nil, val] {
            var requested = [Int]()
            let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
                localStorage: BoundaryHistoryStorage(), readRemote: { _, _, page, filter in
                    requested.append(page)
                    let tx = page == 1 ? omitted : payment
                    return .init(items: filter?(tx) == false ? [] : [tx], endReached: page >= 2)
                }, readJournal: { [] })
            let rows = try await service.getHistory(count: 1, assetId: asset)
            XCTAssertEqual(requested, [1, 2])
            XCTAssertEqual(rows.map { $0.base.txHash }, [payment.id])
            XCTAssertNil(service.getTransaction(by: omitted.id))
            XCTAssertEqual(service.getTransaction(by: payment.id)?.base.status, .success)
        }
    }
    func testRememberedReceiptForAnotherTokenIsExcludedButStillAvailableByHash() async throws {
        let receipt = row(.transfer, ["assetId": xor, "from": "fixture", "to": "peer", "amount": "1"])
        let payment = transferRow()
        let store = BoundaryHistoryStorage()
        store.transactions["fixture"] = [pendingTransfer(hash: receipt.id)]
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: store, readRemote: { _, _, page, filter in
                let tx = page == 1 ? payment : receipt
                return .init(items: filter?(tx) == false ? [] : [tx], endReached: page == 2)
            }, readJournal: { [] })
        _ = try await service.getPageHistory(count: 1, page: 2, assetId: xor)
        let first = try await service.getPageHistory(count: 1, page: 1, assetId: val)
        XCTAssertEqual(first.transactions.map { $0.base.txHash }, [payment.id])
        XCTAssertFalse(first.endReached)
        let cached = try XCTUnwrap(service.getTransaction(by: receipt.id) as? TransferTransaction)
        XCTAssertEqual(cached.tokenId, xor)
        XCTAssertEqual(cached.base.status, .success)
    }
    func testRememberedReceiptIsSortedByItsFinalTimestamp() async throws {
        let receipt = transferRow()
        let other = pendingTransfer(hash: "0x" + String(repeating: "12", count: 32))
        var older = pendingTransfer(hash: receipt.id)
        older.base = TransactionBase(txHash: receipt.id, blockHash: "", fee: .init(value: 0),
            status: .pending, timestamp: "98")
        let store = BoundaryHistoryStorage()
        store.transactions["fixture"] = [older, other]
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: store, readRemote: { _, _, page, _ in
                .init(items: page == 2 ? [receipt] : [], endReached: page == 2)
            }, readJournal: { [] })
        _ = try await service.getPageHistory(count: 1, page: 2, assetId: val)
        let first = try await service.getPageHistory(count: 1, page: 1, assetId: val)
        XCTAssertEqual(first.transactions.map { $0.base.txHash }, [receipt.id, other.base.txHash])
        XCTAssertEqual(first.transactions.map { $0.base.timestamp }, ["100", "99"])
    }
    func testRecentTokenHistoryContinuesPastEmptyFilteredPages() async throws {
        let tx = transferRow()
        var requested = [Int]()
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: BoundaryHistoryStorage(), readRemote: { _, _, page, filter in
                requested.append(page)
                return .init(items: page == 3 && filter?(tx) == true ? [tx] : [], endReached: page >= 3)
            }, readJournal: { [] })
        let rows = try await service.getHistory(count: 100, assetId: val)
        XCTAssertEqual(requested, [1, 2, 3])
        XCTAssertEqual(rows.map { $0.base.txHash }, [tx.id])
        XCTAssertEqual(service.getTransaction(by: tx.id)?.base.status, .success)
    }
    func testRecentTokenHistoryStopsAtThePageLimitWhenThereIsNoMatch() async throws {
        var requested = [Int]()
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: BoundaryHistoryStorage(), readRemote: { _, _, page, _ in
                requested.append(page)
                return .init(items: [], endReached: page >= PIIndexerClient.maximumHistoryPages + 1)
            }, readJournal: { [] })
        do {
            _ = try await service.getHistory(count: 100, assetId: val)
            XCTFail("Older pages were not read: that there is no activity is not known")
        } catch { XCTAssertEqual(error as? RecentActivityGap, .older) }
        // Page N is a walk over pages 1...N, so a refresh may not go far.
        XCTAssertEqual(requested, Array(1...HistoryService.recentActivityPages))
        XCTAssertLessThanOrEqual(HistoryService.recentActivityPages, 3)
    }
    func testRecentTokenHistoryTellsAFailedReadFromNoActivity() async throws {
        func history(_ page: HistoryService.RemotePage, _ store: BoundaryHistoryStorage = .init()) -> HistoryService {
            HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
                localStorage: store, readRemote: { _, _, _, _ in page }, readJournal: { [] })
        }
        let failed = HistoryService.RemotePage(items: [], endReached: true, errorMessage: "offline")
        do {
            _ = try await history(failed).getHistory(count: 100, assetId: val)
            XCTFail("A failed read was shown as no activity")
        } catch { XCTAssertEqual(error as? RecentActivityGap, .unavailable) }
        let none = try await history(.init(items: [], endReached: true)).getHistory(count: 100, assetId: val)
        XCTAssertTrue(none.isEmpty)
        // What this run sent is still listed when the indexer cannot be read.
        let store = BoundaryHistoryStorage(), hash = "0x" + String(repeating: "12", count: 32)
        store.transactions["fixture"] = [pendingTransfer(hash: hash)]
        let sent = try await history(failed, store).getHistory(count: 100, assetId: val)
        XCTAssertEqual(sent.map { $0.base.txHash }, [hash])
    }
    func testIndexedTransactionReplacesItsLocalHashVariantInListAndDetails() async throws {
        let tx = transferRow(success: false)
        let localHash = String(repeating: "AB", count: 32)
        let store = BoundaryHistoryStorage()
        store.transactions["fixture"] = [pendingTransfer(hash: localHash)]
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: store, readRemote: { _, _, _, _ in .init(items: [tx], endReached: true) }, readJournal: { [] })
        let rows = try await service.getHistory(count: 10, assetId: nil)
        XCTAssertEqual(rows.map { $0.base.txHash }, [tx.id])
        XCTAssertEqual(service.getTransaction(by: localHash)?.base.status, .failed)
    }
    func testPendingLocalRefreshCannotDowngradeTheCachedFinalReceipt() async throws {
        let tx = transferRow()
        let store = BoundaryHistoryStorage()
        store.transactions["fixture"] = [pendingTransfer(hash: tx.id)]
        let service = HistoryService(operationManager: OperationManager(), address: "fixture", assets: [],
            localStorage: store, readRemote: { _, _, page, _ in
                .init(items: page == 2 ? [tx] : [], endReached: page == 2)
            }, readJournal: { [] })
        _ = try await service.getPageHistory(count: 50, page: 2, assetId: nil)
        let first = try await service.getPageHistory(count: 50, page: 1, assetId: nil)
        XCTAssertEqual(first.transactions.first?.base.status, .success)
        XCTAssertEqual(service.getTransaction(by: tx.id)?.base.status, .success)
    }
    func testEverySupportedTransferSpellingFiltersOnItsAssetId() throws {
        for path: KmmCallCodingPath in [.transfer, .adarTransfer, .transferKeepAlive] {
            let item = row(path, ["assetId": val]); XCTAssertTrue(try matches(val, item)); XCTAssertFalse(try matches(xor, item))
        }
    }
    func testReferralOperationsAppearOnlyInTheXorAssetHistory() throws {
        for path: KmmCallCodingPath in [.bondReferralBalance, .unbondReferralBalance, .setReferral] {
            XCTAssertTrue(try matches(xor, row(path))); XCTAssertFalse(try matches(val, row(path)))
        }
    }
    func testSwapsAppearInBothInputAndOutputAssetsButNotUnrelatedAssets() throws {
        let item = row(.swap, ["baseAssetId": xor, "targetAssetId": val])
        XCTAssertTrue(try matches(xor, item)); XCTAssertTrue(try matches(val, item)); XCTAssertFalse(try matches("unrelated", item))
    }
    func testLiquidityDepositsAndWithdrawalsAppearInBothConstituentAssets() throws {
        for path: KmmCallCodingPath in [.depositLiquidity, .withdrawLiquidity] {
            let item = row(path, ["baseAssetId": xor, "targetAssetId": val])
            XCTAssertTrue(try matches(xor, item)); XCTAssertTrue(try matches(val, item)); XCTAssertFalse(try matches("unrelated", item))
        }
    }
    func testAtomicAndOrdinaryLiquidityBatchesUseTheirOuterAssetParameters() throws {
        for path: KmmCallCodingPath in [.batchUtility, .batchAllUtility] {
            let item = row(path, ["input_asset_a": xor, "input_asset_b": val])
            XCTAssertTrue(try matches(xor, item)); XCTAssertTrue(try matches(val, item)); XCTAssertFalse(try matches("unrelated", item))
        }
    }
    func testAssetFilterUsesTheLiquidityCallThatTheBatchActuallyDisplays() throws {
        let matchesXOR = try XCTUnwrap(requestedFilter(asset: xor))
        let matchesVAL = try XCTUnwrap(requestedFilter(asset: val))
        let unrelated = try XCTUnwrap(requestedFilter(asset: "OTHER"))
        for path: KmmCallCodingPath in [.batchUtility, .batchAllUtility] {
            for method in ["depositLiquidity", "withdrawLiquidity"] {
                let outer = row(path, ["input_asset_a": "OTHER"])
                func batch(module: String) -> TxHistoryItem {
                    let nested = TxHistoryItemNested(module: module, method: method, hash: "nested", data: [
                        TxHistoryItemParam(paramName: "input_asset_a", paramValue: xor),
                        TxHistoryItemParam(paramName: "input_asset_b", paramValue: val)
                    ])
                    return TxHistoryItem(id: outer.id, blockHash: outer.blockHash, module: outer.module,
                        method: outer.method, timestamp: "100", networkFee: "7", success: true,
                        data: outer.data, nestedData: [nested])
                }
                let tx = batch(module: "poolXYK")
                XCTAssertTrue(matchesXOR(tx))
                XCTAssertTrue(matchesVAL(tx))
                XCTAssertFalse(unrelated(tx))
                XCTAssertFalse(matchesXOR(batch(module: "other")))
            }
        }
    }
    func testRewardClaimsUseTheRewardAssetParameter() throws {
        let item = row(.getRewards, ["assetId": val]); XCTAssertTrue(try matches(val, item)); XCTAssertFalse(try matches(xor, item))
    }
    func testFarmDepositsAndWithdrawalsMatchAllThreeQualifiedAssets() throws {
        for path: KmmCallCodingPath in [.farmDeposit, .farmWithdraw] {
            let item = row(path, ["assetId": val, "baseAssetId": xor, "rewardAssetId": "reward"])
            for asset in [xor, val, "reward"] { XCTAssertTrue(try matches(asset, item)) }
            XCTAssertFalse(try matches("unrelated", item))
        }
    }
    func testMissingAssetParametersAndUnknownCallsDoNotMatchAnAsset() throws {
        for path: KmmCallCodingPath in [.transfer, .swap, .depositLiquidity, .withdrawLiquidity, .batchUtility, .getRewards, .farmDeposit, .farmWithdraw, .init(moduleName: "unknown", callName: "unknown")] {
            XCTAssertFalse(try matches(xor, row(path)))
        }
    }
    private func service(fails: Bool = false) -> HistoryService {
        HistoryService(operationManager: OperationManager(), address: "fixture", assets: [], localStorage: BoundaryHistoryStorage(),
            readRemote: { address, count, page, _ in
                XCTAssertEqual(address, "fixture"); XCTAssertEqual(count, 10)
                if fails { throw URLError(.timedOut) }
                return .init(items: [], endReached: page == 2, mayOmitIncomingTransfers: true, cachedAt: Date(timeIntervalSince1970: 100))
            }, readJournal: { [] })
    }
    func testLegacyHistoryCompletionDeliversAnAuthoritativeEmptySuccessOnce() async {
        let s = service(), done = expectation(description: "history callback")
        s.getHistory(count: 10, assetId: nil) { result in
            do { XCTAssertTrue(try result.get().isEmpty) } catch { XCTFail("Unexpected history failure: \(error)") }; done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
    }
    func testLegacyHistoryCompletionPropagatesReadFailure() async {
        let s = service(fails: true), done = expectation(description: "history error callback")
        s.getHistory(count: 10, assetId: nil) { result in
            guard case .failure(let e) = result else { XCTFail("Failure became success"); done.fulfill(); return }
            XCTAssertEqual((e as? URLError)?.code, .timedOut); done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
    }
    func testLegacyPageCompletionPreservesPaginationAndStaleReadQualification() async {
        let s = service(), done = expectation(description: "page callback")
        s.getPageHistory(count: 10, page: 2, assetId: nil) { result in
            do {
                let p = try result.get(); XCTAssertTrue(p.transactions.isEmpty); XCTAssertTrue(p.endReached)
                XCTAssertTrue(p.mayOmitIncomingTransfers); XCTAssertEqual(p.cachedAt, Date(timeIntervalSince1970: 100))
            } catch { XCTFail("Unexpected page failure: \(error)") }; done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
    }
    func testLegacyPageCompletionPropagatesReadFailure() async {
        let s = service(fails: true), done = expectation(description: "page error callback")
        s.getPageHistory(count: 10, page: 2, assetId: nil) { result in
            guard case .failure(let e) = result else { XCTFail("Failure became success"); done.fulfill(); return }
            XCTAssertEqual((e as? URLError)?.code, .timedOut); done.fulfill()
        }
        await fulfillment(of: [done], timeout: 2)
    }
}
private final class BoundaryHistoryStorage: LocalTransactionStorageProtocol { var transactions: [String: [Transaction]] = [:] }

extension WalletFacadeFlowTests {
    private func pair(_ f: FacadeFixture, dex: String? = "0", base: String? = nil) -> TransferInfo {
        TransferInfo(source: base ?? f.xor, destination: f.val, amount: AmountDecimal(value: 1), asset: f.xor, details: "", fees: [], context: dex.map { [TransactionContextKeys.dex: $0] })
    }
    func testLiquidityPairCreationRejectsInvalidDexIdentifiersBeforeStorageReads() throws {
        let f = try FacadeFixture()
        for dex: String? in [nil, "", "-1", "4294967296", "x"] { XCTAssertThrowsError(try f.facade.createLiquidityPairIfNeeded(pair(f, dex: dex))) }
        XCTAssertTrue(f.engine.queries.isEmpty)
    }
    func testAnInitializedLiquidityPoolDoesNotCreateAnotherPair() throws {
        let f = try FacadeFixture(); try f.pool()
        XCTAssertNil(try f.facade.createLiquidityPairIfNeeded(pair(f)))
        XCTAssertEqual(f.engine.queries, [[try f.propertiesKey()]])
    }
    func testFailedPoolReadCannotBeMistakenForAnAbsentPool() throws {
        let f = try FacadeFixture(); f.engine.failAll = true
        XCTAssertThrowsError(try f.facade.createLiquidityPairIfNeeded(pair(f)))
        XCTAssertEqual(f.engine.queries.count, 1)
    }
    func testPairLookupFailureCannotLaunchInitialization() throws {
        let f = try FacadeFixture(); f.engine.pairFailure = true
        XCTAssertThrowsError(try f.facade.createLiquidityPairIfNeeded(pair(f)))
        XCTAssertEqual(f.engine.pairRequests, 1)
    }
    func testMissingConcreteExtrinsicFactoryCannotInitializeAnUnregisteredPair() throws {
        let f = try FacadeFixture(); f.engine.pairEnabled = false
        XCTAssertThrowsError(try f.facade.createLiquidityPairIfNeeded(pair(f)))
        XCTAssertEqual(f.engine.pairRequests, 1)
    }
    func testMissingConcreteExtrinsicFactoryCannotInitializeARegisteredPair() throws {
        let f = try FacadeFixture(); f.engine.pairEnabled = true
        XCTAssertThrowsError(try f.facade.createLiquidityPairIfNeeded(pair(f)))
        XCTAssertEqual(f.engine.pairRequests, 1)
    }
}
