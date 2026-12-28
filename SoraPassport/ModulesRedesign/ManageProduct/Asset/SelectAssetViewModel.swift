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
import SoraFoundation

protocol SelectAssetViewModelProtocol: Produtable {
    typealias ItemType = AssetListItem
}

final class SelectAssetViewModel {

    var setupNavigationBar: ((WalletViewMode) -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var dismiss: ((Bool) -> Void)?
    var selectionCompletion: ((String) -> Void)?

    var assetItems: [AssetListItem] = [] {
        didSet {
            filterAssetList(with: normalizedQuery)
        }
    }

    var filteredAssetItems: [AssetListItem] = [] {
        didSet {
            setupItems?(isActiveSearch ? filteredAssetItems : assetItems)
        }
    }

    var mode: WalletViewMode = .selection

    var isActiveSearch: Bool = false {
        didSet {
            setupItems?(isActiveSearch ? filteredAssetItems : assetItems)
        }
    }
    
    var priceInfo: PriceInfo? {
        didSet {
            applyPrices(to: assetItems)
            DispatchQueue.main.async {
                self.reloadItems?(self.isActiveSearch ? self.filteredAssetItems : self.assetItems)
            }
        }
    }

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var searchText: String = "" {
        didSet { filterAssetList(with: normalizedQuery) }
    }

    weak var assetManager: AssetManagerProtocol?
    var assetViewModelFactory: AssetViewModelFactory
    weak var fiatService: FiatServiceProtocol?
    private weak var assetsProvider: AssetProviderProtocol?
    private var marketCapService: MarketCapServiceProtocol
    var assetIds: [String] = []
    private let priceInfoService: PriceInfoServiceProtocol
    /// Every token chooser leaves out tokens on the Polkaswap blacklist, also when the list
    /// changes while it is open.
    var assetBlacklist: AssetBlacklistStoring = AssetBlacklistStore.shared
    private var blacklistObserver: NSObjectProtocol?
    private var priceTask: Task<Void, Never>?
    private var didChooseToken = false

    deinit {
        priceTask?.cancel()
        if let blacklistObserver {
            assetsProvider?.remove(observer: self)
            NotificationCenter.default.removeObserver(blacklistObserver)
        }
    }

    init(assetViewModelFactory: AssetViewModelFactory,
         fiatService: FiatServiceProtocol,
         assetManager: AssetManagerProtocol?,
         assetsProvider: AssetProviderProtocol?,
         assetIds: [String],
         marketCapService: MarketCapServiceProtocol,
         priceInfoService: PriceInfoServiceProtocol = PriceInfoService.shared) {
        self.assetViewModelFactory = assetViewModelFactory
        self.fiatService = fiatService
        self.assetManager = assetManager
        self.assetsProvider = assetsProvider
        self.assetIds = assetIds
        self.marketCapService = marketCapService
        self.priceInfoService = priceInfoService
    }
}

extension SelectAssetViewModel: SelectAssetViewModelProtocol {
    var navigationTitle: String {
        R.string.localizable.chooseToken(preferredLanguages: .currentLocale)
    }

    var searchBarPlaceholder: String {
        R.string.localizable.assetListSearchPlaceholder(preferredLanguages: .currentLocale)
    }
    
    func viewDidLoad() {
        setupNavigationBar?(mode)
        if blacklistObserver == nil {
            assetsProvider?.add(observer: self)
            blacklistObserver = NotificationCenter.default.addObserver(
                forName: AssetBlacklistStore.didChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.loadItems()
            }
        }
        loadItems()
    }
}

extension SelectAssetViewModel: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        Task { @MainActor [weak self] in
            self?.updateRows(with: data)
        }
    }
}

