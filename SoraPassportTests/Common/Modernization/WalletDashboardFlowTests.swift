// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import BigInt
import Combine
import IrohaCrypto
import RobinHood
import SoraKeystore
import SoraFoundation
import SoraUIKit
import SSFUtils
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class WalletDashboardFlowTests: XCTestCase {
    private var previousAccount: AccountItem?
    private var settings: [String: Any] = [:]
    private var priorNexus = false
    private var owner: AccountItem!
    private let keys = ["enabledCardIdentifiers", "backupedAccountAddresses", "savedAddresses"]
    override func setUpWithError() throws {
        try super.setUpWithError()
        previousAccount = SelectedWalletSettings.shared.currentAccount
        for key in keys { if let value = UserDefaults.standard.object(forKey: key) { settings[key] = value }; UserDefaults.standard.removeObject(forKey: key) }
        priorNexus = SettingsManager.shared.nexusEnabled; SettingsManager.shared.nexusEnabled = false
        let publicKey = Data(repeating: 7, count: 32)
        owner = AccountItem(address: try SS58AddressFactory().address(fromAccountId: publicKey, type: SNAddressType(chain: .sora)), cryptoType: .sr25519, networkType: 69, username: "Dashboard fixture", publicKeyData: publicKey, settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
        SelectedWalletSettings.shared.commitInternalValue(owner)
    }
    override func tearDown() {
        for key in keys { UserDefaults.standard.set(settings[key], forKey: key) }
        SettingsManager.shared.nexusEnabled = priorNexus
        SelectedWalletSettings.shared.commitInternalValue(previousAccount)
        super.tearDown()
    }
    private struct Fixture { let model: RedesignWalletViewModel; let route: DashboardRoute; let view: DashboardView; let edit: DashboardEdit; let pools: DashboardPools; let source: DashboardSource }
    private func make(networkAccounts: @escaping @MainActor () -> [NetworkAccount] = { [] }, reader: NexusToriiReading? = nil) -> Fixture {
        let reader = reader ?? DashboardNetworkReader()
        let assets = DashboardAssets(), fiat = DashboardFiat(), market = DashboardMarket(), pools = DashboardPools(), network = WalletNetworkOperationFactoryProtocolMock(), edit = DashboardEdit(), route = DashboardRoute(), view = DashboardView(), source = DashboardSource()
        let poolRows = PoolsItemService(marketCapService: market, fiatService: fiat, poolViewModelsFactory: PoolViewModelFactory(walletAssets: assets.assets, assetManager: assets, fiatService: fiat))
        let model = RedesignWalletViewModel(wireframe: route, providerFactory: BalanceProviderFactory(accountId: owner.address, cacheFacade: CoreDataCacheFacade.shared, networkOperationFactory: network, identifierFactory: SingleProviderIdentifierFactory()), assetManager: assets, fiatService: fiat, farmingService: DashboardFarms(), itemFactory: WalletItemFactory(), networkFacade: network, accountId: owner.publicKeyData.toHex(), address: owner.address, polkaswapNetworkFacade: PolkaswapNetworkOperationFactory(engine: DashboardEngine()), qrEncoder: DashboardQR(), sharingFactory: DashboardShare(), poolsService: pools, referralFactory: DashboardReferrals(), assetsProvider: DashboardBalances(), walletContext: WalletContextMock(), editViewService: edit, poolsViewModelService: poolRows, marketCapService: market, selectedNetworkAccounts: networkAccounts, nexusReadClient: reader)
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        model.portfolioHome = PortfolioHome(dataSource: source, preferences: PortfolioPreferences(defaults: suite))
        model.view = view
        return Fixture(model: model, route: route, view: view, edit: edit, pools: pools, source: source)
    }
    private func load(_ f: Fixture) {
        f.model.fetchAssets()
        f.model.startNetworkRows()
    }
    private func row<T>(_ type: T.Type, _ f: Fixture) throws -> T { try XCTUnwrap(f.model.walletItems.compactMap { $0 as? T }.first) }
    private func displayed(_ f: Fixture) -> [SoramitsuTableViewItemProtocol] { var rows: [SoramitsuTableViewItemProtocol] = []; f.model.setupItems = { rows = $0 }; f.model.updateItems(); return rows }
    private func wait() async { try? await Task.sleep(nanoseconds: 30_000_000) }
    /// The home lists other networks' XOR in the portfolio's other-networks card.
    private func networkRows(_ f: Fixture) -> [NetworkAssetRow] { f.model.portfolioHome.otherNetworksItem.rows }

    func testFetchCompletionReturnsTheSameRenderedCardsExactlyOnce() { let f = make(); var renders = 0, completions = 0; var shown: [SoramitsuTableViewItemProtocol] = []; f.model.setupItems = { renders += 1; shown = $0 }; f.model.fetchAssets { rows in completions += 1; XCTAssertEqual(rows.map { ObjectIdentifier($0) }, shown.map { ObjectIdentifier($0) }) }; XCTAssertEqual(renders, 1); XCTAssertEqual(completions, 1) }
    func testRebuildingCardsDoesNotAppendDuplicates() { let f = make(); load(f); load(f); XCTAssertEqual(f.model.walletItems.count, 4); XCTAssertEqual(displayed(f).filter { $0 is BackupItem }.count, 1) }
    func testUnknownBackupStateShowsTheBackupCard() { let f = make(); load(f); XCTAssertTrue(displayed(f).contains { $0 is BackupItem }) }
    func testCloudBackupHidesOnlyThisAccountsBackupCard() { let f = make(); load(f); ApplicationConfig.shared.backupedAccountAddresses = [owner.address]; XCTAssertFalse(displayed(f).contains { $0 is BackupItem }) }
    func testAnotherWalletsBackupDoesNotHideThisWalletsCard() { let f = make(); load(f); ApplicationConfig.shared.backupedAccountAddresses = ["another-wallet"]; XCTAssertTrue(displayed(f).contains { $0 is BackupItem }) }
    func testLocallyConfirmedBackupAlsoHidesTheCard() { let f = make(); load(f); UserDefaults.standard.set([owner.address], forKey: "savedAddresses"); XCTAssertFalse(displayed(f).contains { $0 is BackupItem }) }
    func testClosingReferralPreservesPoolPreferenceAndUpdatesVisibility() throws { let f = make(); load(f); try row(FriendsItem.self, f).onClose?(); XCTAssertEqual(ApplicationConfig.shared.getAvailableApplicationSections(), [Cards.liquidAssets.id, Cards.pooledAssets.id]); XCTAssertTrue(f.model.isReferralProgramHidden); XCTAssertFalse(displayed(f).contains { $0 is FriendsItem }) }
    func testDisabledPoolsAreRemovedAndMarkedHidden() throws { let f = make(); load(f); ApplicationConfig.shared.updateAvailableApplicationSections(cards: [Cards.referralProgram.id]); XCTAssertFalse(displayed(f).contains { $0 is PoolsItem }); XCTAssertTrue(try row(PoolsItem.self, f).isHidden) }
    func testReenabledPoolsReappearWithoutRebuilding() throws { let f = make(); load(f); ApplicationConfig.shared.updateAvailableApplicationSections(cards: []); _ = displayed(f); ApplicationConfig.shared.updateAvailableApplicationSections(cards: [Cards.pooledAssets.id]); XCTAssertTrue(displayed(f).contains { $0 is PoolsItem }); XCTAssertFalse(try row(PoolsItem.self, f).isHidden) }
    func testPoolAvailabilityRemovesUnavailablePoolPreference() async { let f = make(); load(f); f.edit.completion?(false); await wait(); XCTAssertEqual(f.edit.viewModels.map(\.id), [Cards.referralProgram.id]); XCTAssertFalse(ApplicationConfig.shared.getAvailableApplicationSections().contains(Cards.pooledAssets.id)) }
    func testPoolAvailabilityKeepsBothCardChoices() async { let f = make(); load(f); f.edit.completion?(true); await wait(); XCTAssertEqual(f.edit.viewModels.map(\.id), Cards.allCases.filter { $0 != .liquidAssets }.map(\.id)) }
    func testPoolAvailabilityRefreshReloadsTheExistingPoolItem() async throws { let f = make(); load(f); let pool = try row(PoolsItem.self, f); var reloaded: [SoramitsuTableViewItemProtocol] = []; f.model.reloadItem = { reloaded += $0 }; f.edit.completion?(false); await wait(); XCTAssertTrue(reloaded.contains { $0 === pool }); XCTAssertTrue(pool.isHidden) }
    func testReferralCardOpensTheReferralFlow() throws { let f = make(); load(f); try row(FriendsItem.self, f).onTap?(); XCTAssertEqual(f.route.calls, ["showReferralProgram"]) }
    func testBackupCardOpensOptionsForTheBoundWallet() throws { let f = make(); load(f); try row(BackupItem.self, f).onTap?(); XCTAssertEqual(f.route.optionAccount?.address, owner.address) }
    func testEditCardKeepsTheSameServicesAndRefreshesAfterEditing() throws { let f = make(); load(f); try row(EditViewItem.self, f).onTap?(); XCTAssertEqual(f.route.calls, ["showEditView"]); XCTAssertTrue(f.route.editService === f.edit); var rendered = 0; f.model.setupItems = { _ in rendered += 1 }; f.route.editCompletion?(); XCTAssertEqual(rendered, 1) }
    func testPoolExpandArrowTogglesTheCurrentItemAndReloads() throws { let f = make(); load(f); let pool = try row(PoolsItem.self, f); let was = pool.isExpand; var count = 0; f.model.reloadItem = { _ in count += 1 }; pool.arrowButtonHandler?(); XCTAssertEqual(pool.isExpand, !was); pool.arrowButtonHandler?(); XCTAssertEqual(pool.isExpand, was); XCTAssertEqual(count, 2) }
    func testPoolSeeAllOpensPoolList() throws { let f = make(); load(f); try row(PoolsItem.self, f).expandButtonHandler?(); XCTAssertEqual(f.route.calls, ["showFullListPools"]) }
    func testRemovedPoolDoesNotOpenStaleDetails() throws { let f = make(); load(f); try row(PoolsItem.self, f).poolHandler?("removed"); XCTAssertTrue(f.route.calls.isEmpty) }
    func testPoolSelectionOpensItsMatchingDetails() throws { let f = make(); load(f); f.pools.pool = PoolInfo(baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: WalletAssetId.val.rawValue, poolId: "selected", accountId: owner.address); try row(PoolsItem.self, f).poolHandler?("selected"); XCTAssertEqual(f.route.poolId, "selected") }
    func testFullAssetListReceivesTheBoundAddressAndUpdateCallback() { let f = make(); f.model.showFullListAssets(); XCTAssertEqual(f.route.assetAddress, owner.address); XCTAssertNotNil(f.route.updateHandler) }
    func testFullPoolListReceivesAnUpdateCallback() { let f = make(); f.model.showFullListPools(); XCTAssertEqual(f.route.calls, ["showFullListPools"]); XCTAssertNotNil(f.route.updateHandler) }
    func testSingleNetworkSendUsesTheExistingSoraFlow() { let f = make(); f.model.sendFromWallet(); XCTAssertEqual(f.route.calls, ["showSend"]); XCTAssertEqual(f.route.recipient, ""); XCTAssertNil(f.route.token) }
    func testSingleNetworkReceiveRunsItsProvidedActionOnce() { let f = make(); var calls = 0; f.model.receive { calls += 1 }; XCTAssertEqual(calls, 1) }
    func testBackupEventRendersCurrentPreferencesAgain() { let f = make(); load(f); var renders = 0; f.model.setupItems = { _ in renders += 1 }; f.model.processAccountBackuped(event: AccountBackuped()); XCTAssertEqual(renders, 1) }
    func testSavingOrDeletingADriveBackupUpdatesTheHomeAtOnce() async { let f = make(); load(f); var shown: [Bool] = []; f.model.setupItems = { rows in shown.append(rows.contains { $0 is BackupItem }) }; ApplicationConfig.shared.backupedAccountAddresses = [owner.address]; await wait(); XCTAssertEqual(shown.last, false); ApplicationConfig.shared.backupedAccountAddresses = []; await wait(); XCTAssertEqual(shown.last, true) }
    func testWalletCardsDoNotRetainTheViewModelAfterLeavingTheScreen() { weak var weakModel: RedesignWalletViewModel?; autoreleasepool { let f = make(); load(f); weakModel = f.model }; XCTAssertNil(weakModel) }
    func testPortfolioHomeReplacesTheAccountHeaderAndAssetsCard() throws { let f = make(); load(f); XCTAssertEqual(f.model.walletItems.count, 4);  let shown = displayed(f); let home = f.model.portfolioHome.items; XCTAssertTrue(zip(home, shown).allSatisfy { $0 === $1 }, "The portfolio comes first"); XCTAssertTrue(shown[home.count...].contains { $0 is EditViewItem }); }
    func testPortfolioHomeKeepsTheCardsBelowIt() { let f = make(); load(f); let shown = displayed(f); XCTAssertTrue(shown.contains { $0 is BackupItem }); XCTAssertTrue(shown.contains { $0 is FriendsItem }); XCTAssertTrue(shown.contains { $0 is PoolsItem }) }
    func testEditViewHasNoAssetsSwitchUnderThePortfolio() async { let f = make(); load(f); f.edit.completion?(true); await wait(); XCTAssertFalse(f.edit.viewModels.contains { $0.id == Cards.liquidAssets.id }); XCTAssertTrue(f.edit.viewModels.contains { $0.id == Cards.referralProgram.id }) }
    func testPortfolioHomeReadsOnlyWhileVisible() { let f = make(); let screen = RedesignWalletViewController(viewModel: f.model); f.model.view = screen; screen.loadViewIfNeeded(); XCTAssertEqual(f.source.starts, 0); screen.viewWillAppear(false); screen.viewDidAppear(false); XCTAssertEqual(f.source.starts, 1); XCTAssertEqual(f.source.stops, 0); screen.viewDidDisappear(false); XCTAssertEqual(f.source.stops, 1) }
    func testPortfolioRefreshesWhenTheAssetListCloses() async { let f = make(); load(f); f.model.updateAssets(updatedSection: .pools); await wait(); XCTAssertEqual(f.source.refreshes, 0); f.model.updateAssets(updatedSection: .assets); await wait(); XCTAssertEqual(f.source.refreshes, 1) }
    private func show(_ screen: RedesignWalletViewController, size: CGSize) async -> UIWindow {
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.rootViewController = screen
        window.isHidden = false
        // Let UIKit finish presenting this test window before resizing or hiding it.
        await waitUntil { screen.viewModel.portfolioHome.heroItem.isSkyVisible }
        screen.view.layoutIfNeeded()
        return window
    }

    func testPortfolioHomeRunsUnderTheStatusBar() async {
        let f = make()
        let screen = RedesignWalletViewController(viewModel: f.model)
        f.model.view = screen
        screen.additionalSafeAreaInsets.top = 47
        let window = await show(screen, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }
        let table = screen.view.subviews.first { $0 is SoramitsuTableView }
        XCTAssertGreaterThan(screen.view.safeAreaInsets.top, 0)
        XCTAssertEqual(table?.frame.minY ?? -1, 0, accuracy: 0.5)
    }
    func testTheHerosRingsCrossBothPagesOfAWideScreen() async throws {
        let f = make(); let screen = RedesignWalletViewController(viewModel: f.model); f.model.view = screen
        let window = await show(screen, size: CGSize(width: 951, height: 669))
        defer { window.isHidden = true }
        screen.view.layoutIfNeeded()
        try XCTSkipUnless(screen.view.bounds.width == 951, "this host does not lay a window out at the open screen's size")
        XCTAssertTrue(screen.isTwoPage)
        let left = try XCTUnwrap(screen.view.subviews.first { $0 is SoramitsuTableView } as? SoramitsuTableView)
        XCTAssertFalse(left.clipsToBounds, "the page's edge does not cut the rings")
        XCTAssertEqual(left.frame.width + f.model.portfolioHome.heroItem.skyOverhang, 951, accuracy: 0.5)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844); window.layoutIfNeeded(); screen.view.layoutIfNeeded()
        XCTAssertFalse(screen.isTwoPage); XCTAssertTrue(left.clipsToBounds)
        XCTAssertEqual(f.model.portfolioHome.heroItem.skyOverhang, 0)
    }
    func testBurstBindsEachChangedCardOnceWithItsLatestValue() async throws {
        let f = make()
        let screen = RedesignWalletViewController(viewModel: f.model)
        f.model.view = screen
        let window = await show(screen, size: CGSize(width: 390, height: 844))
        defer { window.isHidden = true }
        let first = DashboardTestItem(), second = DashboardTestItem()
        // The home sends its own list again once its background checks finish. This screen shows only the two cards.
        let showItems = try XCTUnwrap(f.model.setupItems)
        f.model.setupItems = nil
        showItems([first, second])
        await waitUntil { !first.bindings.isEmpty && !second.bindings.isEmpty }
        first.bindings = []
        second.bindings = []
        for value in 1...100 {
            first.value = value
            f.model.reloadItem?([first])
        }
        second.value = 42
        f.model.reloadItem?([second, first])
        await waitUntil { !second.bindings.isEmpty }
        XCTAssertEqual(first.bindings, [100])
        XCTAssertEqual(second.bindings, [42])
        first.value = 101
        f.model.reloadItem?([first])
        await waitUntil { first.bindings.last == 101 }
        XCTAssertEqual(first.bindings, [100, 101])
    }
    func testRealDashboardControllerLoadsOnlyOneTableAndBindsItsModel() { let f = make(); let screen = RedesignWalletViewController(viewModel: f.model); f.model.view = screen; screen.loadViewIfNeeded(); screen.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844); screen.view.layoutIfNeeded(); XCTAssertEqual(screen.view.subviews.filter { $0 is SoramitsuTableView }.count, 1); XCTAssertEqual(f.model.walletItems.count, 4) }
    func testPortfolioRouterForwardsSendToTheWalletNetworkChoice() { let f = make(); PortfolioWalletRouter(wallet: f.model).showSend(from: f.view); XCTAssertEqual(f.route.calls, ["showSend"]) }
    func testPortfolioReceiveForwardsTheSelectedAddressAndName() { let f = make(); PortfolioWalletRouter(wallet: f.model).showSora2Receive(from: f.view); XCTAssertEqual(f.route.qrAddress, owner.address); XCTAssertEqual(f.route.qrName, owner.username) }
    func testPortfolioReceiveWithNoAccountDoesNotOpenAnEmptyQR() { let f = make(); SelectedWalletSettings.shared.commitInternalValue(nil); PortfolioWalletRouter(wallet: f.model).showSora2Receive(from: f.view); XCTAssertTrue(f.route.calls.isEmpty) }
    /// The home draws its own header. A navigation bar over it is see-through until the page scrolls, which VoiceOver
    /// does by itself, and it takes the touches meant for the wallet button even while nobody can see it.
    func testPortfolioHomeHasNoNavigationBarAndTheTokenPageKeepsItsOwn() {
        let f = make(); let screen = RedesignWalletViewController(viewModel: f.model); f.model.view = screen
        // The Wallet tab as `MainTabBarViewFactory` builds it.
        let navigation = SoraNavigationController(); navigation.navigationBar.isHidden = true; navigation.viewControllers = [screen]
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844)); window.rootViewController = navigation
        window.isHidden = false; defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        XCTAssertTrue(navigation.isNavigationBarHidden, "The bar covers the wallet button and the rings")
        navigation.pushViewController(UIViewController(), animated: false); window.layoutIfNeeded()
        XCTAssertFalse(navigation.isNavigationBarHidden); XCTAssertFalse(navigation.navigationBar.isHidden, "The token page needs its back button")
        navigation.popViewController(animated: false); window.layoutIfNeeded()
        XCTAssertTrue(navigation.isNavigationBarHidden, "The bar stayed over the home after Back")
    }
    func testRetainedDashboardCannotCombineNewWalletWithOldReceiveServices() throws {
        let f = make()
        let key = Data(repeating: 11, count: 32)
        let other = AccountItem(address: try SS58AddressFactory().address(fromAccountId: key, type: SNAddressType(chain: .sora)),
                                cryptoType: .sr25519, networkType: 69, username: "Other wallet", publicKeyData: key,
                                settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 1, isSelected: true)
        SelectedWalletSettings.shared.commitInternalValue(other)
        PortfolioWalletRouter(wallet: f.model).showSora2Receive(from: f.view)
        XCTAssertTrue(f.route.calls.isEmpty)
    }

    func testLateAvailabilityCannotDisablePoolsForTheNextWallet() async {
        let f = make()
        load(f)
        let next = AccountItem(address: "other-wallet", cryptoType: owner.cryptoType, networkType: owner.networkType,
                               username: "Other wallet", publicKeyData: Data(repeating: 11, count: 32),
                               settings: owner.settings, order: 1, isSelected: true)
        SelectedWalletSettings.shared.commitInternalValue(next)
        let cards = [Cards.pooledAssets.id, Cards.referralProgram.id]
        ApplicationConfig.shared.updateAvailableApplicationSections(cards: cards)
        let original = ApplicationConfig.shared.getAvailableApplicationSections()
        f.edit.completion?(false)
        f.model.closeReferralProgram()
        await wait()
        XCTAssertEqual(ApplicationConfig.shared.getAvailableApplicationSections(), original)
        XCTAssertTrue(f.edit.viewModels.isEmpty)
    }

    func testUnchangedAvailabilityDoesNotRewritePreferencesOrReloadTheCard() async {
        let f = make()
        load(f)
        var reloads = 0
        f.model.reloadItem = { _ in reloads += 1 }
        f.edit.completion?(true)
        await waitUntil { !f.edit.viewModels.isEmpty }
        XCTAssertNil(UserDefaults.standard.object(forKey: "enabledCardIdentifiers"))
        XCTAssertEqual(reloads, 0)
    }
}

