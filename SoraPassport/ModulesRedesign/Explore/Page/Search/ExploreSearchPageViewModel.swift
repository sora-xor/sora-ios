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

import UIKit
import Combine

final class ExploreSearchPageViewModel {
    @Published var snapshot: ExplorePageSnapshot = ExplorePageSnapshot()
    var snapshotPublisher: Published<ExplorePageSnapshot>.Publisher { $snapshot }
    
    private var cancellables: Set<AnyCancellable> = []
    private var searchQuery = ""
    private var isActive = true
    private var assets: [ExploreAssetViewModel] = [] {
        didSet { unpricedPools = nil }
    }
    private var pools: [ExplorePoolViewModel] = [] {
        didSet { unpricedPools = nil }
    }
    private var farms: [ExploreFarmViewModel] = []
    private var unpricedPools: [ExplorePoolViewModel]?
    
    var wireframe: ExploreWireframeProtocol
    weak var view: ControllerBackedProtocol?
    
    var assetViewModelsService: ExploreAssetViewModelService
    var poolViewModelsService: ExplorePoolsViewModelService
    var farmsViewModelsService: ExploreFarmsViewModelService
    private weak var accountPoolsService: PoolsServiceInputProtocol?

    init(wireframe: ExploreWireframeProtocol,
         assetViewModelsService: ExploreAssetViewModelService,
         poolViewModelsService: ExplorePoolsViewModelService,
         farmsViewModelsService: ExploreFarmsViewModelService,
         accountPoolsService: PoolsServiceInputProtocol?) {
        self.wireframe = wireframe
        self.assetViewModelsService = assetViewModelsService
        self.poolViewModelsService = poolViewModelsService
        self.farmsViewModelsService = farmsViewModelsService
        self.accountPoolsService = accountPoolsService
    }
    
    /// A place in the results is a rank by value: without prices there is none.
    private func createAssetsSection(assetViewModels: [ExploreAssetViewModel], ranked: Bool) -> ExplorePageSection {
        ExplorePageSection(items: assetViewModels.enumerated().map { index, element in
            .asset(ExploreAssetItem(serialNumber: ranked ? String(index + 1) : "", assetViewModel: element))
        })
    }

    private func createPoolsSection(poolViewModels: [ExplorePoolViewModel], ranked: Bool) -> ExplorePageSection {
        ExplorePageSection(items: poolViewModels.enumerated().map { index, element in
            .pool(ExplorePoolItem(serialNumber: ranked ? String(index + 1) : "", poolViewModel: element))
        })
    }

    private func createFarmsSection(viewModels: [ExploreFarmViewModel], ranked: Bool) -> ExplorePageSection {
        ExplorePageSection(items: viewModels.enumerated().map { index, element in
            .farm(ExploreFarmItem(serialNumber: ranked ? String(index + 1) : "", farmViewModel: element))
        })
    }
    
    private func createSnapshot(
        assets: [ExploreAssetViewModel],
        pools: [ExplorePoolViewModel],
        farms: [ExploreFarmViewModel],
        ranked: Bool
    ) -> ExplorePageSnapshot {
        var sections: [ExplorePageSection] = []
        if !assets.isEmpty { sections.append(createAssetsSection(assetViewModels: assets, ranked: ranked)) }
        if !pools.isEmpty { sections.append(createPoolsSection(poolViewModels: pools, ranked: ranked)) }
        if !farms.isEmpty { sections.append(createFarmsSection(viewModels: farms, ranked: ranked)) }

        var snapshot = ExplorePageSnapshot()
        snapshot.appendSections(sections)
        sections.forEach { snapshot.appendItems($0.items, toSection: $0) }
        return snapshot
    }
    
    /// Subscribe before reading the initial lists. Each publisher sends its current value
    /// immediately, so only subsequent changes need a trip through the main queue.
    private func observe<Row>(_ publisher: Published<[Row]>.Publisher,
                              at keyPath: ReferenceWritableKeyPath<ExploreSearchPageViewModel, [Row]>) {
        publisher.dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] rows in
                guard let self, self.isActive else { return }
                self[keyPath: keyPath] = rows
                self.showResults()
            }
            .store(in: &cancellables)
    }
}

extension ExploreSearchPageViewModel: ExplorePageViewModelProtocol {
    var isNeedHeaders: Bool { true }

