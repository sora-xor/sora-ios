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
        fiatText = FiatTextBuilder(fiatData: prices.fiatData)
        deltas = prices.marketCapInfo.reduce(into: [:]) { $0[$1.assetId] = $1.hourDelta }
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
            setupTableViewItems(with: isActiveSearch ? filteredAssetItems : assetItems)
        }
    }

    private var normalizedQuery = ""
    var searchText = "" {
        didSet {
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
        setupNavigationBar?(mode)
        loadRows()
        assetsProvider?.add(observer: self)
        if blacklistObserver == nil {
            blacklistObserver = NotificationCenter.default.addObserver(
                forName: AssetBlacklistStore.didChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.loadRows()
            }
        }
    }

    private func loadRows() {
        Task { @MainActor [weak self] in
            self?.updateRows()
        }
    }
    
    func viewdismissed() {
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
    /// The list that is saved after editing: the rows as edited, then every
    /// asset of the wallet that had no row (its balance had not arrived
    /// when the list was built). Saving only the rows would take such an
    /// asset out of the wallet until the next start.
    static func listToSave(edited: [AssetInfo], current: [AssetInfo]) -> [AssetInfo] {
        let editedIds = Set(edited.map(\.identifier))
        return edited + current.filter { !editedIds.contains($0.identifier) }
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
        items.forEach { item in
            let assetInfo = item.assetInfo
            item.assetHandler = { [weak self] identifier in
                self?.showAssetDetails(with: assetInfo)
            }
            
            item.favoriteHandle = { item in
                item.assetInfo.visible = !item.assetInfo.visible
            }
        }
        assetItems = items.sorted { $0.assetViewModel.isFavorite && !$1.assetViewModel.isFavorite }

        priceTask?.cancel()
        let assetIds = balanceItems.map(\.identifier)
        priceTask = Task { @MainActor [weak self, priceInfoService] in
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
        let assetInfos = self.assetItems.map({ $0.assetInfo })
        assetManager?.saveAssetList(
            Self.listToSave(edited: assetInfos, current: assetManager?.getAssetList() ?? [])
        )
    }
    
    func setupTableViewItems(with items: [AssetListItem]) {
        if mode == .edit || isActiveSearch {
            setupItems?(items)
            return
        }

        // An asset whose balance could not be read is not a zero balance,
        // nor is one the wallet holds all reserved: neither is put behind
        // "show zero balances".
        let aboveZero = items.filter { WalletAssetId(rawValue: $0.assetInfo.assetId) != nil || $0.assetInfo.visible || !$0.owned.isZero || $0.balanceUnavailable }
        let underZero = items.filter { WalletAssetId(rawValue: $0.assetInfo.assetId) == nil && !$0.assetInfo.visible && $0.owned.isZero && !$0.balanceUnavailable }
        var resultItems: [SoramitsuTableViewItemProtocol] = aboveZero
        
        if aboveZero.count < items.count, underZero.count > 0 {
            let zeroItem = ZeroBalanceItem(isShown: isNeedZeroBalance)

            zeroItem.buttonHandler = { [weak self] in
                guard let self = self else { return }
                self.isNeedZeroBalance = !self.isNeedZeroBalance
                self.reloadItems?([zeroItem])
            }

            resultItems.append(zeroItem)
        }
        
        if isNeedZeroBalance {
            resultItems.append(contentsOf: underZero)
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