private final class DashboardTestItem: NSObject, SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { DashboardTestCell.self }
    var value = 0
    var bindings = [Int]()
    func itemHeight(forWidth width: CGFloat, context: SoramitsuTableViewContext?) -> CGFloat { 44 }
}

private final class DashboardTestCell: SoramitsuTableViewCell, SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? DashboardTestItem else { return }
        item.bindings.append(item.value)
    }
}

@MainActor private final class DashboardSource: PortfolioDataSource {
    var snapshot = PortfolioSnapshot(wallets: [], holdings: [], networks: [.sora2], swapsAvailable: false, swapDisclaimerAccepted: false, liveNetworks: [.sora2])
    var onChange: ((PortfolioSnapshot) -> Void)?
    var isSample: Bool { true }
    var starts = 0, stops = 0, refreshes = 0
    func start() { starts += 1; onChange?(snapshot) }
    func stop() { stops += 1 }
    func refreshAll() { refreshes += 1; onChange?(snapshot) }
    func asset(_ id: String) -> (symbol: String, icon: String?)? { nil }
}
private final class DashboardEdit: EditViewServiceProtocol { var viewModels: [EnabledViewModel] = []; var completion: ((Bool) -> Void)?; func loadModels(completion: ((Bool) -> Void)?) { self.completion = completion }; func loaded(pools: [PoolInfo]) {} }
private final class DashboardView: UIViewController, RedesignWalletViewProtocol {
    var presentations: [UIViewController] = []
    override func present(_ viewControllerToPresent: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        presentations.append(viewControllerToPresent); completion?()
    }
}
private final class DashboardAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    let assets = [AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "SORA", visible: true),
        AssetInfo(id: WalletAssetId.val.rawValue, symbol: "VAL", chainId: "", precision: 18, icon: nil, displayName: "Validator", visible: true),
        AssetInfo(id: "custom-zero", symbol: "ZERO", chainId: "", precision: 18, icon: nil, displayName: "Zero asset", visible: false),
        AssetInfo(id: "custom-unknown", symbol: "UNKNOWN", chainId: "", precision: 18, icon: nil, displayName: "Unread asset", visible: false)]
    var saved: [[AssetInfo]] = []
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.identifier == identifier } }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) { saved.append(list) }
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { 2 }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private actor DashboardFiat: FiatServiceProtocol { func getFiat() async -> [PIExactFiatData] { [] } }
private final class DashboardMarket: MarketCapServiceProtocol { func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] } }
private final class DashboardBalances: AssetProviderProtocol {
    var balances: [BalanceData] = []; var unavailable: Set<String> = []; var additions = 0
    func getBalances(with assetIds: [String]) -> [BalanceData] { balances.filter { assetIds.contains($0.identifier) } }
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { unavailable.intersection(assetIds) }
    func add(observer: AssetProviderObserverProtocol) { additions += 1 }
    func remove(observer: AssetProviderObserverProtocol) {}
}

