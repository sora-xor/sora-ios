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
import SoraKeystore

import RobinHood
import SoraFoundation

/// A network row's XOR balance once its read has finished.
enum NetworkRowBalance: Equatable {
    case loaded(String)
    case unavailable
}

enum UpdatedSection {
    case assets
    case pools
}

protocol RedesignWalletViewModelProtocol: AnyObject {
    var reloadItem: (([SoramitsuTableViewItemProtocol]) -> Void)? { get set }
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)? { get set }
    @MainActor
    func fetchAssets(completion: @escaping ([SoramitsuTableViewItemProtocol]) -> Void)
    func closeReferralProgram()
    @MainActor
    func updateItems()
    func updateAssets(updatedSection: UpdatedSection)
    func showFullListAssets()
    func showFullListPools()
    func showAssetDetails(with assetInfo: AssetInfo)
    func showPoolDetails(with pool: PoolInfo)
    func showInternerConnectionAlert()
    func showReferralProgram(assetManager: AssetManagerProtocol)
    func showEditView(poolsService: PoolsServiceInputProtocol,
                      editViewService: EditViewServiceProtocol,
                      completion: (() -> Void)?)
    func showBackupAccount()
}

final class RedesignWalletViewModel {
    
    var reloadItem: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    
    var providerFactory: BalanceProviderFactory
    var assetManager: AssetManagerProtocol
    let fiatService: FiatServiceProtocol
    internal let farmingService: DemeterFarmingServiceProtocol
    
    var walletItems: [SoramitsuTableViewItemProtocol] = []
    
    var isReferralProgramHidden: Bool = false
    
    weak var view: RedesignWalletViewProtocol?
    var wireframe: RedesignWalletWireframeProtocol?
    var itemFactory: WalletItemFactoryProtocol
    let networkFacade: WalletNetworkOperationFactoryProtocol
    let polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol
    let poolsService: PoolsServiceInputProtocol
    let accountId: String
    let address: String
    let qrEncoder: WalletQREncoderProtocol
    let sharingFactory: AccountShareFactoryProtocol
    private let accountRepository: AnyDataProviderRepository<AccountItem>
    var referralFactory: ReferralsOperationFactoryProtocol
    var assetsProvider: AssetProviderProtocol
    var walletContext: CommonWalletContextProtocol
    var editViewService: EditViewServiceProtocol
    let feeProvider = FeeProvider()
    let eventCenter = EventCenter.shared
    let marketCapService: MarketCapServiceProtocol
    let poolsViewModelService: PoolsItemService
    @MainActor lazy var portfolioHome = PortfolioHome(dataSource: PortfolioHome.makeDataSource(assetManager: assetManager), stats: .shared)

    /// The selected wallet's accounts on other networks, shown as XOR rows in
    /// the assets list. Never another wallet's: see `refreshNetworkRows()`.
    private var networkAccounts: [NetworkAccount] = []
    // A wallet/network ID survives an address change. Its balance does not.
    private var networkBalances: [NetworkAccount: NetworkRowBalance] = [:]
    private var networkRowsTask: Task<Void, Never>?
    private let nexusReadClient: NexusToriiReading
    /// Whether a send can start on a network now, and the check of the account's keys before SORA2's Send opens.
    var canSend: @MainActor (NetworkId) -> Bool = { WalletNetworkAccounts.canSend(on: $0) }
    var sendPreflight: WalletAccountCapability.SendPreflight = WalletAccountCapability.liveSendPreflight
    private let selectedNetworkAccounts: @MainActor () -> [NetworkAccount]
    
