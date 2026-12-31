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


protocol PoolListViewModelProtocol: Produtable {
    typealias ItemType = PoolListItem
}

final class PoolListViewModel {

    var setupNavigationBar: ((WalletViewMode) -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var dismiss: ((Bool) -> Void)?
    
    var poolItems: [PoolListItem] = [] {
        didSet {
            filterAssetList(with: normalizedQuery)
        }
    }

    var filteredPoolItems: [PoolListItem] = [] {
        didSet {
            setupItems?(isActiveSearch ? filteredPoolItems : poolItems)
        }
    }

    var mode: WalletViewMode = .view {
        didSet {
            if mode == .view { saveUpdates() }
            updatePriceRefresh()

            setupNavigationBar?(mode)

            poolItems.forEach { item in
                item.poolViewModel.mode = mode
            }

            setupItems?(isActiveSearch ? filteredPoolItems : poolItems)
        }
    }

    var isActiveSearch: Bool = false {
        didSet {
            updatePriceRefresh()
            setupItems?(isActiveSearch ? filteredPoolItems : poolItems)
        }
    }

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var searchText: String = "" {
        didSet { filterAssetList(with: normalizedQuery) }
    }

    weak var assetManager: AssetManagerProtocol?
    var poolViewModelFactory: PoolViewModelFactory
    var fiatService: FiatServiceProtocol
    var poolsService: PoolsServiceInputProtocol?
    var wireframe: PoolListWireframeProtocol = PoolListWireframe()
    var providerFactory: BalanceProviderFactory
    weak var view: UIViewController?
    var operationFactory: WalletNetworkOperationFactoryProtocol
    var assetsProvider: AssetProviderProtocol
    let marketCapService: MarketCapServiceProtocol
    let farmingService: DemeterFarmingServiceProtocol
    let feeProvider: FeeProviderProtocol
    let updateHandler: ((UpdatedSection) -> Void)?
    private var pricesObservation: PIPricesObservation?
    private var loading: Task<Void, Never>?
    // Includes positions that could not be rendered (e.g. missing token metadata).
    private var latestPools: [PoolInfo]?
    private var loadingList = false
    private var pricesDue = false
    private var dismissed = false

    deinit { loading?.cancel() }

    init(poolsService: PoolsServiceInputProtocol,
         assetManager: AssetManagerProtocol,
         fiatService: FiatServiceProtocol,
         poolViewModelFactory: PoolViewModelFactory,
         providerFactory: BalanceProviderFactory,
         operationFactory: WalletNetworkOperationFactoryProtocol,
         assetsProvider: AssetProviderProtocol,
         marketCapService: MarketCapServiceProtocol,
         farmingService: DemeterFarmingServiceProtocol,
         feeProvider: FeeProviderProtocol,
         updateHandler: ((UpdatedSection) -> Void)?
    ) {
        self.poolViewModelFactory = poolViewModelFactory
        self.fiatService = fiatService
        self.assetManager = assetManager
        self.poolsService = poolsService
        self.providerFactory = providerFactory
        self.operationFactory = operationFactory
        self.assetsProvider = assetsProvider
        self.marketCapService = marketCapService
        self.farmingService = farmingService
        self.feeProvider = feeProvider
        self.updateHandler = updateHandler
    }
    func dismissIfNeeded() {
        if poolItems.isEmpty {
            dismiss?(false)
        }
    }
}

extension PoolListViewModel: PoolListViewModelProtocol {
    
    var searchBarPlaceholder: String {
        R.string.localizable.commonSearchPools(preferredLanguages: .currentLocale)
    }
    
    func viewDidLoad() {
        dismissed = false
        setupNavigationBar?(mode)

        let pools = poolsService?.getAccountPools() ?? []
        loaded(pools: pools)
        // The first answer can be the catalog of an earlier day, served at
        // once while PI is read. Value the pools again when that read
        // ends. Not while the list is being edited or searched: building
        // it again would undo what the user is doing.
        pricesObservation = PIPricesObservation { [weak self] in
            self?.pricesDue = true
            self?.updatePriceRefresh()
        }
    }
    