private final class DashboardQR: WalletQREncoderProtocol {
    func encode(receiverInfo _: ReceiveInfo) throws -> Data {
        Data("substrate:test".utf8)
    }
}
private struct DashboardShare: AccountShareFactoryProtocol {
    func createSources(for _: ReceiveInfo, qrImage _: UIImage) -> [Any] { [] }
}
private final class DashboardPools: PoolsServiceInputProtocol {
    let state = PoolNetworkState(isPresented: false, isEnabled: false)
    var pool: PoolInfo? = nil

    func loadAccountPools() {}
    func getAccountPools() -> [PoolInfo] { pool.map { [$0] } ?? [] }
    var saved: [[PoolInfo]] = []
    func updatePools(_ pools: [PoolInfo]) { saved.append(pools) }
    func getPool(by _: String) -> PoolInfo? { pool }
    func getPool(by _: String, targetAssetId _: String) async -> PoolInfo? { pool }
    func loadPool(by _: String, targetAssetId _: String) async -> PoolInfo? { pool }
    func loadPairState(baseAssetId _: String, targetAssetId _: String) async throws -> PoolNetworkState { state }
    func loadPools(currentAsset _: AssetInfo) -> [PoolInfo] { [] }
    func loadTargetPools(for _: String) -> [PoolInfo] { [] }
    func appendDelegate(delegate _: PoolsServiceOutput) {}
}
private final class DashboardFarms: DemeterFarmingServiceProtocol {
    func getUserFarmInfos(baseAssetId _: String?, targetAssetId _: String?) async -> [UserFarm] { [] }
    func loadUserFarmInfos(baseAssetId _: String?, targetAssetId _: String?, accountId _: Data) async throws -> [UserFarm] { [] }
    func getAllFarms() async throws -> [Farm] { [] }
    func getFarm(with _: String) -> Farm? { nil }
    func getFarmDetails(baseAssetId _: String, poolAssetId _: String, rewardAssetId _: String) async throws -> [Farm] { [] }
    func getSingleSidedXorFarmedPools(completion: @escaping ([UserFarmInfo]) -> Void) { completion([]) }
}