    init(wireframe: RedesignWalletWireframeProtocol?,
         providerFactory: BalanceProviderFactory,
         assetManager: AssetManagerProtocol,
         fiatService: FiatServiceProtocol,
         farmingService: DemeterFarmingServiceProtocol,
         itemFactory: WalletItemFactoryProtocol,
         networkFacade: WalletNetworkOperationFactoryProtocol,
         accountId: String,
         address: String,
         polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol,
         qrEncoder: WalletQREncoderProtocol,
         sharingFactory: AccountShareFactoryProtocol,
         poolsService: PoolsServiceInputProtocol,
         referralFactory: ReferralsOperationFactoryProtocol,
         assetsProvider: AssetProviderProtocol,
         walletContext: CommonWalletContextProtocol,
         editViewService: EditViewServiceProtocol,
         poolsViewModelService: PoolsItemService,
         marketCapService: MarketCapServiceProtocol,
         selectedNetworkAccounts: @escaping @MainActor () -> [NetworkAccount] = { WalletNetworkAccounts.selectedWallet() },
         nexusReadClient: NexusToriiReading = NexusToriiReadClient()) {
        self.wireframe = wireframe
        self.accountId = accountId
        self.address = address
        self.providerFactory = providerFactory
        self.assetManager = assetManager
        self.fiatService = fiatService
        self.farmingService = farmingService
        self.itemFactory = itemFactory
        self.networkFacade = networkFacade
        self.polkaswapNetworkFacade = polkaswapNetworkFacade
        self.qrEncoder = qrEncoder
        self.sharingFactory = sharingFactory
        self.referralFactory = referralFactory
        self.assetsProvider = assetsProvider
        self.accountRepository = AnyDataProviderRepository(
            UserDataStorageFacade.shared
            .createRepository(filter: nil,
                              sortDescriptors: [],
                              mapper: AnyCoreDataMapper(AccountItemMapper()))
        )
        self.poolsService = poolsService
        self.walletContext = walletContext
        self.editViewService = editViewService
        self.marketCapService = marketCapService
        self.selectedNetworkAccounts = selectedNetworkAccounts
        self.nexusReadClient = nexusReadClient
        self.poolsViewModelService = poolsViewModelService
        self.eventCenter.add(observer: self, dispatchIn: .main)
    }
}

extension RedesignWalletViewModel: RedesignWalletViewModelProtocol {
    
    func setupModels() {
        editViewService.loadModels { [weak editViewService, weak self] isPoolAvailable in
            guard
                let editViewService = editViewService,
                let self = self
            else { return }
            
            var enabledIds = ApplicationConfig.shared.getAvailableApplicationSections()
            let poolId = Cards.pooledAssets.id

            // The portfolio is always shown: it is not one of the cards Edit view turns on or off.
            let cards = Cards.allCases.filter { $0 != .liquidAssets }
            var models = cards.map { card in
                EnabledViewModel(id: card.id,
                                 title: card.title,
                                 state: card.defaultState)
            }

            if !isPoolAvailable {
                models.removeAll(where: { $0.id == poolId })
                enabledIds.removeAll(where: { $0 == poolId } )
            }
            
            editViewService.viewModels = models
            ApplicationConfig.shared.updateAvailableApplicationSections(cards: enabledIds)
            
            DispatchQueue.main.async {
                if let poolsItem = self.walletItems.first(where: { $0 is PoolsItem }) as? PoolsItem {
                    poolsItem.isHidden = !enabledIds.contains(Cards.pooledAssets.id)
                    self.reloadItem?([poolsItem])
                }
            }
        }
    }

    func closeReferralProgram() {
        var config = ApplicationConfig.shared.getAvailableApplicationSections()
        config.removeAll(where: { $0 == Cards.referralProgram.id })
        ApplicationConfig.shared.updateAvailableApplicationSections(cards: config)
        isReferralProgramHidden = true
    }
    
    @MainActor
    func updateItems() {
        setupItems?(visibleItems())
    }

    /// The portfolio first, then the cards below it, each with its own rule.
    @MainActor
    private func visibleItems() -> [SoramitsuTableViewItemProtocol] {
        var items = portfolioHome.items
        let enabledIds = ApplicationConfig.shared.getAvailableApplicationSections()
        let backupedAccounts = ApplicationConfig.shared.getAvailableBackupedAccounts()

        if !backupedAccounts.contains(address), let backupItem = walletItems.first(where: { $0 is BackupItem }) {
            items.append(backupItem)
        }

        if let poolsItem = walletItems.first(where: { $0 is PoolsItem }) as? PoolsItem {
            poolsItem.isHidden = !enabledIds.contains(Cards.pooledAssets.id)

            if enabledIds.contains(Cards.pooledAssets.id) {
                items.append(poolsItem)
            }
        }

        if enabledIds.contains(Cards.referralProgram.id), let friendsItem = walletItems.first(where: { $0 is FriendsItem }) {
            items.append(friendsItem)
        }

        if let editViewItem = walletItems.first(where: { $0 is EditViewItem }) {
            items.append(editViewItem)
        }

        return items
    }

    func updateAssets(updatedSection: UpdatedSection) {
        guard updatedSection == .assets else { return }
        // The asset list closed: tokens shown, hidden or reordered there change the portfolio.
        Task { @MainActor in self.portfolioHome.viewModel.refreshAll() }
    }
    