    func viewdismissed() {
        dismissed = true
        pricesObservation = nil
        loading?.cancel()
        latestPools = nil
        updateHandler?(.pools)
    }
}

extension PoolListViewModel: PoolsServiceOutput {
    func loaded(pools: [PoolInfo]) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.loaded(pools: pools) }
            return
        }
        guard !dismissed else { return }
        latestPools = pools
        loadRows(pools, pricesOnly: false)
    }

    private func updatePriceRefresh() {
        guard !dismissed, let pools = latestPools, !pools.isEmpty else { return }
        guard mode == .view, !isActiveSearch else {
            if !loadingList, let loading {
                loading.cancel()
                pricesDue = true
            }
            return
        }
        if pricesDue { loadRows(pools, pricesOnly: !loadingList) }
    }

    private func loadRows(_ pools: [PoolInfo], pricesOnly: Bool) {
        loading?.cancel()
        pricesDue = false
        loadingList = !pricesOnly && !pools.isEmpty
        guard !pools.isEmpty else {
            loading = nil
            poolItems = []
            dismiss?(false)
            return
        }

        // One read and one price index for the whole list. Build rows off
        // the main thread and publish only the most recent complete list.
        loading = Task { [weak self, fiatService, poolViewModelFactory] in
            guard !Task.isCancelled else { return }
            let prices = await fiatService.getFiat()
            guard !Task.isCancelled else { return }
            let valuation = PoolValuation(pools: pools, fiatData: prices)
            var rows: [PoolListItem] = []
            rows.reserveCapacity(pools.count)
            for position in valuation.positions {
                guard !Task.isCancelled else { return }
                guard let model = poolViewModelFactory.createPoolViewModel(for: position, mode: .view) else { continue }
                let item = PoolListItem(poolInfo: position.pool, poolViewModel: model)
                item.tapHandler = { [weak self, weak item] in
                    guard let item else { return }
                    self?.showPoolDetails(poolInfo: item.poolInfo)
                }
                item.favoriteHandle = { item in
                    item.poolInfo.isFavorite.toggle()
                    item.poolViewModel.isFavorite = item.poolInfo.isFavorite
                }
                rows.append(item)
            }
            await self?.publish(rows)
        }
    }

    @MainActor private func publish(_ rows: [PoolListItem]) {
        guard !Task.isCancelled, !dismissed else { return }
        loading = nil
        loadingList = false
        if mode == .edit {
            let favorites = Dictionary(poolItems.lazy.map { ($0.poolInfo.poolId, $0.poolInfo.isFavorite) },
                                       uniquingKeysWith: { first, _ in first })
            for row in rows {
                row.poolViewModel.mode = mode
                if let favorite = favorites[row.poolInfo.poolId] {
                    row.poolInfo.isFavorite = favorite
                    row.poolViewModel.isFavorite = favorite
                }
            }
        }
        poolItems = rows.sorted { $0.poolViewModel.isFavorite && !$1.poolViewModel.isFavorite }
    }

    func showPoolDetails(poolInfo: PoolInfo) {
        guard let assetManager = assetManager, let poolsService = poolsService else { return }

        wireframe.showPoolDetails(on: view,
                                  poolInfo: poolInfo,
                                  assetManager: assetManager,
                                  fiatService: fiatService,
                                  poolsService: poolsService,
                                  providerFactory: providerFactory,
                                  operationFactory: operationFactory,
                                  assetsProvider: assetsProvider,
                                  marketCapService: marketCapService, 
                                  farmingService: farmingService,
                                  feeProvider: feeProvider,
                                  dismissHandler: dismissIfNeeded)
    }
}

private extension PoolListViewModel {
    func filterAssetList(with query: String) {
        filteredPoolItems = query.isEmpty ? poolItems : poolItems.filter { item in
            item.poolViewModel.title.lowercased().contains(query)
        }
    }

    func saveUpdates() {
        guard !dismissed, !poolItems.isEmpty else { return }
        guard let latestPools else {
            poolsService?.updatePools(poolItems.map(\.poolInfo))
            return
        }
        // updatePools treats omitted IDs as removals. Carry only the user's
        // favorite choices over to the complete, most recent positions.
        let favorites = Dictionary(poolItems.lazy.map { ($0.poolInfo.poolId, $0.poolInfo.isFavorite) },
                                   uniquingKeysWith: { first, _ in first })
        var updated = latestPools
        var changed = false
        for index in updated.indices {
            guard let favorite = favorites[updated[index].poolId], favorite != updated[index].isFavorite else { continue }
            updated[index].isFavorite = favorite
            changed = true
        }
        guard changed else { return }
        self.latestPools = updated
        if loadingList { loadRows(updated, pricesOnly: false) }
        poolsService?.updatePools(updated)
    }
}
