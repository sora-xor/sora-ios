// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import Combine
import SoraFoundation
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class ExploreScreenBehaviorTests: XCTestCase {
    private var previousLanguage = "en"
    override func setUp() { super.setUp(); previousLanguage = LocalizationManager.shared.selectedLocalization; LocalizationManager.shared.selectedLocalization = "en" }
    override func tearDown() { LocalizationManager.shared.selectedLocalization = previousLanguage; super.tearDown() }
    private var xor: ExploreAssetViewModel {
        ExploreAssetViewModel(assetId: "xor", symbol: "XOR", title: "SORA", price: "$2", serialNumber: "1", marketCap: .loaded("$200"), deltaPrice: .error)
    }
    private var val: ExploreAssetViewModel {
        ExploreAssetViewModel(assetId: "val", symbol: "VAL", title: "Validator", price: "$3", serialNumber: "2", marketCap: .error, deltaPrice: .error)
    }
    private var pool: ExplorePoolViewModel {
        ExplorePoolViewModel(poolId: "xor-val", title: "XOR-VAL", tvl: "$400", serialNumber: "1", apy: "4% APY", baseAssetId: "xor", targetAssetId: "val")
    }
    private var farm: ExploreFarmViewModel {
        ExploreFarmViewModel(farmId: "xor-demeter", title: "XOR Demeter", tvl: "$500 TVL", serialNumber: "1", apr: "5% APR")
    }
    private func search(manager: ExplorationAssets = ExplorationAssets()) -> (ExploreSearchPageViewModel, ExplorationRoute) {
        let factory = ExploreItemFactory(assetManager: manager)
        let assets = ExploreAssetViewModelService(marketCapService: ExplorationMarket(), fiatService: nil, itemFactory: factory, assetInfos: [])
        let pools = ExplorePoolsViewModelService(itemFactory: factory, poolsService: ExplorationPools(), apyService: ExplorationAPY())
        let farms = ExploreFarmsViewModelService(demeterFarmingService: ExplorationFarms())
        assets.viewModels = [xor, val]; pools.viewModels = [pool]; farms.viewModels = [farm]
        let route = ExplorationRoute()
        return (ExploreSearchPageViewModel(wireframe: route, assetViewModelsService: assets, poolViewModelsService: pools, farmsViewModelsService: farms, accountPoolsService: nil), route)
    }
    private func snapshot(_ groups: [[ExplorePageSectionItem]]) -> ExplorePageSnapshot {
        var result = ExplorePageSnapshot()
        for items in groups { let section = ExplorePageSection(items: items); result.appendSections([section]); result.appendItems(items, toSection: section) }
        return result
    }
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
    private func settle() async { try? await Task.sleep(nanoseconds: 40_000_000) }
    /// The lists reach search over the main queue, in turn: what was sent before this has arrived after it.
    private func delivered() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }
    private func texts(_ view: UIView) -> [String] { views(UILabel.self, in: view).compactMap { $0.text ?? $0.attributedText?.string } }

    func testSearchSetupDisplaysAlreadyLoadedCatalog() {
        let (model, _) = search()
        model.setup()
        XCTAssertEqual(model.snapshot.numberOfSections, 3)
        XCTAssertEqual(model.snapshot.numberOfItems, 4)
    }
    func testHiddenSearchDoesNoWorkAndReopeningReadsTheLatestLists() async throws {
        let manager = ExplorationAssets()
        let (model, route) = search(manager: manager)
        var counts: [Int] = []
        let sink = model.snapshotPublisher.dropFirst().sink { counts.append($0.numberOfItems) }
        defer { sink.cancel() }
        model.setSearchActive(false)
        model.setup()
        model.searchTextChanged(with: "xor")
        model.assetViewModelsService.viewModels = [xor]
        model.farmsViewModelsService.viewModels = []
        await delivered()
        XCTAssertEqual(counts, [])
        XCTAssertEqual(manager.lookups, 0)
        XCTAssertEqual(manager.catalogReads, 0)

        model.setSearchActive(true)
        await delivered()
        XCTAssertEqual(counts, [2])
        XCTAssertEqual(manager.lookups, 1)
        let old = try XCTUnwrap(model.snapshot.itemIdentifiers.first)
        model.assetViewModelsService.viewModels = [xor, val] // a queued update from the first search
        model.setSearchActive(false)
        model.didSelect(with: old)
        model.assetViewModelsService.viewModels = [val]
        model.poolViewModelsService.viewModels = []
        model.searchTextChanged(with: "validator")
        model.setSearchActive(true)
        await delivered()
        XCTAssertEqual(counts, [2, 0, 1])
        model.didSelect(with: old)
        XCTAssertTrue(route.assets.isEmpty)
        model.didSelect(with: model.snapshot.itemIdentifiers.first)
        XCTAssertEqual(route.assets, ["val"])
    }

    func testSearchReusesUnpricedRowsAndInvalidatesThemWhenReservesChange() async throws {
        let manager = ExplorationAssets()
        let (model, _) = search(manager: manager)
        model.setup()
        await delivered()
        XCTAssertEqual(manager.lookups, 1)
        model.searchTextChanged(with: "xor")
        model.searchTextChanged(with: " XOR ")
        XCTAssertEqual(manager.catalogReads, 1)
        model.searchTextChanged(with: "xor-val")
        model.farmsViewModelsService.viewModels = []
        await delivered()
        XCTAssertEqual(manager.lookups, 1)

        var updated = pool
        updated.baseReserves = 53
        model.poolViewModelsService.viewModels = [updated]
        await delivered()
        XCTAssertEqual(manager.lookups, 2)
        guard case let .pool(row)? = model.snapshot.itemIdentifiers.first else { return XCTFail("Pool missing") }
        XCTAssertTrue(row.poolViewModel.tvl?.hasPrefix(Decimal(53).formatNumber()) == true)

        var priced = xor
        priced.liquidityUSD = 12
        model.assetViewModelsService.viewModels = [priced]
        await delivered()
        guard case let .pool(pricedRow)? = model.snapshot.itemIdentifiers.first else { return XCTFail("Pool missing") }
        XCTAssertEqual(pricedRow.poolViewModel.tvl, "$400")
        model.assetViewModelsService.viewModels = [xor]
        await delivered()
        XCTAssertEqual(manager.lookups, 3)
    }

    func testPartiallyLoadedPoolsKeepTheirOrderWithoutReusingDollarValues() {
        let manager = ExplorationAssets()
        let (model, _) = search(manager: manager)
        var shallow = pool
        shallow.baseReserves = 10
        var deep = pool
        deep.poolId = "xor-other"
        deep.targetAssetId = "other"
        deep.baseReserves = 100
        model.poolViewModelsService.viewModels = [shallow, ExplorePoolViewModel(serialNumber: "2"), deep]
        model.setup()
        let rows = model.snapshot.itemIdentifiers.compactMap { item -> ExplorePoolViewModel? in
            if case let .pool(row) = item { return row.poolViewModel }
            return nil
        }
        XCTAssertEqual(rows.map(\.poolId), ["xor-val", nil, "xor-other"])
        XCTAssertFalse(rows.contains { $0.tvl?.contains("$") == true })
        XCTAssertEqual(manager.lookups, 1)
    }

    func testFilteredAndIncompletePoolsCannotOpenDetails() throws {
        let (model, route) = search()
        model.poolViewModelsService.viewModels = [pool, ExplorePoolViewModel(serialNumber: "2"),
            ExplorePoolViewModel(poolId: "missing", serialNumber: "3", baseAssetId: "xor", targetAssetId: ""),
            ExplorePoolViewModel(poolId: "same", serialNumber: "4", baseAssetId: "xor", targetAssetId: "xor")]
        model.setup()
        let poolRows = model.snapshot.itemIdentifiers.filter { if case .pool = $0 { return true }; return false }
        XCTAssertEqual(poolRows.count, 4)
        for item in poolRows.dropFirst() { model.didSelect(with: item) }
        XCTAssertTrue(route.pools.isEmpty)
        let old = try XCTUnwrap(poolRows.first)
        model.searchTextChanged(with: "validator")
        model.didSelect(with: old)
        XCTAssertTrue(route.pools.isEmpty)
        model.searchTextChanged(with: "xor-val")
        model.didSelect(with: model.snapshot.itemIdentifiers.first)
        XCTAssertEqual(route.pools.map(\.poolId), ["xor-val"])
    }

    func testAssetIdentityUsesTheDisplayedDeltaWithEitherTextRepresentation() {
        var first = xor
        first.deltaPrice = .loaded(SoramitsuTextItem(text: "+2%", fontData: FontType.textM))
        var same = xor
        same.deltaPrice = .loaded(NSAttributedString(string: "+2%"))
        var changed = xor
        changed.deltaPrice = .loaded(SoramitsuTextItem(text: "-2%", fontData: FontType.textM))
        XCTAssertEqual(first, same)
        XCTAssertEqual(Set([first, same, changed]).count, 2)
    }

    func testSearchNormalizesWhitespaceAndCaseAcrossAllKinds() {
        let (model, _) = search(); model.setup()
        model.searchTextChanged(with: "  XOR  ")
        XCTAssertEqual(model.snapshot.numberOfSections, 3)
        XCTAssertEqual(model.snapshot.numberOfItems, 3)
        model.searchTextChanged(with: "VALIDATOR")
        XCTAssertEqual(model.snapshot.numberOfItems, 1)
        model.searchTextChanged(with: "no match")
        XCTAssertEqual(model.snapshot.numberOfSections, 0)
        model.searchTextChanged(with: "")
        XCTAssertEqual(model.snapshot.numberOfItems, 4)
    }
    func testRefreshingPricesPreservesTheCurrentSearchFilter() async {
        let (model, _) = search(); model.setup(); model.searchTextChanged(with: "validator")
        XCTAssertEqual(model.snapshot.numberOfItems, 1)
        var updated = xor; updated.price = "$8"
        model.assetViewModelsService.viewModels = [updated, val]
        await delivered()
        XCTAssertEqual(model.snapshot.numberOfItems, 1)
        guard case let .asset(item)? = model.snapshot.itemIdentifiers.first else { return XCTFail("Expected the matching asset") }
        XCTAssertEqual(item.assetViewModel.assetId, "val")
        model.poolViewModelsService.viewModels = []
        await delivered()
        XCTAssertEqual(model.snapshot.numberOfItems, 1)
    }
    /// A number in front of a result is its rank by value: there is none to give without prices.
    func testSearchNumbersItsResultsOnlyWhilePricesAreKnown() async {
        func numbers(_ model: ExploreSearchPageViewModel) -> [String] {
            model.snapshot.itemIdentifiers.map { item in
                switch item {
                case let .asset(row): return row.serialNumber
                case let .pool(row): return row.serialNumber
                case let .farm(row): return row.serialNumber
                }
            }
        }
        let (model, _) = search(); model.setup()
        XCTAssertEqual(numbers(model), ["", "", "", ""])
        var priced = xor; priced.liquidityUSD = 200
        model.assetViewModelsService.viewModels = [priced, val]
        await delivered()
        XCTAssertEqual(numbers(model), ["1", "2", "1", "1"])
        model.searchTextChanged(with: "validator")
        XCTAssertEqual(numbers(model), ["1"], "the prices are known whether or not a result has one")
    }
    /// Without prices a pool's value could only be worked out from an old one.
    func testSearchShowsAPoolsReservesInsteadOfAnOldValue() {
        let (model, _) = search()
        var stale = pool; stale.baseReserves = 1250
        model.poolViewModelsService.viewModels = [stale]
        model.setup(); model.searchTextChanged(with: "xor-val")
        guard case let .pool(row)? = model.snapshot.itemIdentifiers.first else { return XCTFail("Expected the pool") }
        XCTAssertFalse(row.poolViewModel.tvl?.contains("$") ?? true)
        XCTAssertTrue(row.poolViewModel.tvl?.hasPrefix(Decimal(1250).formatNumber()) ?? false)
    }
    /// Without prices no pool has a value, and the first of 400 would often be close to empty.
    func testSearchPutsTheDeepestPoolsFirstWithoutPrices() async {
        func pool(_ target: String, _ reserves: Decimal, usd: Decimal? = nil) -> ExplorePoolViewModel {
            ExplorePoolViewModel(poolId: "xor-" + target, title: "XOR-" + target, tvl: "", serialNumber: "", apy: "",
                                 baseAssetId: WalletAssetId.xor.rawValue, targetAssetId: target, tvlUSD: usd,
                                 baseReserves: reserves, targetReserves: reserves)
        }
        func targets(_ model: ExploreSearchPageViewModel) -> [String?] {
            model.snapshot.itemIdentifiers.compactMap { item in
                if case let .pool(row) = item { return row.poolViewModel.targetAssetId }
                return nil
            }
        }
        let (model, _) = search()
        model.poolViewModelsService.viewModels = [pool("dust", 0.1), pool("empty", 0), pool("deep", 900), pool("some", 5)]
        model.setup()
        XCTAssertEqual(targets(model), ["deep", "some", "dust", "empty"])
        model.searchTextChanged(with: "xor-d")
        XCTAssertEqual(targets(model), ["deep", "dust"])
        // With prices the pools come sorted by value already.
        var priced = xor; priced.liquidityUSD = 200
        model.assetViewModelsService.viewModels = [priced, val]
        await delivered()
        XCTAssertEqual(targets(model), ["dust", "deep"])
    }
    func testRepeatedSetupKeepsOnlyOneCatalogSubscription() async {
        let (model, _) = search(); model.setup(); model.setup()
        await delivered()
        var deliveries = 0
        let sink = model.snapshotPublisher.dropFirst().sink { _ in deliveries += 1 }
        model.assetViewModelsService.viewModels = [val]
        await delivered()
        XCTAssertEqual(deliveries, 1)
        withExtendedLifetime(sink) {}
    }
    /// The three lists are finished on threads of their own. Combined there, an older set could be shown after the
    /// newest one, and its rows went on loading for good.
    func testListsThatArriveTogetherAreAllShown() async {
        let loading = [ExploreAssetViewModel()], loadingPools = [ExplorePoolViewModel(serialNumber: "1")], loadingFarms = [ExploreFarmViewModel(serialNumber: "1")]
        for round in 0..<400 {
            let (model, _) = search()
            let assets = model.assetViewModelsService, pools = model.poolViewModelsService, farms = model.farmsViewModelsService
            let (tokens, listed, farmed) = ([xor, val], [pool], [farm])
            assets.viewModels = loading; pools.viewModels = loadingPools; farms.viewModels = loadingFarms
            model.setup()
            var elsewhere = false
            let sink = model.snapshotPublisher.sink { _ in if !Thread.isMainThread { elsewhere = true } }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { assets.viewModels = tokens }
                group.addTask { pools.viewModels = listed }
                group.addTask { farms.viewModels = farmed }
            }
            await delivered()
            XCTAssertFalse(elsewhere, "the lists must be put together on the main queue")
            let ids = model.snapshot.itemIdentifiers.map { item -> String? in
                switch item {
                case let .asset(row): return row.assetViewModel.assetId
                case let .pool(row): return row.poolViewModel.poolId
                case let .farm(row): return row.farmViewModel.farmId
                }
            }
            guard ids == ["xor", "val", "xor-val", "xor-demeter"], !elsewhere else {
                return XCTFail("round \(round): \(ids)")
            }
            withExtendedLifetime(sink) {}
        }
    }
    func testThePageShowsBothListsThatArriveTogether() async {
        let factory = ExploreItemFactory(assetManager: ExplorationAssets()), slow = ExplorationSlowReads()
        for round in 0..<400 {
            let assets = ExploreAssetViewModelService(marketCapService: ExplorationMarket(), fiatService: nil, itemFactory: factory, assetInfos: [], priceInfoService: slow)
            let pools = ExplorePoolsViewModelService(itemFactory: factory, poolsService: slow, apyService: ExplorationAPY())
            let farms = ExploreFarmsViewModelService(demeterFarmingService: ExplorationFarms())
            let home = ExploreHomeViewModel(wireframe: ExplorationRoute(), assetsService: assets, poolsService: pools, farmsService: farms, accountPoolsService: nil)
            home.setup()
            await delivered()
            XCTAssertEqual(home.content, ExploreHomeContent())
            let (tokens, listed) = ([xor, val], [pool])
            await withTaskGroup(of: Void.self) { group in
                group.addTask { assets.viewModels = tokens }
                group.addTask { pools.viewModels = listed }
            }
            await delivered(); await delivered()
            guard home.content.tokens != .loading, home.content.pools != .loading else {
                return XCTFail("round \(round): a card is still loading")
            }
        }
    }
    func testAnOlderTokenReadDoesNotReplaceTheNewerOne() async {
        let slow = ExplorationSlowReads(seconds: 0.05)
        let assets = ExploreAssetViewModelService(marketCapService: ExplorationMarket(), fiatService: nil, itemFactory: ExploreItemFactory(assetManager: ExplorationAssets()), assetInfos: [], priceInfoService: slow)
        let older = Task { await assets.setup() }
        older.cancel()
        assets.viewModels = [xor]
        _ = await older.value
        XCTAssertEqual(assets.viewModels.map(\.assetId), ["xor"])
    }
    func testSearchRoutesAssetAndPoolSelectionsAndIgnoresPlaceholders() {
        let (model, route) = search()
        model.didSelect(with: .asset(ExploreAssetItem(serialNumber: "1", assetViewModel: xor)))
        model.didSelect(with: .asset(ExploreAssetItem(serialNumber: "2", assetViewModel: ExploreAssetViewModel())))
        model.didSelect(with: .pool(ExplorePoolItem(serialNumber: "1", poolViewModel: pool)))
        model.didSelect(with: .farm(ExploreFarmItem(serialNumber: "1", farmViewModel: farm)))
        model.didSelect(with: nil)
        XCTAssertEqual(route.assets, ["xor"])
        XCTAssertEqual(route.pools.map(\.poolId), ["xor-val"])
        XCTAssertTrue(route.farms.isEmpty)
    }
    func testExplorePageRendersAssetPoolAndFarmCells() async throws {
        let model = ExplorationPage(headers: false)
        model.snapshot = snapshot([[
            .asset(ExploreAssetItem(serialNumber: "1", assetViewModel: xor)),
            .pool(ExplorePoolItem(serialNumber: "1", poolViewModel: pool)),
            .farm(ExploreFarmItem(serialNumber: "1", farmViewModel: farm))]])
        let page = ExplorePageView(); page.viewModel = model
        await settle()
        XCTAssertEqual(page.tableView.numberOfRows(inSection: 0), 3)
        let cells = (0..<3).compactMap { page.tableView.dataSource?.tableView(page.tableView, cellForRowAt: IndexPath(row: $0, section: 0)) }
        XCTAssertEqual(cells.count, 3)
        XCTAssertTrue(texts(cells[0]).contains("SORA"))
        XCTAssertTrue(texts(cells[1]).contains("XOR-VAL"))
        XCTAssertTrue(texts(cells[2]).contains("XOR Demeter"))
        XCTAssertTrue(page.emptyListLabel.isHidden)
        page.tableView(page.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        XCTAssertEqual(model.selected.count, 1)
        model.snapshot = ExplorePageSnapshot()
        await settle()
        XCTAssertFalse(page.emptyListLabel.isHidden)
    }
    func testReplacingPageModelStopsOldPublisherFromOverwritingNewResults() async {
        let first = ExplorationPage(headers: true)
        first.snapshot = snapshot([[.asset(ExploreAssetItem(serialNumber: "1", assetViewModel: xor))]])
        let second = ExplorationPage(headers: true)
        second.snapshot = snapshot([[.pool(ExplorePoolItem(serialNumber: "1", poolViewModel: pool))]])
        let page = ExplorePageView(); page.viewModel = first; await settle()
        page.viewModel = second; await settle()
        first.snapshot = ExplorePageSnapshot(); await settle()
        XCTAssertEqual(page.tableView.numberOfSections, 1)
        XCTAssertTrue(page.emptyListLabel.isHidden)
        page.tableView(page.tableView, didSelectRowAt: IndexPath(row: 0, section: 0))
        guard case .pool? = second.selected.first else { return XCTFail("Old publisher replaced the new page") }
        XCTAssertTrue(first.selected.isEmpty)
    }
    func testFilteredSectionHeadersDescribeTheirActualItems() async throws {
        let model = ExplorationPage(headers: true)
        let page = ExplorePageView(); page.viewModel = model
        for (item, title) in [(ExplorePageSectionItem.pool(ExplorePoolItem(serialNumber: "1", poolViewModel: pool)), "Pools"),
                              (.farm(ExploreFarmItem(serialNumber: "1", farmViewModel: farm)), "Farms"),
                              (.asset(ExploreAssetItem(serialNumber: "1", assetViewModel: xor)), "Assets")] {
            model.snapshot = snapshot([[item]]); await settle()
            let header = try XCTUnwrap(page.tableView(page.tableView, viewForHeaderInSection: 0))
            XCTAssertTrue(texts(header).contains(title.uppercased()), "Expected \(title), received \(texts(header))")
        }
    }
    func testChangingToHeaderedPageRestoresHeaderHeight() async {
        let page = ExplorePageView()
        page.viewModel = ExplorationPage(headers: false)
        await settle()
        XCTAssertEqual(page.tableView.sectionHeaderHeight, 0)
        page.viewModel = ExplorationPage(headers: true)
        await settle()
        XCTAssertNotEqual(page.tableView.sectionHeaderHeight, 0)
    }
    func testReusedAssetCellClearsThePreviousMarketCap() {
        let cell = ExploreAssetCell(style: .default, reuseIdentifier: nil)
        cell.set(item: ExploreAssetItem(serialNumber: "1", assetViewModel: xor))
        XCTAssertTrue(texts(cell).contains("$200"))
        cell.set(item: ExploreAssetItem(serialNumber: "2", assetViewModel: val))
        XCTAssertFalse(texts(cell).contains("$200"))
        XCTAssertTrue(texts(cell).contains("Validator"))
    }

    func testLoadingPreviewGivesWayToTheWholeListWhenOneRowArrives() async {
        let model = ExplorationPage(headers: false)
        var rows = (1...5).map { rank in
            ExplorePageSectionItem.pool(ExplorePoolItem(serialNumber: "", poolViewModel: ExplorePoolViewModel(serialNumber: String(rank))))
        }
        model.snapshot = snapshot([rows])
        let page = ExplorePageView()
        page.viewModel = model
        await settle()
        if LitMotion.allowed {
            XCTAssertEqual(page.tableView.numberOfRows(inSection: 0), 3)
        } else {
            XCTAssertEqual(page.tableView.numberOfSections, 0)
            XCTAssertFalse(page.emptyListLabel.isHidden)
        }

        rows[0] = .pool(ExplorePoolItem(serialNumber: "1", poolViewModel: pool))
        model.snapshot = snapshot([rows])
        await settle()
        XCTAssertEqual(page.tableView.numberOfRows(inSection: 0), 5)
        XCTAssertTrue(page.emptyListLabel.isHidden)
    }

    func testReusedFarmCellResetsRankRewardAndRate() throws {
        let cell = ExploreFarmCell(style: .default, reuseIdentifier: nil)
        let image = try XCTUnwrap(UIImage(systemName: "circle"))
        var loaded = farm
        loaded.rewardAssetIcon = image
        cell.set(item: ExploreFarmItem(serialNumber: "3", farmViewModel: loaded))
        let row = try XCTUnwrap(views(ExploreFarmView.self, in: cell).first)
        XCTAssertEqual(row.serialNumber.text, "3")
        XCTAssertEqual(row.amountUpLabel.text, "5% APR")
        XCTAssertEqual(row.rewardImageView.image, image)

        cell.set(item: ExploreFarmItem(serialNumber: "", farmViewModel: ExploreFarmViewModel(serialNumber: "")))
        XCTAssertTrue(row.serialNumber.isHidden)
        XCTAssertNil(row.rewardImageView.image)
        XCTAssertNil(row.amountUpLabel.text)
        XCTAssertEqual(row.rewardImageView.sora.loadingPlaceholder.type, LitMotion.allowed ? .shimmer : .none)

        cell.set(item: ExploreFarmItem(serialNumber: "2", farmViewModel: farm))
        XCTAssertFalse(row.serialNumber.isHidden)
        XCTAssertEqual(row.serialNumber.text, "2")
        XCTAssertEqual(row.rewardImageView.sora.loadingPlaceholder.type, .none)
    }

    func testSupplyKeepsItsRateColumnWithoutAnAPYWhileExploreReclaimsTheSpace() throws {
        var unpriced = pool
        unpriced.apy = ""
        let supply = SupplyPoolView()
        supply.set(item: SupplyPoolItem(poolViewModel: unpriced))
        let row = try XCTUnwrap(views(ExplorePoolView.self, in: supply).first)
        XCTAssertTrue(row.serialNumber.isHidden)
        XCTAssertFalse(row.amountUpLabel.isHidden)
        XCTAssertEqual(row.amountUpLabel.sora.loadingPlaceholder.type, .none)
        row.configure(with: unpriced, rank: "1")
        XCTAssertTrue(row.amountUpLabel.isHidden)
    }

    func testRewardBadgeStaysOnTheTrailingTokenInBothDirections() {
        for direction in [UISemanticContentAttribute.forceLeftToRight, .forceRightToLeft] {
            let reward = SoramitsuImageView()
            let icons = AssetPairIconView(reward: reward)
            icons.semanticContentAttribute = direction
            icons.frame = CGRect(x: 0, y: 0, width: 64, height: 40)
            icons.layoutIfNeeded()
            let badge = reward.convert(reward.bounds, to: icons)
            XCTAssertEqual(icons.first.frame.width, 40)
            XCTAssertEqual(icons.second.frame.width, 40)
            XCTAssertEqual(icons.second.frame.minX, direction == .forceLeftToRight ? 24 : 0)
            XCTAssertEqual(badge, CGRect(x: direction == .forceLeftToRight ? 46 : 0, y: 22, width: 18, height: 18))
        }
    }

    func testLoadingToUnavailableAssetStateHasDifferentDiffableIdentity() {
        var loading = xor; loading.marketCap = .loading
        var unavailable = loading; unavailable.marketCap = .error
        XCTAssertNotEqual(loading, unavailable)
        var deltaLoading = xor; deltaLoading.deltaPrice = .loading
        var deltaUnavailable = deltaLoading; deltaUnavailable.deltaPrice = .error
        XCTAssertNotEqual(deltaLoading, deltaUnavailable)
        XCTAssertEqual(Set([loading, unavailable]).count, 2)
        XCTAssertEqual(Set([deltaLoading, deltaUnavailable]).count, 2)
    }
}

