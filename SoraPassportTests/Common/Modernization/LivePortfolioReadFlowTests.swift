// SPDX-License-Identifier: Apache-2.0
import Foundation
import RobinHood
import SoraKeystore
import XCTest
@testable import SoraPassport

@MainActor
final class LivePortfolioReadFlowTests: XCTestCase {
    private var previousAccount: AccountItem?, previousNexus = false, previousTaira = false
    private var fixtures = [LiveReadFixture]()
    override func setUp() { super.setUp(); previousAccount = SelectedWalletSettings.shared.currentAccount; previousNexus = SettingsManager.shared.nexusEnabled; previousTaira = SettingsManager.shared.isTairaEnabled; SettingsManager.shared.nexusEnabled = false; SettingsManager.shared.isTairaEnabled = false; SelectedWalletSettings.shared.commitInternalValue(LiveReadFixture.account("wallet-a")) }
    override func tearDown() { fixtures.forEach { $0.subject.stop(); $0.reader.release(); $0.prices.release() }; fixtures = []; SelectedWalletSettings.shared.commitInternalValue(previousAccount); SettingsManager.shared.nexusEnabled = previousNexus; SettingsManager.shared.isTairaEnabled = previousTaira; super.tearDown() }
    private func make(cached: Bool = false, store: PortfolioReadStore? = nil, deadline: TimeInterval = 15) -> LiveReadFixture { let f = LiveReadFixture(cached:cached,store:store,deadline:deadline); fixtures.append(f); return f }
    private func wait(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async { for _ in 0..<250 { if predicate(){return}; try? await Task.sleep(nanoseconds:10_000_000) }; XCTFail("Portfolio read did not settle",file:file,line:line) }
    private func settled(_ f: LiveReadFixture) async { await wait { !f.subject.snapshot.isLoading && !f.prices.calls.isEmpty }; try? await Task.sleep(nanoseconds:30_000_000) }
    func testNewSourceShowsLoadingUntilAllWalletsHaveBeenRead() async { let f = make(); f.reader.held = true; f.subject.start(); await wait{f.reader.calls.count == 1}; XCTAssertTrue(f.subject.snapshot.isLoading); f.reader.release(); await settled(f); XCTAssertFalse(f.subject.snapshot.isLoading) }
    func testCachedWalletsAndBalancesAreImmediatelyVisible() { let f = make(cached:true); XCTAssertFalse(f.subject.snapshot.isLoading); XCTAssertEqual(f.subject.snapshot.wallets.map(\.id),["wallet-a"]); XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,5) }
    func testEveryStoredWalletIsReadByItsOwnAddress() async { let f = make(); f.repository.accounts.append(LiveReadFixture.account("wallet-b",order:1)); f.subject.start(); await settled(f); XCTAssertEqual(Set(f.reader.calls.map(\.address)),["wallet-a","wallet-b"]); XCTAssertEqual(f.reader.calls.count,2); XCTAssertEqual(f.subject.snapshot.wallets.map(\.isSelected),[true,false]) }
    func testAccountStorageOrderDeterminesVisibleWalletOrder() async { let f = make(); f.repository.accounts = [LiveReadFixture.account("wallet-b",order:2),LiveReadFixture.account("wallet-a",order:1)]; f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.wallets.map(\.id),["wallet-a","wallet-b"]) }
    func testExactRawFreeReservedAndFrozenValuesReachHoldings() async { let f = make(); f.reader.value = .success([f.xor:PortfolioRawBalance(free:10,reserved:2,frozen:3)]); f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,12); XCTAssertEqual(f.subject.snapshot.holdings.first?.transferable,7) }
    func testAssetPrecisionAndIdentityArePassedToTheReader() async { let f = make(); f.subject.start(); await settled(f); XCTAssertEqual(f.reader.calls.first?.assets.map(\.id),[f.xor,f.val]); XCTAssertEqual(f.reader.calls.first?.assets.map(\.precision),[18,6]) }
    func testZeroBalancesDoNotCreateHoldingRows() async { let f = make(); f.reader.value = .success([f.xor:.zero]); f.subject.start(); await settled(f); XCTAssertTrue(f.subject.snapshot.holdings.isEmpty); XCTAssertEqual(f.subject.snapshot.wallets.count,1) }
    func testFailedFirstReadShowsUnavailableWalletRatherThanEmptyLiveBalance() async { let f = make(); f.reader.value = .failure(LiveReadError.offline); f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness.state,.partial); XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness.unreachable,[.sora2]); XCTAssertNil(f.cache.reads["wallet-a"]?.lastRead) }
    func testFailedRefreshPreservesTheLastKnownBalance() async { let f = make(cached:true); f.reader.value = .failure(LiveReadError.offline); f.subject.refreshAll(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,5); XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness.state,.partial) }
    func testSuccessfulRetryClearsThePreviousReadFailure() async { let f = make(cached:true); f.cache.reads["wallet-a"]?.failed = [.sora2]; f.subject.refreshAll(); await settled(f); XCTAssertEqual(f.cache.reads["wallet-a"]?.failed,[]); XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness.state,.live) }
    func testRecentCachedBalancesAvoidAnAutomaticStorageRead() async { let f = make(cached:true); f.subject.start(); await settled(f); XCTAssertTrue(f.reader.calls.isEmpty) }
    func testExplicitRefreshBypassesRecentReadBackoff() async { let f = make(cached:true); f.subject.refreshAll(); await settled(f); XCTAssertEqual(f.reader.calls.count,1) }
    func testStaleCachedBalancesAreRefreshedWhenStarted() async { let f = make(cached:true); f.cache.reads["wallet-a"]?.lastAttempt = Date(timeIntervalSinceNow:-120); f.subject.start(); await settled(f); XCTAssertEqual(f.reader.calls.count,1) }
    func testRepeatedStartDoesNotDuplicateTheInFlightRead() async { let f = make(); f.reader.held = true; f.subject.start(); f.subject.start(); f.subject.start(); await wait{f.reader.calls.count == 1}; f.reader.release(); await settled(f); XCTAssertEqual(f.reader.calls.count,1) }
    func testConcurrentForceRefreshRequestsCoalesceIntoOneFollowUp() async { let f = make(); f.reader.held = true; f.subject.refreshAll(); await wait{f.reader.calls.count == 1}; f.subject.refreshAll(); f.subject.refreshAll(); f.reader.release(); await wait{f.reader.calls.count == 2}; try? await Task.sleep(nanoseconds:30_000_000); XCTAssertEqual(f.reader.calls.count,2) }
    func testBalanceEventRefreshesTheSelectedWalletImmediately() async { let f = make(cached:true); f.subject.start(); await settled(f); f.subject.processBalanceChanged(event:WalletBalanceChanged()); await wait{f.reader.calls.count == 1}; XCTAssertEqual(f.reader.calls.first?.address,"wallet-a") }
    func testBalanceEventDoesNotRefreshRecentUnselectedWallets() async { let f = make(cached:true); f.repository.accounts.append(LiveReadFixture.account("wallet-b",order:1)); f.cache.reads["wallet-b"] = f.cache.reads["wallet-a"]; f.subject.start(); await settled(f); f.subject.processBalanceChanged(event:WalletBalanceChanged()); await wait{f.reader.calls.count == 1}; XCTAssertEqual(f.reader.calls.map(\.address),["wallet-a"]) }
    func testBalanceEventDuringAnInFlightReadIsNotLost() async { let f = make(); f.reader.held = true; f.subject.start(); await wait{f.reader.calls.count == 1}; f.subject.processBalanceChanged(event:WalletBalanceChanged()); try? await Task.sleep(nanoseconds:30_000_000); f.reader.release(); await wait{f.reader.calls.count == 2}; XCTAssertEqual(f.reader.calls.count,2) }
    func testStoppedSourceDoesNotReadOnBalanceEvents() async { let f = make(cached:true); f.subject.start(); await settled(f); f.subject.stop(); f.subject.processBalanceChanged(event:WalletBalanceChanged()); try? await Task.sleep(nanoseconds:40_000_000); XCTAssertTrue(f.reader.calls.isEmpty) }
    func testRestartConsumesBalanceChangesReceivedWhileStopped() async { let f = make(cached:true); f.subject.start(); await settled(f); f.subject.stop(); f.subject.processBalanceChanged(event:WalletBalanceChanged()); try? await Task.sleep(nanoseconds:20_000_000); f.subject.start(); await wait{f.reader.calls.count == 1} }
    func testRepositoryFailurePreservesAlreadyKnownWallets() async { let f = make(cached:true); f.repository.failure = LiveReadError.offline; f.subject.refreshAll(); await wait { f.repository.fetches == 1 }; try? await Task.sleep(nanoseconds:40_000_000); XCTAssertEqual(f.subject.snapshot.wallets.map(\.id),["wallet-a"]); XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,5) }
    func testAuthoritativeEmptyRepositoryRemovesDeletedWallets() async { let f = make(cached:true); f.repository.accounts = []; f.subject.refreshAll(); await settled(f); XCTAssertTrue(f.subject.snapshot.wallets.isEmpty); XCTAssertTrue(f.subject.snapshot.holdings.isEmpty) }
    func testRepositoryReadDoesNotWriteWalletMetadata() async { let f = make(); f.subject.start(); await settled(f); XCTAssertEqual(f.repository.writes,0) }
    func testPriceRequestsIncludeOnlyHeldAssetsAndNativeXor() async { let f = make(); f.reader.value = .success([f.val:PortfolioRawBalance(free:3,reserved:0,frozen:0)]); f.subject.start(); await settled(f); XCTAssertEqual(Set(f.prices.calls.last ?? []),Set([f.xor,f.val])) }
    func testPriceRequestsOmitUnheldNonNativeAssets() async { let f = make(); f.subject.start(); await settled(f); XCTAssertEqual(f.prices.calls.last,[f.xor]) }
    func testExactPriceIsAttachedToTheMatchingHolding() async throws { let f = make(); f.prices.info = PriceInfo(fiatData:[PIExactFiatData(id:f.xor,priceUsd:try PIQuantity("1.234567890123456789"))],marketCapInfo:[]); f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.token.priceUSD,Decimal(string:"1.234567890123456789")) }
    func testUnpricedHoldingRemainsUnavailableRatherThanZeroPriced() async { let f = make(); f.subject.start(); await settled(f); XCTAssertNil(f.subject.snapshot.holdings.first?.token.priceUSD) }
    func testChangeCallbacksPublishOnlyOnTheMainThread() async { let f = make(); var updates = [PortfolioSnapshot](); f.subject.onChange = { XCTAssertTrue(Thread.isMainThread); updates.append($0) }; f.subject.start(); await settled(f); XCTAssertFalse(updates.isEmpty); XCTAssertEqual(updates.last,f.subject.snapshot) }
    func testAssetLookupUsesTheCurrentCatalog() { let f = make(); XCTAssertEqual(f.subject.asset(f.val)?.symbol,"VAL"); XCTAssertNil(f.subject.asset("missing")) }
    func testASlowWalletDoesNotHoldBackTheOthers() async { let f = make(); f.repository.accounts.append(LiveReadFixture.account("wallet-b",order:1)); f.reader.holdAddresses(["wallet-a"]); f.subject.start(); await wait{f.subject.snapshot.holdings.contains{$0.walletId == "wallet-b"}}; XCTAssertTrue(f.subject.snapshot.isLoading); XCTAssertFalse(f.subject.snapshot.holdings.contains{$0.walletId == "wallet-a"}); f.reader.release(); await settled(f); XCTAssertEqual(Set(f.subject.snapshot.holdings.map(\.walletId)),["wallet-a","wallet-b"]) }
    func testOnlyAFewWalletsAreReadAtOnceAndTheSelectedOneIsAmongTheFirst() async { let f = make(); f.repository.accounts = (0..<5).map{LiveReadFixture.account("other-\($0)",order:Int16($0))} + [LiveReadFixture.account("wallet-a",order:9)]; f.reader.held = true; f.subject.start(); await wait{f.reader.calls.count == 4}; try? await Task.sleep(nanoseconds:50_000_000); XCTAssertEqual(f.reader.calls.count,4); XCTAssertTrue(f.reader.calls.contains{$0.address == "wallet-a"}); f.reader.release(); await settled(f); XCTAssertEqual(f.reader.calls.count,6) }
    func testABalanceReadThatNeverAnswersFailsAtTheDeadline() async { let f = make(deadline:0.05); f.reader.held = true; f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness.unreachable,[.sora2]); XCTAssertNil(f.cache.reads["wallet-a"]?.lastRead); f.reader.release(); try? await Task.sleep(nanoseconds:30_000_000); XCTAssertNil(f.cache.reads["wallet-a"]?.lastRead,"A late answer is dropped") }
    func testAPriceReadThatNeverAnswersFailsAtTheDeadline() async { let f = make(deadline:0.05); f.prices.held = true; f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,10); XCTAssertNil(f.subject.snapshot.holdings.first?.token.priceUSD); f.subject.refreshAll(); await wait{ f.prices.calls.count == 2 }; XCTAssertEqual(f.prices.calls.count,2,"the held price read ended at its deadline and freed the next one") }
    func testSavedBalancesShowAtOnceAndAreReadAgainAtLaunch() async { let defaults = UserDefaults(suiteName:UUID().uuidString)!; let store = PortfolioReadStore(defaults:defaults); let read = Date(timeIntervalSinceNow:-3600); store.save(reads:["wallet-a":PortfolioWalletReadState(sora2:[WalletAssetId.xor.rawValue:PortfolioRawBalance(free:5,reserved:0,frozen:0)],lastRead:read)],prices:PortfolioPriceSource()); let f = make(store:PortfolioReadStore(defaults:defaults)); f.reader.held = true; f.subject.start(); await wait{f.subject.snapshot.holdings.first?.amount == 5}; XCTAssertTrue(f.subject.snapshot.isLoading); XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness,.saved(read)); await wait{f.reader.calls.count == 1}; f.reader.release(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,10); XCTAssertEqual(PortfolioReadStore(defaults:defaults).load()?.reads["wallet-a"]?.sora2?[f.xor]?.free,10,"The new read is saved") }
    func testARemovedWalletsSavedBalancesAreForgotten() async { let defaults = UserDefaults(suiteName:UUID().uuidString)!; let store = PortfolioReadStore(defaults:defaults); store.save(reads:["removed":PortfolioWalletReadState(sora2:[WalletAssetId.xor.rawValue:PortfolioRawBalance(free:5,reserved:0,frozen:0)],lastRead:Date())],prices:PortfolioPriceSource()); let f = make(store:PortfolioReadStore(defaults:defaults)); f.subject.start(); await settled(f); XCTAssertFalse(f.subject.snapshot.holdings.contains{$0.walletId == "removed"}); XCTAssertEqual(PortfolioReadStore(defaults:defaults).load()?.reads["removed"],nil); XCTAssertNotNil(PortfolioReadStore(defaults:defaults).load()?.reads["wallet-a"]) }
    func testRemovedWalletIsDroppedFromDiskBeforeAReplacementReadCompletes() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = PortfolioReadStore(defaults: defaults)
        store.save(reads: ["removed": PortfolioWalletReadState(lastRead: Date())], prices: PortfolioPriceSource())
        let fixture = make(store: PortfolioReadStore(defaults: defaults))
        fixture.reader.held = true
        fixture.prices.held = true
        fixture.subject.start()
        await wait { fixture.reader.calls.count == 1 }
        XCTAssertNil(PortfolioReadStore(defaults: defaults).load()?.reads["removed"])
        fixture.reader.release()
        fixture.prices.release()
        await settled(fixture)
    }

    func testSavedReadsRoundTripExactlyAndAreDueAReadAfterLoading() throws { let defaults = UserDefaults(suiteName:UUID().uuidString)!; let date = Date(timeIntervalSince1970:1_000), xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue; let exact = try XCTUnwrap(Decimal(string:"1.234567890123456789")); PortfolioReadStore(defaults:defaults).save(reads:["w":PortfolioWalletReadState(sora2:[xor:PortfolioRawBalance(free:exact,reserved:2,frozen:3),val:.zero],nexus:[.taira:7],lastRead:date,lastAttempt:date,failed:[.sora2])],prices:PortfolioPriceSource(usd:[xor:exact],change:[xor:-1.5],asOf:date,readAt:date)); let loaded = try XCTUnwrap(PortfolioReadStore(defaults:defaults).load()); let read = try XCTUnwrap(loaded.reads["w"]); XCTAssertEqual(read.sora2?[xor],PortfolioRawBalance(free:exact,reserved:2,frozen:3)); XCTAssertNil(read.sora2?[val],"Zero balances are not kept"); XCTAssertEqual(read.nexus,[.taira:7]); XCTAssertEqual(read.lastRead,date); XCTAssertNil(read.lastAttempt); XCTAssertEqual(read.failed,[.sora2],"Review 2026-11-27 (I-P): the networks the last attempt could not read are kept with the figures"); XCTAssertEqual(PortfolioFreshnessPolicy.freshness(lastRead:read.lastRead,failedNetworks:read.failed,now:date.addingTimeInterval(30)),.partial(date,unreachable:[.sora2]),"A relaunch within two minutes of the last good read does not call them Live"); XCTAssertEqual(loaded.prices,PortfolioPriceSource(usd:[xor:exact],change:[xor:-1.5],asOf:date,readAt:date)) }
    func testUnreadableSavedReadsStartEmpty() { let defaults = UserDefaults(suiteName:UUID().uuidString)!; defaults.set(Data("nonsense".utf8),forKey:PortfolioReadStore.key); XCTAssertNil(PortfolioReadStore(defaults:defaults).load()); XCTAssertTrue(PortfolioReadCache(store:PortfolioReadStore(defaults:defaults)).reads.isEmpty) }
    func testAnEmptyPriceAnswerKeepsSavedPricesAndSaysHowOld() async throws { let f = make(); let read = Date(timeIntervalSince1970:1_000); f.cache.prices = PortfolioPriceSource(usd:[f.xor:2],readAt:read); f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.token.priceUSD,2); XCTAssertEqual(f.subject.snapshot.pricesAsOf,read) }
    func testFreshPricesClearTheAgeNote() async throws { let f = make(); f.cache.prices = PortfolioPriceSource(usd:[f.xor:2],asOf:Date(timeIntervalSince1970:1_000),readAt:Date(timeIntervalSince1970:1_000)); f.prices.info = PriceInfo(fiatData:[PIExactFiatData(id:f.xor,priceUsd:try PIQuantity("3"))],marketCapInfo:[]); f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.token.priceUSD,3); XCTAssertNil(f.subject.snapshot.pricesAsOf); XCTAssertNotNil(f.cache.prices.readAt) }
    func testLoadingEndsWithTheBalancesNotWithThePrices() async { let f = make(); f.prices.held = true; f.subject.start(); await wait{ !f.subject.snapshot.isLoading }; XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,10); XCTAssertEqual(f.prices.calls,[[f.xor]]); f.prices.release(); await settled(f) }
    func testPricesAreAskedForWhileTheBalancesAreStillBeingRead() async { let f = make(); f.reader.held = true; f.subject.start(); await wait{ !f.prices.calls.isEmpty && f.reader.calls.count == 1 }; XCTAssertTrue(f.subject.snapshot.isLoading); XCTAssertEqual(f.reader.calls.count,1); f.reader.release(); await settled(f); XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,10) }
    func testFailedReadsAreCountedAndASuccessResetsThem() async { let f = make(); f.reader.value = .failure(LiveReadError.offline); f.subject.refreshAll(); await settled(f); XCTAssertEqual(f.cache.reads["wallet-a"]?.failedReads,1); f.reader.value = .success([f.xor:PortfolioRawBalance(free:10,reserved:0,frozen:0)]); f.subject.refreshAll(); await wait{ f.cache.reads["wallet-a"]?.failedReads == 0 }; XCTAssertEqual(f.subject.snapshot.holdings.first?.amount,10) }
    func testARetryIsCountedFromTheFailureNotFromTheAttempt() async { let f = make(cached:true); f.cache.reads["wallet-a"]?.failedReads = 1; f.cache.reads["wallet-a"]?.lastAttempt = Date(timeIntervalSinceNow:-30); f.cache.reads["wallet-a"]?.lastFailure = Date(timeIntervalSinceNow:-1); f.subject.start(); await settled(f); XCTAssertTrue(f.reader.calls.isEmpty) }
    func testAFailedReadIsTriedAgainLongBeforeTheMinute() async { let f = make(cached:true); f.cache.reads["wallet-a"]?.failedReads = 1; f.cache.reads["wallet-a"]?.lastAttempt = Date(timeIntervalSinceNow:-6); f.subject.start(); await settled(f); XCTAssertEqual(f.reader.calls.count,1) }
    func testABalanceRefreshIsNotHeldBackByAPendingPriceRead() async { let f = make(); f.prices.held = true; f.subject.start(); await wait{ !f.subject.snapshot.isLoading && f.reader.calls.count == 1 }; f.subject.refreshAll(); await wait{ f.reader.calls.count == 2 }; XCTAssertEqual(f.prices.calls.count,1,"the price read is still the first one"); f.prices.release(); await settled(f) }
    func testDisabledNexusDoesNotIssueAnyNexusReads() async { let f = make(); f.subject.start(); await settled(f); XCTAssertEqual(f.subject.snapshot.networks,[.sora2]); XCTAssertEqual(f.nexus.calls,0) }

    func testAnExplicitlyUnavailablePriceRemovesTheOldQuoteAndChange() async {
        let f = make()
        f.cache.prices = PortfolioPriceSource(usd: [f.xor: 2], change: [f.xor: 12], readAt: Date())
        f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: nil)], marketCapInfo: [])
        f.subject.start()
        await settled(f)
        XCTAssertNil(f.subject.snapshot.holdings.first?.token.priceUSD)
        XCTAssertNil(f.subject.snapshot.holdings.first?.token.change24h)
        XCTAssertTrue(f.cache.prices.usd.isEmpty)
    }

    func testANewlyImportedWalletNeverFlashesThePreviousWalletsCachedBalance() {
        let f = make(cached: true)
        SelectedWalletSettings.shared.commitInternalValue(LiveReadFixture.account("new-wallet"))
        XCTAssertTrue(f.subject.snapshot.wallets.isEmpty)
        XCTAssertTrue(f.subject.snapshot.holdings.isEmpty)
        XCTAssertTrue(f.subject.snapshot.isLoading)
    }

    func testTheCachedFirstFrameUsesTheCurrentWalletSelection() {
        let f = make(cached: true)
        f.cache.wallets.append(PortfolioWalletSource(id: "wallet-b", name: "Second", order: 1,
                                                     isSelected: false, visibleAssetIds: nil,
                                                     orderedAssetIds: nil, addresses: [:]))
        SelectedWalletSettings.shared.commitInternalValue(LiveReadFixture.account("wallet-b"))
        XCTAssertEqual(f.subject.snapshot.wallets.filter(\.isSelected).map(\.id), ["wallet-b"])
    }

    func testANewCatalogDropsAbsentQuotesInsteadOfMarkingThemFresh() async throws {
        let f = make()
        f.reader.value = .success([f.xor: PortfolioRawBalance(free: 10, reserved: 0, frozen: 0),
                                  f.val: PortfolioRawBalance(free: 3, reserved: 0, frozen: 0)])
        f.cache.prices = PortfolioPriceSource(usd: [f.xor: 2, f.val: 9], change: [f.xor: 12, f.val: 5],
                                              readAt: Date(timeIntervalSinceNow: -3600))
        f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("3"))],
                                 marketCapInfo: [])
        f.subject.start()
        await settled(f)
        let xor = try XCTUnwrap(f.subject.snapshot.holdings.first { $0.token.id == f.xor })
        let val = try XCTUnwrap(f.subject.snapshot.holdings.first { $0.token.id == f.val })
        XCTAssertEqual(xor.token.priceUSD, 3)
        XCTAssertNil(xor.token.change24h, "A current quote without change data must not reuse yesterday's change")
        XCTAssertNil(val.token.priceUSD)
        XCTAssertNil(val.token.change24h)
        XCTAssertEqual(PortfolioAggregator.summary(f.subject.snapshot, scope: .allWallets).total, 30)
    }

    /// A blacklist that arrives after the portfolio is on screen hides the holding at once,
    /// without waiting for the next balance read.
    func testABlacklistThatArrivesLaterHidesTheHoldingAtOnce() async {
        let f = make(cached: true)
        f.cache.reads["wallet-a"] = PortfolioWalletReadState(sora2: [f.xor: PortfolioRawBalance(free: 5, reserved: 0, frozen: 0),
                                                                     f.val: PortfolioRawBalance(free: 4, reserved: 0, frozen: 0)],
                                                             lastRead: Date(), lastAttempt: Date())
        let blacklist = FixedAssetBlacklist(AssetBlacklist(assetIds: [], source: .remote))
        f.subject.assetBlacklist = blacklist
        var updates = 0
        f.subject.onChange = { _ in updates += 1 }
        XCTAssertEqual(f.subject.snapshot.holdings.first { $0.token.id == f.val }?.isBlacklisted, false)
        blacklist.list = AssetBlacklist(assetIds: [f.val], source: .remote)
        NotificationCenter.default.post(name: AssetBlacklistStore.didChange, object: nil)
        await wait { f.subject.snapshot.holdings.first { $0.token.id == f.val }?.isBlacklisted == true }
        XCTAssertEqual(f.subject.snapshot.holdings.first { $0.token.id == f.val }?.isHidden, true)
        XCTAssertGreaterThan(updates, 0)
        XCTAssertTrue(f.reader.calls.isEmpty, "no balance is read for it")
    }

    // MARK: An account list that cannot be read

    func testAFailedAccountListReadWithNothingKnownStaysLoadingAndNeverLooksEmpty() async {
        let f = make()
        f.repository.failure = LiveReadError.offline
        var lookedEmpty = false
        f.subject.onChange = { snapshot in
            if !snapshot.isLoading, snapshot.wallets.isEmpty { lookedEmpty = true }
        }
        f.subject.start()
        await wait { f.subject.finishedPasses == 1 }
        XCTAssertEqual(f.repository.thrown, 1)
        XCTAssertTrue(f.subject.snapshot.isLoading, "no wallet list is not an empty wallet")
        XCTAssertTrue(f.subject.snapshot.wallets.isEmpty)
        // Account storage answers at the next read.
        f.repository.failure = nil
        f.subject.refreshAll()
        await settled(f)
        XCTAssertEqual(f.repository.thrown, 1)
        XCTAssertFalse(lookedEmpty)
        XCTAssertEqual(f.subject.snapshot.holdings.first?.amount, 10)
    }

    func testLateEmptyInventoryCannotEraseANewerWalletOrItsChartHistory() async {
        let fixture = make()
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let preferences = PortfolioPreferences(defaults: defaults)
        preferences.scope = .wallet("wallet-a")
        preferences.setSlots(["asset": 2], scope: .wallet("wallet-a"), lens: .tokens)
        let cache = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults), preferences: preferences)
        func source() -> LivePortfolioDataSource {
            LivePortfolioDataSource(assetManager: fixture.assets, sora2Reader: fixture.reader, nexusReader: fixture.nexus,
                                    accountRepository: AnyDataProviderRepository(fixture.repository), cache: cache,
                                    priceService: fixture.prices, networkAccounts: { [] })
        }
        let older = source(), newer = source()
        defer { older.stop(); newer.stop() }

        let gate = BlockOperation {}
        fixture.repository.accounts = []
        fixture.repository.fetchDependency = gate
        older.refreshAll()
        await wait { fixture.repository.fetches == 1 }
        fixture.repository.accounts = [LiveReadFixture.account("wallet-a")]
        fixture.repository.fetchDependency = nil
        newer.refreshAll()
        await wait { newer.finishedPasses == 1 }
        OperationQueue.main.addOperation(gate)
        await wait { older.finishedPasses == 1 }

        XCTAssertEqual(cache.wallets.map(\.id), ["wallet-a"])
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.reads["wallet-a"]?.sora2?[fixture.xor]?.free, 10)
        XCTAssertEqual(preferences.scope, .wallet("wallet-a"))
        XCTAssertEqual(preferences.slots(scope: .wallet("wallet-a"), lens: .tokens), ["asset": 2])
    }

    // MARK: A token list that grows

    func testATokenListedAfterAPassIsReadAtTheNextPassNotAMinuteLater() async {
        let f = make()
        let full = f.assets.items
        f.assets.items = full.filter { $0.assetId == f.xor }
        f.subject.start()
        await settled(f)
        XCTAssertEqual(f.reader.calls.map { $0.assets.map(\.id) }, [[f.xor]])
        // The same list: the next pass reads nothing, the wallet was read a moment ago.
        f.subject.stop()
        f.subject.start()
        await wait { f.subject.finishedPasses == 2 }
        XCTAssertEqual(f.reader.calls.count, 1)
        // VAL is listed: no wallet has been asked about it.
        f.assets.items = full
        f.reader.value = .success([f.xor: PortfolioRawBalance(free: 10, reserved: 0, frozen: 0),
                                   f.val: PortfolioRawBalance(free: 3, reserved: 0, frozen: 0)])
        f.subject.stop()
        f.subject.start()
        await wait { f.reader.calls.count == 2 }
        XCTAssertEqual(f.reader.calls.last?.assets.map(\.id), [f.xor, f.val])
        await wait { f.subject.snapshot.holdings.first { $0.token.id == f.val }?.amount == 3 }
        // A list that only lost a token leaves nothing unread.
        f.assets.items = full.filter { $0.assetId == f.xor }
        f.subject.stop()
        f.subject.start()
        await wait { f.subject.finishedPasses == 4 }
        XCTAssertEqual(f.reader.calls.count, 2)
    }

    func testAnotherTabWaitsForAReadThatAlreadyAsksAboutTheNewToken() async {
        let f = make()
        let full = f.assets.items
        f.assets.items = full.filter { $0.assetId == f.xor }
        f.subject.start()
        await settled(f)
        // VAL is listed, and the wallet's read that asks about it is under way.
        f.assets.items = full
        f.reader.value = .success([f.xor: PortfolioRawBalance(free: 10, reserved: 0, frozen: 0),
                                   f.val: PortfolioRawBalance(free: 3, reserved: 0, frozen: 0)])
        f.reader.held = true
        f.subject.stop()
        f.subject.start()
        await wait { f.reader.calls.count == 2 }
        // A Wallet tab built meanwhile does not start the same read over it.
        let reader = LiveReadBalances()
        let newer = LivePortfolioDataSource(assetManager: LiveReadAssets(), sora2Reader: reader, nexusReader: f.nexus,
                                            accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                            priceService: LiveReadPrices(), readDeadline: 15)
        defer { newer.stop() }
        newer.start()
        await wait { newer.finishedPasses == 1 }
        XCTAssertTrue(reader.calls.isEmpty)
        f.reader.release()
        await wait { f.cache.reads["wallet-a"]?.sora2?[f.val]?.free == 3 }
    }

    // MARK: Two Wallet tabs (a tab rebuilt while the first one reads)

    private func replacementTab(_ f: LiveReadFixture, reader: LiveReadBalances = LiveReadBalances(),
                                prices: LiveReadPrices = LiveReadPrices()) -> LivePortfolioDataSource {
        LivePortfolioDataSource(assetManager: f.assets, sora2Reader: reader, nexusReader: f.nexus,
                                accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                priceService: prices, networkAccounts: { [] })
    }

    func testReplacementTabStaysLoadingUntilTheSharedFirstReadArrives() async {
        let f = make()
        f.reader.held = true
        f.subject.start()
        await wait { f.reader.calls.count == 1 }
        f.subject.stop()
        let reader = LiveReadBalances()
        let next = replacementTab(f, reader: reader)
        defer { next.stop() }
        XCTAssertTrue(next.snapshot.isLoading)
        next.start()
        await wait { next.finishedPasses == 1 }
        XCTAssertTrue(reader.calls.isEmpty)
        XCTAssertTrue(next.snapshot.isLoading)
        f.reader.release()
        await wait { f.subject.finishedPasses == 1 }
        XCTAssertEqual(next.snapshot.holdings.first?.amount, 10)
        XCTAssertFalse(next.snapshot.isLoading)
    }

    func testReplacementTabReceivesSharedReadFailureInsteadOfShowingAnEmptyWallet() async {
        let f = make()
        f.reader.value = .failure(LiveReadError.offline)
        f.reader.held = true
        f.subject.start()
        await wait { f.reader.calls.count == 1 }
        f.subject.stop()
        let next = replacementTab(f)
        defer { next.stop() }
        next.start()
        await wait { next.finishedPasses == 1 }
        f.reader.release()
        await wait { f.subject.finishedPasses == 1 }
        XCTAssertFalse(next.snapshot.isLoading)
        XCTAssertEqual(next.snapshot.wallets.first?.freshness.unreachable, [.sora2])
    }

    func testSupersededInventoryDoesNotLeaveVisibleWalletLoading() async {
        let f = make()
        let gate = BlockOperation {}
        f.repository.fetchDependency = gate
        f.subject.start()
        await wait { f.repository.fetches == 1 }
        f.repository.fetchDependency = nil
        let other = replacementTab(f, reader: f.reader)
        other.refreshAll()
        await wait { other.finishedPasses == 1 }
        OperationQueue.main.addOperation(gate)
        await wait { f.subject.finishedPasses == 1 }
        XCTAssertFalse(f.subject.snapshot.isLoading)
        XCTAssertEqual(f.subject.snapshot.holdings.first?.amount, 10)
        XCTAssertEqual(f.reader.calls.count, 1)
    }

    func testMissingTokenCatalogDoesNotTurnACachedPortfolioIntoAnEmptyWallet() async {
        let f = make(cached: true)
        let tokens = f.assets.items
        f.assets.items = []
        f.subject.start()
        await wait { f.subject.finishedPasses == 1 }
        XCTAssertTrue(f.subject.snapshot.isLoading)
        XCTAssertTrue(f.reader.calls.isEmpty)
        XCTAssertEqual(f.cache.reads["wallet-a"]?.sora2?[f.xor]?.free, 5)
        f.assets.items = tokens
        f.subject.refreshAll()
        await wait { f.subject.finishedPasses == 2 }
        XCTAssertFalse(f.subject.snapshot.isLoading)
        XCTAssertEqual(f.subject.snapshot.holdings.first?.amount, 10)
    }

    func testAnAlreadyVisibleTabReceivesTheReplacementTabsBalanceAndInventory() async {
        let f = make()
        f.repository.accounts.append(LiveReadFixture.account("wallet-b", order: 1))
        f.subject.start()
        await settled(f)
        f.repository.accounts = [LiveReadFixture.account("wallet-b")]
        SelectedWalletSettings.shared.commitInternalValue(f.repository.accounts[0])
        let reader = LiveReadBalances()
        reader.value = .success([f.xor: PortfolioRawBalance(free: 42, reserved: 0, frozen: 0)])
        let next = replacementTab(f, reader: reader)
        next.refreshAll()
        await wait { next.finishedPasses == 1 }
        XCTAssertEqual(f.subject.snapshot.wallets.map(\.id), ["wallet-b"])
        XCTAssertEqual(f.subject.snapshot.wallets.first?.isSelected, true)
        XCTAssertEqual(f.subject.snapshot.holdings.map(\.amount), [42])
    }

    private func checkLateQuote(_ quote: String?, file: StaticString = #filePath, line: UInt = #line) async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let f = make(store: PortfolioReadStore(defaults: defaults))
        if let quote {
            f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity(quote))], marketCapInfo: [])
        }
        f.prices.held = true
        f.subject.start()
        await wait { f.prices.waiting == 1 && f.subject.finishedPasses == 1 }
        f.subject.stop()
        let fresh = LiveReadPrices()
        fresh.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("3"))], marketCapInfo: [])
        let next = replacementTab(f, prices: fresh)
        defer { next.stop() }
        next.start()
        await wait { next.snapshot.holdings.first?.token.priceUSD == 3 }
        let expected = f.cache.prices
        f.prices.release()
        await wait { f.prices.answered == 1 }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(f.cache.prices, expected, file: file, line: line)
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.prices, expected, file: file, line: line)
        XCTAssertEqual(next.snapshot.holdings.first?.token.priceUSD, 3, file: file, line: line)
        XCTAssertNil(next.snapshot.pricesAsOf, file: file, line: line)
    }

    func testLatePriceFromPreviousTabCannotReplaceTheNewerQuote() async throws {
        try await checkLateQuote("2")
    }

    func testLatePriceFailureFromPreviousTabCannotMarkTheNewerQuoteStale() async throws {
        try await checkLateQuote(nil)
    }

    func testQueuedPriceReadCannotSupersedeAReplacementTab() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let f = make(store: PortfolioReadStore(defaults: defaults))
        f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("2"))], marketCapInfo: [])
        f.prices.held = true
        f.subject.start()
        await wait { f.prices.waiting == 1 && f.subject.finishedPasses == 1 }
        f.subject.refreshAll()
        await wait { f.subject.finishedPasses == 2 }
        f.subject.stop()

        let fresh = LiveReadPrices()
        fresh.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("3"))], marketCapInfo: [])
        let next = replacementTab(f, prices: fresh)
        defer { next.stop() }
        next.start()
        await wait { next.snapshot.holdings.first?.token.priceUSD == 3 }
        f.prices.held = false
        f.prices.release()
        await wait { !f.subject.isReadingPrices }
        XCTAssertEqual(f.prices.calls, [[f.xor]])
        XCTAssertEqual(next.snapshot.holdings.first?.token.priceUSD, 3)
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.prices.usd[f.xor], 3)
    }

    func testLateBalanceDiscoveryCannotRestartAnOlderTabsPriceRead() async throws {
        let f = make()
        f.reader.value = .success([f.val: PortfolioRawBalance(free: 4, reserved: 0, frozen: 0)])
        f.reader.held = true
        f.subject.start()
        await wait { f.prices.answered == 1 && !f.subject.isReadingPrices && f.reader.calls.count == 1 }
        f.subject.stop()
        let fresh = LiveReadPrices()
        fresh.info = PriceInfo(fiatData: [PIExactFiatData(id: f.val, priceUsd: try PIQuantity("3"))], marketCapInfo: [])
        let next = replacementTab(f, prices: fresh)
        defer { next.stop() }
        next.start()
        await wait { next.finishedPasses == 1 && f.cache.prices.usd[f.val] == 3 }
        f.reader.release()
        await wait { !f.subject.isReading && !f.subject.isReadingPrices }
        XCTAssertEqual(f.prices.calls, [[f.xor]])
        XCTAssertNil(f.cache.prices.asOf)
        XCTAssertEqual(next.snapshot.holdings.first?.token.priceUSD, 3)
    }

    func testRepeatedBalanceEventsReuseThePendingQuoteForTheSameTokens() async throws {
        let f = make()
        f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("2"))], marketCapInfo: [])
        f.prices.held = true
        f.subject.start()
        await wait { f.prices.waiting == 1 && f.subject.finishedPasses == 1 }
        f.subject.processBalanceChanged(event: WalletBalanceChanged())
        await wait { f.subject.finishedPasses == 2 }
        f.prices.held = false
        f.prices.release()
        await wait { !f.subject.isReadingPrices }
        XCTAssertEqual(f.reader.calls.count, 2)
        XCTAssertEqual(f.prices.calls, [[f.xor]])
        XCTAssertEqual(f.subject.snapshot.holdings.first?.token.priceUSD, 2)
    }

    func testForceRefreshStillQueuesOneNewPriceReadForTheSameTokens() async throws {
        let f = make()
        f.prices.held = true
        f.subject.start()
        await wait { f.prices.waiting == 1 && f.subject.finishedPasses == 1 }
        f.subject.refreshAll()
        await wait { f.subject.finishedPasses == 2 }
        f.subject.refreshAll()
        await wait { f.subject.finishedPasses == 3 }
        f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("4"))], marketCapInfo: [])
        f.prices.held = false
        f.prices.release()
        await wait { !f.subject.isReadingPrices }
        XCTAssertEqual(f.prices.calls, [[f.xor], [f.xor]])
        XCTAssertEqual(f.subject.snapshot.holdings.first?.token.priceUSD, 4)
    }

    func testBalanceDiscoveryWhilePricesAreBusyExpandsTheNextPriceRequest() async {
        let f = make()
        f.prices.held = true
        f.reader.held = true
        f.reader.value = .success([f.val: PortfolioRawBalance(free: 4, reserved: 0, frozen: 0)])
        f.subject.start()
        await wait { f.prices.waiting == 1 && f.reader.calls.count == 1 }
        f.reader.release()
        await wait { f.subject.finishedPasses == 1 }
        f.prices.held = false
        f.prices.release()
        await wait { !f.subject.isReadingPrices }
        XCTAssertEqual(f.prices.calls, [[f.xor], [f.xor, f.val]])
    }

    func testDisabledNetworkFailureDoesNotMakeTheCurrentWalletPartial() {
        let f = make(cached: true)
        f.cache.reads["wallet-a"]?.failed = [.minamoto]
        XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness.state, .live)
        XCTAssertEqual(f.subject.snapshot.wallets.first?.freshness.unreachable, [])
    }

    func testEnablingAnAccountOnAnotherNetworkReadsItBeforeTheNextMinute() async {
        let f = make(cached: true)
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        let account = NetworkAccount(walletId: "wallet-a", networkId: .taira, derivationVersion: 1,
                                     publicKey: Data(repeating: 3, count: 32), address: "taira-a")
        let nexus = LiveReadNexusRecorder()
        let source = LivePortfolioDataSource(assetManager: f.assets, sora2Reader: f.reader, nexusReader: nexus,
                                             accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                             priceService: f.prices, networkAccounts: { [account] })
        defer { source.stop() }
        source.start()
        await wait { source.finishedPasses == 1 }
        XCTAssertEqual(nexus.addresses, ["taira-a"])
        XCTAssertEqual(source.snapshot.holdings.first { $0.network == .taira }?.amount, 7)
    }

    func testReplacedNetworkAddressNeverInheritsThePreviousAddressBalance() async {
        let f = make()
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        func account(_ address: String, byte: UInt8) -> NetworkAccount {
            NetworkAccount(walletId: "wallet-a", networkId: .taira, derivationVersion: 1,
                           publicKey: Data(repeating: byte, count: 32), address: address)
        }
        var current = account("taira-old", byte: 3)
        let nexus = LiveReadNexusRecorder()
        let source = LivePortfolioDataSource(assetManager: f.assets, sora2Reader: f.reader, nexusReader: nexus,
                                             accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                             priceService: f.prices, networkAccounts: { [current] })
        defer { source.stop() }
        source.start()
        await wait { source.finishedPasses == 1 }
        XCTAssertEqual(source.snapshot.holdings.first { $0.network == .taira }?.amount, 7)
        source.stop()
        current = account("taira-new", byte: 4)
        nexus.amount = 19
        var displayed = [Decimal]()
        source.onChange = { snapshot in
            if snapshot.wallets.first?.addresses[.taira] == "taira-new",
               let holding = snapshot.holdings.first(where: { $0.network == .taira }) {
                displayed.append(holding.amount)
            }
        }
        source.start()
        await wait { source.finishedPasses == 2 }
        XCTAssertEqual(nexus.addresses, ["taira-old", "taira-new"])
        XCTAssertFalse(displayed.contains(7))
        XCTAssertEqual(displayed.last, 19)
    }

    func testSavedNetworkBalanceIsOnlyShownForTheAddressThatWasRead() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let f = make(store: PortfolioReadStore(defaults: defaults))
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        func account(_ address: String) -> NetworkAccount {
            NetworkAccount(walletId: "wallet-a", networkId: .taira, derivationVersion: 1,
                           publicKey: Data(repeating: 3, count: 32), address: address)
        }
        func source(_ cache: PortfolioReadCache, _ address: String) -> LivePortfolioDataSource {
            LivePortfolioDataSource(assetManager: f.assets, sora2Reader: f.reader, nexusReader: LiveReadNexusRecorder(),
                                    accountRepository: AnyDataProviderRepository(f.repository), cache: cache,
                                    priceService: f.prices, networkAccounts: { [account(address)] })
        }
        let first = source(f.cache, "taira-old")
        first.refreshAll()
        await wait { first.finishedPasses == 1 }
        let rebuilt = source(f.cache, "taira-new")
        XCTAssertEqual(rebuilt.snapshot.wallets.first?.addresses[.taira], "taira-new")
        XCTAssertNil(rebuilt.snapshot.holdings.first { $0.network == .taira })
        func saved(_ address: String) -> PortfolioSnapshot {
            source(PortfolioReadCache(store: PortfolioReadStore(defaults: defaults)), address).snapshot
        }
        XCTAssertEqual(saved("taira-old").holdings.first { $0.network == .taira }?.amount, 7)
        let changed = saved("taira-new")
        XCTAssertEqual(changed.holdings.first { $0.network == .sora2 }?.amount, 10)
        XCTAssertNil(changed.holdings.first { $0.network == .taira })
    }

    func testOlderNetworkCacheWithoutAnAddressKeepsOnlyTheWalletsNativeBalance() {
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let store = PortfolioReadStore(defaults: defaults)
        let f = make()
        let wallet = PortfolioWalletSource(id: "wallet-a", name: "First", order: 0, isSelected: true,
                                           visibleAssetIds: nil, orderedAssetIds: nil, addresses: [:])
        let read = PortfolioWalletReadState(sora2: [f.xor: PortfolioRawBalance(free: 5, reserved: 0, frozen: 0)],
                                            nexus: [.taira: 7], lastRead: Date())
        store.save(reads: ["wallet-a": read], prices: PortfolioPriceSource(), wallets: [wallet])
        let cache = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults))
        let account = NetworkAccount(walletId: "wallet-a", networkId: .taira, derivationVersion: 1,
                                     publicKey: Data(repeating: 3, count: 32), address: "taira-new")
        let source = LivePortfolioDataSource(assetManager: f.assets, sora2Reader: f.reader, nexusReader: f.nexus,
                                             accountRepository: AnyDataProviderRepository(f.repository), cache: cache,
                                             priceService: f.prices, networkAccounts: { [account] })
        XCTAssertEqual(cache.reads["wallet-a"]?.nexus[.taira], 7)
        XCTAssertEqual(source.snapshot.holdings.first { $0.network == .sora2 }?.amount, 5)
        XCTAssertNil(source.snapshot.holdings.first { $0.network == .taira })
    }

    /// Five wallets on a cold start; this tab reads four at once and queues the fifth, which a
    /// newer tab begins reading meanwhile. Each tab still reads it when its turn comes (as on
    /// master): a tab never ends its first pass on a read it does not wait for.
    func testTheFirstPassDoesNotEndBeforeAQueuedWalletAnotherTabBeganIsRead() async {
        let f = make()
        f.repository.accounts = (0..<5).map { LiveReadFixture.account("w\($0)", order: Int16($0)) }
        SelectedWalletSettings.shared.commitInternalValue(LiveReadFixture.account("w0"))
        f.reader.holdAddresses(["w0", "w1", "w2", "w3"])
        var endedWithAnUnreadWallet = false
        f.subject.onChange = { snapshot in
            if !snapshot.isLoading, snapshot.wallets.contains(where: { $0.freshness.updatedAt == nil }) {
                endedWithAnUnreadWallet = true
            }
        }
        f.subject.start()
        await wait { f.reader.calls.count == 4 }
        // The newer tab begins the fifth wallet's read, and its node is slow.
        let reader = LiveReadBalances()
        reader.value = .success([f.xor: PortfolioRawBalance(free: 10, reserved: 0, frozen: 0)])
        reader.held = true
        let newer = LivePortfolioDataSource(assetManager: LiveReadAssets(), sora2Reader: reader, nexusReader: f.nexus,
                                            accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                            priceService: LiveReadPrices(), readDeadline: 15)
        defer { newer.stop(); reader.release() }
        newer.start()
        await wait { reader.calls.map(\.address) == ["w4"] }
        f.reader.release()
        await wait { f.subject.finishedPasses == 1 && !f.subject.isReading }
        XCTAssertTrue(f.reader.calls.contains { $0.address == "w4" }, "the queued wallet is read here too")
        XCTAssertFalse(endedWithAnUnreadWallet, "loading never ends with a wallet whose read is still pending")
        XCTAssertFalse(f.subject.snapshot.isLoading)
    }

    /// The queued wallet's Taira address is known to this tab only (the newer tab loaded the
    /// account list before it was added): this tab still reads it.
    func testAQueuedWalletIsReadOnEveryNetworkThisTabKnowsEvenWhenAnotherTabBeganItsRead() async {
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        let f = make()
        f.repository.accounts = (0..<5).map { LiveReadFixture.account("w\($0)", order: Int16($0)) }
        SelectedWalletSettings.shared.commitInternalValue(LiveReadFixture.account("w0"))
        let taira = NetworkAccount(walletId: "w4", networkId: .taira, derivationVersion: 1,
                                   publicKey: Data(repeating: 3, count: 32), address: "taira-w4")
        let nexus = LiveReadNexusRecorder()
        f.reader.holdAddresses(["w0", "w1", "w2", "w3"])
        let first = LivePortfolioDataSource(assetManager: f.assets, sora2Reader: f.reader, nexusReader: nexus,
                                            accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                            priceService: LiveReadPrices(), readDeadline: 15,
                                            networkAccounts: { [taira] })
        defer { first.stop() }
        first.start()
        await wait { f.reader.calls.count == 4 }
        let reader = LiveReadBalances()
        reader.value = .success([f.xor: PortfolioRawBalance(free: 10, reserved: 0, frozen: 0)])
        let newer = LivePortfolioDataSource(assetManager: LiveReadAssets(), sora2Reader: reader, nexusReader: nexus,
                                            accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                            priceService: LiveReadPrices(), readDeadline: 15,
                                            networkAccounts: { [] })
        defer { newer.stop() }
        newer.start()
        await wait { newer.finishedPasses == 1 }
        XCTAssertEqual(reader.calls.map(\.address), ["w4"])
        XCTAssertTrue(nexus.addresses.isEmpty)
        f.reader.release()
        await wait { first.finishedPasses == 1 && !first.isReading }
        XCTAssertEqual(nexus.addresses, ["taira-w4"])
        XCTAssertEqual(f.cache.reads["w4"]?.nexus[.taira], 7)
    }

    func testATokenListThatGrowsWhileTheTabIsAwayIsReadAtItsNextAppearance() async {
        let f = make()
        let full = f.assets.items
        f.assets.items = full.filter { $0.assetId == f.xor }
        f.reader.held = true
        f.subject.start()
        await wait { f.reader.calls.count == 1 }
        // The tab is left while the first read is under way, shown again for a moment (which
        // queues a pass) and left again; VAL is listed meanwhile.
        f.subject.stop()
        f.subject.start()
        f.subject.stop()
        f.assets.items = full
        f.reader.release()
        await wait { f.subject.finishedPasses == 1 && !f.subject.isReading }
        XCTAssertEqual(f.reader.calls.count, 1, "nothing is read while the tab is away")
        XCTAssertEqual(f.subject.finishedPasses, 1)
        XCTAssertTrue(f.subject.snapshot.isLoading, "VAL is unread: the first pass is not over")
        f.subject.start()
        await wait { f.reader.calls.count == 2 }
        XCTAssertEqual(f.reader.calls.last?.assets.map(\.id), [f.xor, f.val])
    }

    func testAnAnswerDroppedForANewerReadLeavesTheNewerReadsTokens() async {
        let f = make()
        let full = f.assets.items
        f.assets.items = full.filter { $0.assetId == f.xor }
        f.reader.held = true
        f.subject.start()
        await wait { f.reader.calls.count == 1 }
        // A newer Wallet tab reads the wallet with the full list while that read is under way.
        let reader = LiveReadBalances()
        reader.value = .success([f.xor: PortfolioRawBalance(free: 10, reserved: 0, frozen: 0),
                                 f.val: PortfolioRawBalance(free: 3, reserved: 0, frozen: 0)])
        let newer = LivePortfolioDataSource(assetManager: LiveReadAssets(), sora2Reader: reader, nexusReader: f.nexus,
                                            accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                            priceService: LiveReadPrices(), readDeadline: 15)
        defer { newer.stop() }
        newer.refreshAll()
        await wait { newer.finishedPasses == 1 }
        // The first tab's answer arrives late, for a shorter list: it is dropped, and so is its list.
        f.reader.release()
        await wait { f.subject.finishedPasses == 1 }
        XCTAssertEqual(f.cache.reads["wallet-a"]?.sora2?[f.val]?.free, 3)
        XCTAssertEqual(f.cache.reads["wallet-a"]?.sora2Coverage?.count, 2)
        // The newer tab finds the wallet read for every token a moment ago: nothing is read again.
        newer.start()
        await wait { newer.finishedPasses == 2 }
        XCTAssertEqual(reader.calls.count, 1)
    }

    func testATokenListThatGrowsDuringTheFirstPassKeepsLoadingAndIsReadAtOnce() async {
        let f = make()
        let full = f.assets.items
        f.assets.items = full.filter { $0.assetId == f.xor }
        f.reader.held = true
        f.subject.start()
        await wait { f.reader.calls.count == 1 }
        XCTAssertEqual(f.reader.calls.first?.assets.map(\.id), [f.xor])
        // The full list arrives while the node is still answering the first read.
        f.assets.items = full
        var finishedWithoutVal = false
        f.subject.onChange = { snapshot in
            if !snapshot.isLoading, !snapshot.holdings.contains(where: { $0.token.id == f.val }) { finishedWithoutVal = true }
        }
        f.reader.value = .success([f.xor: PortfolioRawBalance(free: 10, reserved: 0, frozen: 0),
                                   f.val: PortfolioRawBalance(free: 3, reserved: 0, frozen: 0)])
        f.reader.release()
        await wait { f.reader.calls.count == 2 }
        XCTAssertEqual(f.reader.calls.last?.assets.map(\.id), [f.xor, f.val], "the list that grew is read at once, not a minute later")
        await settled(f)
        XCTAssertEqual(f.subject.snapshot.holdings.first { $0.token.id == f.val }?.amount, 3)
        XCTAssertFalse(finishedWithoutVal, "the first pass is not over while a listed token is unread")
    }

    func testAnInvalidLockKeepsTheLastSuccessfulWalletRead() async {
        let f = make(cached: true)
        let original = f.cache.reads["wallet-a"]
        f.reader.value = .success([f.xor: PortfolioRawBalance(free: 9, reserved: 0, frozen: -1)])
        f.subject.refreshAll()
        await wait { f.subject.finishedPasses == 1 }
        let read = f.cache.reads["wallet-a"]
        XCTAssertEqual(read?.failed, [.sora2])
        XCTAssertEqual(read?.lastRead, original?.lastRead)
        XCTAssertEqual(read?.sora2, original?.sora2)
        XCTAssertEqual(f.subject.snapshot.holdings.first?.transferable, 5)
    }

    func testAZeroRefreshReplacesSavedHoldingsAndSurvivesAnOfflineRefresh() async {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let f = make(cached: true, store: PortfolioReadStore(defaults: defaults))
        f.reader.value = .success([f.xor: .zero])
        f.subject.refreshAll()
        await wait { f.subject.finishedPasses == 1 }
        XCTAssertTrue(f.subject.snapshot.holdings.isEmpty)
        XCTAssertEqual(f.cache.reads["wallet-a"]?.sora2, [:], "A successful empty read is distinct from no read")
        XCTAssertTrue(f.cache.reads["wallet-a"]?.sora2Coverage?.contains("\(f.xor):18") == true)
        f.reader.value = .failure(LiveReadError.offline)
        f.subject.refreshAll()
        await wait { f.cache.reads["wallet-a"]?.failed == [.sora2] }
        XCTAssertTrue(f.subject.snapshot.holdings.isEmpty)
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.reads["wallet-a"]?.sora2, [:])
    }
}

