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

protocol ManageAssetListViewModelProtocol: Produtable {
    typealias ItemType = AssetListItem
}

final class ManageAssetListViewModel {

    var setupNavigationBar: ((WalletViewMode) -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var dismiss: ((Bool) -> Void)?
    var updateHandler: ((UpdatedSection) -> Void)?

    private var search = AssetListSearch()
    var assetItems: [AssetListItem] = [] {
        didSet {
            search = AssetListSearch(assetItems)
            filterAssetList()
        }
    }

    var filteredAssetItems: [AssetListItem] = [] {
        didSet {
            setupTableViewItems(with: isActiveSearch ? filteredAssetItems : assetItems)
        }
    }

    var isNeedZeroBalance: Bool = false {
        didSet {
            setupTableViewItems(with: isActiveSearch ? filteredAssetItems : assetItems)
        }
    }

    private var fiatText = FiatTextBuilder(fiatData: [])
    private var deltas: [String: Decimal] = [:]
    private var priceTask: Task<Void, Never>?

    @MainActor
    func updatePrices(_ prices: PriceInfo) {
        guard !isClosed else { return }
        // These rows have no place to show the age of a saved quote.
        let current = prices.pricesAsOf == nil ? prices : nil
        fiatText = FiatTextBuilder(fiatData: current?.fiatData ?? [])
        deltas = current?.marketCapInfo.reduce(into: [:]) { $0[$1.assetId] = $1.hourDelta } ?? [:]
        applyPrices(to: assetItems)
        reloadItems?(isActiveSearch ? filteredAssetItems : assetItems)
    }

    private func applyPrices(to items: [AssetListItem]) {
        for item in items where !item.balanceUnavailable {
            let id = item.assetInfo.identifier
            item.assetViewModel.fiatText = fiatText.build(amount: item.balance, assetId: id)
            item.assetViewModel.deltaPriceText = deltas[id].priceDeltaAttributedText()
        }
    }

    var mode: WalletViewMode = .view {
        didSet {
            guard !isClosed else { return }
            if mode == .view {
                saveUpdates()
            }

            setupNavigationBar?(mode)

            assetItems.forEach { item in
                item.assetViewModel.mode = mode
            }

            setupTableViewItems(with: isActiveSearch ? filteredAssetItems : assetItems)
        }
    }

    var isActiveSearch: Bool = false {
        didSet {
            guard oldValue != isActiveSearch else { return }
            setupTableViewItems(with: isActiveSearch ? filteredAssetItems : assetItems)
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
    var providerFactory: BalanceProviderFactory
    var poolsService: PoolsServiceInputProtocol
    var networkFacade: WalletNetworkOperationFactoryProtocol?
    var accountId: String
    var address: String
    var polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol
    var qrEncoder: WalletQREncoderProtocol
    var sharingFactory: AccountShareFactoryProtocol
    var wireframe: AssetListWireframeProtocol
    weak var view: UIViewController?
    let referralFactory: ReferralsOperationFactoryProtocol
    private weak var assetsProvider: AssetProviderProtocol?
    private let farmingService: DemeterFarmingServiceProtocol
    private var marketCapService: MarketCapServiceProtocol
    private let priceInfoService: PriceInfoServiceProtocol
    /// The Polkaswap token blacklist this list follows, also when it changes while the list is open.
    var assetBlacklist: AssetBlacklistStoring = AssetBlacklistStore.shared
    private var blacklistObserver: NSObjectProtocol?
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
         providerFactory: BalanceProviderFactory,
         poolsService: PoolsServiceInputProtocol,
         networkFacade: WalletNetworkOperationFactoryProtocol?,
         accountId: String,
         address: String,
         polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol,
         qrEncoder: WalletQREncoderProtocol,
         sharingFactory: AccountShareFactoryProtocol,
         referralFactory: ReferralsOperationFactoryProtocol,
         assetsProvider: AssetProviderProtocol?,
         marketCapService: MarketCapServiceProtocol,
         farmingService: DemeterFarmingServiceProtocol,
         wireframe: AssetListWireframeProtocol,
         updateHandler: ((UpdatedSection) -> Void)?,
         priceInfoService: PriceInfoServiceProtocol = PriceInfoService.shared
    ) {
        self.assetViewModelFactory = assetViewModelFactory
        self.fiatService = fiatService
        self.assetManager = assetManager
        self.providerFactory = providerFactory
        self.poolsService = poolsService
        self.networkFacade = networkFacade
        self.accountId = accountId
        self.address = address
        self.polkaswapNetworkFacade = polkaswapNetworkFacade
        self.qrEncoder = qrEncoder
        self.sharingFactory = sharingFactory
        self.referralFactory = referralFactory
        self.updateHandler = updateHandler
        self.assetsProvider = assetsProvider
        self.marketCapService = marketCapService
        self.farmingService = farmingService
        self.wireframe = wireframe
        self.priceInfoService = priceInfoService
    }
}

extension ManageAssetListViewModel: ManageAssetListViewModelProtocol {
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
            self?.loadRows()
        }
        loadRows()
    }

