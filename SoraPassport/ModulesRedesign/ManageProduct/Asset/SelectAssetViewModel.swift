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

    private var search = AssetListSearch()
    var assetItems: [AssetListItem] = [] {
        didSet {
            search = AssetListSearch(assetItems)
            filterAssetList()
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
            guard !isClosed, oldValue != isActiveSearch else { return }
            if !isActiveSearch && !normalizedQuery.isEmpty {
                searchText = ""
            } else {
                setupItems?(isActiveSearch ? filteredAssetItems : assetItems)
            }
        }
    }
    
    private var fiatText: FiatTextBuilder?
    var priceInfo: PriceInfo? {
        didSet {
            guard !isClosed else { return }
            // A saved quote would look current in the picker, which has no as-of label.
            let current = priceInfo?.pricesAsOf == nil ? priceInfo : nil
            fiatText = FiatTextBuilder(fiatData: current?.fiatData ?? [])
            applyPrices(to: assetItems)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isClosed else { return }
                self.reloadItems?(self.isActiveSearch ? self.filteredAssetItems : self.assetItems)
            }
        }
    }

    private var normalizedQuery = ""
    var searchText = "" {
        didSet {
            guard !isClosed else { return }
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard query != normalizedQuery else { return }
            normalizedQuery = query
            filterAssetList()
        }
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
    private var isClosed = false

    deinit { stopObserving() }

    private func stopObserving() {
        isClosed = true
        priceTask?.cancel()
        priceTask = nil
        if let blacklistObserver {
            assetsProvider?.remove(observer: self)
            NotificationCenter.default.removeObserver(blacklistObserver)
            self.blacklistObserver = nil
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
        guard !isClosed, blacklistObserver == nil else { return }
        setupNavigationBar?(mode)
        assetsProvider?.add(observer: self)
        blacklistObserver = NotificationCenter.default.addObserver(
            forName: AssetBlacklistStore.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.loadItems()
        }
        loadItems()
    }

    func viewdismissed() {
        stopObserving()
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
        guard !isClosed else { return }
        priceTask?.cancel()
        priceTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let service = self?.priceInfoService, let ids = self?.assetIds else { return }
            self?.updateRows(with: self?.assetsProvider?.getBalances(with: ids) ?? [])
            guard !Task.isCancelled, let offered = self?.assetItems.map({ $0.assetInfo.identifier }), !offered.isEmpty else { return }
            let prices = await service.getPriceInfo(for: offered)
            guard !Task.isCancelled else { return }
            self?.priceInfo = prices
        }
    }

    /// The catalog determines what can be chosen, even before the first balance read.
    /// Resolve balances in one pass. A stale or ambiguous amount must never look spendable.
    @MainActor
    func updateRows(with balanceItems: [BalanceData]) {
        guard !isClosed else { return }
        let ids = assetBlacklist.current().pickable(assetIds)
        var unavailable = assetsProvider?.unavailableBalanceAssetIds(among: ids) ?? []
        let loading = assetsProvider?.isAwaitingFirstRead == true
        var amounts: [String: Decimal] = [:]
        amounts.reserveCapacity(balanceItems.count)
        for balance in balanceItems {
            let id = balance.identifier
            // A duplicate stays ambiguous even if a later entry looks valid.
            let amount = balance.balance.decimalValue
            if balance.isUnavailable || amount.isNaN || amount < 0 {
                unavailable.insert(id)
            } else if amounts.updateValue(amount, forKey: id) != nil {
                unavailable.insert(id)
            }
        }
        let factory = assetViewModelFactory
        var seen = Set<String>()
        var current: AssetListItem?
        var favorites: [AssetListItem] = []
        var others: [AssetListItem] = []
        for id in ids {
            guard seen.insert(id).inserted, let asset = factory.assetManager.assetInfo(for: id),
                  asset.identifier == id else { continue }
            let amount = amounts[id]
            let unknown = unavailable.contains(id) || (!loading && amount == nil)
            let pending = !unknown && amount == nil
            // Artwork is decoded only for visible rows, using the portfolio cache.
            var model = AssetViewModel(identifier: id, title: asset.name,
                                       subtitle: unknown ? WalletUX.balanceUnavailableText : asset.symbol,
                                       fiatText: "", mode: .selection, isFavorite: asset.visible)
            model.balanceIsLoading = pending
            let item = AssetListItem(assetInfo: asset, assetViewModel: model, balance: unknown ? 0 : (amount ?? 0))
            item.balanceUnavailable = unknown
            item.isCurrentToken = id == factory.selectedAssetId
            item.assetHandler = { [weak self, weak item] identifier in
                guard let self, let item, !self.isClosed, identifier == id,
                      !self.assetBlacklist.current().hides(assetId: id) else { return }
                let displayed = self.isActiveSearch ? self.filteredAssetItems : self.assetItems
                guard displayed.contains(where: { $0 === item }) else { return }
                self.stopObserving()
                self.dismiss?(true)
                // Re-selecting the current token must not erase the draft or restart a swap quote.
                if id != self.assetViewModelFactory.selectedAssetId {
                    self.selectionCompletion?(id)
                }
            }
            if item.isCurrentToken {
                current = item
            } else if model.isFavorite {
                favorites.append(item)
            } else {
                others.append(item)
            }
        }
        // Stable ordering in one pass, without sorting every balance refresh.
        var items = favorites
        if let current { items.insert(current, at: 0) }
        items.append(contentsOf: others)
        distinguishSymbols(in: items)
        applyPrices(to: items)
        assetItems = items
    }

    func applyPrices(to items: [AssetListItem]) {
        guard let fiatText else { return }
        for item in items where !item.balanceUnavailable && !item.assetViewModel.balanceIsLoading {
            let fiat = fiatText.build(amount: item.balance, assetId: item.assetInfo.assetId)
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

    func filterAssetList() {
        filteredAssetItems = search.results(for: normalizedQuery, picker: true)
    }
}