final class PortfolioReadStoreTests: XCTestCase {
    private let defaults = UserDefaults(suiteName: UUID().uuidString)!

    func testLegacyJSONAndMalformedBalanceTuple() throws {
        let json = #"{"wallets":{"a":{"sora2":{"valid":["1.234567890123456789","2","0"],"bad":["1","x","2","3"]},"nexus":{}}},"usd":{},"change":{}}"#
        defaults.set(Data(json.utf8), forKey: PortfolioReadStore.key)
        let loaded = try XCTUnwrap(PortfolioReadStore(defaults: defaults).load()?.reads["a"]?.sora2)
        XCTAssertEqual(loaded["valid"]?.free, Decimal(string: "1.234567890123456789"))
        XCTAssertNil(loaded["bad"])
    }

    func testMalformedAmountsDoNotInflateHoldingsOrLeaveTheWalletLive() throws {
        let json = """
        {"wallets":{"a":{"sora2":{"valid":["0","4","1"],"prefix":["42xyz","0","0"],
         "badLock":["1","0","-9"],"rounded":["1234567890123456789012345678901234567891","0","0"]},
         "nexus":{"minamoto":"-3","taira":"2"},"lastRead":100}},
         "usd":{"valid":"0.125","other":"1.9USD","bad":"-2"},"change":{"valid":"-1.5","bad":"2%"}}
        """
        defaults.set(Data(json.utf8), forKey: PortfolioReadStore.key)
        let loaded = try XCTUnwrap(PortfolioReadStore(defaults: defaults).load())
        let state = try XCTUnwrap(loaded.reads["a"])
        XCTAssertEqual(state.sora2, ["valid": PortfolioRawBalance(free: 0, reserved: 4, frozen: 1)])
        XCTAssertEqual(state.nexus, [.taira: 2])
        XCTAssertEqual(state.failed, [.sora2, .minamoto])
        let freshness = PortfolioFreshnessPolicy.freshness(lastRead: state.lastRead, failedNetworks: state.failed,
                                                           now: Date(timeIntervalSinceReferenceDate: 110))
        XCTAssertEqual(freshness.state, .partial)
        XCTAssertEqual(loaded.prices.usd, ["valid": Decimal(string: "0.125")!])
        XCTAssertEqual(loaded.prices.change, ["valid": -1.5])
    }

