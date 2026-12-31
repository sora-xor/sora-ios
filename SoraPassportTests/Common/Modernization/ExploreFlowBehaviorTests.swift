// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import Combine
import SoraFoundation
import SoraKeystore
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class ExploreFlowBehaviorTests: XCTestCase {
    private var language = "en"
    private var enabled = false
    private var animations = true
    override func setUp() {
        super.setUp()
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        enabled = SettingsManager.shared.polkamarktEnabled
        animations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
    }
    override func tearDown() {
        LocalizationManager.shared.selectedLocalization = language
        SettingsManager.shared.polkamarktEnabled = enabled
        UIView.setAnimationsEnabled(animations)
        super.tearDown()
    }
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
    private func screen() -> (ExploreViewController, ExploreFlowHome, ExploreFlowPage, ExploreFlowRoute) {
        let home = ExploreFlowHome()
        let search = ExploreFlowPage()
        let route = ExploreFlowRoute()
        let screen = ExploreViewController(home: home, searchViewModel: search)
        screen.wireframe = route
        screen.loadViewIfNeeded()
        screen.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        screen.view.layoutIfNeeded()
        return (screen, home, search, route)
    }
    func testExploreBuildsItsPageAndSearchOnce() {
        let (screen, home, search, _) = screen()
        XCTAssertEqual(home.setups, 1)
        XCTAssertEqual(search.setups, 1)
        XCTAssertFalse(screen.homeView.isHidden)
        XCTAssertEqual(views(ExplorePageView.self, in: screen.view).map(\.isHidden), [true])
        screen.applyLocalization()
        XCTAssertNotNil(screen.navigationItem.title)
        XCTAssertNotNil(screen.navigationItem.searchController?.searchBar.placeholder)
    }
    /// The flower means Swap everywhere, and a bare chart said nothing: both buttons are words on the page now.
    func testTheBarHasNoUnlabelledButtons() {
        SettingsManager.shared.polkamarktEnabled = true
        let (screen, _, _, _) = screen()
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        XCTAssertNil(screen.navigationItem.leftBarButtonItem)
        XCTAssertNil(screen.navigationItem.rightBarButtonItem)
    }
    func testSearchPresentationRestoresThePageWhenDismissed() throws {
        let (screen, _, model, _) = screen()
        XCTAssertEqual(model.visibility, [false])
        let search = try XCTUnwrap(screen.navigationItem.searchController)
        let results = try XCTUnwrap(views(ExplorePageView.self, in: screen.view).first)
        search.searchBar.text = "VAL"
        screen.willPresentSearchController(search)
        XCTAssertEqual(model.visibility, [false, true])
        XCTAssertEqual(model.queries.last, "VAL")
        XCTAssertFalse(results.isHidden)
        XCTAssertTrue(screen.homeView.isHidden)
        screen.willDismissSearchController(search)
        XCTAssertEqual(model.visibility, [false, true, false])
        XCTAssertTrue(results.isHidden)
        XCTAssertFalse(screen.homeView.isHidden)
    }
    func testSearchDebouncesToTheLatestText() async throws {
        let (screen, _, model, _) = screen()
        let search = try XCTUnwrap(screen.navigationItem.searchController)
        search.searchBar.text = "Old"
        screen.updateSearchResults(for: search)
        search.searchBar.text = "XOR"
        screen.updateSearchResults(for: search)
        for _ in 0..<150 where model.queries.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(model.queries, ["xor"])
    }
    func testCreatePoolRoutesFromTheCurrentScreen() {
        let (screen, _, _, route) = screen()
        let button = screen.homeView.createPoolButton
        XCTAssertEqual(button.sora.attributedText?.attributedString.string,
                       R.string.localizable.exploreCreatePool(preferredLanguages: .currentLocale))
        button.sendActions(for: .touchUpInside)
        XCTAssertTrue(route.liquidityController === screen)
    }
    func testPredictionMarketsRechecksFeatureAdmission() {
        SettingsManager.shared.polkamarktEnabled = true
        let (screen, _, _, _) = screen()
        var opened = 0
        screen.showPredictionMarkets = { opened += 1 }
        let row = screen.homeView.marketsRow
        XCTAssertFalse(row.isHidden)
        XCTAssertEqual(row.content.titleLabel.sora.text, WalletUX.text("Prediction markets"))
        XCTAssertTrue(row.accessibilityLabel?.hasPrefix(WalletUX.text("Prediction markets")) ?? false)
        row.sendActions(for: .touchUpInside)
        XCTAssertEqual(opened, 1)
        SettingsManager.shared.polkamarktEnabled = false
        row.sendActions(for: .touchUpInside)
        XCTAssertEqual(opened, 1)
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        XCTAssertTrue(row.isHidden)
    }
    func testRowsOpenWhatTheyShow() async throws {
        let (screen, home, _, _) = screen()
        home.content = ExploreHomeContent(
            tokens: .loaded([ExploreAssetViewModel(assetId: "xor", title: "SORA"), ExploreAssetViewModel(assetId: "val", title: "Validator")]),
            pools: .loaded([ExplorePoolViewModel(poolId: "xor-val", title: "XOR-VAL", serialNumber: "")]))
        for _ in 0..<100 where screen.homeView.tokensCard.rows.count != 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        try XCTUnwrap(screen.homeView.tokensCard.rows.last).sendActions(for: .touchUpInside)
        try XCTUnwrap(screen.homeView.poolsCard.rows.first).sendActions(for: .touchUpInside)
        XCTAssertEqual(home.tokens, ["val"])
        XCTAssertEqual(home.pools, ["xor-val"])
    }
    func testFallbackAssetsPublishTheSameRowsReturnedToThePage() async {
        let manager = ExploreFlowAssets()
        let prices = ExploreFlowPrices()
        let service = ExploreAssetViewModelService(marketCapService: ExploreFlowMarket(), fiatService: nil,
            itemFactory: ExploreItemFactory(assetManager: manager), assetInfos: manager.assets, priceInfoService: prices)
        let result = await service.setup()
        XCTAssertEqual(result.map(\.assetId), ["xor", "val"])
        XCTAssertEqual(service.viewModels, result)
        XCTAssertEqual(prices.requests, [["val", "xor"]])
        XCTAssertEqual(result.map(\.serialNumber), ["1", "2"])
        XCTAssertTrue(result.allSatisfy { $0.price == "" && $0.marketCap.value == nil })
    }
    func testPartialMarketDataDoesNotRemoveAnAssetFromExplore() async throws {
        let manager = ExploreFlowAssets()
        let prices = ExploreFlowPrices()
        prices.value = PriceInfo(fiatData: [PIExactFiatData(id: "val", priceUsd: try PIQuantity("3"))],
            marketCapInfo: [MarketCapInfo(assetId: "val", hourDelta: 1, liquidity: 100)])
        let service = ExploreAssetViewModelService(marketCapService: ExploreFlowMarket(), fiatService: nil,
            itemFactory: ExploreItemFactory(assetManager: manager), assetInfos: manager.assets, priceInfoService: prices)
        let rows = await service.setup()
        XCTAssertEqual(rows.map(\.assetId), ["val", "xor"])
        XCTAssertEqual(rows.map(\.serialNumber), ["1", "2"])
        XCTAssertEqual(rows.first?.price, "$3")
        XCTAssertEqual(rows.first?.marketCap.value, "$300")
        XCTAssertEqual(rows.last?.price, "")
        XCTAssertNil(rows.last?.marketCap.value)
    }
    func testPricesFromAnEarlierDayAreNotShownAsTodays() async throws {
        let manager = ExploreFlowAssets()
        let prices = ExploreFlowPrices()
        prices.value = PriceInfo(fiatData: [PIExactFiatData(id: "val", priceUsd: try PIQuantity("3"))],
            marketCapInfo: [MarketCapInfo(assetId: "val", hourDelta: 1, liquidity: 100)],
            pricesAsOf: Date(timeIntervalSinceNow: -86_400))
        let service = ExploreAssetViewModelService(marketCapService: ExploreFlowMarket(), fiatService: nil,
            itemFactory: ExploreItemFactory(assetManager: manager), assetInfos: manager.assets, priceInfoService: prices)
        let rows = await service.setup()
        XCTAssertFalse(rows.arePriced)
        XCTAssertTrue(rows.allSatisfy { $0.price == "" && $0.marketCap.value == nil && $0.deltaPrice.value == nil })
    }
    func testPoolRatesFillTheExistingRowsInOrderWithOneBatch() async throws {
        let assets = ExploreFlowAssets()
        let factory = ExploreItemFactory(assetManager: assets)
        let rates = ExploreFlowRates()
        let service = ExplorePoolsViewModelService(
            itemFactory: factory, poolsService: ExploreFlowPools(), apyService: rates,
            fiatService: FiatService(assets: { [] })
        )
        var lists: [[ExplorePoolViewModel]] = []
        let subscription = service.$viewModels.dropFirst().sink { rows in
            XCTAssertTrue(Thread.isMainThread)
            lists.append(rows)
        }
        service.setup()
        for _ in 0..<200 where lists.count < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        withExtendedLifetime(subscription) {}
        XCTAssertEqual(lists.count, 2)
        XCTAssertEqual(lists.first?.map(\.poolId), ["first", "second"])
        XCTAssertTrue(lists.first?.allSatisfy { $0.apy == nil } == true)
        XCTAssertEqual(lists.last?.map(\.poolId), ["first", "second"])
        XCTAssertEqual(lists.last?.map(\.serialNumber), ["1", "2"])
        XCTAssertEqual(lists.last?.map(\.apy), ["", factory.apyText(Decimal(string: "0.125"))])
        XCTAssertFalse(lists.last?.last?.apy?.isEmpty ?? true)
        let batches = await rates.batches
        XCTAssertEqual(batches, 1)
        XCTAssertEqual(assets.lookups, 4)
        XCTAssertEqual(factory.apyText(.greatestFiniteMagnitude), "")
    }

    func testValuationKeepsFirstUsableBasePriceAndTreatsOverflowAsUnknown() throws {
        let pools = [
            ExplorePoolsService.ScannedPool(id: "a", baseAssetId: "xor", targetAssetId: "val", reserves: 10),
            ExplorePoolsService.ScannedPool(id: "b", baseAssetId: "val", targetAssetId: "xor", reserves: .greatestFiniteMagnitude),
            ExplorePoolsService.ScannedPool(id: "c", baseAssetId: "other", targetAssetId: "xor", reserves: 4),
        ]
        let prices = [
            PIExactFiatData(id: "xor", priceUsd: nil),
            PIExactFiatData(id: "xor", priceUsd: try PIQuantity("2")),
            PIExactFiatData(id: "xor", priceUsd: try PIQuantity("99")),
            PIExactFiatData(id: "val", priceUsd: try PIQuantity("2")),
        ]
        let valued = ExplorePoolsService.value(pools, with: prices)
        XCTAssertEqual(valued.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(valued.map(\.tvl), [40, 0, 0])
        XCTAssertEqual(valued.map(\.tvlIsKnown), [true, false, false])
    }

    func testFarmListSortsByValueAndPreservesUnknownPricing() async throws {
        let source = ExploreFlowFarms()
        let manager = ExploreFlowAssets()
        source.farms = [Farm(id: "unknown", name: "Unknown", baseAsset: manager.assets[0], poolAsset: nil,
                             rewardAsset: nil, tvl: 0, apr: 0, depositFee: 0, tvlIsKnown: false, aprIsKnown: false),
                        Farm(id: "known", name: "Known", baseAsset: manager.assets[0], poolAsset: manager.assets[1],
                             rewardAsset: manager.assets[0], tvl: 1200, apr: Decimal(string: "0.25")!, depositFee: 0)]
        let service = ExploreFarmsViewModelService(demeterFarmingService: source)
        service.setup()
        for _ in 0..<100 where service.viewModels.first?.farmId == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.viewModels.map(\.farmId), ["known", "unknown"])
        XCTAssertEqual(service.viewModels.map(\.serialNumber), ["1", "2"])
        XCTAssertEqual(service.viewModels.last?.tvl, "")
        XCTAssertEqual(service.viewModels.last?.apr, "")
        XCTAssertEqual(service.viewModels.first?.apr, "25% APR")
        XCTAssertEqual(service.getFarm(with: "known")?.name, "Known")
    }
    func testExploreLeavesOutFarmsThatHaveEnded() async throws {
        let source = ExploreFlowFarms()
        let manager = ExploreFlowAssets()
        source.farms = [true, false].map { ended in
            Farm(id: ended ? "ended" : "open", name: "XOR-VAL", baseAsset: manager.assets[0], poolAsset: manager.assets[1],
                 rewardAsset: manager.assets[0], tvl: 100, apr: 0, depositFee: 0, isRemoved: ended)
        }
        let service = ExploreFarmsViewModelService(demeterFarmingService: source)
        service.setup()
        for _ in 0..<100 where service.viewModels.first?.farmId == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(service.viewModels.map(\.farmId), ["open"])
        XCTAssertEqual(service.viewModels.map(\.serialNumber), ["1"])
    }
    func testFarmLoadingFailureEndsPlaceholders() async throws {
        let source = ExploreFlowFarms(); source.fails = true
        let service = ExploreFarmsViewModelService(demeterFarmingService: source)
        service.setup()
        for _ in 0..<100 where !service.viewModels.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(service.viewModels.isEmpty)
    }
}