    @MainActor
    func fetchAssets(completion: @escaping ([SoramitsuTableViewItemProtocol]) -> Void) {
        walletItems = buildItems()
        let items = visibleItems()
        setupItems?(items)
        completion(items)
        setupModels()
        refreshNetworkRows()
    }

    @MainActor
    private func buildItems() -> [SoramitsuTableViewItemProtocol] {
        
        var items: [SoramitsuTableViewItemProtocol] = []

        let backupItem: SoramitsuTableViewItemProtocol = itemFactory.createBackupItem(with: self,
                                                                                      assetManager: assetManager)
        items.append(backupItem)
        
        let friendsItem: SoramitsuTableViewItemProtocol = itemFactory.createInviteFriendsItem(with: self,
                                                                                              assetManager: assetManager)
        items.append(friendsItem)
        isReferralProgramHidden = false

        let poolItem: SoramitsuTableViewItemProtocol = itemFactory.createPoolsItem(with: self,
                                                                                   poolsService: poolsService,
                                                                                   networkFacade: networkFacade,
                                                                                   polkaswapNetworkFacade: polkaswapNetworkFacade,
                                                                                   assetManager: assetManager,
                                                                                   fiatService: fiatService,
                                                                                   poolsViewModelService: poolsViewModelService,
                                                                                   marketCapService: marketCapService)
        items.append(poolItem)
        
        
        let editViewItem: SoramitsuTableViewItemProtocol = itemFactory.createEditViewItem(with: self,
                                                                                          poolsService: poolsService,
                                                                                          editViewService: editViewService)
        items.append(editViewItem)

        preparePortfolio()

        return items
    }

    func showInternerConnectionAlert() {
        wireframe?.present(message: nil,
                           title: R.string.localizable.connectionErrorMessage(preferredLanguages: .currentLocale),
                           closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
                           from: view)
    }