private final class ExplorationPage: ExplorePageViewModelProtocol {
    @Published var snapshot = ExplorePageSnapshot()
    var snapshotPublisher: Published<ExplorePageSnapshot>.Publisher { $snapshot }
    let isNeedHeaders: Bool
    var selected: [ExplorePageSectionItem] = []
    init(headers: Bool) { isNeedHeaders = headers }
    func setup() {}
    func didSelect(with item: ExplorePageSectionItem?) { if let item { selected.append(item) } }
    func searchTextChanged(with text: String) {}
}
private final class ExplorationRoute: ExploreWireframeProtocol {
    var assets: [String] = []; var pools: [PoolInfo] = []; var farms: [Farm] = []
    func showAssetDetails(on viewController: UIViewController?, assetId: String) { assets.append(assetId) }
    func showAccountPoolDetails(on viewController: UIViewController?, poolInfo: PoolInfo) { pools.append(poolInfo) }
    func showLiquidity(on controller: UIViewController?) {}
    func showFarmDetails(on viewController: UIViewController?, farm: Farm) { farms.append(farm) }
}
private final class ExplorationAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    private(set) var lookups = 0
    private(set) var catalogReads = 0
    func assetInfo(for identifier: String) -> AssetInfo? { lookups += 1; return nil }
    func getAssetList() -> [AssetInfo]? { catalogReads += 1; return [] }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { 0 }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private final class ExplorationMarket: MarketCapServiceProtocol {
    func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] }
}
private final class ExplorationPools: ExplorePoolsServiceInputProtocol {
    func getPools(with fiat: [PIExactFiatData]) async throws -> [ExplorePool] { [] }
}
/// Reads that are still running while a test puts the lists in place itself.
private final class ExplorationSlowReads: PriceInfoServiceProtocol, ExplorePoolsServiceInputProtocol {
    private let seconds: Double
    init(seconds: Double = 5) { self.seconds = seconds }
    private func wait() async {
        await withCheckedContinuation { done in
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { done.resume() }
        }
    }
    func getPriceInfo(for assetIds: [String]) async -> PriceInfo { await wait(); return PriceInfo(fiatData: [], marketCapInfo: []) }
    func getPools(with fiat: [PIExactFiatData]) async throws -> [ExplorePool] { await wait(); return [] }
}
private actor ExplorationAPY: APYServiceProtocol {
    func getApy(for baseAssetId: String, targetAssetId: String) async -> Decimal? { nil }
    func setup(factory: PolkaswapNetworkOperationFactoryProtocol) {}
}
private final class ExplorationFarms: DemeterFarmingServiceProtocol {
    func getUserFarmInfos(baseAssetId: String?, targetAssetId: String?) async -> [UserFarm] { [] }
    func loadUserFarmInfos(baseAssetId: String?, targetAssetId: String?, accountId: Data) async throws -> [UserFarm] { [] }
    func getAllFarms() async throws -> [Farm] { [] }
    func getFarm(with id: String) -> Farm? { nil }
    func getFarmDetails(baseAssetId: String, poolAssetId: String, rewardAssetId: String) async throws -> [Farm] { [] }
    func getSingleSidedXorFarmedPools(completion: @escaping ([UserFarmInfo]) -> Void) { completion([]) }
}