private final class ExploreFlowHome: ExploreHomeViewModelProtocol {
    @Published var content = ExploreHomeContent()
    var contentPublisher: AnyPublisher<ExploreHomeContent, Never> { $content.eraseToAnyPublisher() }
    var setups = 0
    var tokens: [String] = []
    var pools: [String] = []
    func setup() { setups += 1 }
    func select(token: ExploreAssetViewModel) { tokens.append(token.assetId ?? "") }
    func select(pool: ExplorePoolViewModel) { pools.append(pool.poolId ?? "") }
}
private final class ExploreFlowPage: ExplorePageViewModelProtocol {
    @Published var snapshot = ExplorePageSnapshot()
    var snapshotPublisher: Published<ExplorePageSnapshot>.Publisher { $snapshot }
    var isNeedHeaders: Bool { false }
    var setups = 0
    var queries: [String] = []
    var visibility: [Bool] = []
    func setSearchActive(_ active: Bool) { visibility.append(active) }
    func setup() { setups += 1 }
    func didSelect(with item: ExplorePageSectionItem?) {}
    func searchTextChanged(with text: String) { queries.append(text) }
}
private final class ExploreFlowRoute: ExploreWireframeProtocol {
    weak var liquidityController: UIViewController?
    func showAssetDetails(on viewController: UIViewController?, assetId: String) {}
    func showAccountPoolDetails(on viewController: UIViewController?, poolInfo: PoolInfo) {}
    func showLiquidity(on controller: UIViewController?) { liquidityController = controller }
    func showFarmDetails(on viewController: UIViewController?, farm: Farm) {}
}
private final class ExploreFlowAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    let assets = [AssetInfo(id: "val", symbol: "VAL", chainId: "", precision: 18, icon: nil, displayName: "Validator", visible: true),
                  AssetInfo(id: "xor", symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "SORA", visible: true)]
    private(set) var lookups = 0
    func assetInfo(for identifier: String) -> AssetInfo? {
        lookups += 1
        return assets.first { $0.assetId == identifier }
    }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { UInt(assets.count) }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private final class ExploreFlowPrices: PriceInfoServiceProtocol {
    var value = PriceInfo(fiatData: [], marketCapInfo: [])
    var requests: [[String]] = []
    func getPriceInfo(for assetIds: [String]) async -> PriceInfo { requests.append(assetIds); return value }
}
private final class ExploreFlowMarket: MarketCapServiceProtocol {
    func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] }
}
private final class ExploreFlowFarms: DemeterFarmingServiceProtocol {
    var farms: [Farm] = []
    var fails = false
    func getUserFarmInfos(baseAssetId: String?, targetAssetId: String?) async -> [UserFarm] { [] }
    func loadUserFarmInfos(baseAssetId: String?, targetAssetId: String?, accountId: Data) async throws -> [UserFarm] { [] }
    func getAllFarms() async throws -> [Farm] { if fails { throw NSError(domain: "fixture", code: 1) }; return farms }
    func getFarm(with id: String) -> Farm? { farms.first { $0.id == id } }
    func getFarmDetails(baseAssetId: String, poolAssetId: String, rewardAssetId: String) async throws -> [Farm] { [] }
    func getSingleSidedXorFarmedPools(completion: @escaping ([UserFarmInfo]) -> Void) { completion([]) }
}

private final class ExploreFlowPools: ExplorePoolsServiceInputProtocol {
    func getPools(with fiatData: [PIExactFiatData]) async throws -> [ExplorePool] {
        [
            ExplorePool(id: "first", baseAssetId: "xor", targetAssetId: "val", tvl: 20),
            ExplorePool(id: "second", baseAssetId: "val", targetAssetId: "xor", tvl: 15),
        ]
    }
}

private actor ExploreFlowRates: APYServiceProtocol {
    private(set) var batches = 0
    func rates(for pairs: [APYPoolPair]) async -> [APYPoolPair: Decimal] {
        batches += 1
        return [APYPoolPair(baseAssetId: "val", targetAssetId: "xor"): Decimal(0.125)]
    }
    func getApy(for baseAssetId: String, targetAssetId: String) async -> Decimal? {
        XCTFail("Explore requested a rate per pool")
        return nil
    }
    func setup(factory: PolkaswapNetworkOperationFactoryProtocol) {}
}