private final class DashboardReferrals: ReferralsOperationFactoryProtocol {
    func createReferrerBalancesOperation() -> JSONRPCListOperation<JSONScaleDecodable<SoraPassport.Balance>>? { nil }
    func createExtrinsicSetReferrerOperation(with _: String) -> BaseOperation<String> {
        ClosureOperation { "" }
    }
    func createExtrinsicReserveReferralBalanceOperation(with _: BigUInt) -> BaseOperation<String> {
        ClosureOperation { "" }
    }
    func createExtrinsicUnreserveReferralBalanceOperation(with _: BigUInt) -> BaseOperation<String> {
        ClosureOperation { "" }
    }
    func createReferrerOperation() -> JSONRPCListOperation<String?>? { nil }
}
private final class DashboardEngine: JSONRPCEngine {
    var url: URL?; var pendingEngineRequests: [JSONRPCRequest] { [] }
    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions, completion closure: ((Result<T, Error>) -> Void)?) throws -> UInt16 { XCTFail("Unexpected network request"); throw CancellationError() }
    func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void, failureClosure: @escaping (Error, Bool) -> Void) throws -> UInt16 { XCTFail("Unexpected subscription"); throw CancellationError() }
    func cancelForIdentifier(_ identifier: UInt16) {}
    func generateRequestId() -> UInt16 { 1 }
    func addSubscription(_ subscription: JSONRPCSubscribing) {}
    func connectIfNeeded() {}
    func disconnectIfNeeded() {}
    func unsubsribe(_ identifier: UInt16) throws {}
}

private final class DashboardRoute: RedesignWalletWireframeProtocol {
    var calls: [String] = []
    var optionAccount: AccountItem?, assetAddress: String?, poolId: String?, recipient: String?, token: String?, qrAddress: String?, qrName: String?
    var editService: EditViewServiceProtocol?, editCompletion: (() -> Void)?, updateHandler: ((UpdatedSection) -> Void)?
    func showAssetDetails(on viewController: UIViewController?,
                          assetInfo: AssetInfo,
                          assetManager: AssetManagerProtocol,
                          fiatService: FiatServiceProtocol,
                          assetViewModelFactory: AssetViewModelFactory,
                          poolsService: PoolsServiceInputProtocol,
                          poolViewModelsFactory: PoolViewModelFactory,
                          providerFactory: BalanceProviderFactory,
                          networkFacade: WalletNetworkOperationFactoryProtocol?,
                          accountId: String,
                          address: String,
                          polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol,
                          qrEncoder: WalletQREncoderProtocol,
                          sharingFactory: AccountShareFactoryProtocol,
                          referralFactory: ReferralsOperationFactoryProtocol,
                          assetsProvider: AssetProviderProtocol,
                          marketCapService: MarketCapServiceProtocol,
                          farmingService: DemeterFarmingServiceProtocol) { calls.append("showAssetDetails"); token = assetInfo.symbol }
    func showFullListAssets(on controller: UIViewController?,
                            assetManager: AssetManagerProtocol,
                            fiatService: FiatServiceProtocol,
                            assetViewModelFactory: AssetViewModelFactory,
                            providerFactory: BalanceProviderFactory,
                            poolsService: PoolsServiceInputProtocol,
                            networkFacade: WalletNetworkOperationFactoryProtocol?,
                            accountId: String,
                            address: String,
                            polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol,
                            qrEncoder: WalletQREncoderProtocol,
                            sharingFactory: AccountShareFactoryProtocol,
                            referralFactory: ReferralsOperationFactoryProtocol,
                            assetsProvider: AssetProviderProtocol,
                            marketCapService: MarketCapServiceProtocol,
                            farmingService: DemeterFarmingServiceProtocol,
                            updateHandler: ((UpdatedSection) -> Void)?) { calls.append("showFullListAssets"); assetAddress = address; self.updateHandler = updateHandler }
    func showFullListPools(on controller: UIViewController?,
                           poolsService: PoolsServiceInputProtocol,
                           networkFacade: WalletNetworkOperationFactoryProtocol,
                           polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol,
                           assetManager: AssetManagerProtocol,
                           fiatService: FiatServiceProtocol,
                           poolViewModelFactory: PoolViewModelFactory,
                           providerFactory: BalanceProviderFactory,
                           operationFactory: WalletNetworkOperationFactoryProtocol,
                           assetsProvider: AssetProviderProtocol,
                           marketCapService: MarketCapServiceProtocol,
                           farmingService: DemeterFarmingServiceProtocol,
                           updateHandler: ((UpdatedSection) -> Void)?) { calls.append("showFullListPools"); self.updateHandler = updateHandler }
    func showPoolDetails(on viewController: UIViewController?,
                         poolInfo: PoolInfo,
                         assetManager: AssetManagerProtocol,
                         fiatService: FiatServiceProtocol,
                         poolsService: PoolsServiceInputProtocol,
                         providerFactory: BalanceProviderFactory,
                         operationFactory: WalletNetworkOperationFactoryProtocol,
                         assetsProvider: AssetProviderProtocol,
                         marketCapService: MarketCapServiceProtocol,
                         farmingService: DemeterFarmingServiceProtocol) { calls.append("showPoolDetails"); poolId = poolInfo.poolId }
    func showManageAccount(on view: UIViewController, completion: @escaping () -> Void) { calls.append("showManageAccount") }
    func showGenerateQR(on controller: UIViewController?,
                        accountId: String,
                        address: String,
                        username: String,
                        qrEncoder: WalletQREncoderProtocol,
                        sharingFactory: AccountShareFactoryProtocol,
                        assetManager: AssetManagerProtocol?,
                        assetsProvider: AssetProviderProtocol?,
                        networkFacade: WalletNetworkOperationFactoryProtocol,
                        providerFactory: BalanceProviderFactory,
                        isScanQRShown: Bool,
                        marketCapService: MarketCapServiceProtocol,
                        closeHandler: (() -> Void)?) { calls.append("showGenerateQR"); qrAddress = address; qrName = username }
    func showSend(on controller: UIViewController?,
                  selectedTokenId: String?,
                  selectedAddress: String,
                  fiatService: FiatServiceProtocol?,
                  assetManager: AssetManagerProtocol?,
                  providerFactory: BalanceProviderFactory,
                  networkFacade: WalletNetworkOperationFactoryProtocol?,
                  assetsProvider: AssetProviderProtocol,
                  qrEncoder: WalletQREncoderProtocol,
                  sharingFactory: AccountShareFactoryProtocol,
                  marketCapService: MarketCapServiceProtocol) { calls.append("showSend"); recipient = selectedAddress; token = selectedTokenId }
    func showReferralProgram(from view: RedesignWalletViewProtocol?,
                             walletContext: CommonWalletContextProtocol,
                             assetManager: AssetManagerProtocol) { calls.append("showReferralProgram") }
    func showEditView(from view: RedesignWalletViewProtocol?,
                      poolsService: PoolsServiceInputProtocol,
                      editViewService: EditViewServiceProtocol,
                      completion: (() -> Void)?) { calls.append("showEditView"); editService = editViewService; editCompletion = completion }
    func showAccountOptions(from view: RedesignWalletViewProtocol?,
                            account: AccountItem?) { calls.append("showAccountOptions"); optionAccount = account }
}