    func testCompressedCacheIsExactAndRejectsDamagedFrames() throws {
        let balances = Dictionary(uniqueKeysWithValues: (0..<128).map {
            ("asset-\($0)", PortfolioRawBalance(free: Decimal($0 + 1), reserved: 2, frozen: 3))
        })
        let reads = ["wallet": PortfolioWalletReadState(sora2: balances)]
        let store = PortfolioReadStore(defaults: defaults)
        store.save(reads: reads, prices: PortfolioPriceSource())
        let frame = try XCTUnwrap(defaults.data(forKey: PortfolioReadStore.key))
        XCTAssertEqual(frame.first, 1)
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.reads, reads)
        var tooLarge = frame, tooSmall = frame, damaged = frame
        tooLarge.replaceSubrange(1..<5, with: [0, 128, 0, 1]) // 8 MiB + 1
        tooSmall.replaceSubrange(1..<5, with: [0, 0, 0, 1])
        damaged[damaged.count - 1] ^= 1
        for invalid in [tooLarge, tooSmall, damaged, Data(frame.dropLast()), frame + Data([0])] {
            defaults.set(invalid, forKey: PortfolioReadStore.key)
            XCTAssertNil(store.load())
        }
        store.save(reads: reads, prices: PortfolioPriceSource())
        XCTAssertEqual(store.load()?.reads, reads)
    }

    func testAccountInventoryPurgesRemovedReadsFromMemoryAndDisk() throws {
        let store = PortfolioReadStore(defaults: defaults)
        let state = PortfolioWalletReadState(nexus: [.taira: 3])
        store.save(reads: ["kept": state, "removed": state], prices: PortfolioPriceSource())
        let cache = PortfolioReadCache(store: store)
        let kept = PortfolioWalletSource(id: "kept", name: "Kept", order: 0, isSelected: true,
                                         visibleAssetIds: nil, orderedAssetIds: nil, addresses: [:])
        cache.updateWallets([kept])
        XCTAssertEqual(cache.reads, ["kept": state])
        XCTAssertEqual(try XCTUnwrap(PortfolioReadStore(defaults: defaults).load()).reads, ["kept": state])
        cache.updateWallets([])
        XCTAssertTrue(try XCTUnwrap(PortfolioReadStore(defaults: defaults).load()).reads.isEmpty)
    }

    func testConfirmedInventoryPrunesWalletAddressesFromChartPreferences() {
        let preferences = PortfolioPreferences(defaults: defaults)
        preferences.scope = .wallet("removed")
        preferences.setSlots(["asset": 3], scope: .wallet("removed"), lens: .tokens)
        preferences.setSlots(["sora2": 2], scope: .wallet("removed"), lens: .networks)
        preferences.setSlots(["asset": 4], scope: .wallet("kept"), lens: .tokens)
        preferences.setSlots(["asset": 1], scope: .allWallets, lens: .tokens)
        preferences.setSlots(["removed": 2, "kept": 4], scope: .allWallets, lens: .wallets)
        var saved = defaults.dictionary(forKey: PortfolioPreferences.slotsKey)!
        saved["wallet:removed|wallets"] = ["removed": "invalid slot"]
        defaults.set(saved, forKey: PortfolioPreferences.slotsKey)
        let cache = PortfolioReadCache(preferences: preferences)
        // A launch starts with no wallets until the repository answers.
        XCTAssertEqual(preferences.scope, .wallet("removed"))

        let wallet = PortfolioWalletSource(id: "kept", name: "Kept", order: 0, isSelected: true,
                                           visibleAssetIds: nil, orderedAssetIds: nil, addresses: [:])
        cache.updateWallets([wallet])
        let reloaded = PortfolioPreferences(defaults: defaults)
        XCTAssertNil(reloaded.scope)
        XCTAssertNil(reloaded.slots(scope: .wallet("removed"), lens: .tokens))
        XCTAssertNil(reloaded.slots(scope: .wallet("removed"), lens: .networks))
        XCTAssertEqual(reloaded.slots(scope: .wallet("kept"), lens: .tokens), ["asset": 4])
        XCTAssertEqual(reloaded.slots(scope: .allWallets, lens: .wallets), ["kept": 4])
        XCTAssertEqual(reloaded.slots(scope: .allWallets, lens: .tokens), ["asset": 1])

        reloaded.scope = .wallet("kept")
        cache.updateWallets([wallet])
        XCTAssertEqual(preferences.scope, .wallet("kept"))
        cache.updateWallets([])
        XCTAssertNil(defaults.object(forKey: PortfolioPreferences.slotsKey))
        XCTAssertNil(preferences.scope)
    }

    func testCleanCacheStillNoticesRemovalAndDoesNotRecreateSavedData() {
        let cache = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults))
        _ = cache.adopt()
        cache.reads["old"] = PortfolioWalletReadState(lastRead: Date())
        cache.save()
        XCTAssertNotNil(defaults.data(forKey: PortfolioReadStore.key))
        defaults.removeObject(forKey: PortfolioReadStore.key)
        defaults.removeObject(forKey: PortfolioReadStore.markKey)
        cache.save()
        XCTAssertEqual(cache.forgotten, 1)
        XCTAssertTrue(cache.reads.isEmpty)
        cache.save()
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key))
    }

    func testNestedChangesAndRosterEditsSurviveUnchangedInventoryPasses() throws {
        let cache = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults))
        func wallet(_ name: String) -> PortfolioWalletSource {
            PortfolioWalletSource(id: "w", name: name, order: 0, isSelected: true, visibleAssetIds: nil,
                                  orderedAssetIds: [WalletAssetId.val.rawValue], addresses: [:])
        }
        cache.reads["w"] = PortfolioWalletReadState(sora2: [:])
        cache.updateWallets([wallet("First")])
        cache.updateWallets([wallet("First")])
        cache.save()
        cache.reads["w"]?.sora2?["token"] = PortfolioRawBalance(free: 12, reserved: 3, frozen: 1)
        cache.save()
        cache.prices.usd["token"] = 4
        cache.save()
        let stored = try XCTUnwrap(PortfolioReadStore(defaults: defaults).load())
        XCTAssertEqual(stored.reads, cache.reads)
        XCTAssertEqual(stored.prices, cache.prices)
        XCTAssertEqual(stored.wallets.first?.name, "First")
        cache.updateWallets([wallet("Renamed")])
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.wallets.first?.name, "Renamed")
    }

    func testOversizedReplacementDropsPreviousCache() {
        let store = PortfolioReadStore(defaults: defaults)
        store.save(reads: ["old": PortfolioWalletReadState()], prices: PortfolioPriceSource())
        XCTAssertNotNil(store.load())
        let tooLong = String(repeating: "a", count: 8 * 1024 * 1024)
        store.save(reads: [:], prices: PortfolioPriceSource(usd: [tooLong: 1]))
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key))
    }

    func testSmallerSaveRestoresTheRosterAfterAnOversizedWrite() throws {
        let cache = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults))
        let wallet = PortfolioWalletSource(id: "kept", name: "Kept", order: 0, isSelected: true,
                                           visibleAssetIds: nil, orderedAssetIds: nil, addresses: [:])
        cache.updateWallets([wallet])
        cache.prices.usd = [String(repeating: "x", count: 8 * 1024 * 1024): 1]
        cache.save()
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key))
        cache.prices.usd = ["token": 2]
        cache.save()
        let stored = try XCTUnwrap(PortfolioReadStore(defaults: defaults).load())
        XCTAssertEqual(stored.wallets.first?.id, wallet.id)
        XCTAssertEqual(stored.prices, cache.prices)
    }
}