private extension SelectAssetViewModel {
    func loadItems() {
        priceTask?.cancel()
        priceTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let service = self?.priceInfoService, let ids = self?.assetIds else { return }
            self?.updateRows(with: self?.assetsProvider?.getBalances(with: ids) ?? [])
            guard let offered = self?.assetItems.map({ $0.assetInfo.identifier }), !offered.isEmpty else { return }
            let prices = await service.getPriceInfo(for: offered)
            guard !Task.isCancelled else { return }
            self?.priceInfo = prices
        }
    }

    /// The catalog determines what can be chosen, even before the first balance read.
    /// Resolve balances in one pass. A stale or ambiguous amount must never look spendable.
    @MainActor
    func updateRows(with balanceItems: [BalanceData]) {
        let ids = assetBlacklist.current().pickable(assetIds)
        let unavailable = assetsProvider?.unavailableBalanceAssetIds(among: ids) ?? []
        let loading = assetsProvider?.isAwaitingFirstRead == true
        let balances = Dictionary(grouping: balanceItems, by: \.identifier)
        let factory = assetViewModelFactory
        var seen = Set<String>()
        let items: [AssetListItem] = ids.compactMap { id in
            guard seen.insert(id).inserted, let asset = factory.assetManager.assetInfo(for: id) else { return nil }
            let matches = balances[id] ?? []
            let pending = loading && matches.isEmpty && !unavailable.contains(id)
            let balance = matches.first
            let amount = balance?.balance.decimalValue ?? 0
            let unknown = !pending && (unavailable.contains(id) || matches.count != 1 ||
                balance?.isUnavailable == true || amount.isNaN || amount < 0)
            // Artwork is decoded only for visible rows, using the portfolio cache.
            var model = AssetViewModel(identifier: id, title: asset.name,
                                       subtitle: unknown ? WalletUX.balanceUnavailableText : asset.symbol,
                                       fiatText: "", mode: .selection, isFavorite: asset.visible)
            model.balanceIsLoading = pending
            let item = AssetListItem(assetInfo: asset, assetViewModel: model, balance: unknown ? 0 : amount)
            item.balanceUnavailable = unknown
            item.isCurrentToken = id == factory.selectedAssetId
            item.assetHandler = { [weak self] identifier in
                guard let self, !self.didChooseToken, !self.assetBlacklist.current().hides(assetId: identifier) else { return }
                self.didChooseToken = true
                self.dismiss?(true)
                // Re-selecting the current token must not erase the draft or restart a swap quote.
                if identifier != self.assetViewModelFactory.selectedAssetId {
                    self.selectionCompletion?(identifier)
                }
            }
            return item
        }
        distinguishSymbols(in: items)
        applyPrices(to: items)
        assetItems = items.sorted {
            if $0.isCurrentToken != $1.isCurrentToken { return $0.isCurrentToken }
            return $0.assetViewModel.isFavorite && !$1.assetViewModel.isFavorite
        }
    }

    func applyPrices(to items: [AssetListItem]) {
        guard let priceInfo else { return }
        let prices = Dictionary(priceInfo.fiatData.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for item in items where !item.balanceUnavailable && !item.assetViewModel.balanceIsLoading {
            let price = prices[item.assetInfo.assetId]?.priceUsd?.decimalValue
            let fiat = WalletUX.balanceFiatText(amount: item.balance, price: price)
            item.assetViewModel.fiatText = fiat.hasPrefix("<") ? AmountThreshold.written(step: String(fiat.dropFirst())) : fiat
        }
    }

    /// Compare against all candidates, so narrowing a search never removes an identity cue.
    func distinguishSymbols(in items: [AssetListItem]) {
        let groups = Dictionary(grouping: items) { $0.assetInfo.symbol.lowercased() }
        for group in groups.values where group.count > 1 {
            let byShortID = Dictionary(grouping: group) { item -> String in
                let id = item.assetInfo.identifier
                return id.count > 16 ? String(id.prefix(8)) + "…" + id.suffix(6) : id
            }
            for (shortID, rows) in byShortID {
                for row in rows {
                    row.pickerIdentifier = rows.count == 1 ? shortID : row.assetInfo.identifier
                }
            }
        }
    }

    func filterAssetList(with query: String) {
        if query.isEmpty {
            assetItems.forEach { $0.matchingAssetId = false }
            filteredAssetItems = assetItems
            return
        }
        var exact = [AssetListItem]()
        var partial = [AssetListItem]()
        for item in assetItems {
            let id = item.assetInfo.assetId.lowercased()
            let symbol = item.assetInfo.symbol.lowercased()
            let name = item.assetViewModel.title.lowercased()
            item.matchingAssetId = query == id || (query.hasPrefix("0x") && id.contains(query))
            if id == query || symbol == query {
                exact.append(item)
            } else if id.contains(query) || symbol.contains(query) || name.contains(query) {
                partial.append(item)
            }
        }
        filteredAssetItems = exact + partial
    }
}