    private func loadRows() {
        Task { @MainActor [weak self] in
            self?.updateRows()
        }
    }
    
    func viewdismissed() {
        guard !isClosed else { return }
        stopObserving()
        updateHandler?(.assets)
    }
}

extension ManageAssetListViewModel: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        Task { @MainActor [weak self] in
            self?.updateRows(with: data)
        }
    }
}

extension ManageAssetListViewModel {
    /// Only favorites and order come from the editor. Keep the latest catalog's
    /// membership and metadata, including assets whose balances have not arrived.
    static func listToSave(edited: [AssetInfo], current: [AssetInfo]) -> [AssetInfo] {
        guard !edited.isEmpty else { return current }
        let selection = AssetManager.savedSelection(for: edited, keeping: nil)
        let settings = AccountSettings(visibleAssetIds: selection.visible, orderedAssetIds: selection.ordered)
        return AssetManager.arrangedAssets(current, settings: settings)
    }

    /// The rows of the full asset list under the Polkaswap token blacklist. A blacklisted
    /// asset the wallet holds (free plus reserved, even if none of it can be spent now), or
    /// whose balance could not be read, keeps its row, marked hidden: this list is where such
    /// funds stay in view, can be opened and sent away. One with a known zero balance is not
    /// listed. Other rows are left as they are.
    static func applyingBlacklist(_ items: [AssetListItem], blacklist: AssetBlacklist) -> [AssetListItem] {
        items.compactMap { item in
            let assetId = item.assetInfo.assetId
            guard blacklist.hides(assetId: assetId) else {
                return item
            }
            guard blacklist.keepsRow(assetId: assetId, balance: item.owned,
                                     balanceUnavailable: item.balanceUnavailable) else {
                return nil
            }
            item.markHiddenByBlacklist()
            return item
        }
    }
}

private extension ManageAssetListViewModel {
    @MainActor
    func updateRows(with delivered: [BalanceData]? = nil) {
        guard !isClosed else { return }
        priceTask?.cancel()
        priceTask = nil
        let ids = (assetManager?.getAssetList() ?? []).map(\.identifier)
        let balanceItems: [BalanceData]
        if let delivered {
            let listed = Set(ids)
            balanceItems = delivered.filter { listed.contains($0.identifier) }
        } else {
            balanceItems = assetsProvider?.getBalances(with: ids) ?? []
        }
        let mode = self.mode
        let factory = assetViewModelFactory
        // An asset whose balance could not be read keeps its row. Leaving
        // it out would also drop it from the list that is saved after
        // editing.
        let rows = factory.assetListItems(
            assetIds: ids,
            balances: balanceItems,
            unavailable: assetsProvider?.unavailableBalanceAssetIds(among: ids) ?? [],
            mode: mode
        ) { balance, assetInfo in
            factory.createAssetViewModel(with: balance, assetInfo: assetInfo, fiatData: [], mode: mode)
        }
        let items = Self.applyingBlacklist(rows, blacklist: assetBlacklist.current())
        applyPrices(to: items)
        var favorites: [AssetListItem] = []
        var others: [AssetListItem] = []
        var assetIds: [String] = []
        for item in items {
            let id = item.assetInfo.identifier
            item.assetHandler = { [weak self, weak item] identifier in
                guard let self, !self.isClosed, let item, identifier == id,
                      item.assetInfo.identifier == id else { return }
                guard self.isDisplayed(item) else { return }
                self.showAssetDetails(with: item.assetInfo)
            }

            item.favoriteHandle = { item in
                guard item.canFavorite else { return }
                item.assetInfo.visible.toggle()
            }
            if !item.balanceUnavailable { assetIds.append(id) }
            if item.assetViewModel.isFavorite { favorites.append(item) } else { others.append(item) }
        }
        favorites.append(contentsOf: others)
        assetItems = favorites

        guard !isClosed, !assetIds.isEmpty else { return }
        priceTask = Task { @MainActor [weak self, priceInfoService, assetIds] in
            guard !Task.isCancelled else { return }
            let prices = await priceInfoService.getPriceInfo(for: assetIds)
            guard !Task.isCancelled else { return }
            self?.updatePrices(prices)
        }
    }

