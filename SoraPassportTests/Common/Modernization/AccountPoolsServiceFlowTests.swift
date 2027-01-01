// SPDX-License-Identifier: Apache-2.0
import BigInt
import Foundation
import IrohaCrypto
import RobinHood
import sorawallet
import SSFUtils
import XCTest
@testable import SoraPassport

@MainActor
final class AccountPoolsServiceFlowTests: XCTestCase {
    private func equal<T: Equatable>(_ a: T, _ b: T, file: StaticString = #filePath, line: UInt = #line) { XCTAssertEqual(a, b, file: file, line: line) }
    private func settle() async { try? await Task.sleep(nanoseconds: 80_000_000) }
    private func load(_ f: PoolServiceFixture) async {
        let done = expectation(description: "pools loaded"); f.output.onLoad = { done.fulfill() }
        f.service.loadAccountPools(); await fulfillment(of: [done], timeout: 3)
        f.output.onLoad = nil; await settle()
    }
    private func saved(_ f: PoolServiceFixture) throws -> [PoolInfo] { let op = f.repository.fetchAllOperation(with: .init()); op.start(); return try XCTUnwrap(op.result).get() }
    func testConstructorHonorsTheProvidedOperationManager() throws {
        let f = try PoolServiceFixture(); XCTAssertTrue((f.service.operationManager as AnyObject) === f.manager)
    }
    func testRemotePoolDetailsReachTheDelegateAndRepository() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]; await load(f)
        let pool = try XCTUnwrap(f.service.getAccountPools().first)
        equal(pool.accountId, "public-fixture"); equal(pool.baseAssetId, f.xor); equal(pool.targetAssetId, f.val)
        equal(pool.accountPoolBalance, 5); equal(pool.yourPoolShare, 25); equal(pool.targetAssetPooledByAccount, 100)
        equal(try saved(f).map(\.poolId), [pool.poolId]); equal(f.output.values.last?.map(\.poolId), [pool.poolId])
    }
    func testRemoteFailureCannotErasePreviouslyLoadedPools() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]; await load(f)
        let id = try XCTUnwrap(f.service.getAccountPools().first?.poolId)
        f.provider.failure = PoolServiceFailure.offline; f.service.loadAccountPools(); await settle()
        equal(f.service.getAccountPools().map(\.poolId), [id]); equal(try saved(f).map(\.poolId), [id])
        equal(f.output.values.count, 1)
    }
    func testAuthoritativeEmptyResultRemovesExistingPools() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]; await load(f)
        f.provider.details = []; await load(f)
        equal(f.service.getAccountPools().count, 0); equal(try saved(f).count, 0)
    }
    func testDifferentWalletsHaveDistinctPersistentPoolIdentities() async throws {
        let first = try PoolServiceFixture(); first.provider.details = [first.details()]; await load(first)
        let second = try PoolServiceFixture(); second.provider.accountSettings = WalletAccountSettings(accountId: "another-wallet", assets: [])
        second.provider.details = [second.details()]; await load(second)
        XCTAssertNotEqual(first.service.getAccountPools().first?.poolId, second.service.getAccountPools().first?.poolId)
    }
    func testDistinctPairsCannotOverwriteEachOtherInStorage() async throws {
        let f = try PoolServiceFixture(); let first = f.details()
        let second = PoolDetails(baseAsset: f.xor, targetAsset: f.pswap, yourPoolShare: 0, baseAssetPooledByAccount: 0, targetAssetPooledByAccount: 0, baseAssetPooledTotal: 1, targetAssetPooledTotal: 2, totalIssuances: 3, baseAssetReserves: 1, targetAssetReserves: 2, accountPoolBalance: 0, farms: [])
        f.provider.details = [first, second]; await load(f)
        equal(Set(f.service.getAccountPools().map(\.poolId)).count, 2); equal(try saved(f).count, 2)
    }
    func testLegacyPoolIdentityMigrationPreservesFavoriteAndRemovesOldRow() async throws {
        let f = try PoolServiceFixture(); let legacy = f.pool("legacy-id", favorite: false)
        f.service.updatePools([legacy]); await settle(); f.provider.details = [f.details()]; await load(f)
        let current = try XCTUnwrap(f.service.getAccountPools().first)
        equal(current.isFavorite, false); XCTAssertNotEqual(current.poolId, "legacy-id"); equal(try saved(f).map(\.poolId), [current.poolId])
    }
    func testLegacyPoolIdentityMigrationPreservesTheUsersOrder() async throws {
        let f = try PoolServiceFixture(); f.service.updatePools([f.pool("second", target: f.pswap), f.pool("first")]); await settle()
        let first = f.details(); let second = PoolDetails(baseAsset: f.xor, targetAsset: f.pswap, yourPoolShare: 0, baseAssetPooledByAccount: 0, targetAssetPooledByAccount: 0, baseAssetPooledTotal: 1, targetAssetPooledTotal: 2, totalIssuances: 3, baseAssetReserves: 1, targetAssetReserves: 2, accountPoolBalance: 0, farms: [])
        f.provider.details = [first, second]; await load(f)
        equal(f.service.getAccountPools().map(\.targetAssetId), [f.pswap, f.val])
    }
    func testPoolIdentityIsStableAcrossRefreshes() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]; await load(f)
        let id = f.service.getAccountPools().first?.poolId; await load(f)
        equal(f.service.getAccountPools().first?.poolId, id); equal(try saved(f).count, 1)
    }
    func testRefreshPreservesTheUsersFavoriteChoice() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]; await load(f)
        var pool = try XCTUnwrap(f.service.getAccountPools().first); pool.isFavorite = false
        f.service.updatePools([pool]); await settle(); await load(f)
        equal(f.service.getAccountPools().first?.isFavorite, false)
    }
    func testUpdatingFavoriteDoesNotDropTheExactPoolTokenBalance() async throws {
        let f = try PoolServiceFixture(); let pool = f.pool("a", favorite: true)
        f.service.updatePools([pool]); await settle()
        equal(f.service.getAccountPools().first?.accountPoolBalance, 5)
        equal(try saved(f).first?.accountPoolBalance, 5)
    }
    func testReplacingVisibilityPreservesEveryFinancialField() throws {
        let f = try PoolServiceFixture(); let pool = f.pool("a"); var favorite = pool; favorite.isFavorite = true
        let updated = pool.replacingVisible(favorite)
        equal(updated.isFavorite, true); equal(updated.accountPoolBalance, 5); equal(updated.yourPoolShare, 25)
        equal(updated.baseAssetPooledByAccount, 50); equal(updated.targetAssetPooledByAccount, 100)
        equal(updated.totalIssuances, 20); equal(updated.baseAssetReserves, 200); equal(updated.targetAssetReserves, 400)
    }
    func testPoolLookupMatchesIdAndBothAssetSides() async throws {
        let f = try PoolServiceFixture(); f.service.updatePools([f.pool("a")]); await settle()
        equal(f.service.getPool(by: "a")?.poolId, "a"); XCTAssertNil(f.service.getPool(by: "missing"))
        equal(await f.service.getPool(by: f.xor, targetAssetId: f.val)?.poolId, "a"); equal(f.provider.singleRequests.count, 0)
    }
    func testAssetFilteringIncludesTheBaseAndTheTarget() throws {
        let f = try PoolServiceFixture(); f.service.updatePools([f.pool("a"), f.pool("b", base: f.val, target: f.pswap), f.pool("c", base: f.xor, target: f.pswap)])
        equal(f.service.loadPools(currentAsset: f.asset(f.val)).map(\.poolId), ["a", "b"])
        equal(f.service.loadTargetPools(for: f.val).map(\.poolId), ["b"])
    }
    func testFavoritePoolsAreOrderedBeforeOtherPools() throws {
        let f = try PoolServiceFixture(); f.service.updatePools([f.pool("a"), f.pool("b", favorite: true), f.pool("c")])
        equal(f.service.getAccountPools().map(\.poolId), ["b", "a", "c"])
    }
    func testSavedOrderingDoesNotPlaceUnknownPoolsBeforeKnownOnes() throws {
        let f = try PoolServiceFixture(); f.service.updatePools([f.pool("a"), f.pool("b"), f.pool("c")]); f.service.currentOrder = ["b"]
        equal(f.service.getAccountPools().first?.poolId, "b")
    }
    func testSavedOrderIsReadOnceAndUnchangedOrderIsNotRewritten() throws {
        let f = try PoolServiceFixture()
        let preferences = try XCTUnwrap(PoolOrderPreferences(suiteName: f.suite))
        f.restart(using: preferences)
        let pools = (0..<100).map { f.pool("pool-\($0)") }
        f.service.updatePools(pools)
        let writes = preferences.writes
        f.service.updatePools(pools)
        XCTAssertEqual(preferences.writes, writes)

        f.service.currentOrder = ["pool-9", "pool-4", "pool-9", "other-wallet", "pool-0"]
        let reads = preferences.reads
        let ids = f.service.getAccountPools().map(\.poolId)
        XCTAssertEqual(preferences.reads - reads, 1)
        XCTAssertEqual(Array(ids.prefix(3)), ["pool-9", "pool-4", "pool-0"])
        XCTAssertEqual(Array(ids.dropFirst(3)), ids.dropFirst(3).sorted())
        // Do not cache ranks across a later preference change.
        f.service.currentOrder = ["pool-3"]
        XCTAssertEqual(f.service.getAccountPools().first?.poolId, "pool-3")
    }

    func testDuplicateRemotePoolKeepsThePreviousListAndSavedPreferences() async throws {
        let f = try PoolServiceFixture()
        f.provider.details = [f.details(), f.details(target: f.pswap)]
        await load(f)
        let order = f.service.currentOrder
        let ids = Set(try saved(f).map(\.poolId))
        f.provider.details = [f.details(), f.details()]
        f.service.loadAccountPools()
        await until { f.provider.reads == 2 }
        await settle()
        XCTAssertEqual(f.output.values.count, 1)
        XCTAssertEqual(f.service.currentOrder, order)
        XCTAssertEqual(Set(try saved(f).map(\.poolId)), ids)
        XCTAssertEqual(f.service.getAccountPools().map(\.poolId), order)
    }

    func testAccountChangeDuringAReadDoesNotSaveRowsUnderAnotherWallet() async throws {
        let f = try PoolServiceFixture()
        let started = expectation(description: "remote read started")
        let gate = DispatchSemaphore(value: 0)
        f.provider.gate = gate
        f.provider.onStart = { started.fulfill() }
        f.provider.details = [f.details()]
        f.service.loadAccountPools()
        await fulfillment(of: [started], timeout: 3)
        f.provider.accountSettings = otherWallet
        gate.signal()
        await settle()
        XCTAssertTrue(f.output.values.isEmpty)
        XCTAssertTrue(try saved(f).isEmpty)
    }
    func testDuplicateDelegateRegistrationProducesOneRefreshNotification() async throws {
        let f = try PoolServiceFixture(); f.service.appendDelegate(delegate: f.output); f.provider.details = [f.details()]
        f.service.loadAccountPools(); await settle(); equal(f.output.values.count, 1)
    }
    func testDelegateIsHeldWeakly() throws {
        let f = try PoolServiceFixture(); var delegate: PoolServiceOutput? = PoolServiceOutput(); weak var weakDelegate = delegate
        f.service.appendDelegate(delegate: delegate!); delegate = nil; XCTAssertNil(weakDelegate)
    }
    func testPoolCallbacksArriveOnMainQueue() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]; await load(f); XCTAssertTrue(f.output.allMain)
    }
    func testLoadSinglePoolMapsEveryAmountWithoutMutatingThePortfolio() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]
        let loaded = await f.service.loadPool(by: f.xor, targetAssetId: f.val)
        let result = try XCTUnwrap(loaded)
        equal(result.baseAssetId, f.xor); equal(result.targetAssetId, f.val); equal(result.accountPoolBalance, 5)
        equal(result.baseAssetPooledTotal, 200); equal(result.targetAssetPooledTotal, 400); equal(result.totalIssuances, 20)
        equal(f.service.getAccountPools().count, 0)
    }
    func testMissingLocalPoolLoadsTheRequestedPair() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details()]
        let result = await f.service.getPool(by: f.xor, targetAssetId: f.val)
        equal(result?.baseAssetId, f.xor); equal(f.provider.singleRequests.map { $0.0 }, [f.xor]); equal(f.provider.singleRequests.map { $0.1 }, [f.val])
    }
    func testFailedSinglePoolReadRemainsUnavailable() async throws {
        let f = try PoolServiceFixture(); f.provider.failure = PoolServiceFailure.offline
        let value = await f.service.loadPool(by: f.xor, targetAssetId: f.val); XCTAssertNil(value)
    }
    func testReservesSubscriptionUsesTheExactPairStorageKey() throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        equal(f.engine.subscriptionKeys, [[try StorageKeyFactory().poolReservesKey(baseAssetId: Data(hexStringSSF: f.xor), targetAssetId: Data(hexStringSSF: f.val)).toHex(includePrefix: true)]])
        equal(f.service.subscriptionIds.count, 1)
    }
    func testRepeatedPairSubscriptionDoesNotRegisterDuplicateListeners() throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        equal(f.engine.subscriptionKeys.count, 1)
    }
    func testFirstReserveSnapshotDoesNotTriggerRedundantPortfolioRead() async throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        try f.engine.update(block: "0x01"); await settle(); equal(f.provider.reads, 0)
    }
    func testChangedReserveBlockTriggersPortfolioRead() async throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        try f.engine.update(block: "0x01"); try f.engine.update(block: "0x02"); await settle(); equal(f.provider.reads, 1)
    }
    func testDuplicateReserveBlockDoesNotTriggerDuplicateReads() async throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        try f.engine.update(block: "0x01"); try f.engine.update(block: "0x01"); await settle(); equal(f.provider.reads, 0)
    }
    func testUnsubscribeCancelsAllRegisteredIdentifiersAndClearsSnapshots() throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.pswap)
        try f.engine.update(block: "0x01"); let ids = f.service.subscriptionIds; f.service.unsubscribePoolsReserves()
        equal(f.engine.cancelled, ids); equal(f.service.subscriptionIds, []); XCTAssertTrue(f.service.subscriptionUpdates.isEmpty)
    }
    func testCallbackFromCancelledSubscriptionCannotReloadThePortfolio() async throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        try f.engine.update(block: "0x01"); f.service.unsubscribePoolsReserves()
        try f.engine.update(block: "0x02"); try f.engine.update(block: "0x03"); await settle(); equal(f.provider.reads, 0)
    }
    func testSubscriptionSetupFailureDoesNotLeaveAnIdentifier() throws {
        let f = try PoolServiceFixture(); f.engine.failSubscribe = true
        f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val); equal(f.service.subscriptionIds, [])
    }
    func testReleasedServiceCancelsItsLiveSubscriptions() throws {
        let f = try PoolServiceFixture(); f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        weak var weakService = f.service; let ids = f.service.subscriptionIds; f.service = nil
        XCTAssertNil(weakService); equal(f.engine.cancelled, ids)
    }
    func testMissingSubscriptionEngineDoesNotCrash() throws {
        let f = try PoolServiceFixture(); f.service.polkaswapNetworkFacade = nil
        f.service.subscribePoolReserves(baseAsset: f.xor, targetAsset: f.val)
        f.service.subscribeAccountPool(baseAssetId: f.xor); equal(f.service.subscriptionIds, [])
    }
    func testAccountPoolSubscriptionsAreDeduplicatedPerBaseAsset() throws {
        let f = try PoolServiceFixture(); f.service.subscribeAccountPool(baseAssetId: f.xor); f.service.subscribeAccountPool(baseAssetId: f.xor)
        equal(f.engine.subscriptionKeys.count, 1)
    }
    func testCancelledAccountPoolCallbackDoesNotStartNewSubscriptions() async throws {
        let f = try PoolServiceFixture(); f.service.subscribeAccountPool(baseAssetId: f.xor); f.service.unsubscribePoolsReserves()
        try f.engine.update(block: "0x01"); await settle(); equal(f.service.subscriptionIds, [])
    }
    func testLateRefreshCannotReplaceANewerPortfolioInMemoryOrStorage() async throws {
        let f = try PoolServiceFixture(); let started = expectation(description: "first remote read started")
        let gate = DispatchSemaphore(value: 0); f.provider.gate = gate; f.provider.onStart = { started.fulfill() }
        f.provider.details = [f.details()]; f.service.loadAccountPools(); await fulfillment(of: [started], timeout: 3)
        f.provider.onStart = nil
        var latest = f.details(); latest = PoolDetails(baseAsset: latest.baseAsset, targetAsset: f.pswap, yourPoolShare: 50, baseAssetPooledByAccount: 1, targetAssetPooledByAccount: 2, baseAssetPooledTotal: 2, targetAssetPooledTotal: 4, totalIssuances: 10, baseAssetReserves: 2, targetAssetReserves: 4, accountPoolBalance: 5, farms: [])
        f.provider.details = [latest]; await load(f); gate.signal(); await settle()
        equal(f.service.getAccountPools().map(\.targetAssetId), [f.pswap]); equal(try saved(f).map(\.targetAssetId), [f.pswap])
    }
    private func until(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<150 { if condition() { return }; try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
    func testSetupReadsKnownBasesAtOnceThenFollowsEveryDEXOfTheChain() async throws {
        let f = try PoolServiceFixture(); f.dexes.answers = [f.allBases]
        f.service.setup(); await until { f.engine.subscriptionKeys.count == 4 }
        equal(f.engine.subscriptionKeys, try f.allBases.map { [try f.accountKey($0)] }); await until { f.provider.reads == 1 }
        equal(f.provider.requestedBases, [[f.xor, f.xstusd]])
    }
    func testKnownDEXListIsReadInOnePass() async throws {
        let f = try PoolServiceFixture(); f.dexes.known = f.allBases; f.dexes.answers = [f.allBases]
        f.provider.details = [f.details(), f.details(base: f.kusd, target: f.pswap), f.details(base: f.vxor, target: f.kusd)]
        f.service.setup(); await until { f.output.values.count == 1 }; await settle()
        equal(f.provider.requestedBases, [f.allBases]); equal(f.service.getAccountPools().map(\.baseAssetId), [f.xor, f.kusd, f.vxor])
        let kusd = try XCTUnwrap(f.service.getAccountPools().first { $0.baseAssetId == f.kusd })
        equal(kusd.targetAssetId, f.pswap); equal(kusd.yourPoolShare, 25); equal(kusd.baseAssetPooledByAccount, 50); equal(kusd.targetAssetPooledByAccount, 100)
        equal(f.service.loadTargetPools(for: f.kusd).map(\.targetAssetId), [f.pswap]); equal(f.service.loadPools(currentAsset: f.asset(f.kusd)).map(\.baseAssetId), [f.kusd, f.vxor])
    }
    func testPoolOnADEXNamedAfterTheFirstReadIsListedAndSaved() async throws {
        let f = try PoolServiceFixture(runtime: PoolServiceRuntime()); f.dexes.answers = [f.allBases]
        f.provider.details = [f.details(), f.details(base: f.kusd)]
        f.service.setup(); await until { f.output.values.count == 1 && f.engine.subscriptionKeys.count == 4 }
        equal(f.service.getAccountPools().map(\.baseAssetId), [f.xor])
        let first = f.service.getAccountPools().map(\.poolId)
        try f.engine.send([f.val], to: f.accountKey(f.kusd)); await until { f.output.values.count == 2 }
        equal(f.provider.requestedBases, [[f.xor, f.xstusd], f.allBases])
        equal(f.service.getAccountPools().map(\.baseAssetId), [f.xor, f.kusd]); equal(Array(f.service.getAccountPools().map(\.poolId).prefix(1)), first)
        equal(Set(try saved(f).map(\.baseAssetId)), [f.xor, f.kusd])
        XCTAssertTrue(f.engine.subscriptionKeys.contains([try f.reservesKey(f.kusd, f.val)]))
        // The same list again: the base was read, so the pools are not read once more.
        try f.engine.send([f.val], to: f.accountKey(f.kusd)); await settle(); equal(f.provider.reads, 2)
    }
    func testAccountWithoutPoolsOnTheOtherDEXesIsReadOnce() async throws {
        let f = try PoolServiceFixture(runtime: PoolServiceRuntime()); f.dexes.answers = [f.allBases]
        f.service.setup(); await until { f.output.values.count == 1 && f.engine.subscriptionKeys.count == 4 }
        for base in f.allBases { try f.engine.send(nil, to: f.accountKey(base)) }
        try f.engine.send([], to: f.accountKey(f.vxor)); await settle(); await settle()
        equal(f.provider.reads, 1)
    }
    func testFailedDEXReadKeepsAndRefreshesTheSavedPoolsOfEveryBase() async throws {
        let f = try PoolServiceFixture(); f.dexes.known = f.allBases
        f.provider.details = [f.details(), f.details(base: f.xstusd), f.details(base: f.kusd)]; await load(f)
        var pools = f.service.getAccountPools(); pools.reverse(); pools[0].isFavorite = false
        f.service.updatePools(pools); await settle()
        let order = f.service.getAccountPools().map(\.baseAssetId), hidden = pools[0].baseAssetId
        // The next launch cannot read the chain's DEX list.
        f.restart(); f.dexes.known = [f.xor, f.xstusd]; f.provider.requestedBases = []; f.output.values = []
        f.service.setup(); await until { f.output.values.count == 1 }
        equal(f.provider.requestedBases, [[f.xor, f.xstusd, f.kusd]])
        equal(f.service.getAccountPools().map(\.baseAssetId), order); equal(f.service.getAccountPools().filter { !$0.isFavorite }.map(\.baseAssetId), [hidden])
        equal(Set(try saved(f).map(\.baseAssetId)), [f.xor, f.xstusd, f.kusd]); XCTAssertTrue(f.engine.subscriptionKeys.contains([try f.accountKey(f.kusd)]))
    }
    func testFailedDEXReadStillListsXorAndXstusdPools() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details(), f.details(base: f.xstusd)]
        f.service.setup(); await until { f.output.values.count == 1 }
        equal(f.provider.requestedBases, [[f.xor, f.xstusd]]); equal(f.service.getAccountPools().map(\.baseAssetId), [f.xor, f.xstusd])
        equal(f.engine.subscriptionKeys, try [f.xor, f.xstusd].map { [try f.accountKey($0)] })
    }
    func testWaitingDEXReadDoesNotHoldXorPoolsBack() async throws {
        let f = try PoolServiceFixture(); f.dexes.holds = true; f.provider.details = [f.details()]
        f.service.setup(); await until { f.output.values.count == 1 }
        equal(f.service.getAccountPools().map(\.baseAssetId), [f.xor]); f.dexes.release()
    }
    func testFailedDEXReadIsRepeatedUntilTheListIsKnown() async throws {
        let f = try PoolServiceFixture(); f.dexes.delay = 0.02; f.dexes.answers = [nil, nil, f.allBases]
        f.service.setup(); await until { f.engine.subscriptionKeys.count == 4 }; await settle()
        equal(f.dexes.reads, 3); equal(f.dexes.failures, [0, 1])
    }
    func testReleasedServiceStopsAskingForTheDEXList() async throws {
        let f = try PoolServiceFixture(); f.dexes.delay = 0.1
        f.service.setup(); await until { f.dexes.failures == [0] }
        f.service = nil; try? await Task.sleep(nanoseconds: 250_000_000); equal(f.dexes.reads, 1)
    }
    func testSavedPoolsOfAnotherWalletDoNotAddABase() async throws {
        let f = try PoolServiceFixture(); f.service.updatePools([f.pool("other", base: f.kusd, account: "another-wallet")]); await settle()
        await load(f); equal(f.provider.requestedBases, [[f.xor, f.xstusd]])
    }
    private let otherWallet = WalletAccountSettings(accountId: "another-wallet", assets: [])
    func testAnotherWalletsReadKeepsThisWalletsSavedPoolsAndFavorites() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details(), f.details(target: f.pswap)]; await load(f)
        var pools = f.service.getAccountPools(); pools.reverse(); pools[1].isFavorite = false; f.service.updatePools(pools); await settle()
        let order = f.service.getAccountPools().map(\.targetAssetId), hidden = pools[1].targetAssetId, own = f.provider.accountSettings
        // Another wallet with a pool of its own, and one with none.
        for (wallet, details) in [("another-wallet", [f.details()]), ("empty-wallet", [])] {
            f.provider.accountSettings = WalletAccountSettings(accountId: wallet, assets: []); f.provider.details = details; f.restart(); await load(f)
            equal(f.service.getAccountPools().count, details.count)
        }
        equal(try saved(f).filter { $0.accountId == own.accountId }.count, 2)
        f.provider.accountSettings = own; f.provider.details = [f.details(), f.details(target: f.pswap)]; f.restart(); await load(f)
        equal(f.service.getAccountPools().map(\.targetAssetId), order)
        equal(f.service.getAccountPools().filter { !$0.isFavorite }.map(\.targetAssetId), [hidden])
    }
    func testReorderingInAnotherWalletKeepsThisWalletsPoolsAndOrder() async throws {
        let f = try PoolServiceFixture(); let both = [f.details(), f.details(target: f.pswap)]; f.provider.details = both; await load(f)
        f.service.updatePools(f.service.getAccountPools().reversed()); await settle()
        let order = f.service.getAccountPools().map(\.targetAssetId), own = f.provider.accountSettings
        f.provider.accountSettings = otherWallet; f.restart(); await load(f)
        f.service.updatePools(f.service.getAccountPools().reversed()); await settle(); let otherOrder = f.service.getAccountPools().map(\.targetAssetId)
        equal(try saved(f).count, 4)
        f.provider.accountSettings = own; f.restart(); await load(f); equal(f.service.getAccountPools().map(\.targetAssetId), order)
        f.provider.accountSettings = otherWallet; f.restart(); await load(f); equal(f.service.getAccountPools().map(\.targetAssetId), otherOrder)
    }
    func testNewWalletKeepsTheOrderOfItsFirstReadBesideAnotherWalletsOrder() async throws {
        let targets = [WalletAssetId.val.rawValue, WalletAssetId.pswap.rawValue, WalletAssetId.kusd.rawValue, WalletAssetId.xst.rawValue]
        for targets in [targets, targets.reversed()] {
            let f = try PoolServiceFixture(); f.provider.details = [f.details()]; await load(f)
            f.provider.accountSettings = otherWallet; f.provider.details = targets.map { f.details(target: $0) }; f.restart(); await load(f)
            equal(f.service.getAccountPools().map(\.targetAssetId), targets)
        }
    }
    func testUpdatingPoolsRemovesOnlyTheWalletsOwnMissingRow() async throws {
        let f = try PoolServiceFixture(); f.provider.details = [f.details(), f.details(target: f.pswap)]; await load(f)
        let kept = f.service.getAccountPools()[0]; f.service.updatePools([kept]); await settle()
        equal(try saved(f).map(\.poolId), [kept.poolId]); equal(f.service.getAccountPools().map(\.poolId), [kept.poolId])
    }
    func testRemovedWalletLeavesNoSavedPoolsAndTheOthersKeepTheirs() async throws {
        let f = try PoolServiceFixture(), removed = f.provider.accountSettings.accountId; f.provider.details = [f.details(), f.details(target: f.pswap)]; await load(f)
        f.provider.accountSettings = otherWallet; f.restart(); await load(f); let kept = Set(f.service.getAccountPools().map(\.poolId))
        for _ in 0..<2 {
            AccountPoolsService.forgetSavedPools(accountId: removed, repository: AnyDataProviderRepository(f.repository), operationManager: f.manager, preferences: UserDefaults(suiteName: f.suite)!); await settle()
            equal(Set(try saved(f).map(\.poolId)), kept); equal(Set(f.service.currentOrder), kept)
        }
    }
    /// The whole way of an account whose only pools are on the DEXes added later: first launch, a DEX list that
    /// cannot be read at first, and the next launch without it.
    func testAccountWithOnlyKusdAndVxorPoolsRecoversFromAFailedDEXRead() async throws {
        let f = try PoolServiceFixture(runtime: PoolServiceRuntime()); f.dexes.delay = 0.02; f.dexes.answers = [nil, f.allBases]
        f.provider.details = [f.details(base: f.kusd), f.details(base: f.vxor, target: f.kusd)]
        f.service.setup(); await until { f.engine.subscriptionKeys.count == 4 && f.output.values.count == 1 }
        equal(f.service.getAccountPools().count, 0)
        try f.engine.send([f.val], to: f.accountKey(f.kusd)); try f.engine.send([f.kusd], to: f.accountKey(f.vxor))
        await until { f.service.getAccountPools().count == 2 }; await settle()
        equal(f.service.getAccountPools().map(\.baseAssetId), [f.kusd, f.vxor]); equal(try saved(f).count, 2)
        f.restart(); f.dexes.known = [f.xor, f.xstusd]; f.dexes.delay = 60; f.output.values = []; f.provider.requestedBases = []
        f.service.setup(); await until { f.output.values.count == 1 }
        equal(Set(f.provider.requestedBases.flatMap { $0 }), Set(f.allBases)); equal(f.service.getAccountPools().map(\.baseAssetId), [f.kusd, f.vxor])
    }
    func testPairStateCombinesExistingReservesAndEnabledDEX() async throws {
        let f = try PoolServiceFixture(); f.engine.hasReserves = true; f.engine.enabled = true
        let result = try await f.service.loadPairState(baseAssetId: f.xor, targetAssetId: f.val)
        equal(result, PoolNetworkState(isPresented: true, isEnabled: true)); equal(result.liquidityAction, .deposit)
    }
    func testPairStateRequiresRegisterAndInitializeForMissingPair() async throws {
        let f = try PoolServiceFixture(); f.engine.hasReserves = false; f.engine.enabled = false
        let result = try await f.service.loadPairState(baseAssetId: f.xor, targetAssetId: f.val); equal(result.liquidityAction, .registerInitializeAndDeposit)
    }
    func testPairStateInitializesAnEnabledPairWithoutReserves() async throws {
        let f = try PoolServiceFixture(); f.engine.hasReserves = false; f.engine.enabled = true
        let result = try await f.service.loadPairState(baseAssetId: f.xor, targetAssetId: f.val); equal(result.liquidityAction, .initializeAndDeposit)
    }
    func testPairStateRejectsExistingButDisabledPool() async throws {
        let f = try PoolServiceFixture(); f.engine.hasReserves = true; f.engine.enabled = false
        let result = try await f.service.loadPairState(baseAssetId: f.xor, targetAssetId: f.val); equal(result.liquidityAction, .reject)
    }
    func testPairStatePropagatesRPCFailure() async throws {
        let f = try PoolServiceFixture(); f.engine.failRead = true
        do { _ = try await f.service.loadPairState(baseAssetId: f.xor, targetAssetId: f.val); XCTFail("Expected unavailable pair state") } catch {}
    }
}
private final class PoolOrderPreferences: UserDefaults {
    private(set) var reads = 0
    private(set) var writes = 0
    override func array(forKey defaultName: String) -> [Any]? {
        if defaultName == "poolsOrder" { reads += 1 }
        return super.array(forKey: defaultName)
    }
    override func set(_ value: Any?, forKey defaultName: String) {
        if defaultName == "poolsOrder" { writes += 1 }
        super.set(value, forKey: defaultName)
    }
}
private enum PoolServiceFailure: Swift.Error { case offline }
@MainActor private final class PoolServiceFixture {
    let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue, pswap = WalletAssetId.pswap.rawValue
    let xstusd = WalletAssetId.xstusd.rawValue, kusd = WalletAssetId.kusd.rawValue, vxor = "0x006a271832f44c93bd8692584d85415f0f3dccef9748fecd129442c8edcb4361"
    var allBases: [String] { [xor, xstusd, kusd, vxor] }
    let repository = InMemoryDataProviderRepository<PoolInfo>(), provider = PoolServiceProvider(), engine = PoolServiceEngine(), manager = PoolServiceManager(), output = PoolServiceOutput()
    let suite = "pool-service-tests-" + UUID().uuidString
    let dexes = PoolServiceDexes(), runtime: PoolServiceRuntime?
    var service: AccountPoolsService!
    init(runtime: PoolServiceRuntime? = nil) throws {
        self.runtime = runtime; restart()
    }
    /// The same saved pools and order, read by a new service.
    func restart(using defaults: UserDefaults? = nil) {
        let preferences = defaults ?? UserDefaults(suiteName: suite)!, dexes = dexes; let factory = PolkaswapNetworkOperationFactory(engine: engine)
        service = AccountPoolsService(operationManager: manager, networkFacade: nil, polkaswapNetworkFacade: factory, config: ApplicationConfig.shared, poolRepository: AnyDataProviderRepository(repository), detailsProvider: provider, runtimeService: runtime, polkaswapOperationFactory: factory, preferences: preferences, knownBaseAssetIds: { dexes.known }, chainBaseAssetIds: { await dexes.read() }, dexRetryDelay: { dexes.failures.append($0); return dexes.delay }, dexIdProvider: { _ in 0 }, startAutomatically: false)
        service.appendDelegate(delegate: output)
    }
    deinit { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    func asset(_ id: String) -> AssetInfo { AssetInfo(id: id, symbol: "TEST", chainId: "", precision: 18, icon: nil, displayName: "Fixture", visible: true) }
    func accountKey(_ base: String) throws -> String { try StorageKeyFactory().accountPoolsKeyForId(XCTUnwrap(provider.address.accountId), baseAssetId: Data(hexStringSSF: base)).toHex(includePrefix: true) }
    func reservesKey(_ base: String, _ target: String) throws -> String { try StorageKeyFactory().poolReservesKey(baseAssetId: Data(hexStringSSF: base), targetAssetId: Data(hexStringSSF: target)).toHex(includePrefix: true) }
    func pool(_ id: String, favorite: Bool = false, base: String? = nil, target: String? = nil, account: String = "public-fixture") -> PoolInfo {
        PoolInfo(baseAssetId: base ?? xor, targetAssetId: target ?? val, poolId: id, isFavorite: favorite, accountId: account, yourPoolShare: 25, baseAssetPooledByAccount: 50, targetAssetPooledByAccount: 100, baseAssetPooledTotal: 200, targetAssetPooledTotal: 400, totalIssuances: 20, baseAssetReserves: 200, targetAssetReserves: 400, accountPoolBalance: 5)
    }
    func details(base: String? = nil, target: String? = nil) -> PoolDetails { PoolDetails(baseAsset: base ?? xor, targetAsset: target ?? val, yourPoolShare: 25, baseAssetPooledByAccount: 50, targetAssetPooledByAccount: 100, baseAssetPooledTotal: 200, targetAssetPooledTotal: 400, totalIssuances: 20, baseAssetReserves: 200, targetAssetReserves: 400, accountPoolBalance: 5, farms: []) }
}
/// The DEX list as `DexInfoService` gives it: what is known now, and the chain's own list.
@MainActor private final class PoolServiceDexes {
    var known = [WalletAssetId.xor.rawValue, WalletAssetId.xstusd.rawValue]
    /// One answer for each read; a failed read once they are used up.
    var answers = [[String]?](), reads = 0, failures = [Int](), delay: TimeInterval = 60, holds = false
    private var waiting = [CheckedContinuation<Void, Never>]()
    func read() async -> [String]? {
        reads += 1; if holds { await withCheckedContinuation { waiting.append($0) } }
        let answer = answers.isEmpty ? nil : answers.removeFirst(); if let answer { known = answer }; return answer
    }
    func release() { holds = false; waiting.forEach { $0.resume() }; waiting = [] }
}
private final class PoolServiceRuntime: SoraPassport.RuntimeCodingServiceProtocol {
    private static let coder: Result<RuntimeCoderFactory, Error> = Result {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let metadata = try Data(contentsOf: root.appendingPathComponent("Fixtures/Modernization/sora2-metadata-spec133.scale"))
        let snapshot = try RuntimeSnapshotFactory.makeOwnTypesSnapshot(chainId: PIIndexerClient.soraMainnetGenesis, runtimeMetadataItem: SoraPassport.RuntimeMetadataItem(chain: PIIndexerClient.soraMainnetGenesis, version: 133, txVersion: 131, metadata: metadata, resolver: nil), ownTypes: Data(contentsOf: root.appendingPathComponent("SoraPassport/Resources/runtime-sora.json")), dataHasher: .twox256)
        return RuntimeCoderFactory(catalog: snapshot.typeRegistryCatalog, specVersion: 133, txVersion: 131, metadata: snapshot.metadata)
    }
    func fetchCoderFactoryOperation(with timeout: TimeInterval, closure: SoraPassport.RuntimeMetadataClosure?) -> BaseOperation<RuntimeCoderFactoryProtocol> { ClosureOperation { try Self.coder.get() } }
}
private final class PoolServiceProvider: AccountPoolDetailsProviding {
    var address: String { try! SS58AddressFactory().addressFromAccountId(data: Data(repeating: 3, count: 32), type: SoraPassport.Chain.sora.addressType()) }
    var accountSettings: WalletAccountSettingsProtocol = WalletAccountSettings(accountId: "public-fixture", assets: [])
    var details = [PoolDetails](), failure: Swift.Error?, reads = 0, requestedBases = [[String]](), singleRequests = [(String, String)]()
    var gate: DispatchSemaphore?, onStart: (() -> Void)?
    func getAccountPoolsDetails(baseAssetIds: [String]) throws -> CompoundOperationWrapper<[PoolDetails]> {
        reads += 1; requestedBases.append(baseAssetIds); let failure = failure, details = details.filter { baseAssetIds.contains($0.baseAsset) }, gate = gate, onStart = onStart; self.gate = nil
        return .init(targetOperation: ClosureOperation { onStart?(); if let gate { _ = gate.wait(timeout: .now() + 3) }; if let failure { throw failure }; return details })
    }
    func getPoolDetails(baseAsset: String, targetAsset: String) async throws -> PoolDetails { singleRequests.append((baseAsset, targetAsset)); if let failure { throw failure }; return try XCTUnwrap(details.first) }
}
private final class PoolServiceOutput: PoolsServiceOutput {
    var values = [[PoolInfo]](), allMain = true, onLoad: (() -> Void)?
    func loaded(pools: [PoolInfo]) { allMain = allMain && Thread.isMainThread; values.append(pools); onLoad?() }
}
private final class PoolServiceManager: OperationManagerProtocol {
    let manager = OperationManager()
    func enqueue(operations: [Operation], in mode: OperationMode) { manager.enqueue(operations: operations, in: mode) }
}
private final class PoolServiceEngine: JSONRPCEngine {
    var url: URL?; var pendingEngineRequests: [JSONRPCRequest] { [] }
    var subscriptionKeys = [[String]](), callbacks = [(Data) throws -> Void](), cancelled = [UInt16](), failSubscribe = false, failRead = false, enabled = false, hasReserves = false
    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions, completion closure: ((Result<T, Swift.Error>) -> Void)?) throws -> UInt16 {
        let result = Result<T, Swift.Error> {
            if failRead { throw PoolServiceFailure.offline }
            let body: Any = method == SoraPassport.RPCMethod.getStorage ? (hasReserves ? "0x" + String(repeating: "00", count: 32) : NSNull()) : enabled
            return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed]))
        }
        DispatchQueue.global().async { closure?(result) }; return 1
    }
    func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void, failureClosure: @escaping (Swift.Error, Bool) -> Void) throws -> UInt16 {
        if failSubscribe { throw PoolServiceFailure.offline }
        let keys = try JSONDecoder().decode([[String]].self, from: JSONEncoder().encode(params)); subscriptionKeys.append(keys[0])
        callbacks.append { updateClosure(try JSONDecoder().decode(T.self, from: $0)) }; return UInt16(callbacks.count)
    }
    /// An `AccountPools` entry as the node sends it to its subscriber.
    func send(_ targets: [String]?, to key: String) throws {
        let value: Any = targets.map { "0x" + String(format: "%02x", $0.count << 2) + $0.map { String($0.dropFirst(2)) }.joined() } ?? NSNull()
        let body: [String: Any] = ["jsonrpc": "2.0", "method": "state_storage", "params": ["subscription": "1", "result": ["block": "0x01", "changes": [[key, value]]]]]
        let data = try JSONSerialization.data(withJSONObject: body)
        for (index, keys) in subscriptionKeys.enumerated() where keys == [key] { try callbacks[index](data) }
    }
    func update(block: String) throws { let body: [String: Any] = ["jsonrpc": "2.0", "method": "state_storage", "params": ["subscription": "1", "result": ["block": block, "changes": []]]]; try callbacks.first?(JSONSerialization.data(withJSONObject: body)) }
    func cancelForIdentifier(_ identifier: UInt16) { cancelled.append(identifier) }; func generateRequestId() -> UInt16 { 1 }; func addSubscription(_ subscription: JSONRPCSubscribing) {}; func connectIfNeeded() {}; func disconnectIfNeeded() {}; func unsubsribe(_ identifier: UInt16) throws {}
}