    func showFullListAssets() {
        let assets = assetManager.getAssetList() ?? []
        let factory = AssetViewModelFactory(walletAssets: assets,
                                            assetManager: assetManager,
                                            fiatService: fiatService)
        
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showFullListAssets(on: view?.controller,
                                          assetManager: assetManager,
                                          fiatService: fiatService,
                                          assetViewModelFactory: factory,
                                          providerFactory: providerFactory,
                                          poolsService: poolsService,
                                          networkFacade: networkFacade,
                                          accountId: accountId,
                                          address: address,
                                          polkaswapNetworkFacade: polkaswapNetworkFacade,
                                          qrEncoder: qrEncoder,
                                          sharingFactory: sharingFactory,
                                          referralFactory: referralFactory,
                                          assetsProvider: assetsProvider,
                                          marketCapService: marketCapService,
                                          farmingService: farmingService,
                                          updateHandler: updateAssets)
        }
    }
    
    func showFullListPools() {
        let factory = PoolViewModelFactory(walletAssets: assetManager.getAssetList() ?? [],
                                            assetManager: assetManager,
                                           fiatService: fiatService)
        
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showFullListPools(on: view?.controller,
                                         poolsService: poolsService,
                                         networkFacade: networkFacade,
                                         polkaswapNetworkFacade: polkaswapNetworkFacade,
                                         assetManager: assetManager,
                                         fiatService: fiatService,
                                         poolViewModelFactory: factory,
                                         providerFactory: providerFactory,
                                         operationFactory: networkFacade,
                                         assetsProvider: assetsProvider,
                                         marketCapService: marketCapService,
                                         farmingService: farmingService,
                                         updateHandler: updateAssets)
        }
    }
    
    func showAssetDetails(with assetInfo: AssetInfo) {
        let factory = AssetViewModelFactory(walletAssets: [assetInfo],
                                            assetManager: assetManager,
                                            fiatService: fiatService)

        let poolFactory = PoolViewModelFactory(walletAssets: assetManager.getAssetList() ?? [],
                                            assetManager: assetManager,
                                               fiatService: fiatService)

        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showAssetDetails(on: view?.controller,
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

    func showPoolDetails(with pool: PoolInfo) {
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showPoolDetails(on: view?.controller,
                                       poolInfo: pool,
                                       assetManager: assetManager,
                                       fiatService: fiatService,
                                       poolsService: poolsService,
                                       providerFactory: providerFactory,
                                       operationFactory: networkFacade,
                                       assetsProvider: assetsProvider,
                                       marketCapService: marketCapService,
                                       farmingService: farmingService)
        }
    }
    
    func showReferralProgram(assetManager: AssetManagerProtocol) {
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showReferralProgram(from: view,
                                           walletContext: walletContext,
                                           assetManager: assetManager)
        }
    }
    
    func showEditView(poolsService: PoolsServiceInputProtocol,
                      editViewService: EditViewServiceProtocol,
                      completion: (() -> Void)?) {
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showEditView(from: view,
                                    poolsService: poolsService,
                                    editViewService: editViewService,
                                    completion: completion)
        }
    }
    
    /// Opens Send at once. A wallet that can send on more than one network gets them as pills in the form;
    /// it starts on `network`, or on the main one.
    @MainActor
    func sendFromWallet(on network: NetworkId? = nil) {
        let networks = sendNetworks()
        guard networks.count > 1 || (networks.count == 1 && networks[0].account.networkId != .sora2),
              let source = view?.controller else {
            showSora2Send()
            return
        }
        let ids = networks.map(\.account.networkId)
        let main = WalletNetworkDirectory.current.mainNetwork(walletNetworks: Set(ids))
        let starting = network.flatMap { ids.contains($0) ? $0 : nil }
            ?? WalletSendSheet.startingNetwork(main: main, networks: ids, balances: xorBalances(for: networks.map(\.account)))
        guard let starting else { return }
        let sheet = WalletSendSheet(
            networks: networks,
            makeSora2Form: { [self] in
                Sora2SendForm.make(selectedTokenId: nil, selectedAddress: nil, fiatService: fiatService,
                                   assetManager: assetManager, providerFactory: providerFactory,
                                   networkFacade: networkFacade, assetsProvider: assetsProvider,
                                   qrEncoder: qrEncoder, sharingFactory: sharingFactory,
                                   marketCapService: marketCapService)
            },
            makePage: { [weak self] account in self?.makeNetworkPage(account: account) },
            preflight: { [sendPreflight] controller, proceed in sendPreflight(controller, nil, proceed) })
        sheet.present(on: starting, from: source)
    }

    /// The networks a send can start on now, the main one first. One that is not live yet is not offered.
    @MainActor
    private func sendNetworks() -> [WalletSendSheet.Network] {
        let accounts = selectedNetworkAccounts()
        let sendable = Set(accounts.map(\.networkId).filter { canSend($0) })
        return WalletNetworkChoices.make(action: .send, accounts: accounts, balances: [:], canSend: { sendable.contains($0) })
            .filter { $0.isAvailable && $0.network.isLive }
            .map { choice in
                let tag = choice.tag == .testnet ? choice.tag?.title : nil
                return WalletSendSheet.Network(account: choice.account,
                                               option: SendNetworkOption(network: choice.account.networkId,
                                                                         title: choice.network.name, tag: tag))
            }
    }

    /// The provider was built for this screen's wallet. Account selection can
    /// change before the tab and its provider are rebuilt.
    private func nativeXor(for accounts: [NetworkAccount]) -> AmountDecimal? {
        guard accounts.first(where: { $0.networkId == .sora2 })?.walletId == address,
              SelectedWalletSettings.shared.currentAccount?.address == address else { return nil }
        return assetsProvider.availableBalance(for: WalletAssetId.xor.rawValue)?.balance
    }

    /// The XOR the wallet is known to hold on each network; a network not read yet is not in it.
    @MainActor
    private func xorBalances(for accounts: [NetworkAccount]) -> [NetworkId: Decimal] {
        var balances: [NetworkId: Decimal] = [:]
        balances[.sora2] = nativeXor(for: accounts)?.decimalValue
        for account in accounts {
            if case let .loaded(quantity) = networkBalances[account] {
                balances[account.networkId] = Decimal(string: quantity, locale: Locale(identifier: "en_US_POSIX"))
            }
        }
        return balances
    }

    @MainActor
    func receive(showSora2Receive: @escaping () -> Void) {
        startReceive(sora2: showSora2Receive)
    }

    @MainActor
    private func showSora2Send() {
        wireframe?.showSend(on: view?.controller, selectedTokenId: nil, selectedAddress: "",
                            fiatService: fiatService, assetManager: assetManager,
                            providerFactory: providerFactory, networkFacade: networkFacade,
                            assetsProvider: assetsProvider, qrEncoder: qrEncoder,
                            sharingFactory: sharingFactory, marketCapService: marketCapService)
    }

    /// Receive asks which network only when there is a real choice; otherwise it
    /// opens SORA2's flow exactly as before.
    @MainActor
    private func startReceive(sora2: @escaping () -> Void) {
        let accounts = selectedNetworkAccounts()
        guard
            accounts.contains(where: { $0.networkId == .sora2 }),
            accounts.contains(where: { $0.networkId != .sora2 }),
            let source = view?.controller
        else {
            sora2()
            return
        }
        let choices = WalletNetworkChoices.make(
            action: .receive,
            accounts: accounts,
            balances: networkBalanceTexts(for: accounts),
            canSend: { _ in false }
        )
        let open: @MainActor (WalletNetworkChoice) -> Void = { [weak self] choice in
            if choice.account.networkId == .sora2 {
                sora2()
            } else {
                self?.openNetworkReceive(account: choice.account)
            }
        }
        if let only = WalletNetworkChoices.onlyChoice(choices) {
            open(only)
            return
        }
        WalletNetworkPickerViewController.present(choices: choices, from: source, onPick: open)
    }

    /// XOR on a network other than SORA2: its balance, receive address,
    /// history and, where the network allows it, Send.
    @MainActor
    func openNetwork(account: NetworkAccount) {
        guard let presenter = view?.controller, let detail = makeNetworkPage(account: account) else {
            return
        }
        // Opened as SORA2 opens XOR's asset details.
        NexusSora2Presentation.present(detail, from: presenter)
    }

    /// The network's page, for an account of the selected wallet on a network that is on.
    @MainActor
    private func makeNetworkPage(account: NetworkAccount) -> NexusNetworkDetailViewController? {
        let settings = SettingsManager.shared
        guard
            settings.nexusEnabled,
            account.walletId == SelectedWalletSettings.shared.currentAccount?.address,
            NexusPortfolioPresentationPolicy.networkDetailIsAvailable(
                networkId: account.networkId,
                nexusEnabled: settings.nexusEnabled,
                tairaEnabled: settings.isTairaEnabled,
                tairaAdmitted: NexusNetworkAdmissionPolicy.current.isTairaAdmitted
            ),
            let configuration = NexusNetworkConfiguration.configuration(for: account.networkId)
        else {
            return nil
        }
        let runtime = NexusTransactionRuntime.shared
        let detail = NexusNetworkDetailViewController(
            account: account,
            configuration: configuration,
            coordinator: runtime.coordinator,
            readClient: nexusReadClient,
            mutationUnavailableReason: runtime.initializationFailed
                ? NexusPortfolioPresentationPolicy.journalUnavailableMessage
                : nil,
            xorAsset: assetManager.assetInfo(for: WalletAssetId.xor.rawValue)
        )
        detail.onClose = { [weak self] () -> Void in self?.networkPageDidClose() }
        return detail
    }

    /// A network page opens over this screen, so closing it is no
    /// `viewWillAppear` here. Without this, a send or a faucet claim made there
    /// would not reach the home: its rows would keep the old balance until the
    /// next tab switch, the portfolio until its next timed read.
    @MainActor
    private func networkPageDidClose() {
        refreshNetworkRows()
        portfolioHome.viewModel.refreshAll()
    }

    /// The wallet's Receive on a network other than SORA2: SORA2's Receive
    /// screen with that network's address, as SORA2's Receive opens.
    @MainActor
    func openNetworkReceive(account: NetworkAccount) {
        let settings = SettingsManager.shared
        guard
            settings.nexusEnabled,
            account.walletId == SelectedWalletSettings.shared.currentAccount?.address,
            NexusPortfolioPresentationPolicy.networkDetailIsAvailable(
                networkId: account.networkId,
                nexusEnabled: settings.nexusEnabled,
                tairaEnabled: settings.isTairaEnabled,
                tairaAdmitted: NexusNetworkAdmissionPolicy.current.isTairaAdmitted
            ),
            let configuration = NexusNetworkConfiguration.configuration(for: account.networkId),
            let presenter = view?.controller
        else {
            return
        }
        NexusNetworkDetailViewController.presentReceive(
            account: account,
            configuration: configuration,
            xorAsset: assetManager.assetInfo(for: WalletAssetId.xor.rawValue),
            from: presenter,
            onKeyChange: { [weak self] next in
                self?.networkPageDidClose()
                self?.openNetworkReceive(account: next)
            }
        )
    }

    /// Reloads the other networks' XOR rows for the selected wallet. Account
    /// selection is a privacy boundary: rows and balances of any other wallet
    /// are dropped before anything is read.
    @MainActor
    func refreshNetworkRows() {
        networkRowsTask?.cancel()
        let accounts = selectedNetworkAccounts()
        networkBalances = networkBalances.filter { accounts.contains($0.key) }
        networkAccounts = accounts
        applyNetworkRows()
        let liveAccounts = accounts.filter {
            $0.networkId != .sora2 && WalletNetworkDirectory.current.info($0.networkId).isLive
        }
        guard !liveAccounts.isEmpty else {
            return
        }
        let readClient = nexusReadClient
        networkRowsTask = Task { [weak self] in
            for account in liveAccounts {
                guard let configuration = NexusNetworkConfiguration.configuration(for: account.networkId) else {
                    continue
                }
                let balance: NetworkRowBalance
                do {
                    let current = try await readCurrentNexusXorBalance(
                        account: account,
                        configuration: configuration,
                        readClient: readClient
                    )
                    balance = .loaded(current.quantity.rawValue)
                } catch {
                    if NexusPortfolioTaskPolicy.isCancellation(error) {
                        return
                    }
                    balance = .unavailable
                }
                guard
                    let self,
                    !Task.isCancelled,
                    account.walletId == SelectedWalletSettings.shared.currentAccount?.address,
                    self.networkAccounts.contains(account)
                else {
                    return
                }
                self.networkBalances[account] = balance
                self.applyNetworkRows()
            }
        }
    }

    @MainActor
    private func applyNetworkRows() {
        let directory = WalletNetworkDirectory.current
        let main = directory.mainNetwork(walletNetworks: Set(networkAccounts.map(\.networkId)))
        let xor = assetManager.assetInfo(for: WalletAssetId.xor.rawValue)
        // XOR's picture comes with the asset list; until that has loaded the row shows the SORA mark it
        // stands for, never an empty white disc.
        let icon = xor.flatMap { RemoteSerializer.shared.image(with: $0.icon ?? "") } ?? R.image.soraLogoBig()
        let name = xor?.name ?? "XOR"
        let rows: [NetworkAssetRow] = directory.ordered(networkAccounts.map(\.networkId), main: main)
            .filter { $0 != .sora2 }
            .compactMap { networkId in
                guard let account = networkAccounts.first(where: { $0.networkId == networkId }) else {
                    return nil
                }
                let network = directory.info(networkId)
                let amount: String
                if !network.isLive {
                    // The "Coming soon" tag says it; a second line repeating it was noise.
                    amount = ""
                } else {
                    switch networkBalances[account] {
                    case let .loaded(quantity):
                        amount = "\(Self.xorText(quantity)) XOR"
                    case .unavailable:
                        amount = WalletUX.balanceUnavailableText
                    case nil:
                        amount = ""
                    }
                }
                return NetworkAssetRow(
                    account: account,
                    title: directory.rowLabel(for: networkId, main: main).map { "\(name) · \($0)" } ?? name,
                    amount: amount,
                    tag: directory.tag(for: networkId, main: main),
                    icon: icon,
                    isMain: networkId == main
                )
            }
        let card = portfolioHome.otherNetworksItem
        guard card.rows != rows else {
            return
        }
        card.rows = rows
        reloadItem?([card])
    }

    /// XOR balances by network for the Receive and Send choices.
    @MainActor
    private func networkBalanceTexts(for accounts: [NetworkAccount]) -> [NetworkId: String] {
        var texts: [NetworkId: String] = [:]
        if let sora2 = nativeXor(for: accounts) {
            texts[.sora2] = Self.xorText(sora2.stringValue)
        }
        for account in accounts {
            if case let .loaded(quantity) = networkBalances[account] {
                texts[account.networkId] = Self.xorText(quantity)
            }
        }
        return texts
    }

    private static func xorText(_ quantity: String) -> String {
        guard let value = Decimal(string: quantity, locale: Locale(identifier: "en_US_POSIX")) else {
            return quantity
        }
        return NumberFormatter.cryptoAmounts.stringFromDecimal(value) ?? quantity
    }

    func showBackupAccount() {
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showAccountOptions(from: view,
                                          account: SelectedWalletSettings.shared.currentAccount)
        }
    }
}

extension RedesignWalletViewModel: EventVisitorProtocol {
    func processAccountBackuped(event: AccountBackuped) {
        performWalletUI { [weak self] in self?.updateItems() }
    }

    /// Switching account in a sheet does not make the wallet reappear; drop
    /// the previous wallet's network rows at once.
    func processSelectedAccountChanged(event: SelectedAccountChanged) {
        performWalletUI { [weak self] in self?.refreshNetworkRows() }
    }
}