    func filterAssetList() {
        filteredAssetItems = search.results(for: normalizedQuery, picker: false)
    }

    func saveUpdates() {
        guard let assetManager, let current = assetManager.getAssetList() else { return }
        assetManager.saveAssetList(Self.listToSave(edited: assetItems.map { $0.assetInfo }, current: current))
    }
    
    // Reserved funds and unread balances must remain visible even with zeros collapsed.
    func isZeroBalanceRow(_ item: AssetListItem) -> Bool {
        !item.assetInfo.visible && item.owned.isZero && !item.balanceUnavailable &&
            WalletAssetId(rawValue: item.assetInfo.assetId) == nil
    }

    func isDisplayed(_ item: AssetListItem) -> Bool {
        if isActiveSearch { return filteredAssetItems.contains { $0 === item } }
        if mode != .edit && !isNeedZeroBalance && isZeroBalanceRow(item) { return false }
        return assetItems.contains { $0 === item }
    }

    func setupTableViewItems(with items: [AssetListItem]) {
        guard !isClosed else { return }
        if mode == .edit || isActiveSearch {
            setupItems?(items)
            return
        }

        var resultItems: [SoramitsuTableViewItemProtocol] = []
        var zeroBalances: [AssetListItem] = []
        for item in items {
            if !isZeroBalanceRow(item) {
                resultItems.append(item)
            } else if isNeedZeroBalance {
                zeroBalances.append(item)
            }
        }

        if resultItems.count < items.count {
            let zeroItem = ZeroBalanceItem(isShown: isNeedZeroBalance)

            zeroItem.buttonHandler = { [weak self] in
                guard let self, !self.isClosed else { return }
                self.isNeedZeroBalance.toggle()
            }

            resultItems.append(zeroItem)
            resultItems.append(contentsOf: zeroBalances)
        }

        setupItems?(resultItems)
    }
    
    func showAssetDetails(with assetInfo: AssetInfo) {
        guard let assetManager = assetManager, let fiatService = fiatService else { return }

        let factory = AssetViewModelFactory(walletAssets: [assetInfo],
                                            assetManager: assetManager,
                                            fiatService: fiatService)

        let poolFactory = PoolViewModelFactory(walletAssets: assetManager.getAssetList() ?? [],
                                            assetManager: assetManager,
                                               fiatService: fiatService)

        wireframe.showAssetDetails(on: view,
                                   assetInfo: assetInfo,
                                   assetManager: assetManager,
                                   fiatService: fiatService,
                                   assetViewModelFactory: factory,
                                   poolsService: poolsService,
                                   poolViewModelsFactory: poolFactory,
                                   providerFactory: providerFactory,
                                   networkFacade: networkFacade,
                                   accountId: accountId,
                                   address: address,
                                   polkaswapNetworkFacade: polkaswapNetworkFacade,
                                   qrEncoder: qrEncoder,
                                   sharingFactory: sharingFactory,
                                   referralFactory: referralFactory,
                                   assetsProvider: assetsProvider,
                                   marketCapService: marketCapService,
                                   farmingService: farmingService)
    }
}