/// A launch shows the wallets the last run listed, with their saved balances, before account storage
/// answers; the wallet network store decides which of them still exist.
extension LivePortfolioReadFlowTests {
    private func savedLaunch(roster: [String], reads: [String: Decimal], stored: [String]?,
                             lastRead: Date = Date(timeIntervalSinceNow: -3600), alsoHeld: [String: Decimal] = [:],
                             visibleAssetIds: [String]? = nil, orderedAssetIds: [String]? = nil)
        -> (f: LiveReadFixture, subject: LivePortfolioDataSource) {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let xor = WalletAssetId.xor.rawValue
        let wallets = roster.enumerated().map { index, id in
            PortfolioWalletSource(id: id, name: "Name \(id)", order: index, isSelected: false,
                                  visibleAssetIds: visibleAssetIds, orderedAssetIds: orderedAssetIds, addresses: [:])
        }
        PortfolioReadStore(defaults: defaults).save(
            reads: reads.mapValues { amount in
                PortfolioWalletReadState(sora2: alsoHeld.mapValues { PortfolioRawBalance(free: $0, reserved: 0, frozen: 0) }
                                            .merging([xor: PortfolioRawBalance(free: amount, reserved: 0, frozen: 0)]) { $1 },
                                         lastRead: lastRead)
            },
            prices: PortfolioPriceSource(), wallets: wallets)
        let f = make(store: PortfolioReadStore(defaults: defaults))
        let accounts = stored.map { ids in
            ids.map { NetworkAccount(walletId: $0, networkId: .sora2, derivationVersion: 1, publicKey: Data(), address: $0) }
        }
        let subject = LivePortfolioDataSource(assetManager: f.assets, sora2Reader: f.reader, nexusReader: f.nexus,
                                              accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                              priceService: f.prices, readDeadline: f.deadline,
                                              networkAccounts: { if let accounts { return accounts }; throw LiveReadError.offline })
        f.subject = subject // stopped and released by tearDown with the fixture
        return (f, subject)
    }