extension WalletDashboardFlowTests {
    private func sendScreen(_ f: Fixture, amount: PortfolioAmountChoice?) throws -> InputAssetAmountViewController {
        PortfolioWalletRouter(wallet: f.model).showSora2Send(from: f.view, assetId: WalletAssetId.val.rawValue,
            recipient: owner.address, amount: amount)
        let container = try XCTUnwrap(f.view.presentations.last as? BlurViewController)
        XCTAssertEqual(container.modalPresentationStyle, .pageSheet)
        let nav = try XCTUnwrap(container.children.first as? UINavigationController)
        return try XCTUnwrap(nav.viewControllers.first as? InputAssetAmountViewController)
    }
    func testPortfolioPrefilledSendPreservesTheExactAmountAndAsset() throws {
        let f = make(), amount = Decimal(string: "1.234567890123456789")!
        let screen = try sendScreen(f, amount: .exact(amount)), model = try XCTUnwrap(screen.viewModel as? InputAssetAmountViewModel)
        XCTAssertEqual(model.inputedFirstAmount, amount); XCTAssertEqual(model.firstAssetId, WalletAssetId.val.rawValue)
        XCTAssertTrue(model.view === screen); XCTAssertTrue(model.assetManager === f.model.assetManager)
        XCTAssertTrue(screen.isViewLoaded)
    }
    func testPortfolioSendWithNoAmountLeavesTheFieldEmpty() throws {
        let f = make(), screen = try sendScreen(f, amount: nil)
        XCTAssertEqual(screen.viewModel.inputedFirstAmount, 0)
    }
    func testPortfolioMaximumSendUsesTheCurrentTokenBalance() throws {
        let f = make(); let balances = try XCTUnwrap(f.model.assetsProvider as? DashboardBalances)
        balances.balances = [BalanceData(identifier: WalletAssetId.val.rawValue, balance: AmountDecimal(string: "7.123456789012345678")!)]
        let screen = try sendScreen(f, amount: .max)
        XCTAssertEqual(screen.viewModel.inputedFirstAmount, Decimal(string: "7.123456789012345678"))
    }
    func testPortfolioMaximumSendDoesNotInventAnUnavailableBalance() throws {
        let f = make(); let balances = try XCTUnwrap(f.model.assetsProvider as? DashboardBalances)
        balances.unavailable = [WalletAssetId.val.rawValue]
        let screen = try sendScreen(f, amount: .max), model = try XCTUnwrap(screen.viewModel as? InputAssetAmountViewModel)
        XCTAssertEqual(model.inputedFirstAmount, 0); XCTAssertTrue(model.firstAssetBalanceUnavailable)
    }
    func testPortfolioReceiveKeepsTheWalletsNetworkSelectionFlow() {
        let f = make(); PortfolioWalletRouter(wallet: f.model).showReceive(from: f.view)
        XCTAssertEqual(f.route.qrAddress, owner.address); XCTAssertEqual(f.route.qrName, owner.username)
    }
    func testPortfolioManagementRoutesKeepTheBoundWalletServices() {
        let f = make(), router = PortfolioWalletRouter(wallet: f.model)
        router.showManageWallets(from: f.view); router.showManageAssets(from: f.view)
        XCTAssertEqual(f.route.calls, ["showManageAccount", "showFullListAssets"]); XCTAssertEqual(f.route.assetAddress, owner.address)
    }
    func testPortfolioNetworkRouteRejectsSora2AndDisabledNetworks() {
        let f = make(), router = PortfolioWalletRouter(wallet: f.model)
        XCTAssertFalse(router.showNetwork(.sora2, send: true, from: f.view))
        XCTAssertFalse(router.showNetwork(.minamoto, send: true, from: f.view)); XCTAssertTrue(f.view.presentations.isEmpty)
    }
    func testPortfolioRouterDoesNotKeepAClosedWalletAliveOrPresentEmptyScreens() {
        var router: PortfolioWalletRouter!
        autoreleasepool { let f = make(); router = PortfolioWalletRouter(wallet: f.model) }
        let view = DashboardView()
        router.showSora2Send(from: view, assetId: nil, recipient: nil, amount: nil)
        router.showSend(from: view); router.showReceive(from: view); router.showSora2Receive(from: view)
        router.showSwap(from: view, fromAssetId: "XOR", toAssetId: "VAL")
        router.showManageAssets(from: view); router.showManageWallets(from: view)
        XCTAssertTrue(view.presentations.isEmpty); XCTAssertFalse(router.showNetwork(.taira, send: false, from: view))
    }
}