    func setup() {
        cancellables.removeAll()
        guard isActive else { return }
        observe(assetViewModelsService.$viewModels, at: \.assets)
        observe(poolViewModelsService.$viewModels, at: \.pools)
        observe(farmsViewModelsService.$viewModels, at: \.farms)
        assets = assetViewModelsService.viewModels
        pools = poolViewModelsService.viewModels
        farms = farmsViewModelsService.viewModels
        showResults()
    }

    func setSearchActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            setup()
        } else {
            cancellables.removeAll()
            assets = []
            pools = []
            farms = []
            if snapshot.numberOfItems > 0 { snapshot = ExplorePageSnapshot() }
        }
    }

    func didSelect(with item: ExplorePageSectionItem?) {
        guard isActive, let item else { return }
        // UIKit may still be displaying the preceding snapshot when a new query or list arrives.
        guard cancellables.isEmpty || snapshot.indexOfItem(item) != nil else { return }
        switch item {
        case .asset(let item):
            guard let id = item.assetViewModel.assetId, !id.isEmpty else { return }
            wireframe.showAssetDetails(on: view?.controller, assetId: id)
        case .pool(let item):
            wireframe.showPool(item.poolViewModel, accountPools: accountPoolsService, on: view?.controller)
        case .farm(let item):
            guard let id = item.farmViewModel.farmId, let farm = farmsViewModelsService.getFarm(with: id) else { return }
            wireframe.showFarmDetails(on: view?.controller, farm: farm)
        }
    }
    
    func searchTextChanged(with text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard query != searchQuery else { return }
        searchQuery = query
        if isActive { showResults() }
    }

    /// Pool order depends on the entire reserve list, including pools outside the query.
    /// Keep the order and reserve labels until the pools or token metadata change.
    private func poolsByDepth() -> [ExplorePoolViewModel] {
        if let unpricedPools { return unpricedPools }
        // While placeholders remain, preserve the service order but still remove stale
        // dollar values from the pools that have already loaded.
        let order = pools.allSatisfy { $0.poolId != nil }
            ? ExploreHighlights.byDepth(pools.map(\.reserves), xor: WalletAssetId.xor.rawValue)
            : Array(pools.indices)
        let manager = poolViewModelsService.itemFactory.assetManager
        var symbols: [String: String] = [:]
        let rows = order.map { index in
            let pool = pools[index]
            guard pool.poolId != nil else { return pool }
            guard let id = pool.baseAssetId, !id.isEmpty else { return pool.unpriced(baseSymbol: nil) }
            if symbols[id] == nil { symbols[id] = manager.assetInfo(for: id)?.symbol ?? "" }
            return pool.unpriced(baseSymbol: symbols[id])
        }
        unpricedPools = rows
        return rows
    }

    /// A pool or a farm is found by the symbol and the name of each of its tokens, also the one a farm pays.
    private func tokenIds(matching query: String) -> Set<String> {
        let listed = poolViewModelsService.itemFactory.assetManager.getAssetList() ?? []
        var matches = Set<String>()
        for token in listed where token.symbol.lowercased().contains(query) || token.name.lowercased().contains(query) {
            matches.insert(token.assetId)
        }
        return matches
    }

    private func showResults() {
        let query = searchQuery
        let ranked = assets.arePriced
        let pools = ranked ? self.pools : poolsByDepth()
        let tokens = query.isEmpty ? [] : tokenIds(matching: query)
        let filteredAssets = query.isEmpty ? assets : assets.filter {
            ($0.symbol ?? "").lowercased().contains(query) || ($0.title ?? "").lowercased().contains(query)
        }
        let filteredPools = query.isEmpty ? pools : pools.filter {
            ($0.poolId ?? "").lowercased().contains(query) || ($0.title ?? "").lowercased().contains(query)
                || tokens.matches($0.baseAssetId) || tokens.matches($0.targetAssetId)
        }
        let filteredFarms = query.isEmpty ? farms : farms.filter {
            ($0.title ?? "").lowercased().contains(query) || ($0.farmId ?? "").lowercased().contains(query)
                || tokens.matches($0.baseAssetId) || tokens.matches($0.poolAssetId) || tokens.matches($0.rewardAssetId)
        }
        snapshot = createSnapshot(assets: filteredAssets, pools: filteredPools, farms: filteredFarms, ranked: ranked)
    }
}

private extension Set where Element == String {
    func matches(_ id: String?) -> Bool { id.map { contains($0) } ?? false }
}