    func testALaunchShowsTheSavedWalletsAndBalancesBeforeAccountStorageAnswers() async {
        let read = Date(timeIntervalSinceNow: -3600)
        let (f, subject) = savedLaunch(roster: ["wallet-a", "wallet-b"], reads: ["wallet-a": 5, "wallet-b": 2],
                                       stored: ["wallet-a", "wallet-b"], lastRead: read)
        // Nothing has been asked of account storage yet.
        XCTAssertEqual(f.repository.fetches, 0)
        XCTAssertEqual(subject.snapshot.wallets.map(\.id), ["wallet-a", "wallet-b"])
        XCTAssertEqual(subject.snapshot.wallets.map(\.isSelected), [true, false])
        XCTAssertEqual(subject.snapshot.wallets.map(\.name), ["Name wallet-a", "Name wallet-b"])
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: subject.snapshot.holdings.map { ($0.walletId, $0.amount) }),
                       ["wallet-a": 5, "wallet-b": 2])
        XCTAssertTrue(subject.snapshot.isLoading, "saved balances are not this launch's reads")
        XCTAssertEqual(subject.snapshot.wallets.first?.freshness, .saved(read))
        // Account storage then replaces the list, and the reads replace the saved balances.
        f.repository.accounts = [LiveReadFixture.account("wallet-a"), LiveReadFixture.account("wallet-b", order: 1)]
        subject.start()
        for _ in 0..<250 where subject.snapshot.isLoading || f.prices.calls.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(subject.snapshot.isLoading)
        XCTAssertEqual(subject.snapshot.wallets.map(\.name), ["wallet-a", "wallet-b"])
        XCTAssertEqual(subject.snapshot.holdings.map(\.amount), [10, 10])
    }

    func testAWalletNoLongerInTheNetworkStoreIsLeftOutOfTheFirstFrame() {
        let (_, subject) = savedLaunch(roster: ["wallet-a", "wallet-b"], reads: ["wallet-a": 5, "wallet-b": 2],
                                       stored: ["wallet-a"])
        XCTAssertEqual(subject.snapshot.wallets.map(\.id), ["wallet-a"])
        XCTAssertEqual(subject.snapshot.holdings.map(\.walletId), ["wallet-a"])
    }

    func testTheFirstFrameNeedsEveryStoredWalletAndKeepsTheSavedOrder() {
        // A wallet added since the list was saved: a total without it would be too low.
        let (_, partial) = savedLaunch(roster: ["wallet-a"], reads: ["wallet-a": 5], stored: ["wallet-a", "wallet-b"])
        XCTAssertTrue(partial.snapshot.wallets.isEmpty)
        XCTAssertTrue(partial.snapshot.holdings.isEmpty)
        XCTAssertTrue(partial.snapshot.isLoading)
        // The selected wallet (wallet-a) need not come first.
        let (_, whole) = savedLaunch(roster: ["wallet-b", "wallet-a"], reads: ["wallet-a": 5, "wallet-b": 2],
                                     stored: ["wallet-a", "wallet-b"])
        XCTAssertEqual(whole.snapshot.wallets.map(\.id), ["wallet-b", "wallet-a"])
        XCTAssertEqual(whole.snapshot.wallets.map(\.isSelected), [false, true])
    }

    func testATokenHiddenInTheAssetListStaysHiddenInTheFirstFrame() {
        let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue
        let other = "0x00a1b2c3d4e5f60000000000000000000000000000000000000000000000beef"
        let (f, subject) = savedLaunch(roster: ["wallet-a"], reads: ["wallet-a": 5], stored: ["wallet-a"],
                                       alsoHeld: [val: 3], visibleAssetIds: [xor, other], orderedAssetIds: [xor, other, val])
        // Only the app's default tokens of the lists are saved (an account's lists name every token).
        XCTAssertEqual(f.cache.savedWallets.first?.orderedAssetIds, [xor, val])
        XCTAssertEqual(f.cache.savedWallets.first?.visibleAssetIds, [xor])
        let shown = Dictionary(uniqueKeysWithValues: subject.snapshot.holdings.map { ($0.token.id, $0.isHidden) })
        XCTAssertEqual(shown, [xor: false, val: true])
    }

    func testOnlyTheDefaultTokensOfAnAssetListAreSaved() {
        let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue
        XCTAssertNil(PortfolioReadStore.defaultTokens(nil))
        XCTAssertEqual(PortfolioReadStore.defaultTokens([]), [])
        XCTAssertEqual(PortfolioReadStore.defaultTokens(["0xabc", val, "0xdef", xor]), [val, xor])
        XCTAssertEqual(PortfolioReadStore.defaultTokens(["0xabc"]), ["0xabc"], "a list that was not empty stays so")
    }

    func testASaveBeforeAccountStorageAnswersKeepsTheSavedList() {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let listed = ["wallet-a", "wallet-b"].enumerated().map { index, id in
            PortfolioWalletSource(id: id, name: id, order: index, isSelected: false, visibleAssetIds: nil,
                                  orderedAssetIds: nil, addresses: [:])
        }
        PortfolioReadStore(defaults: defaults).save(reads: [:], prices: PortfolioPriceSource(), wallets: listed)
        let cache = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults))
        XCTAssertEqual(cache.savedWallets.map(\.id), ["wallet-a", "wallet-b"])
        // Prices answer first: that save knows no list of this run.
        cache.prices.readAt = Date()
        cache.save()
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.wallets.map(\.id), ["wallet-a", "wallet-b"])
        // Account storage's list replaces it.
        cache.wallets = [listed[1]]
        cache.save()
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.wallets.map(\.id), ["wallet-b"])
    }

    func testASavedListWithoutTheSelectedWalletIsNotShown() {
        // Forget all, then another wallet imported: the list belongs to wallets that are gone.
        let (_, gone) = savedLaunch(roster: ["wallet-b", "wallet-c"], reads: ["wallet-b": 2],
                                       stored: ["wallet-a", "wallet-b", "wallet-c"])
        XCTAssertTrue(gone.snapshot.wallets.isEmpty)
        XCTAssertTrue(gone.snapshot.holdings.isEmpty)
        XCTAssertTrue(gone.snapshot.isLoading)
        // The selected wallet is listed but no longer stored.
        let (_, unstored) = savedLaunch(roster: ["wallet-a", "wallet-b"], reads: ["wallet-a": 5], stored: ["wallet-b"])
        XCTAssertTrue(unstored.snapshot.wallets.isEmpty)
    }

    func testAnUnreadableNetworkStoreLeavesTheFirstFrameToAccountStorage() async {
        let (f, subject) = savedLaunch(roster: ["wallet-a"], reads: ["wallet-a": 5], stored: nil)
        XCTAssertTrue(subject.snapshot.wallets.isEmpty)
        XCTAssertTrue(subject.snapshot.isLoading)
        f.reader.held = true
        subject.start()
        for _ in 0..<250 where subject.snapshot.holdings.first?.amount != 5 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(subject.snapshot.holdings.first?.amount, 5, "account storage shows the saved balance, as before")
        XCTAssertTrue(subject.snapshot.isLoading)
    }

    func testTheAccountListIsSavedForTheNextLaunchAndKeptBySavesWithoutOne() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let f = make(store: PortfolioReadStore(defaults: defaults))
        f.repository.accounts = [LiveReadFixture.account("wallet-b", order: 2), LiveReadFixture.account("wallet-a", order: 1)]
        f.subject.start()
        await settled(f)
        let saved = try XCTUnwrap(PortfolioReadStore(defaults: defaults).load())
        XCTAssertEqual(saved.wallets.map(\.id), ["wallet-a", "wallet-b"])
        XCTAssertEqual(saved.wallets.map(\.order), [0, 1])
        XCTAssertEqual(saved.wallets.map(\.isSelected), [false, false], "the selection is this launch's")
        XCTAssertEqual(saved.wallets.first?.visibleAssetIds, [])
        // A save that knows no list (account storage not read yet in that run) keeps the saved one.
        let store = PortfolioReadStore(defaults: defaults)
        _ = store.load()
        store.save(reads: [:], prices: PortfolioPriceSource())
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.wallets.map(\.id), ["wallet-a", "wallet-b"])
    }

    func testSavedReadsFromEarlierBuildsWithoutAListStillLoad() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let earlier = #"{"wallets":{"w":{"sora2":{"x":["1","0","0"]},"nexus":{}}},"usd":{},"change":{}}"#
        defaults.set(Data(earlier.utf8), forKey: PortfolioReadStore.key)
        let loaded = try XCTUnwrap(PortfolioReadStore(defaults: defaults).load())
        XCTAssertEqual(loaded.reads["w"]?.sora2?["x"]?.free, 1)
        XCTAssertTrue(loaded.wallets.isEmpty)
    }
}
/// Forgetting the last wallet removes everything the app saved. Nothing this process still holds of the
/// forgotten wallets is written back, shown again, or shown beside the wallet set up next.
extension LivePortfolioReadFlowTests {
    /// A source built on saved settings of its own, and what forgetting the last wallet does to them.
    /// `read`: it has read its wallets and saved them before the test goes on.
    private func source(also others: [String] = [], read: Bool = true) async
        -> (f: LiveReadFixture, defaults: UserDefaults, forgetAll: () -> Void) {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let f = make(store: PortfolioReadStore(defaults: defaults))
        f.repository.accounts += others.enumerated().map { LiveReadFixture.account($1, order: Int16($0 + 1)) }
        if read {
            f.subject.start()
            await settled(f)
            XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.wallets.map(\.id), ["wallet-a"] + others)
        } else {
            _ = f.subject
        }
        return (f, defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    private func nothingIsSaved(_ defaults: UserDefaults, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key), "the forgotten wallets' names and balances stay removed",
                     file: file, line: line)
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.markKey), file: file, line: line)
    }

    func testABalanceReadUnderWayWhenTheLastWalletIsForgottenSavesAndShowsNothing() async {
        let (f, defaults, forgetAll) = await source()
        f.reader.value = .success([f.xor: PortfolioRawBalance(free: 77, reserved: 0, frozen: 0)])
        f.reader.held = true
        f.subject.refreshAll()
        await wait { f.reader.calls.count == 2 }
        let passes = f.subject.finishedPasses
        var shownAfter = [PortfolioSnapshot]()
        f.subject.onChange = { shownAfter.append($0) }
        forgetAll()
        f.reader.release()
        await wait { f.subject.finishedPasses > passes }
        try? await Task.sleep(nanoseconds: 30_000_000)
        nothingIsSaved(defaults)
        XCTAssertTrue(shownAfter.isEmpty, "the answer that came after the forgetting is not shown")
        XCTAssertTrue(f.cache.wallets.isEmpty)
        XCTAssertTrue(f.cache.reads.isEmpty)
        XCTAssertEqual(f.cache.forgotten, 1)
    }

    func testAPriceReadUnderWayWhenTheLastWalletIsForgottenSavesNothing() async throws {
        let (f, defaults, forgetAll) = await source()
        f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("2"))], marketCapInfo: [])
        f.prices.held = true
        f.subject.refreshAll()
        await wait { f.prices.waiting == 1 && !f.subject.isReading }
        forgetAll()
        f.prices.release()
        await wait { f.prices.answered == 2 }
        try? await Task.sleep(nanoseconds: 60_000_000)
        nothingIsSaved(defaults)
        XCTAssertTrue(f.cache.reads.isEmpty)
        XCTAssertNil(f.cache.prices.usd[f.xor])
    }

    func testAnAccountListAnsweringAfterTheLastWalletIsForgottenIsNeitherSavedNorRead() async {
        let (f, defaults, forgetAll) = await source()
        let passes = f.subject.finishedPasses
        // Account storage has read the list, and answers after the wallet is forgotten.
        let answer = f.repository.holdAnswers()
        defer { answer.signal() }
        f.subject.refreshAll()
        await wait { f.repository.fetches == 2 }
        forgetAll()
        answer.signal()
        await wait { f.subject.finishedPasses > passes }
        try? await Task.sleep(nanoseconds: 30_000_000)
        nothingIsSaved(defaults)
        XCTAssertEqual(f.reader.calls.count, 1, "the forgotten wallet is not read again")
        XCTAssertTrue(f.cache.wallets.isEmpty)
    }

    func testAWalletForgottenBeforeItsFirstAccountListAnswersIsNotSaved() async {
        // Nothing was ever saved for this wallet: its first list is still on its way.
        let (f, defaults, forgetAll) = await source(read: false)
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key))
        let answer = f.repository.holdAnswers()
        defer { answer.signal() }
        f.subject.start()
        await wait { f.repository.fetches == 1 }
        forgetAll()
        answer.signal()
        await wait { f.subject.finishedPasses == 1 }
        try? await Task.sleep(nanoseconds: 30_000_000)
        nothingIsSaved(defaults)
        XCTAssertTrue(f.reader.calls.isEmpty)
        XCTAssertTrue(f.subject.snapshot.wallets.isEmpty)
    }

    func testAWalletSetUpAfterForgettingAllShowsAndSavesNothingOfTheForgottenOnes() async {
        let (f, defaults, forgetAll) = await source(also: ["wallet-b"])
        XCTAssertEqual(f.cache.wallets.map(\.id), ["wallet-a", "wallet-b"])
        f.subject.stop()
        forgetAll()
        // The same phrase is imported again: wallet-a is selected, wallet-b is gone.
        f.repository.accounts = [LiveReadFixture.account("wallet-a")]
        let next = nextSource(f)
        defer { next.stop() }
        XCTAssertTrue(next.snapshot.wallets.isEmpty, "nothing held in memory of the forgotten wallets is shown")
        XCTAssertTrue(next.snapshot.holdings.isEmpty)
        XCTAssertTrue(next.snapshot.isLoading)
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key))
        next.start()
        for _ in 0..<250 where next.snapshot.isLoading { try? await Task.sleep(nanoseconds: 10_000_000) }
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(next.snapshot.wallets.map(\.id), ["wallet-a"])
        let saved = PortfolioReadStore(defaults: defaults).load()
        XCTAssertEqual(saved?.wallets.map(\.id), ["wallet-a"], "the wallet set up next is saved as usual")
        XCTAssertEqual(saved?.reads.keys.sorted(), ["wallet-a"])
        // The data source of the forgotten wallets, were it still alive, reads, shows and saves nothing more.
        let calls = f.reader.calls.count, passes = f.subject.finishedPasses
        let currentInventoryRequest = f.cache.inventoryRequest
        var shown = 0
        f.subject.onChange = { _ in shown += 1 }
        f.subject.refreshAll()
        await wait { f.subject.finishedPasses > passes }
        XCTAssertEqual(f.cache.inventoryRequest, currentInventoryRequest,
                       "A forgotten wallet cannot supersede the new wallet’s inventory request")
        XCTAssertEqual(f.reader.calls.count, calls)
        XCTAssertEqual(shown, 0)
        XCTAssertEqual(f.cache.wallets.map(\.id), ["wallet-a"])
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.wallets.map(\.id), ["wallet-a"])
    }

    func testALatePriceOfForgottenWalletsDoesNotReplaceTheNextWalletsPrices() async throws {
        let (f, defaults, forgetAll) = await source()
        f.prices.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("2"))], marketCapInfo: [])
        f.prices.held = true
        f.subject.refreshAll()
        await wait { f.prices.waiting == 1 && !f.subject.isReading }
        f.subject.stop()
        forgetAll()
        // The next wallet is set up and reads its own price while the old answer is still out.
        let fresh = LiveReadPrices()
        fresh.info = PriceInfo(fiatData: [PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("3"))], marketCapInfo: [])
        let next = nextSource(f, prices: fresh)
        defer { next.stop() }
        next.start()
        for _ in 0..<250 where next.snapshot.holdings.first?.token.priceUSD != 3 { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(next.snapshot.holdings.first?.token.priceUSD, 3)
        f.prices.release()
        await wait { f.prices.answered == 2 }
        try? await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(f.cache.prices.usd[f.xor], 3, "the forgotten wallets' late price is dropped")
        XCTAssertEqual(next.snapshot.holdings.first?.token.priceUSD, 3)
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.prices.usd[f.xor], 3)
    }

    /// The data source of the wallet set up next, on the same shared cache.
    private func nextSource(_ f: LiveReadFixture, prices: PriceInfoServiceProtocol? = nil) -> LivePortfolioDataSource {
        let stored = [NetworkAccount(walletId: "wallet-a", networkId: .sora2, derivationVersion: 1, publicKey: Data(),
                                     address: "wallet-a")]
        return LivePortfolioDataSource(assetManager: f.assets, sora2Reader: f.reader, nexusReader: f.nexus,
                                       accountRepository: AnyDataProviderRepository(f.repository), cache: f.cache,
                                       priceService: prices ?? f.prices, readDeadline: f.deadline,
                                       networkAccounts: { stored })
    }

    func testTheCacheDropsForgottenWalletsAndThenSavesTheNextOnes() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        func listed(_ id: String) -> PortfolioWalletSource {
            PortfolioWalletSource(id: id, name: id, order: 0, isSelected: false, visibleAssetIds: nil,
                                  orderedAssetIds: nil, addresses: [:])
        }
        let balance = PortfolioWalletReadState(sora2: [WalletAssetId.xor.rawValue: PortfolioRawBalance(free: 5, reserved: 0, frozen: 0)],
                                               lastRead: Date())
        // A first run has saved nothing: that is not a forgotten wallet.
        let first = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults))
        XCTAssertEqual(first.adopt(), 0)
        first.wallets = [listed("wallet-a")]
        first.reads = ["wallet-a": balance]
        first.save()
        XCTAssertFalse(first.dropIfForgotten())
        // The next launch loads it; an update from a build that saved no mark is no forgetting either.
        defaults.removeObject(forKey: PortfolioReadStore.markKey)
        let cache = PortfolioReadCache(store: PortfolioReadStore(defaults: defaults))
        XCTAssertEqual(cache.adopt(), 0)
        XCTAssertEqual(cache.savedWallets.map(\.id), ["wallet-a"])
        XCTAssertNotNil(defaults.object(forKey: PortfolioReadStore.markKey))
        // Then the last wallet is forgotten.
        defaults.removePersistentDomain(forName: suite)
        cache.prices.readAt = Date()
        cache.save()
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key))
        XCTAssertEqual(cache.forgotten, 1)
        XCTAssertTrue(cache.savedWallets.isEmpty)
        XCTAssertTrue(cache.reads.isEmpty)
        XCTAssertNil(cache.prices.readAt)
        // The wallet set up next is saved as usual, and is not taken for a forgotten one.
        XCTAssertEqual(cache.adopt(), 1)
        cache.wallets = [listed("wallet-b")]
        cache.reads = ["wallet-b": balance]
        cache.save()
        XCTAssertEqual(PortfolioReadStore(defaults: defaults).load()?.wallets.map(\.id), ["wallet-b"])
        XCTAssertEqual(cache.forgotten, 1)
        XCTAssertEqual(cache.wallets.map(\.id), ["wallet-b"])
    }

    func testAWriteThatRacesTheForgettingIsTakenBack() {
        // The wallet is forgotten off the main thread: here, between a save's check and its write.
        let suite = UUID().uuidString
        let defaults = ForgottenWhileWriting(suiteName: suite)!
        let store = PortfolioReadStore(defaults: defaults)
        store.watchForRemoval()
        defaults.beforeWriting = { defaults.removePersistentDomain(forName: suite) }
        store.save(reads: ["wallet-a": PortfolioWalletReadState(lastRead: Date())], prices: PortfolioPriceSource())
        XCTAssertNil(defaults.object(forKey: PortfolioReadStore.key))
        XCTAssertTrue(store.wasRemoved)
    }
}