extension WalletDashboardFlowTests {
    private func networkAccount(_ network: NetworkId) throws -> NetworkAccount {
        let key = Data(repeating: 3, count: 32)
        let address: String
        if network == .taira {
            let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
            address = try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "03", count: 32), chainDiscriminant: configuration.i105Discriminant)
        } else { address = network == .sora2 ? owner.address : "nexus-address-ready" }
        return NetworkAccount(walletId: owner.address, networkId: network, derivationVersion: 1, publicKey: key, address: address)
    }
    private func publishTaira(_ amount: String?, to f: Fixture) {
        f.source.snapshot = PortfolioSnapshot(wallets: [PortfolioFixtures.wallet(owner.address, "Wallet", order: 0, selected: true, networks: [.sora2, .taira])],
                                              holdings: amount.map { [PortfolioFixtures.holding(owner.address, .taira, PortfolioFixtures.xor, $0)] } ?? [],
                                              networks: [.sora2, .taira], swapsAvailable: false, swapDisclaimerAccepted: false, liveNetworks: [.sora2, .taira])
        f.source.onChange?(f.source.snapshot)
    }
    /// The list and "XOR on other networks" must not disagree after the portfolio's own read.
    func testAReadThatChangesAnotherNetworksAmountRefreshesItsRow() async throws {
        let reader = DashboardNetworkReader(), account = try networkAccount(.taira)
        let f = make(networkAccounts: { [account] }, reader: reader)
        load(f)
        await waitUntil { reader.accounts.count == 1 }
        publishTaira("5", to: f)
        await wait()
        XCTAssertEqual(reader.accounts.count, 1, "The first amounts only set the baseline")
        publishTaira("25000", to: f)
        await waitUntil { reader.accounts.count == 2 }
        publishTaira("25000", to: f)
        await wait()
        XCTAssertEqual(reader.accounts.count, 2, "No new read for an unchanged amount")
        publishTaira(nil, to: f)
        await waitUntil { reader.accounts.count == 3 }
    }

    func testAnotherWalletsBalanceDoesNotRereadTheSelectedNetwork() async throws {
        let reader = DashboardNetworkReader(), account = try networkAccount(.taira)
        let f = make(networkAccounts: { [account] }, reader: reader)
        load(f)
        await waitUntil { reader.accounts.count == 1 }
        var renders = 0
        f.model.reloadItem = { _ in renders += 1 }
        let wallets = [PortfolioFixtures.wallet(owner.address, "Mine", order: 0, selected: true, networks: [.taira]),
                       PortfolioFixtures.wallet("other", "Other", order: 1, networks: [.taira])]
        for value in ["10", "50"] {
            let holdings = [PortfolioFixtures.holding(owner.address, .taira, PortfolioFixtures.xor, "5"),
                            PortfolioFixtures.holding("other", .taira, PortfolioFixtures.xor, value)]
            f.source.snapshot = PortfolioSnapshot(wallets: wallets, holdings: holdings, networks: [.taira],
                                                  swapsAvailable: false, swapDisclaimerAccepted: false,
                                                  liveNetworks: [.taira])
            f.source.onChange?(f.source.snapshot)
        }
        await wait()
        XCTAssertGreaterThan(renders, 0)
        XCTAssertEqual(reader.accounts, [account.address])
    }
    /// Its rows are the selected wallet's, so they never sit under another wallet's numbers.
    func testOtherNetworksCardFollowsTheScope() {
        let f = make()
        load(f)
        var reloads = 0
        f.model.reloadItem = { items in if items.contains(where: { $0 === f.model.portfolioHome.otherNetworksItem }) { reloads += 1 } }
        f.source.snapshot = PortfolioSnapshot(wallets: [PortfolioFixtures.wallet(owner.address, "Mine", order: 0, selected: true),
                                                        PortfolioFixtures.wallet("other", "Other", order: 1)],
                                              holdings: [PortfolioFixtures.holding(owner.address, .sora2, PortfolioFixtures.xor, "1")],
                                              networks: [.sora2], swapsAvailable: false, swapDisclaimerAccepted: false, liveNetworks: [.sora2])
        f.source.onChange?(f.source.snapshot)
        let home = f.model.portfolioHome, card = home.otherNetworksItem
        XCTAssertEqual(home.viewModel.state.scope, .allWallets)
        XCTAssertTrue(card.isShown)
        XCTAssertEqual(card.walletName, "Mine", "Under All wallets the rows say whose they are")
        XCTAssertEqual(reloads, 1)
        home.viewModel.selectScope(.wallet("other"))
        XCTAssertFalse(card.isShown)
        XCTAssertEqual(reloads, 2)
        card.rows = [NetworkAssetRow(account: NetworkAccount(walletId: owner.address, networkId: .taira, derivationVersion: 1, publicKey: Data(repeating: 3, count: 32), address: "a"),
                                     title: "XOR", amount: "1 XOR", tag: nil, icon: nil, isMain: false)]
        XCTAssertEqual(card.itemHeight(forWidth: 390, context: nil), 0, "It takes no space")
        home.viewModel.selectScope(.wallet(owner.address))
        XCTAssertTrue(card.isShown)
        XCTAssertNil(card.walletName)
        XCTAssertGreaterThan(card.itemHeight(forWidth: 390, context: nil), 0)
    }
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }
    func testOtherNetworkRowsKeepPreparedAddressesWithoutFetchingAnInactiveNetwork() async throws {
        let account = try networkAccount(.minamoto), reader = DashboardNetworkReader()
        let fixture = make(networkAccounts: { [account] }, reader: reader)
        load(fixture)
        let row = try XCTUnwrap(networkRows(fixture).first)
        XCTAssertEqual(row.account, account)
        // The row's "Coming soon" tag says it; no second line.
        XCTAssertEqual(row.amount, "")
        XCTAssertEqual(reader.definitions, 0)
    }
    func testSora2NeverDuplicatesThePrimaryXorHoldingInOtherNetworkRows() throws {
        let account = try networkAccount(.sora2), reader = DashboardNetworkReader()
        let fixture = make(networkAccounts: { [account] }, reader: reader)
        load(fixture)
        XCTAssertTrue(networkRows(fixture).isEmpty)
        XCTAssertEqual(reader.definitions, 0)
    }
    func testLiveNetworkRowRemainsBlankUntilAnAccountBoundBalanceArrives() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        reader.hold = true
        let fixture = make(networkAccounts: { [account] }, reader: reader)
        load(fixture)
        await waitUntil { reader.pending.count == 1 }
        XCTAssertEqual(networkRows(fixture).first?.amount, "")
        reader.release()
        await waitUntil { networkRows(fixture).first?.amount.contains("XOR") == true }
        XCTAssertEqual(reader.accounts, [account.address])
        XCTAssertEqual(networkRows(fixture).first?.amount, "12.5 XOR")
    }
    func testNetworkRowsOnlyReadWhileVisibleAndCancelBeforeSendingTheAddress() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        var selections = 0
        reader.holdDefinition = true
        defer { reader.release() }
        let f = make(networkAccounts: { selections += 1; return [account] }, reader: reader)
        let screen = RedesignWalletViewController(viewModel: f.model)
        f.model.view = screen
        screen.loadViewIfNeeded()
        XCTAssertEqual(selections, 0)
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        await waitUntil { reader.pending.count == 1 }
        XCTAssertEqual(selections, 1)
        screen.beginAppearanceTransition(false, animated: false)
        screen.endAppearanceTransition()
        f.model.refreshNetworkRows()
        reader.holdDefinition = false
        reader.release()
        await wait()
        XCTAssertEqual(reader.definitions, 1)
        XCTAssertTrue(reader.accounts.isEmpty)
        XCTAssertEqual(selections, 1)
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        await waitUntil { self.networkRows(f).first?.amount == "12.5 XOR" }
        XCTAssertEqual(reader.accounts, [account.address])
        screen.beginAppearanceTransition(false, animated: false)
        screen.endAppearanceTransition()
    }

    func testSupersededRefreshesDoNotStartNetworkReads() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        let f = make(networkAccounts: { [account] }, reader: reader)
        load(f)
        for _ in 0..<99 { f.model.refreshNetworkRows() }
        await waitUntil { self.networkRows(f).first?.amount == "12.5 XOR" }
        XCTAssertEqual(reader.definitions, 1)
        XCTAssertEqual(reader.accounts, [account.address])
    }

    func testAnAccountFromAnotherWalletCannotBeDisplayedOrQueried() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        let foreign = NetworkAccount(walletId: "other", networkId: account.networkId, derivationVersion: 1,
                                     publicKey: account.publicKey, address: account.address)
        let f = make(networkAccounts: { [foreign] }, reader: reader)
        load(f)
        await wait()
        XCTAssertTrue(networkRows(f).isEmpty)
        XCTAssertEqual(reader.definitions, 0)
    }

    func testTinyPositiveXorBalanceRemainsDistinctFromZeroOnTheCardAndPicker() async throws {
        let accounts = try [networkAccount(.sora2), networkAccount(.taira)]
        let reader = DashboardNetworkReader()
        reader.quantity = "0.000000001"
        let f = make(networkAccounts: { accounts }, reader: reader)
        load(f)
        await waitUntil { self.networkRows(f).first?.amount.isEmpty == false }
        let tiny = AmountThreshold.written(step: "0.001")
        let row = try XCTUnwrap(networkRows(f).first)
        XCTAssertEqual(row.amount, "\(tiny) XOR")
        let view = PortfolioNetworkAssetRowView()
        view.configure(row)
        XCTAssertTrue(view.accessibilityLabel?.contains(AmountThreshold.spoken(row.amount)) == true)
        XCTAssertEqual(try receiveChoice(f, network: .taira).balance, tiny)
        reader.quantity = "0"
        f.model.refreshNetworkRows()
        await waitUntil { self.networkRows(f).first?.amount == "0 XOR" }
        XCTAssertEqual(try receiveChoice(f, network: .taira).balance, "0")
    }

    func testRoundedNetworkBalanceIsUnavailableOnBothTheCardAndPicker() async throws {
        let accounts = try [networkAccount(.sora2), networkAccount(.taira)]
        let reader = DashboardNetworkReader()
        reader.quantity = String(repeating: "9", count: 45)
        let f = make(networkAccounts: { accounts }, reader: reader)
        load(f)
        await waitUntil { self.networkRows(f).first?.amount.isEmpty == false }
        XCTAssertEqual(networkRows(f).first?.amount, WalletUX.balanceUnavailableText)
        XCTAssertNil(try receiveChoice(f, network: .taira).balance)
    }
    func testNetworkBalanceFailureIsUnavailableAndNeverInventsZero() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        reader.failure = NexusToriiError.invalidResponse
        let fixture = make(networkAccounts: { [account] }, reader: reader)
        load(fixture)
        await waitUntil { networkRows(fixture).first?.amount == WalletUX.balanceUnavailableText }
        XCTAssertFalse(networkRows(fixture).first?.amount.contains("0 XOR") ?? true)
    }
    func testCancelledNetworkBalanceReadDoesNotBecomeAnUnavailableBalance() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        reader.failure = CancellationError()
        let fixture = make(networkAccounts: { [account] }, reader: reader)
        load(fixture)
        await waitUntil { reader.definitions == 1 }
        for _ in 0..<3 { await Task.yield() }
        XCTAssertEqual(networkRows(fixture).first?.amount, "")
    }
    func testSuccessfulRefreshReplacesAnUnavailableNetworkBalance() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        reader.failure = NexusToriiError.invalidResponse
        let fixture = make(networkAccounts: { [account] }, reader: reader)
        load(fixture)
        await waitUntil { networkRows(fixture).first?.amount == WalletUX.balanceUnavailableText }
        reader.failure = nil; reader.quantity = "27.125"
        fixture.model.refreshNetworkRows()
        await waitUntil { networkRows(fixture).first?.amount == "27.125 XOR" }
        XCTAssertEqual(reader.accounts, [account.address])
    }
    func testSwitchingWalletsDropsRowsBeforeAnOlderBalanceCanComplete() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        var accounts = [account]
        reader.hold = true
        let fixture = make(networkAccounts: { accounts }, reader: reader)
        load(fixture)
        await waitUntil { reader.pending.count == 1 }
        accounts = []
        SelectedWalletSettings.shared.commitInternalValue(nil)
        fixture.model.refreshNetworkRows()
        XCTAssertTrue(networkRows(fixture).isEmpty)
        reader.release()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(networkRows(fixture).isEmpty)
    }
    func testAccountChangeDuringAReadCannotPublishThatWalletsBalance() async throws {
        let account = try networkAccount(.taira), reader = DashboardNetworkReader()
        reader.hold = true
        let fixture = make(networkAccounts: { [account] }, reader: reader)
        load(fixture)
        await waitUntil { reader.pending.count == 1 }
        SelectedWalletSettings.shared.commitInternalValue(nil)
        reader.release()
        for _ in 0..<5 { await Task.yield() }
        XCTAssertEqual(networkRows(fixture).first?.amount, "")
    }
    func testRepeatingAnUnchangedPreparedNetworkDoesNotReloadItsCard() throws {
        var accounts = [try networkAccount(.minamoto)]
        let fixture = make(networkAccounts: { accounts })
        load(fixture)
        XCTAssertEqual(networkRows(fixture).count, 1)
        var reloads = 0
        fixture.model.reloadItem = { items in reloads += items.filter { $0 is PortfolioOtherNetworksItem }.count }
        fixture.model.refreshNetworkRows()
        XCTAssertEqual(reloads, 0, "the same rows do not reload the other-networks card")
        accounts = []
        fixture.model.refreshNetworkRows()
        XCTAssertEqual(reloads, 1)
    }
    func testRemovingTheLastPreparedNetworkCollapsesItsCard() throws {
        var accounts = [try networkAccount(.minamoto)]
        let fixture = make(networkAccounts: { accounts })
        load(fixture)
        XCTAssertEqual(networkRows(fixture).count, 1)
        accounts = []; fixture.model.refreshNetworkRows()
        XCTAssertTrue(networkRows(fixture).isEmpty)
    }
    private func receiveChoice(_ fixture: Fixture, network: NetworkId) throws -> WalletNetworkChoice {
        fixture.model.receive { XCTFail("Expected a choice of networks") }
        let container = try XCTUnwrap(fixture.view.presentations.last as? BlurViewController)
        let navigation = try XCTUnwrap(container.children.first as? UINavigationController)
        let picker = try XCTUnwrap(navigation.topViewController as? WalletNetworkPickerViewController)
        picker.loadViewIfNeeded()
        return try XCTUnwrap(picker.item?.rows.first { $0.choice.network.id == network }?.choice)
    }

    func testReceiveDoesNotShowACachedXorBalanceFlaggedUnavailable() throws {
        let accounts = [try networkAccount(.sora2), try networkAccount(.taira)]
        let fixture = make(networkAccounts: { accounts })
        let provider = try XCTUnwrap(fixture.model.assetsProvider as? DashboardBalances)
        let xor = WalletAssetId.xor.rawValue
        provider.balances = [BalanceData(identifier: xor, balance: AmountDecimal(value: 8))]
        provider.unavailable = [xor]
        XCTAssertNil(try receiveChoice(fixture, network: .sora2).balance)
    }

    func testReceiveCannotAttachAnOldWalletsXorToTheNewWalletsAddress() throws {
        let accounts = try [NetworkId.sora2, .taira].map { network in
            let original = try networkAccount(network)
            return NetworkAccount(walletId: "other", networkId: network, derivationVersion: 1,
                                  publicKey: original.publicKey, address: "other-\(network.rawValue)")
        }
        let fixture = make(networkAccounts: { accounts })
        let provider = try XCTUnwrap(fixture.model.assetsProvider as? DashboardBalances)
        provider.balances = [BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 8))]
        let choice = try receiveChoice(fixture, network: .sora2)
        XCTAssertEqual(choice.account.walletId, "other")
        XCTAssertNil(choice.balance)
    }

    func testChangingOnlyTheNetworkAddressClearsOldBalanceFromPickerAndCard() async throws {
        let primary = try networkAccount(.sora2)
        var other = try networkAccount(.taira)
        let reader = DashboardNetworkReader()
        let fixture = make(networkAccounts: { [primary, other] }, reader: reader)
        load(fixture)
        await waitUntil { networkRows(fixture).first?.amount == "12.5 XOR" }
        XCTAssertEqual(try receiveChoice(fixture, network: .taira).balance, "12.5")
        let config = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let address = try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "04", count: 32),
                                                   chainDiscriminant: config.i105Discriminant)
        other = NetworkAccount(walletId: primary.walletId, networkId: .taira, derivationVersion: 1,
                               publicKey: Data(repeating: 4, count: 32), address: address)
        XCTAssertNil(try receiveChoice(fixture, network: .taira).balance)
        reader.hold = true
        reader.quantity = "27"
        fixture.model.refreshNetworkRows()
        XCTAssertEqual(networkRows(fixture).first?.amount, "")
        await waitUntil { reader.pending.count == 1 }
        reader.release()
        await waitUntil { networkRows(fixture).first?.amount == "27 XOR" }
    }

    func testReceiveShowsNetworkChoicesWhenTheWalletHasMultipleNetworkAddresses() throws {
        let accounts = [try networkAccount(.sora2), try networkAccount(.taira)]
        let fixture = make(networkAccounts: { accounts })
        load(fixture)
        var openedPrimary = false
        fixture.model.receive { openedPrimary = true }
        let container = try XCTUnwrap(fixture.view.presentations.last as? BlurViewController)
        let navigation = try XCTUnwrap(container.children.first as? UINavigationController)
        let picker = try XCTUnwrap(navigation.topViewController as? WalletNetworkPickerViewController)
        picker.loadViewIfNeeded()
        XCTAssertEqual(picker.item?.rows.count, 2)
        XCTAssertFalse(openedPrimary)
        let identities = (picker.item?.rows ?? []).map(\.identifier)
        XCTAssertTrue(identities.contains("wallet.network-choice.sora2"))
        XCTAssertTrue(identities.contains("wallet.network-choice.taira"))
    }
    func testReceiveOnAnotherNetworkOpensSora2sReceiveScreenWithThatAddress() throws {
        let previousTaira = SettingsManager.shared.isTairaEnabled
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        defer { SettingsManager.shared.isTairaEnabled = previousTaira }
        let account = try networkAccount(.taira)
        let fixture = make(networkAccounts: { [account] })
        fixture.model.openNetworkReceive(account: account)
        let container = try XCTUnwrap(fixture.view.presentations.last as? BlurViewController)
        let navigation = try XCTUnwrap(container.children.first as? UINavigationController)
        let receive = try XCTUnwrap(navigation.viewControllers.first as? ReceiveViewController)
        let model = try XCTUnwrap(receive.viewModel as? NexusReceiveViewModel)
        XCTAssertEqual(model.address, account.address)
        XCTAssertTrue(model.name.hasPrefix("Taira"))
        // A Receive for another wallet's account opens nothing.
        let other = NetworkAccount(walletId: "another-wallet", networkId: .taira, derivationVersion: 1,
                                   publicKey: account.publicKey, address: account.address)
        let shown = fixture.view.presentations.count
        fixture.model.openNetworkReceive(account: other)
        XCTAssertEqual(fixture.view.presentations.count, shown)
    }
    private func openTairaPage(_ f: Fixture, _ account: NetworkAccount) throws -> NexusNetworkDetailViewController {
        f.model.openNetwork(account: account)
        let container = try XCTUnwrap(f.view.presentations.last as? BlurViewController)
        let navigation = try XCTUnwrap(container.children.first as? UINavigationController)
        return try XCTUnwrap(navigation.viewControllers.first as? NexusNetworkDetailViewController)
    }
    /// Found by a live send: the Taira page showed the new balance and the home kept the old one,
    /// because closing a page opened over the home is no `viewWillAppear` there.
    func testClosingANetworkPageShowsItsNewBalanceOnTheHome() async throws {
        let previousTaira = SettingsManager.shared.isTairaEnabled
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        defer { SettingsManager.shared.isTairaEnabled = previousTaira }
        let reader = DashboardNetworkReader(), account = try networkAccount(.taira)
        let f = make(networkAccounts: { [account] }, reader: reader)
        load(f)
        await waitUntil { networkRows(f).first?.amount == "12.5 XOR" }
        let page = try openTairaPage(f, account)
        reader.quantity = "11.49"
        page.onClose?()
        await waitUntil { networkRows(f).first?.amount == "11.49 XOR" }
    }
    func testClosingANetworkPageRereadsThePortfolioAsWellAsItsRow() async throws {
        let previousTaira = SettingsManager.shared.isTairaEnabled
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        defer { SettingsManager.shared.isTairaEnabled = previousTaira }
        let reader = DashboardNetworkReader(), account = try networkAccount(.taira)
        let f = make(networkAccounts: { [account] }, reader: reader)
        load(f)
        await waitUntil { reader.accounts.count == 1 }
        let refreshes = f.source.refreshes
        let page = try openTairaPage(f, account)
        page.onClose?()
        await waitUntil { reader.accounts.count == 2 }
        XCTAssertEqual(f.source.refreshes, refreshes + 1)
    }
    func testSendingWithOnlyOneAvailableNetworkUsesTheExistingSora2Route() throws {
        let accounts = [try networkAccount(.sora2), try networkAccount(.minamoto)]
        let fixture = make(networkAccounts: { accounts })
        load(fixture)
        fixture.model.sendFromWallet()
        XCTAssertEqual(fixture.route.calls, ["showSend"])
        XCTAssertTrue(fixture.view.presentations.isEmpty)
    }
    private func card(_ f: Fixture) throws -> (UINavigationController, InputAssetAmountViewController) {
        let container = try XCTUnwrap(f.view.presentations.last as? BlurViewController)
        let navigation = try XCTUnwrap(container.children.first as? UINavigationController)
        return (navigation, try XCTUnwrap(navigation.viewControllers.first as? InputAssetAmountViewController))
    }
    private func sendFixture(_ accounts: [NetworkAccount], reader: NexusToriiReading? = nil) -> Fixture {
        let fixture = make(networkAccounts: { accounts }, reader: reader)
        fixture.model.canSend = { $0 != .minamoto }
        fixture.model.sendPreflight = { _, _, proceed in proceed() }
        return fixture
    }
    /// Send used to ask for a network first, then open Taira's page and wait on it, then the form, then the
    /// recipient over the form.
    func testSendOpensItsFormAtOnceWithTheNetworksAsPills() throws {
        let fixture = sendFixture([try networkAccount(.sora2), try networkAccount(.minamoto), try networkAccount(.taira)])
        load(fixture)
        fixture.model.sendFromWallet()
        XCTAssertEqual(fixture.view.presentations.count, 1)
        let (navigation, form) = try card(fixture)
        XCTAssertEqual(navigation.viewControllers.count, 1)
        form.loadViewIfNeeded()
        XCTAssertEqual(form.networkPills.options.map(\.network), [.sora2, .taira], "A network that is not live yet is not offered")
        XCTAssertEqual(form.networkPills.options.map { $0.tag != nil }, [false, true], "The testnet says so")
        XCTAssertEqual(form.networkPills.selected, .sora2)
        XCTAssertTrue(form.viewModel is InputAssetAmountViewModel)
        XCTAssertTrue(fixture.route.calls.isEmpty)
    }
    func testConflictingNativeBalancesCannotAutomaticallySwitchTheSendNetwork() async throws {
        let previousTaira = SettingsManager.shared.isTairaEnabled
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        defer { SettingsManager.shared.isTairaEnabled = previousTaira }
        let fixture = sendFixture([try networkAccount(.sora2), try networkAccount(.taira)])
        let provider = try XCTUnwrap(fixture.model.assetsProvider as? DashboardBalances)
        provider.balances = [0, 8].map {
            BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: Decimal($0)))
        }
        load(fixture)
        await waitUntil { networkRows(fixture).first?.amount == "12.5 XOR" }
        fixture.model.sendFromWallet()
        let (_, form) = try card(fixture)
        form.loadViewIfNeeded()
        XCTAssertEqual(form.networkPills.selected, .sora2)
    }
    func testSendStartsOnTheOtherNetworkWhenOnlyThatOneHoldsXor() async throws {
        let previousTaira = SettingsManager.shared.isTairaEnabled
        SettingsManager.shared.nexusEnabled = true; SettingsManager.shared.isTairaEnabled = true
        defer { SettingsManager.shared.isTairaEnabled = previousTaira }
        let fixture = sendFixture([try networkAccount(.sora2), try networkAccount(.taira)])
        (fixture.model.assetsProvider as? DashboardBalances)?.balances = [BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0))]
        load(fixture)
        await waitUntil { networkRows(fixture).first?.amount == "12.5 XOR" }
        fixture.model.sendFromWallet()
        let (_, form) = try card(fixture)
        XCTAssertEqual(form.networkPills.selected, .taira)
        XCTAssertTrue(form.viewModel is NexusInputAmountViewModel)
    }
    func testSendOnANamedNetworkStartsThere() throws {
        let previousTaira = SettingsManager.shared.isTairaEnabled
        SettingsManager.shared.nexusEnabled = true; SettingsManager.shared.isTairaEnabled = true
        defer { SettingsManager.shared.isTairaEnabled = previousTaira }
        let fixture = sendFixture([try networkAccount(.sora2), try networkAccount(.taira)])
        load(fixture)
        fixture.model.sendFromWallet(on: .taira)
        XCTAssertEqual(try card(fixture).1.networkPills.selected, .taira)
    }
    func testSendOnSora2WaitsForTheKeysBeforeAnythingOpens() throws {
        let fixture = sendFixture([try networkAccount(.sora2), try networkAccount(.taira)])
        load(fixture)
        var proceed: (@MainActor () -> Void)?
        fixture.model.sendPreflight = { _, _, go in proceed = go }
        fixture.model.sendFromWallet()
        XCTAssertTrue(fixture.view.presentations.isEmpty)
        proceed?()
        XCTAssertEqual(fixture.view.presentations.count, 1)
    }
}

