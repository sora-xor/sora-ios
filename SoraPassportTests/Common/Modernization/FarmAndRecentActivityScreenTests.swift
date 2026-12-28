// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import Combine
import SoraFoundation
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class FarmAndRecentActivityScreenTests: XCTestCase {
    private var subscriptions = Set<AnyCancellable>()
    override func tearDown() { subscriptions.removeAll(); super.tearDown() }
    private func pause() async { try? await Task.sleep(nanoseconds: 35_000_000) }
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
    private func farm(_ id: String = "farm", title: String = "XOR-VAL", subtitle: String = "Reward PSWAP", apr: String? = "10%", percentage: String? = "20%", active: Bool = false, image: UIImage? = nil) -> FarmViewModel {
        FarmViewModel(identifier: id, title: title, subtitle: subtitle, baseAssetImage: image, targetAssetImage: image, rewardAssetImage: image, aprText: apr, percentageText: percentage, isFarmed: active)
    }
    func testFarmListShowsBothStatesWithCorrectAmountsAndAPR() {
        let cell = FarmListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: FarmListItem(title: "Farms", farmViewModels: [farm("idle"), farm("active", active: true)]))
        let rows = views(FarmView.self, in: cell); XCTAssertEqual(rows.count, 2); XCTAssertEqual(cell.titleLabel.text, "Farms")
        XCTAssertEqual(rows[0].roundedAprLabel.text, "10%"); XCTAssertFalse(rows[0].roundedAprLabel.isHidden); XCTAssertTrue(rows[0].secondaryInfoStackView.isHidden)
        XCTAssertTrue(rows[1].roundedAprLabel.isHidden); XCTAssertFalse(rows[1].secondaryInfoStackView.isHidden); XCTAssertEqual(rows[1].poolPercentageLabel.text, "20%")
    }
    func testFarmListUpdatesAndClearsRowsWithoutAccumulatingViews() {
        let cell = FarmListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: FarmListItem(title: "Old", farmViewModels: [farm("one"), farm("two")]))
        cell.set(item: FarmListItem(title: "New", farmViewModels: [farm("three", title: "Current")]))
        XCTAssertEqual(views(FarmView.self, in: cell).map { $0.titleLabel.text }, ["Current"])
        cell.set(item: FarmListItem(title: "Empty", farmViewModels: [])); XCTAssertTrue(views(FarmView.self, in: cell).isEmpty)
    }
    func testFarmListRoutesOnlyTheCurrentFarmAndHandler() throws {
        let cell = FarmListCell(style: .default, reuseIdentifier: nil); var old: [String] = []; var current: [String] = []
        cell.set(item: FarmListItem(title: "Old", farmViewModels: [farm("old")], tapHandler: { old.append($0) }))
        cell.set(item: FarmListItem(title: "Current", farmViewModels: [farm("current")], tapHandler: { current.append($0) }))
        try XCTUnwrap(views(FarmView.self, in: cell).first).sendActions(for: .touchUpInside)
        XCTAssertTrue(old.isEmpty); XCTAssertEqual(current, ["current"])
    }
    func testFarmMissingDataShimmersAndPopulatedImagesStopLoading() throws {
        let cell = FarmListCell(style: .default, reuseIdentifier: nil)
        cell.set(item: FarmListItem(title: "Pending", farmViewModels: [farm(apr: nil, percentage: nil)]))
        let pending = try XCTUnwrap(views(FarmView.self, in: cell).first)
        XCTAssertEqual(pending.roundedAprLabel.sora.loadingPlaceholder.type, .shimmer)
        let image = UIImage(systemName: "circle")!
        cell.set(item: FarmListItem(title: "Ready", farmViewModels: [farm(image: image)]))
        let loaded = try XCTUnwrap(views(FarmView.self, in: cell).first)
        XCTAssertEqual(loaded.firstCurrencyImageView.sora.loadingPlaceholder.type, .none)
        XCTAssertEqual(loaded.secondCurrencyImageView.sora.loadingPlaceholder.type, .none)
        XCTAssertEqual(loaded.rewardImageView.sora.loadingPlaceholder.type, .none)
        XCTAssertEqual(loaded.roundedAprLabel.sora.loadingPlaceholder.type, .none)
    }
    func testFarmIdentityIncludesTheStakedState() { XCTAssertNotEqual(farm(), farm(active: true)) }
    func testFarmIdentityIncludesTheDisplayedShare() { XCTAssertNotEqual(farm(), farm(percentage: "30%")) }
    func testFarmIdentityIncludesTheDisplayedNameAndReward() { XCTAssertNotEqual(farm(), farm(title: "XOR-PSWAP")); XCTAssertNotEqual(farm(), farm(subtitle: "Reward VAL")) }
    func testFarmIdentityIncludesLoadedImagesAndSupportsEqualValues() {
        let image = UIImage(systemName: "circle")!; XCTAssertNotEqual(farm(), farm(image: image)); XCTAssertEqual(farm(), farm()); XCTAssertEqual(Set([farm(), farm()]).count, 1)
    }
    func testFarmListIdentityPropagatesChangesToDisplayedRows() {
        XCTAssertNotEqual(FarmListItem(title: "Farms", farmViewModels: [farm()]), FarmListItem(title: "Farms", farmViewModels: [farm(active: true)]))
    }
    func testFarmViewUsesTheCurrentLanguageDirection() {
        let previous = LocalizationManager.shared.selectedLocalization; defer { LocalizationManager.shared.selectedLocalization = previous }
        LocalizationManager.shared.selectedLocalization = "ar"; let view = FarmView(); XCTAssertEqual(view.titleLabel.sora.alignment, .right)
        LocalizationManager.shared.selectedLocalization = "en"; let leftToRight = FarmView(); XCTAssertEqual(leftToRight.titleLabel.sora.alignment, .left)
    }
    private func row(_ hash: String, twoImages: Bool = false, status: TransactionBase.Status = .success) -> ActivityContentViewModel {
        ActivityContentViewModel(txHash: hash, title: hash, subtitle: "Today", typeTransactionImage: UIImage(systemName: "arrow.up"),
            firstAssetImageViewModel: UIImage(systemName: "circle"), secondAssetImageViewModel: UIImage(systemName: "square"),
            firstBalanceText: SoramitsuTextItem(text: "12 XOR", fontData: FontType.textM), status: status, isNeedTwoImage: twoImages)
    }
    private func service() -> (RecentActivityItemService, RecentScreenHistory, RecentScreenEvents, RecentScreenAssets) {
        let history = RecentScreenHistory(); let events = RecentScreenEvents(); let assets = RecentScreenAssets()
        return (RecentActivityItemService(assetId: "asset", viewModelFactory: RecentScreenFactory(), historyService: history, eventCenter: events, assetsProvider: assets), history, events, assets)
    }
    private func itemAndService(_ rows: [ActivityContentViewModel]) async -> (RecentActivityItem, RecentActivityItemService) {
        let (source, _, _, _) = service(); let item = RecentActivityItem(service: source); await pause(); source.historyViewModels = rows; return (item, source)
    }
    func testRecentActivityRendersOneAndTwoAssetRowsAndPendingStatus() async throws {
        let (item, source) = await itemAndService([row("one"), row("two", twoImages: true, status: .pending)])
        let cell = RecentActivityCell(style: .default, reuseIdentifier: nil); cell.set(item: item, context: nil); await pause()
        let rows = views(ActivityView.self, in: cell); XCTAssertEqual(rows.map { $0.titleLabel.text }, ["one", "two"])
        XCTAssertTrue(rows[0].secondCurrencyImageView.isHidden); XCTAssertFalse(rows[1].secondCurrencyImageView.isHidden)
        XCTAssertEqual(rows[1].amountUpLabel.attributedText?.string, "12 XOR"); XCTAssertFalse(rows[1].statusImageView.isHidden)
        withExtendedLifetime(source) {}
    }
    func testRecentActivityRebindingDisconnectsTheOldService() async {
        let (old, oldSource) = await itemAndService([row("old")]); let (current, currentSource) = await itemAndService([row("current")])
        let cell = RecentActivityCell(style: .default, reuseIdentifier: nil); cell.set(item: old, context: nil); await pause(); cell.set(item: current, context: nil); await pause()
        oldSource.historyViewModels = [row("stale")]; await pause(); XCTAssertEqual(views(ActivityView.self, in: cell).first?.titleLabel.text, "current")
        currentSource.historyViewModels = [row("updated")]; await pause(); XCTAssertEqual(views(ActivityView.self, in: cell).first?.titleLabel.text, "updated")
    }
    func testRecentActivityRebindingUsesOnlyTheCurrentNavigationActions() async throws {
        let (old, oldSource) = await itemAndService([row("old")]); let (current, currentSource) = await itemAndService([row("current")])
        var oldCalls = 0; var hashes: [String] = []; var full = 0; old.openActivityDetailsHandler = { _ in oldCalls += 1 }; old.openFullActivityHandler = { oldCalls += 1 }
        current.openActivityDetailsHandler = { hashes.append($0) }; current.openFullActivityHandler = { full += 1 }
        let cell = RecentActivityCell(style: .default, reuseIdentifier: nil); cell.set(item: old, context: nil); await pause(); cell.set(item: current, context: nil); await pause()
        try XCTUnwrap(views(ActivityView.self, in: cell).first).sendActions(for: .touchUpInside); try XCTUnwrap(views(SoramitsuButton.self, in: cell).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(oldCalls, 0); XCTAssertEqual(hashes, ["current"]); XCTAssertEqual(full, 1); withExtendedLifetime((oldSource, currentSource)) {}
    }
    func testRemovedRecentRowCannotSendItsHashToAReusedCell() async throws {
        let (old, oldService) = await itemAndService([row("old")])
        let (current, currentService) = await itemAndService([row("current")])
        let cell = RecentActivityCell(style: .default, reuseIdentifier: nil)
        var hashes: [String] = []
        current.openActivityDetailsHandler = { hashes.append($0) }
        cell.set(item: old, context: nil)
        let removed = try XCTUnwrap(views(ActivityView.self, in: cell).first)
        cell.set(item: current, context: nil)
        removed.sendActions(for: .touchUpInside)
        try XCTUnwrap(views(ActivityView.self, in: cell).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(hashes, ["current"])
        withExtendedLifetime((oldService, currentService)) {}
    }
    func testLoadingPreviewCannotOpenAnEmptyReceipt() async throws {
        let (item, service) = await itemAndService([ActivityContentViewModel()])
        let cell = RecentActivityCell(style: .default, reuseIdentifier: nil)
        item.openActivityDetailsHandler = { _ in XCTFail("Placeholder must not navigate") }
        cell.set(item: item, context: nil)
        try XCTUnwrap(views(ActivityView.self, in: cell).first).sendActions(for: .touchUpInside)
        withExtendedLifetime(service) {}
    }
    func testRecentActivityCanRecoverFromAnEmptyList() async {
        let (item, source) = await itemAndService([]); let cell = RecentActivityCell(style: .default, reuseIdentifier: nil); cell.set(item: item, context: nil); await pause()
        source.historyViewModels = [row("loaded")]; await pause(); XCTAssertEqual(views(ActivityView.self, in: cell).count, 1)
        let container = views(ActivityView.self, in: cell).first?.superview?.superview
        XCTAssertFalse((container?.constraints ?? []).contains { $0.isActive && $0.firstItem === container && $0.firstAttribute == .height && $0.secondItem == nil && $0.constant == 0 })
    }
    func testRecentHistoryRequestsTheCurrentAssetAndOnlyDisplaysThreeRows() async {
        let (source, history, _, _) = service(); history.transactions = (1...5).map { recentTransaction("tx\($0)") }
        source.setup(); await pause(); XCTAssertEqual(history.requests.map(\.0), [100]); XCTAssertEqual(history.requests.map(\.1), ["asset"])
        XCTAssertEqual(source.historyViewModels.map(\.txHash), ["tx1", "tx2", "tx3"])
    }
    func testUnsupportedActivityDoesNotUseOneOfTheThreeRecentSlots() async {
        let (source, history, _, _) = service()
        history.transactions = [RecentUnsupportedTransaction(base: recentTransaction("unsupported").base),
                                recentTransaction("one"), recentTransaction("two"), recentTransaction("three")]
        let updated = expectation(description: "renderable transactions")
        source.updateHandler = { updated.fulfill() }
        source.setup()
        await fulfillment(of: [updated], timeout: 2)
        XCTAssertEqual(source.historyViewModels.map(\.txHash), ["one", "two", "three"])
    }
    func testRecentHistoryResolvesDuplicatesBeforeLimitingTheList() async {
        let (source, history, _, _) = service()
        let hash = String(repeating: "ae", count: 32)
        history.transactions = [recentTransaction(hash.uppercased(), status: .pending),
                                recentTransaction("two"), recentTransaction("two"),
                                recentTransaction("three"), recentTransaction("0x" + hash)]
        let updated = expectation(description: "distinct transactions")
        source.updateHandler = { updated.fulfill() }
        source.setup()
        await fulfillment(of: [updated], timeout: 2)
        XCTAssertEqual(source.historyViewModels.map(\.txHash), ["0x" + hash, "two", "three"])
        XCTAssertEqual(source.historyViewModels.first?.status, .success)
    }
    func testNewPendingTransferRefreshesRecentActivityBeforeBalanceChanges() async {
        let (source, history, _, _) = service()
        let pending = recentTransaction("sent", status: .pending)
        history.transactions = [pending]
        let updated = expectation(description: "pending transfer")
        source.updateHandler = { updated.fulfill() }
        source.processNewTransactionCreated(event: NewTransactionCreatedEvent(item: pending, accountAddress: "fixture"))
        await fulfillment(of: [updated], timeout: 2)
        XCTAssertEqual(history.requests.map(\.1), ["asset"])
        XCTAssertEqual(source.historyViewModels.map(\.txHash), ["sent"])
        XCTAssertEqual(source.historyViewModels.first?.status, .pending)
    }
    func testUnrelatedPendingTransferDoesNotReloadThisAsset() async {
        let (source, history, _, _) = service()
        let other = recentTransaction("sent", status: .pending, assetId: "other")
        source.processNewTransactionCreated(event: NewTransactionCreatedEvent(item: other, accountAddress: "fixture"))
        await pause()
        XCTAssertTrue(history.requests.isEmpty)
    }
    func testRecentHistoryCompletionPublishesOnTheMainThread() async {
        let (source, history, _, _) = service(); history.transactions = [recentTransaction("loaded")]
        let published = expectation(description: "main publication")
        source.$historyViewModels.dropFirst().sink { _ in XCTAssertTrue(Thread.isMainThread); published.fulfill() }.store(in: &subscriptions)
        source.setup(); await fulfillment(of: [published], timeout: 2)
    }
    func testAFailedReadKeepsTheRowsOfAnEarlierOneAndNotifiesOnce() async {
        let (source, history, _, _) = service(); source.historyViewModels = [row("old")]; history.failure = URLError(.notConnectedToInternet)
        let published = expectation(description: "error publication"); source.updateHandler = { published.fulfill() }; source.setup(); await fulfillment(of: [published], timeout: 2)
        XCTAssertEqual(source.historyViewModels.map(\.txHash), ["old"])
        // Read again and really without activity: the rows go, and the card with them.
        history.failure = nil
        let again = expectation(description: "read again"); source.updateHandler = { again.fulfill() }; source.setup(); await fulfillment(of: [again], timeout: 2)
        XCTAssertTrue(source.historyViewModels.isEmpty); XCTAssertNil(source.gap)
    }
    /// Without a row the card says so and still leads to the whole list, unless there is really no activity.
    func testTheActivityCardStaysWhenItIsNotKnownWhetherThereIsActivity() async throws {
        let unavailable = R.string.localizable.activityErrorTitle(preferredLanguages: .currentLocale)
        for (failure, text) in [(URLError(.notConnectedToInternet) as Error?, unavailable as String?), (RecentActivityGap.unavailable, unavailable),
                                (RecentActivityGap.older, nil), (nil, nil)] {
            let (source, history, _, _) = service(); history.failure = failure
            let item = RecentActivityItem(service: source); var full = 0; item.openFullActivityHandler = { full += 1 }
            let cell = RecentActivityCell(style: .default, reuseIdentifier: nil); cell.set(item: item, context: nil)
            await pause(); await pause()
            XCTAssertTrue(views(ActivityView.self, in: cell).isEmpty)
            let height = cell.contentView.systemLayoutSizeFitting(CGSize(width: 390, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
            let button = views(SoramitsuButton.self, in: cell).first { !$0.isHidden && $0.superview?.superview?.isHidden == false }
            if failure == nil {
                XCTAssertNil(button); XCTAssertLessThan(height, 8)
            } else {
                try XCTUnwrap(button, "\(String(describing: failure))").sendActions(for: .touchUpInside)
                XCTAssertEqual(full, 1); XCTAssertGreaterThan(height, 60)
            }
            XCTAssertEqual(views(SoramitsuLabel.self, in: cell).contains { $0.text == unavailable }, text != nil)
            withExtendedLifetime(source) {}
        }
    }
    func testRecentHistoryOlderCompletionCannotReplaceTheLatestRefresh() async {
        let (source, history, _, _) = service(); history.suspends = true
        source.setup(); await pause(); source.setup(); await pause(); XCTAssertEqual(history.pendingCount, 2)
        history.complete(1, transactions: [recentTransaction("new")]); await pause()
        history.complete(0, transactions: [recentTransaction("old")]); await pause()
        XCTAssertEqual(source.historyViewModels.map(\.txHash), ["new"])
    }
    func testRecentHistoryReleasesEventAndBalanceObserversWhenDiscarded() async {
        var source: RecentActivityItemService?; let history = RecentScreenHistory(); let events = RecentScreenEvents(); let assets = RecentScreenAssets()
        source = RecentActivityItemService(assetId: "asset", viewModelFactory: RecentScreenFactory(), historyService: history, eventCenter: events, assetsProvider: assets)
        XCTAssertNotNil(source); XCTAssertEqual(events.adds, 1); XCTAssertEqual(assets.adds, 1); source = nil; await pause()
        XCTAssertEqual(events.removes, 1); XCTAssertEqual(assets.removes, 1)
    }
    func testRecentHistoryBalanceAndResolvedEventsRefreshWithoutNetworkSideEffects() async {
        let (source, history, _, _) = service(); source.processBalance(data: []); await pause(); source.processPendingSubmissionsResolved(event: Sora2PendingSubmissionsResolved()); await pause()
        XCTAssertEqual(history.requests.count, 2)
    }
}
private struct RecentUnsupportedTransaction: Transaction { var base: TransactionBase }
private func recentTransaction(_ hash: String, status: TransactionBase.Status = .success, assetId: String = "asset") -> Transaction {
    TransferTransaction(base: TransactionBase(txHash: hash, blockHash: "block", fee: Amount(value: 0), status: status, timestamp: "1700000000"), amount: Amount(value: 1), peer: "peer", transferType: .incoming, tokenId: assetId)
}
private final class RecentScreenHistory: HistoryServiceProtocol {
    var transactions: [Transaction] = []; var failure: Error?; var suspends = false
    private let lock = NSLock(); private var pending: [CheckedContinuation<[Transaction], Error>?] = []; private var recorded: [(Int, String?)] = []
    var requests: [(Int, String?)] { lock.lock(); defer { lock.unlock() }; return recorded }
    var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return pending.count }
    func complete(_ index: Int, transactions: [Transaction]) { lock.lock(); let continuation = pending[index]; pending[index] = nil; lock.unlock(); continuation?.resume(returning: transactions) }
    func getHistory(count: Int, assetId: String?) async throws -> [Transaction] {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock(); recorded.append((count, assetId)); if suspends { pending.append(continuation); lock.unlock() } else { lock.unlock(); if let failure { continuation.resume(throwing: failure) } else { continuation.resume(returning: transactions) } }
        }
    }
    func getHistory(count: Int, assetId: String?, completion: @escaping (Result<[Transaction], Error>) -> Void) { completion(.success(transactions)) }
    func getPageHistory(count: Int, page: Int, assetId: String?, completion: @escaping (Result<HistoryPage, Error>) -> Void) { XCTFail("Unexpected page request") }
    func getTransaction(by txHash: String) -> Transaction? { nil }
    func getPageHistory(count: Int, page: Int, assetId: String?) async throws -> HistoryPage { throw CancellationError() }
}
private final class RecentScreenFactory: ActivityViewModelFactoryProtocol {
    var currentDate: Date?
    func createActivityViewModels(with transactions: [Transaction], tapHandler: @escaping (Transaction) -> Void) -> [ActivitySection] { [] }
    func createActivityShimmerModels() -> [ActivitySection] { [] }
    func createActivityViewModel(with transaction: Transaction) -> ActivityContentViewModel? {
        guard transaction is TransferTransaction else { return nil }
        return ActivityContentViewModel(txHash: transaction.base.txHash, title: transaction.base.txHash, status: transaction.base.status)
    }
}
private final class RecentScreenEvents: EventCenterProtocol {
    var adds = 0; var removes = 0
    func notify(with event: EventProtocol) {}; func notify(with event: EventProtocol, completionOnMain: @escaping () -> Void) { completionOnMain() }
    func add(observer: EventVisitorProtocol, dispatchIn queue: DispatchQueue?) { adds += 1 }; func remove(observer: EventVisitorProtocol) { removes += 1 }
}
private final class RecentScreenAssets: AssetProviderProtocol {
    var adds = 0; var removes = 0
    func getBalances(with assetIds: [String]) -> [BalanceData] { [] }; func add(observer: AssetProviderObserverProtocol) { adds += 1 }; func remove(observer: AssetProviderObserverProtocol) { removes += 1 }
}

@MainActor final class PoolDetailsValueLifecycleTests: XCTestCase {
    private func pool(_ base: String = "base", reserves: Decimal? = 100) -> PoolInfo {
        PoolInfo(baseAssetId: base, targetAssetId: "target", poolId: base, accountId: "local",
            baseAssetPooledByAccount: 5, targetAssetPooledByAccount: 10, baseAssetPooledTotal: 100, targetAssetPooledTotal: 200,
            totalIssuances: 10, baseAssetReserves: reserves, targetAssetReserves: 200, accountPoolBalance: 1)
    }
    private func price(_ value: String, asset: String = "base") -> [PIExactFiatData] {
        [PIExactFiatData(id: asset, priceUsd: try! PIQuantity(value))]
    }
    private func wait(_ predicate: () -> Bool) async {
        for _ in 0..<200 { if predicate() { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(predicate())
    }
    private func requests(_ count: Int, in fiat: PoolValueFiat) async {
        for _ in 0..<200 { if await fiat.count >= count { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        let actual = await fiat.count; XCTAssertGreaterThanOrEqual(actual, count)
    }
    private func apyRequests(_ count: Int, in apy: PoolValueAPY) async {
        for _ in 0..<200 { if await apy.count >= count { return }; try? await Task.sleep(nanoseconds: 5_000_000) }
        let actual = await apy.count; XCTAssertGreaterThanOrEqual(actual, count)
    }
    private func fixture(_ pool: PoolInfo) -> (PoolDetailsItemService, PoolValueFiat, PoolValueAPY, NotificationCenter) {
        let fiat = PoolValueFiat(), apy = PoolValueAPY(), center = NotificationCenter()
        let source = PoolDetailsItemService(poolInfo: pool, apyService: apy, fiatService: fiat,
            detailsFactory: DetailViewModelFactory(assetManager: PoolValueAssets()), notificationCenter: center)
        return (source, fiat, apy, center)
    }
    func testTVLUsesTheBaseReserveAndItsExactPrice() async {
        let p = pool(); let (source, fiat, _, _) = fixture(p)
        await fiat.set(price("2.5")); source.setup(with: p)
        await wait { !source.tvlText.isEmpty }
        XCTAssertEqual(source.tvlText, "$" + Decimal(500).formatNumber() + " TVL")
        XCTAssertFalse(source.tvlUnavailable)
    }
    func testMissingPriceFinishesLoadingWithoutInventingZeroTVL() async {
        let p = pool(); let (source, _, _, _) = fixture(p)
        source.setup(with: p); await wait { source.tvlUnavailable }
        XCTAssertEqual(source.tvlText, "")
    }
    func testUnrelatedPriceCannotValueThisPool() async {
        let p = pool(); let (source, fiat, _, _) = fixture(p)
        await fiat.set(price("100", asset: "other")); source.setup(with: p)
        await wait { source.tvlUnavailable }; XCTAssertEqual(source.tvlText, "")
    }
    func testKnownPriceWithEmptyReservesDisplaysZeroTVL() async {
        let p = pool(reserves: nil); let (source, fiat, _, _) = fixture(p)
        await fiat.set(price("2")); source.setup(with: p)
        await wait { !source.tvlText.isEmpty }
        XCTAssertEqual(source.tvlText, "$" + Decimal.zero.formatNumber() + " TVL")
    }
    func testPriceNotificationClearsAValueWhosePriceBecameUnavailable() async {
        let p = pool(); let (source, fiat, _, center) = fixture(p)
        await fiat.set(price("2")); source.setup(with: p); await wait { !source.tvlText.isEmpty }
        await fiat.set([]); center.post(name: PICatalogs.pricesDidChange, object: nil)
        await wait { source.tvlUnavailable }; XCTAssertEqual(source.tvlText, "")
    }
    func testPriceNotificationUsesTheMostRecentlyConfiguredPool() async {
        let first = pool(), second = pool("new", reserves: 10)
        let (source, fiat, _, center) = fixture(first)
        await fiat.set(price("2") + price("3", asset: "new"))
        source.setup(with: first); await wait { !source.tvlText.isEmpty }
        source.setup(with: second); await wait { source.tvlText == "$" + Decimal(60).formatNumber() + " TVL" }
        await fiat.set(price("100") + price("4", asset: "new"))
        center.post(name: PICatalogs.pricesDidChange, object: nil)
        await wait { source.tvlText == "$" + Decimal(80).formatNumber() + " TVL" }
    }
    func testLatePriceFromPreviousPoolCannotOverwriteCurrentTVL() async {
        let first = pool(), second = pool("new", reserves: 10)
        let (source, fiat, _, _) = fixture(first)
        await fiat.suspend(); source.setup(with: first); await requests(1, in: fiat)
        source.setup(with: second); await requests(2, in: fiat)
        await fiat.complete(1, price("3", asset: "new")); await wait { !source.tvlText.isEmpty }
        let current = source.tvlText
        await fiat.complete(0, price("100")); try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(source.tvlText, current); XCTAssertFalse(source.tvlUnavailable)
    }
    func testLatePriceRefreshCannotReplaceANewerReadOfTheSamePool() async {
        let p = pool(); let (source, fiat, _, center) = fixture(p)
        await fiat.suspend(); source.setup(with: p); await requests(1, in: fiat)
        center.post(name: PICatalogs.pricesDidChange, object: nil); await requests(2, in: fiat)
        await fiat.complete(1, price("3")); await wait { !source.tvlText.isEmpty }
        await fiat.complete(0, []); try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(source.tvlText, "$" + Decimal(600).formatNumber() + " TVL"); XCTAssertFalse(source.tvlUnavailable)
    }
    func testSlowAPYDoesNotBlockThePoolValue() async {
        let p = pool(); let (source, fiat, apy, _) = fixture(p)
        await fiat.set(price("2")); await apy.suspend(); source.setup(with: p)
        await wait { !source.tvlText.isEmpty }; XCTAssertTrue(source.details.isEmpty)
        await apyRequests(1, in: apy); await apy.complete(0, nil)
        await wait { !source.details.isEmpty }
    }
    func testSlowPriceDoesNotBlockAPYAndPoolShareDetails() async {
        let p = pool(); let (source, fiat, _, _) = fixture(p)
        await fiat.suspend(); source.setup(with: p)
        await wait { !source.details.isEmpty }; XCTAssertEqual(source.tvlText, "")
        await requests(1, in: fiat); await fiat.complete(0, [])
        await wait { source.tvlUnavailable }
    }
    func testLateAPYForOldPoolCannotReplaceCurrentDetails() async {
        let first = pool(), second = pool("new")
        let (source, _, apy, _) = fixture(first)
        await apy.suspend(); source.setup(with: first); await apyRequests(1, in: apy)
        source.setup(with: second); await apyRequests(2, in: apy)
        await apy.complete(1, Decimal(string: "0.25")); await wait { !source.details.isEmpty }
        let current = source.details.map { $0.assetAmountText.text }
        await apy.complete(0, Decimal(string: "0.99")); try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(source.details.map { $0.assetAmountText.text }, current)
        XCTAssertTrue(source.details.contains { $0.title == "Your NEW pooled" })
    }
    func testPublicationsArriveOnMainForBoundLabels() async {
        let p = pool(); let (source, fiat, _, _) = fixture(p)
        await fiat.set(price("2")); let published = expectation(description: "main value")
        let token = source.tvlTextPublisher.dropFirst().sink { text in
            if !text.isEmpty { XCTAssertTrue(Thread.isMainThread); published.fulfill() }
        }
        source.setup(with: p); await fulfillment(of: [published], timeout: 2)
        withExtendedLifetime(token) {}
    }
    func testDiscardedServiceStopsObservingPriceNotifications() async {
        let p = pool(); let fiat = PoolValueFiat(), apy = PoolValueAPY(), center = NotificationCenter()
        var source: PoolDetailsItemService? = PoolDetailsItemService(poolInfo: p, apyService: apy, fiatService: fiat,
            detailsFactory: DetailViewModelFactory(assetManager: PoolValueAssets()), notificationCenter: center)
        weak var retained = source
        source?.setup(with: p); await requests(1, in: fiat)
        source = nil; await wait { retained == nil }
        let before = await fiat.count; center.post(name: PICatalogs.pricesDidChange, object: nil)
        try? await Task.sleep(nanoseconds: 30_000_000)
        let after = await fiat.count; XCTAssertEqual(after, before)
    }
}
private actor PoolValueFiat: FiatServiceProtocol {
    var values = [PIExactFiatData](), waiting = false, count = 0
    var pending = [CheckedContinuation<[PIExactFiatData], Never>?]()
    func set(_ values: [PIExactFiatData]) { self.values = values }
    func suspend() { waiting = true }
    func complete(_ index: Int, _ value: [PIExactFiatData]) { let c = pending[index]; pending[index] = nil; c?.resume(returning: value) }
    func getFiat() async -> [PIExactFiatData] {
        count += 1
        if !waiting { return values }
        return await withCheckedContinuation { pending.append($0) }
    }
}
private actor PoolValueAPY: APYServiceProtocol {
    var count = 0, waiting = false
    var pending = [CheckedContinuation<Decimal?, Never>?]()
    func setup(factory: PolkaswapNetworkOperationFactoryProtocol) {}
    func suspend() { waiting = true }
    func complete(_ index: Int, _ value: Decimal?) { let c = pending[index]; pending[index] = nil; c?.resume(returning: value) }
    func getApy(for baseAssetId: String, targetAssetId: String) async -> Decimal? {
        count += 1
        if !waiting { return nil }
        return await withCheckedContinuation { pending.append($0) }
    }
}
private final class PoolValueAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    let assets = ["base", "target", "new", WalletAssetId.pswap.rawValue].map {
        AssetInfo(id: $0, symbol: $0.uppercased(), chainId: "", precision: 18, icon: nil, displayName: $0, visible: true)
    }
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.assetId == identifier } }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { UInt(assets.count) }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