/// Defaults in which everything saved is removed just before a given write lands.
private final class ForgottenWhileWriting: UserDefaults {
    var beforeWriting: (() -> Void)?
    override func set(_ value: Any?, forKey defaultName: String) {
        if defaultName == PortfolioReadStore.key, let wipe = beforeWriting {
            beforeWriting = nil
            wipe()
        }
        super.set(value, forKey: defaultName)
    }
}
private enum LiveReadError: Error { case offline }
@MainActor
private final class LiveReadFixture {
    let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue
    let repository = LiveReadRepository(), reader = LiveReadBalances(), nexus = LiveReadNexus(), prices = LiveReadPrices(), assets = LiveReadAssets()
    let cache: PortfolioReadCache, deadline: TimeInterval
    lazy var subject = LivePortfolioDataSource(assetManager:assets,sora2Reader:reader,nexusReader:nexus,accountRepository:AnyDataProviderRepository(repository),cache:cache,priceService:prices,readDeadline:deadline)
    init(cached:Bool,store:PortfolioReadStore?,deadline:TimeInterval) { cache = PortfolioReadCache(store:store); self.deadline = deadline; repository.accounts = [Self.account("wallet-a")]; reader.value = .success([xor:PortfolioRawBalance(free:10,reserved:0,frozen:0)]); if cached { cache.wallets = [PortfolioWalletSource(id:"wallet-a",name:"First",order:0,isSelected:true,visibleAssetIds:nil,orderedAssetIds:nil,addresses:[:])]; cache.reads["wallet-a"] = PortfolioWalletReadState(sora2:[xor:PortfolioRawBalance(free:5,reserved:0,frozen:0)],lastRead:Date(),lastAttempt:Date()) } }
    nonisolated static func account(_ address:String,order:Int16 = 0)->AccountItem { AccountItem(address:address,cryptoType:.sr25519,networkType:Chain.sora.addressType(),username:address,publicKeyData:Data(repeating:3,count:32),settings:AccountSettings(visibleAssetIds:[],orderedAssetIds:[]),order:order,isSelected:false) }
}
private final class LiveReadRepository: DataProviderRepositoryProtocol {
    typealias Model = AccountItem
    var accounts = [AccountItem](), failure:Error?, writes = 0, fetches = 0
    private let lock = NSLock()
    private var thrownCount = 0
    /// How many account list reads have failed, counted when the operation throws.
    var thrown:Int { lock.lock(); defer { lock.unlock() }; return thrownCount }
    private func countThrown() { lock.lock(); thrownCount += 1; lock.unlock() }
    // The answer is fixed when the read is asked for: a test that changes it afterwards changes the next read.
    var fetchDependency: Operation?
    func fetchAllOperation(with options: RepositoryFetchOptions) -> BaseOperation<[AccountItem]> {
        fetches += 1
        let failure = self.failure, accounts = self.accounts, held = self.held
        let operation = ClosureOperation<[AccountItem]> { [weak self] in
            held?.wait()
            held?.signal()
            if let failure { self?.countThrown(); throw failure }
            return accounts
        }
        if let fetchDependency { operation.addDependency(fetchDependency) }
        return operation
    }
    private var held: DispatchSemaphore?
    /// The reads asked for from now on have their answer (fixed when asked) but give it only after `signal()`.
    func holdAnswers()->DispatchSemaphore { let gate = DispatchSemaphore(value:0); held = gate; return gate }
    func fetchOperation(by ids:@escaping()throws->[String],options:RepositoryFetchOptions)->BaseOperation<[AccountItem]>{ ClosureOperation{[]} }
    func fetchOperation(by id:@escaping()throws->String,options:RepositoryFetchOptions)->BaseOperation<AccountItem?>{ ClosureOperation{nil} }
    func fetchOperation(by request:RepositorySliceRequest,options:RepositoryFetchOptions)->BaseOperation<[AccountItem]>{ClosureOperation{[]}}
    func saveOperation(_ update:@escaping()throws->[AccountItem],_ delete:@escaping()throws->[String])->BaseOperation<Void>{writes += 1;return ClosureOperation{}}
    func saveBatchOperation(_ update:@escaping()throws->[AccountItem],_ delete:@escaping()throws->[String])->BaseOperation<Void>{writes += 1;return ClosureOperation{}}
    func replaceOperation(_ models:@escaping()throws->[AccountItem])->BaseOperation<Void>{writes += 1;return ClosureOperation{}}
    func fetchCountOperation()->BaseOperation<Int>{ClosureOperation{self.accounts.count}}
    func deleteAllOperation()->BaseOperation<Void>{writes += 1;return ClosureOperation{}}
}
private final class LiveReadBalances: PortfolioSora2BalanceReading {
    struct Call { let address:String; let assets:[(id:String,precision:Int16)] }
    // Wallets are read side by side, so calls can arrive on several threads at once.
    private let lock = NSLock()
    private var recorded = [Call](), heldAddresses = Set<String>(), pending = [CheckedContinuation<Void,Never>]()
    var value:Result<[String:PortfolioRawBalance],Error> = .success([:]), held = false
    var calls:[Call] { locked { recorded } }
    func holdAddresses(_ addresses:Set<String>){ locked { heldAddresses = addresses } }
    private func locked<T>(_ work:()->T)->T { lock.lock(); defer { lock.unlock() }; return work() }
    private func holds(_ address:String)->Bool { held || heldAddresses.contains(address) }
    func balances(address:String,assets:[(id:String,precision:Int16)]) async throws->[String:PortfolioRawBalance] {
        let result:Result<[String:PortfolioRawBalance],Error> = locked { recorded.append(Call(address:address,assets:assets)); return value }
        if locked({ holds(address) }) { await withCheckedContinuation { (continuation:CheckedContinuation<Void,Never>) in let waits:Bool = locked { guard holds(address) else { return false }; pending.append(continuation); return true }; if !waits { continuation.resume() } } }
        return try result.get()
    }
    func release(){ let waiting:[CheckedContinuation<Void,Never>] = locked { held = false; heldAddresses = []; defer { pending = [] }; return pending }; waiting.forEach { $0.resume() } }
}
private final class LiveReadNexus: PortfolioNexusBalanceReading { var calls = 0; func xorBalance(account:NetworkAccount) async throws->Decimal { calls += 1; XCTFail("No Nexus read expected"); throw LiveReadError.offline } }
private final class LiveReadNexusRecorder: PortfolioNexusBalanceReading {
    var amount: Decimal = 7
    private let lock = NSLock()
    private var recorded = [String]()
    var addresses: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
    private func record(_ address: String) { lock.lock(); recorded.append(address); lock.unlock() }
    func xorBalance(account: NetworkAccount) async throws -> Decimal { record(account.address); return amount }
}
private final class LiveReadPrices: PriceInfoServiceProtocol {
    private let lock = NSLock()
    private var pending = [CheckedContinuation<Void,Never>]()
    var calls = [[String]](), info = PriceInfo(fiatData:[],marketCapInfo:[]), held = false
    func getPriceInfo(for ids:[String]) async->PriceInfo { calls.append(ids); let answer = info; if held { await withCheckedContinuation { (continuation:CheckedContinuation<Void,Never>) in hold(continuation) } }; countAnswered(); return answer }
    private var answeredCount = 0
    /// Price reads being held, and price reads that have answered.
    var waiting:Int { lock.lock(); defer { lock.unlock() }; return pending.count }
    var answered:Int { lock.lock(); defer { lock.unlock() }; return answeredCount }
    private func countAnswered(){ lock.lock(); answeredCount += 1; lock.unlock() }
    private func hold(_ continuation:CheckedContinuation<Void,Never>){ lock.lock(); pending.append(continuation); lock.unlock() }
    func release(){ lock.lock(); let waiting = pending; pending = []; lock.unlock(); waiting.forEach { $0.resume() } }
}
private final class LiveReadAssets: AssetManagerProtocol {
    static var networkAssets:[AssetInfo] = []
    var items = [AssetInfo(id:WalletAssetId.xor.rawValue,symbol:"XOR",chainId:"",precision:18,icon:nil,displayName:"SORA",visible:true),AssetInfo(id:WalletAssetId.val.rawValue,symbol:"VAL",chainId:"",precision:6,icon:nil,displayName:"Validator",visible:true)]
    func assetInfo(for id:String)->AssetInfo?{items.first{$0.assetId == id}}
    func getAssetList()->[AssetInfo]?{items};func updateAssetList(_ list:[AssetInfo]){items = list};func saveAssetList(_ list:[AssetInfo]){XCTFail("Reads must not alter the catalog")};func sortedAssets(_ list:[WalletAsset],onlyVisible:Bool)->[WalletAsset]{list};func visibleCount()->UInt{UInt(items.count)};func setup(for accountSettings:SelectedWalletSettings){}
}
