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
import SoraUIKit

import RobinHood
import BigInt
import IrohaCrypto
import Combine


final class ExploreSearchPageViewModel {
    @Published var snapshot: ExplorePageSnapshot = ExplorePageSnapshot()
    var snapshotPublisher: Published<ExplorePageSnapshot>.Publisher { $snapshot }
    
    private var cancellables: Set<AnyCancellable> = []
    private var searchQuery = ""
    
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
        let assetManager = poolViewModelsService.itemFactory.assetManager
        return ExplorePageSection(items: poolViewModels.enumerated().map { index, element in
            guard !ranked, element.poolId != nil else {
                return .pool(ExplorePoolItem(serialNumber: ranked ? String(index + 1) : "", poolViewModel: element))
            }
            let symbol = assetManager.assetInfo(for: element.baseAssetId ?? "")?.symbol
            return .pool(ExplorePoolItem(serialNumber: "", poolViewModel: element.unpriced(baseSymbol: symbol)))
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
    
    private func setupSubscription() {
        // The services finish on threads of their own. Combined there, an older set of lists could be delivered
        // after the newest one and stay: each list goes to the main queue first.
        Publishers.CombineLatest3(
            assetViewModelsService.$viewModels.receive(on: DispatchQueue.main),
            poolViewModelsService.$viewModels.receive(on: DispatchQueue.main),
            farmsViewModelsService.$viewModels.receive(on: DispatchQueue.main)
        )
        .sink(
            receiveValue: { [weak self] assets, pools, farms in
                guard let self else { return }
                self.snapshot = self.filteredSnapshot(assets: assets, pools: pools, farms: farms)
            }
        ).store(in: &cancellables)
    }
}

extension ExploreSearchPageViewModel: ExplorePageViewModelProtocol {
    var isNeedHeaders: Bool {
        return true
    }
    
    func setup() {
        cancellables.removeAll()
        showCurrentLists()
        setupSubscription()
    }
    
    func didSelect(with item: ExplorePageSectionItem?) {
        switch item {
        case .asset(let item):
            guard let id = item.assetViewModel.assetId else { return }
            performWalletUI { [weak self] in
                guard let self else { return }
                wireframe.showAssetDetails(on: view?.controller, assetId: id)
            }
        case .pool(let item):
            performWalletUI { [weak self] in
                guard let self else { return }
                wireframe.showPool(item.poolViewModel, accountPools: accountPoolsService, on: view?.controller)
            }
        case .farm(let item):
            guard let id = item.farmViewModel.farmId, let farm = farmsViewModelsService.getFarm(with: id) else { return }
            performWalletUI { [weak self] in
                guard let self else { return }
                wireframe.showFarmDetails(on: view?.controller, farm: farm)
            }
        case nil: break
        }
    }
    
    func searchTextChanged(with text: String) {
        searchQuery = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        showCurrentLists()
    }

    private func showCurrentLists() {
        snapshot = filteredSnapshot(assets: assetViewModelsService.viewModels,
                                    pools: poolViewModelsService.viewModels,
                                    farms: farmsViewModelsService.viewModels)
    }

    /// Without prices the pools have no value to be sorted by, and the first ones would often be close to empty.
    private static func byDepth(_ pools: [ExplorePoolViewModel]) -> [ExplorePoolViewModel] {
        guard pools.allSatisfy({ $0.poolId != nil }) else { return pools }
        return ExploreHighlights.byDepth(pools.map(\.reserves), xor: WalletAssetId.xor.rawValue).map { pools[$0] }
    }

    /// A pool or a farm is found by the symbol and the name of each of its tokens, also the one a farm pays.
    private func tokenIds(matching query: String) -> Set<String> {
        let listed = poolViewModelsService.itemFactory.assetManager.getAssetList() ?? []
        return Set(listed.filter {
            $0.symbol.lowercased().contains(query) || $0.name.lowercased().contains(query)
        }.map(\.assetId))
    }

    private func filteredSnapshot(assets: [ExploreAssetViewModel], pools: [ExplorePoolViewModel],
                                  farms: [ExploreFarmViewModel]) -> ExplorePageSnapshot {
        let query = searchQuery
        let pools = assets.arePriced ? pools : Self.byDepth(pools)
        let tokens = query.isEmpty ? [] : tokenIds(matching: query)
        let filteredAssets = query.isEmpty ? assets : assets.filter {
            ($0.symbol ?? "").lowercased().contains(query) || ($0.title ?? "").lowercased().contains(query)
        }
        let filteredPools = query.isEmpty ? pools : pools.filter {
            ($0.poolId ?? "").lowercased().contains(query) || ($0.title ?? "").lowercased().contains(query)
                || tokens.containsAny([$0.baseAssetId, $0.targetAssetId])
        }
        let filteredFarms = query.isEmpty ? farms : farms.filter {
            ($0.title ?? "").lowercased().contains(query) || ($0.farmId ?? "").lowercased().contains(query)
                || tokens.containsAny([$0.baseAssetId, $0.poolAssetId, $0.rewardAssetId])
        }
        return createSnapshot(assets: filteredAssets, pools: filteredPools, farms: filteredFarms, ranked: assets.arePriced)
    }
}

private extension Set where Element == String {
    func containsAny(_ ids: [String?]) -> Bool { ids.contains { id in id.map { contains($0) } == true } }
}