@MainActor
private final class DashboardNetworkReader: NexusToriiReading {
    var failure: Error?
    var quantity = "12.500000001"
    var hold = false
    var holdDefinition = false
    var pending: [() -> Void] = []
    private(set) var definitions = 0
    private(set) var accounts: [String] = []
    func xorAssetDefinition(configuration: NexusNetworkConfiguration) async throws -> NexusAssetDefinition {
        definitions += 1
        if holdDefinition {
            await withCheckedContinuation { continuation in pending.append { continuation.resume() } }
        }
        if let failure { throw failure }
        return NexusAssetDefinition(id: NexusAssetDefinitionIdentity.tairaXorDefinitionID)
    }
    func accountAssets(account: String, configuration: NexusNetworkConfiguration, asset: String, limit: Int, offset: Int) async throws -> NexusAccountAssetList {
        accounts.append(account)
        let data = try JSONSerialization.data(withJSONObject: ["items": [["account_id": account, "asset": asset, "asset_name": "xor", "asset_alias": "xor#universal", "quantity": quantity, "scope": "global"]], "has_more": false, "count_mode": "exact", "total": 1])
        let response = try JSONDecoder().decode(NexusAccountAssetList.self, from: data)
        if hold { return await withCheckedContinuation { continuation in pending.append { continuation.resume(returning: response) } } }
        return response
    }
    func release() { let callbacks = pending; pending = []; callbacks.forEach { $0() } }
    func status(hash: String, configuration: NexusNetworkConfiguration) async throws -> NexusPipelineStatus { XCTFail("Balance reads cannot request transaction status"); throw NexusToriiError.invalidResponse }
    func hasAuthoritativeCommittedTransaction(account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String, transactionHash: String) async throws -> Bool { XCTFail("Balance reads cannot look up transfers"); return false }
    func transferHistoryPage(account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String, cursor: String?) async throws -> NexusCursorHistoryPage { XCTFail("Balance reads cannot fetch history"); throw NexusToriiError.invalidResponse }
    func committedXorTransfers(account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String, transactionHash: String) async throws -> [NexusTransferHistoryItem] { XCTFail("Balance reads cannot request transaction evidence"); return [] }
}
