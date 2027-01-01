// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import IrohaCrypto
import RobinHood
import SoraFoundation
import SoraKeystore
import SoraUIKit
import UIKit

/// The portfolio on the Wallet tab's home: its view model, coordinator and table items.
@MainActor
final class PortfolioHome {
    let viewModel: PortfolioViewModel
    let heroItem = PortfolioHeroItem()
    let noticeItem = PortfolioNoticeItem()
    let systemUpdateItem: PortfolioSystemUpdateItem
    let lensItem = PortfolioLensItem()
    let listItem = PortfolioListItem()
    let otherNetworksItem = PortfolioOtherNetworksItem()
    private(set) var coordinator: PortfolioCoordinator?
    /// A read found a different amount on a network other than SORA2: "XOR on other networks" reads again.
    var onOtherNetworksChange: (() -> Void)?
    /// "XOR on other networks" appeared, stepped aside or changed its title with the scope.
    var reloadOtherNetworks: (() -> Void)?
    private var otherNetworkAmounts: [String: Decimal]?
    private let chartFeed: PortfolioChartFeed?
    private let stats: StatsStore?
    private let dataSource: PortfolioDataSource

    /// The top of the Wallet tab, above its other cards: the hero, the selected account's key
    /// warning while it cannot sign, "Update iOS" on an iOS release exploit kits break into, the
    /// assets, then XOR on other networks. The home has no Tokens / Networks / Wallets switch; it
    /// always lists tokens.
    var items: [SoramitsuTableViewItemProtocol] {
        let notice: [SoramitsuTableViewItemProtocol] = noticeItem.isShown ? [noticeItem] : []
        let update: [SoramitsuTableViewItemProtocol] = systemUpdateItem.isShown ? [systemUpdateItem] : []
        return [heroItem] + notice + update + [listItem, otherNetworksItem]
    }

    init(dataSource: PortfolioDataSource, preferences: PortfolioPreferences = PortfolioPreferences(),
         systemUpdateItem: PortfolioSystemUpdateItem = PortfolioSystemUpdateItem(), stats: StatsStore? = nil) {
        self.dataSource = dataSource
        self.stats = Self.statsStore(for: dataSource, stats)
        chartFeed = self.stats.map { PortfolioChartFeed(store: $0, preferences: preferences) }
        self.systemUpdateItem = systemUpdateItem
        viewModel = PortfolioViewModel(dataSource: dataSource, preferences: preferences)
        PortfolioFormat.locale = LocalizationManager.shared.isArabic ? Locale(identifier: "en_US")
            : LocalizationManager.shared.selectedLocale
        viewModel.onRender = { [weak self] render in self?.apply(render) }
        viewModel.onAgeChange = { [weak self] hero in self?.heroItem.model = hero }
        bindItems()
    }

    /// The price history the hero's line is drawn from: the debug sample has one of its own.
    private static func statsStore(for source: PortfolioDataSource, _ stats: StatsStore?) -> StatsStore? {
        #if !F_RELEASE
        if source.isSample { return PortfolioSampleData.statsStore }
        #endif
        return stats
    }

    /// The data source the build uses: the debug sample when asked for (never in App Store builds),
    /// otherwise every wallet read by address.
    static func makeDataSource(assetManager: AssetManagerProtocol) -> PortfolioDataSource {
        #if !F_RELEASE
        if let variant = PortfolioDebugOptions.sampleVariant {
            return PortfolioSampleDataSource(variant: variant)
        }
        #endif
        return LivePortfolioDataSource(assetManager: assetManager)
    }

    func attach(host: UIViewController, router: PortfolioHandoffRouting, switcher: PortfolioAccountSwitching) {
        let coordinator = PortfolioCoordinator(viewModel: viewModel, router: router, switcher: switcher, stats: stats) { [weak self] id in
            self?.dataSource.asset(id)
        }
        coordinator.host = host
        self.coordinator = coordinator
    }

    private func bindItems() {
        heroItem.onScope = { [weak self] in self?.viewModel.tapScope() }
        heroItem.onChip = { [weak self] in self?.viewModel.tapChip() }
        heroItem.onCaption = { [weak self] in self?.viewModel.tapCaption() }
        heroItem.onGroup = { [weak self] key in self?.viewModel.tapGroup(key) }
        heroItem.onQuickAction = { [weak self] action in self?.viewModel.quickAction(action) }
        heroItem.onBreakdown = { [weak self] range, start in
            guard let self else { return }
            self.coordinator?.showBreakdown(range: range, start: start, history: self.chartFeed?.displayedHistory ?? [:])
        }
        heroItem.onRange = { [weak self] range in self?.chartFeed?.select(range) }
        chartFeed?.onChange = { [weak self] model in self?.heroItem.chart = model }
        lensItem.onSelect = { [weak self] lens in self?.viewModel.selectLens(lens) }
        listItem.onRow = { [weak self] row in self?.viewModel.openRow(row) }
        listItem.onChild = { [weak self] child in self?.viewModel.openChild(child) }
        listItem.onLink = { [weak self] row in
            switch row.kind {
            case .wallet:
                self?.viewModel.openWalletAlone(row.key)
            case .network:
                if let network = PortfolioNetwork(rawValue: row.key) { self?.coordinator?.openNetwork(network) }
            case .token:
                break
            }
        }
        listItem.onRowAction = { [weak self] row, action in
            guard let self else { return }
            let holdings = PortfolioAggregator.holdings(ofToken: row.key, in: self.viewModel.snapshot,
                                                        scope: self.viewModel.state.scope)
            switch action {
            case .none:
                self.coordinator?.showDetail(tokenId: row.key, holdingId: holdings.first?.id)
            case .move?:
                if let holding = holdings.first(where: { $0.transferable > 0 }) {
                    self.coordinator?.showMove(holdingId: holding.id)
                }
            case .swap?:
                let snapshot = self.viewModel.snapshot
                if let holding = holdings.first(where: { PortfolioReadiness.canSwap($0, in: snapshot) }) {
                    self.coordinator?.showSwap(holdingId: holding.id)
                } else {
                    self.coordinator?.showDetail(tokenId: row.key, holdingId: holdings.first?.id)
                }
            }
        }
    }

    private func apply(_ render: PortfolioRender) {
        heroItem.model = render.hero
        chartFeed?.update(viewModel.snapshot, scope: viewModel.state.scope, total: render.total)
        lensItem.lenses = render.list.lenses
        lensItem.selected = render.list.lens
        listItem.model = render.list
        // Only this wallet's XOR can change its network card. Other wallets
        // update the portfolio without starting another account read here.
        let snapshot = viewModel.snapshot
        let selected = snapshot.selectedWallet?.id
        var amounts = [String: Decimal]()
        for holding in snapshot.holdings where holding.network != .sora2 && holding.walletId == selected
            && holding.token.id == WalletAssetId.xor.rawValue {
            let id = holding.id
            if amounts[id] == nil { amounts[id] = holding.amount }
        }
        if let known = otherNetworkAmounts, known != amounts { onOtherNetworksChange?() }
        otherNetworkAmounts = amounts
        applyScopeToOtherNetworks()
    }

    /// These rows are always the selected wallet's: its network pages are the ones they open.
    private func applyScopeToOtherNetworks() {
        let wallets = viewModel.snapshot.wallets
        let selected = wallets.first(where: \.isSelected)
        let isShown: Bool
        let name: String?
        switch viewModel.state.scope {
        case .allWallets:
            isShown = true
            name = wallets.count >= 2 ? selected?.name : nil
        case let .wallet(id):
            isShown = id == selected?.id
            name = nil
        }
        guard isShown != otherNetworksItem.isShown || name != otherNetworksItem.walletName else { return }
        otherNetworksItem.isShown = isShown
        otherNetworksItem.walletName = name
        reloadOtherNetworks?()
    }

    // MARK: Lifecycle

    func viewWillAppear() {
        // Keys may have been restored or removed while the tab was away.
        noticeItem.refreshCapability()
        viewModel.viewWillAppear()
    }

    func viewDidAppear() {
        heroItem.isSkyVisible = true
        coordinator?.consumePendingHandoff()
    }

    func viewDidDisappear() {
        heroItem.isSkyVisible = false
        viewModel.viewDidDisappear()
    }
}

/// The table-side glue of the portfolio home, shared by the Wallet tab and its capture host:
/// the sky runs under the status bar, the parallax gate follows scrolling, rows settle heights, and
/// once the sky has scrolled away the status bar gets the app's chrome material behind it.
@MainActor
final class PortfolioTableBinding: NSObject, UIScrollViewDelegate {
    private let home: PortfolioHome
    private weak var tableView: SoramitsuTableView?
    private weak var host: UIViewController?
    private let backdrop = PortfolioStatusBackdrop()
    private var backdropHeight: NSLayoutConstraint?
    /// The table the asset list is in when the home shows two pages; nil while it is in `tableView`.
    weak var listTableView: SoramitsuTableView?

    init(home: PortfolioHome, tableView: SoramitsuTableView, host: UIViewController) {
        self.home = home
        self.tableView = tableView
        self.host = host
        super.init()
        tableView.scrollViewDelegate = self
        tableView.cardsLieBack = true
        home.heroItem.onHeightChange = { [weak tableView] in
            guard let tableView, tableView.window != nil, tableView.bounds.width > 0 else { return }
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
            }
        }
        home.listItem.onHeightChange = { [weak self, weak tableView] in
            let table = self?.listTableView ?? tableView
            UIView.performWithoutAnimation {
                table?.beginUpdates()
                table?.endUpdates()
            }
        }
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        host.view.addSubview(backdrop)
        let height = backdrop.heightAnchor.constraint(equalToConstant: 0)
        backdropHeight = height
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: host.view.topAnchor),
            backdrop.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            height
        ])
    }

    /// Call from `viewWillAppear`, `viewDidAppear` and `viewSafeAreaInsetsDidChange`. The sky starts
    /// under the status bar: the window's top inset, which a navigation bar (hidden or not) never adds to.
    func safeAreaDidChange() {
        guard let host, let window = host.view.window else { return }
        let top = window.safeAreaInsets.top
        backdropHeight?.constant = top
        guard top != home.heroItem.topInset else { return }
        home.heroItem.topInset = top
        // A table that has no width yet has measured nothing: its first layout measures the rows with this
        // inset. Asked to re-measure now (the safe area arrives before the first layout), it fitted every
        // row to a width of zero, and Auto Layout broke some 150 constraints to answer.
        guard let tableView, tableView.bounds.width > 0 else { return }
        UIView.performWithoutAnimation {
            tableView.beginUpdates()
            tableView.endUpdates()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offset = scrollView.contentOffset.y
        let skyBottom = home.heroItem.topInset + PortfolioTheme.Sky.height
        home.heroItem.isSkyVisible = host?.view.window != nil && offset < skyBottom - 40
        home.heroItem.scrollOffset = offset
        // The card reaches the status bar once the sky (minus the card's overlap) has scrolled by.
        backdrop.setShown(offset > PortfolioTheme.Sky.height - PortfolioTheme.Sky.cardOverlap, animated: true)
    }
}

/// The chrome material behind the status bar while the list scrolls under it. It fades the material
/// in and out (never the effect view's alpha) and lets touches through to the status bar.
final class PortfolioStatusBackdrop: UIView {
    private var background: UIView?
    private let hairline = UIView()
    private(set) var isShown = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        hairline.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hairline)
        NSLayoutConstraint.activate([
            hairline.leadingAnchor.constraint(equalTo: leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale)
        ])
        rebuild()
        SoramitsuUI.updates.addObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background?.layer.shadowPath = UIBezierPath(rect: bounds).cgPath
    }

    func setShown(_ shown: Bool, animated: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        // Reduce Motion keeps fades; this is one.
        UIView.animate(withDuration: animated ? NeonMotion.fast : 0, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.applyVisibility()
        }
    }

    private func rebuild() {
        background?.removeFromSuperview()
        let view = NeonChrome.makeBackgroundView()
        view.frame = bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        insertSubview(view, at: 0)
        background = view
        // The slab behind the status bar stands over the page like the tab bar does. A blur has no shape to cast from.
        if !(view is UIVisualEffectView) {
            view.layer.shadowColor = UIColor(litHex: 0x6B4A40).cgColor
            view.layer.shadowOpacity = 0.22
            view.layer.shadowRadius = 9
            view.layer.shadowOffset = CGSize(width: 0, height: 3)
        }
        hairline.backgroundColor = PortfolioTheme.hairline
        applyVisibility()
    }

    private func applyVisibility() {
        if let effectView = background as? UIVisualEffectView {
            effectView.effect = isShown ? NeonChrome.effect(tokens: PortfolioTheme.tokens) : nil
            effectView.contentView.subviews.forEach { $0.alpha = isShown ? 1 : 0 }
        } else {
            background?.alpha = isShown ? 1 : 0
        }
        hairline.alpha = isShown ? 1 : 0
    }
}

extension PortfolioStatusBackdrop: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        if options.contains(.palette) || options.contains(.effects) { rebuild() }
    }
}

/// Switches the selected wallet the way the account picker does (`ChangeAccountPresenter`):
/// a durable selection, then `SelectedAccountChanged`, after which the tab bar rebuilds every
/// account-bound screen. Nothing else in account storage is written.
@MainActor
final class PortfolioAccountSwitcher: PortfolioAccountSwitching {
    private let repository: AnyDataProviderRepository<AccountItem>
    private let settings: SelectedWalletSettingsProtocol
    private let eventCenter: EventCenterProtocol
    private let operationQueue: OperationQueue

    init(repository: AnyDataProviderRepository<AccountItem> = AnyDataProviderRepository(
        UserDataStorageFacade.shared.createRepository(filter: nil, sortDescriptors: [],
                                                      mapper: AnyCoreDataMapper(AccountItemMapper()))),
         settings: SelectedWalletSettingsProtocol = SelectedWalletSettings.shared,
         eventCenter: EventCenterProtocol = EventCenter.shared,
         operationQueue: OperationQueue = OperationManagerFacade.sharedDefaultQueue) {
        self.repository = repository
        self.settings = settings
        self.eventCenter = eventCenter
        self.operationQueue = operationQueue
    }

    var selectedWalletId: String? { settings.currentAccount?.address }

    func switchTo(walletId: String, completion: @escaping (Bool) -> Void) {
        let operation = repository.fetchAllOperation(with: RepositoryFetchOptions())
        let settings = self.settings, eventCenter = self.eventCenter
        operation.completionBlock = {
            let accounts = (try? operation.extractNoCancellableResultData()) ?? []
            DispatchQueue.main.async {
                guard let account = accounts.first(where: { $0.address == walletId }) else {
                    completion(false)
                    return
                }
                settings.performSave(value: account) { result in
                    DispatchQueue.main.async {
                        switch result {
                        case .success:
                            eventCenter.notify(with: SelectedAccountChanged(), completionOnMain: {
                                completion(true)
                            })
                        case .failure:
                            completion(false)
                        }
                    }
                }
            }
        }
        operationQueue.addOperation(operation)
    }
}

/// Hand-offs with the Wallet tab's own services: the same screens its buttons open today.
@MainActor
final class PortfolioWalletRouter: PortfolioHandoffRouting {
    private weak var wallet: RedesignWalletViewModel?

    init(wallet: RedesignWalletViewModel) {
        self.wallet = wallet
    }

    /// The Wallet tab's Send: one card for every network the wallet can send on.
    func showSend(from controller: UIViewController) {
        wallet?.sendFromWallet()
    }

    func showSora2Send(from controller: UIViewController, assetId: String?, recipient: String?,
                       amount: PortfolioAmountChoice?) {
        guard let wallet else { return }
        let form = Sora2SendForm.make(selectedTokenId: assetId,
                                      selectedAddress: recipient,
                                      fiatService: wallet.fiatService,
                                      assetManager: wallet.assetManager,
                                      providerFactory: wallet.providerFactory,
                                      networkFacade: wallet.networkFacade,
                                      assetsProvider: wallet.assetsProvider,
                                      qrEncoder: wallet.qrEncoder,
                                      sharingFactory: wallet.sharingFactory,
                                      marketCapService: wallet.marketCapService)
        // The Send form's own amount handling: a typed amount, or its Max preset.
        form.loadViewIfNeeded()
        switch amount {
        case let .exact(value)?:
            (form.viewModel as? InputAssetAmountViewModel)?.set(amount: value)
        case .max?:
            form.viewModel.didSelect(variant: 1)
        case nil:
            break
        }
        Sora2SendForm.present(form, from: controller)
    }

    /// The Wallet tab's Receive: it asks for the network when the wallet has a choice.
    func showReceive(from controller: UIViewController) {
        wallet?.receive(showSora2Receive: { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.showSora2Receive(from: controller)
        })
    }

    func showSora2Receive(from controller: UIViewController) {
        guard let wallet, let account = SelectedWalletSettings.shared.currentAccount,
              wallet.address == account.address,
              let accountId = try? SS58AddressFactory().accountId(fromAddress: account.address, type: account.addressType)
                .toHex(includePrefix: true) else { return }
        let name = account.username.isEmpty ? account.address : account.username
        wallet.wireframe?.showGenerateQR(on: controller,
                                         accountId: accountId,
                                         address: account.address,
                                         username: name,
                                         qrEncoder: wallet.qrEncoder,
                                         sharingFactory: wallet.sharingFactory,
                                         assetManager: wallet.assetManager,
                                         assetsProvider: wallet.assetsProvider,
                                         networkFacade: wallet.networkFacade,
                                         providerFactory: wallet.providerFactory,
                                         isScanQRShown: false,
                                         marketCapService: wallet.marketCapService,
                                         closeHandler: nil)
    }

    func showSwap(from controller: UIViewController, fromAssetId: String, toAssetId: String) {
        guard let wallet,
              let swapController = SwapViewFactory.createView(selectedTokenId: fromAssetId,
                                                              selectedSecondTokenId: toAssetId,
                                                              assetManager: wallet.assetManager,
                                                              fiatService: wallet.fiatService,
                                                              networkFacade: wallet.networkFacade,
                                                              polkaswapNetworkFacade: wallet.polkaswapNetworkFacade,
                                                              assetsProvider: wallet.assetsProvider,
                                                              marketCapService: wallet.marketCapService) else { return }
        // The disclaimer the app already requires before the first swap (the tab bar's Polkaswap button).
        if ApplicationConfig.shared.isDisclamerShown {
            controller.present(swapController, animated: true)
            return
        }
        guard let disclaimer = MainTabBarViewFactory.swapDisclamerController(completion: { [weak controller] in
            UserDefaults.standard.set(true, forKey: "isDisclamerShown")
            controller?.present(swapController, animated: true)
        }) else { return }
        controller.present(disclaimer, animated: true)
    }

    /// The bridge starts with XOR chosen; every other token it takes is one tap away.
    func showBridge(from controller: UIViewController) -> Bool {
        guard let wallet,
              let bridge = HashiBridgeFactory.makeViewController(initialAssetId: WalletAssetId.xor.rawValue,
                                                                 assetManager: wallet.assetManager) else { return false }
        if let navigation = controller as? UINavigationController ?? controller.navigationController {
            navigation.pushViewController(bridge, animated: true)
        } else {
            controller.present(UINavigationController(rootViewController: bridge), animated: true)
        }
        return true
    }

    /// The selected wallet's page on another network (balance, address, activity and, where the
    /// network allows it, Send), opened the way the Wallet tab's network rows open it; or that
    /// network's Send, whose recipient the user pastes.
    func showNetwork(_ network: PortfolioNetwork, send: Bool, from controller: UIViewController) -> Bool {
        let settings = SettingsManager.shared
        guard let wallet, network != .sora2,
              let account = WalletNetworkAccounts.selectedWallet().first(where: { $0.networkId == network.networkId }),
              settings.nexusEnabled,
              NexusPortfolioPresentationPolicy.networkDetailIsAvailable(
                  networkId: account.networkId,
                  nexusEnabled: settings.nexusEnabled,
                  tairaEnabled: settings.isTairaEnabled,
                  tairaAdmitted: NexusNetworkAdmissionPolicy.current.isTairaAdmitted
              ) else { return false }
        if send, WalletNetworkAccounts.canSend(on: account.networkId) {
            wallet.sendFromWallet(on: account.networkId)
        } else {
            wallet.openNetwork(account: account)
        }
        return true
    }

    func showManageWallets(from controller: UIViewController) {
        wallet?.wireframe?.showManageAccount(on: controller) {}
    }

    func showManageAssets(from controller: UIViewController) {
        wallet?.showFullListAssets()
    }
}

extension RedesignWalletViewModel {
    /// Connects the portfolio home to the Wallet tab: its sheets and hand-offs, the selected
    /// account's key warning and the network pages of XOR on other networks.
    @MainActor
    func preparePortfolio() {
        let home = portfolioHome
        if home.coordinator == nil, let controller = view?.controller {
            home.attach(host: controller, router: PortfolioWalletRouter(wallet: self), switcher: PortfolioAccountSwitcher())
        }
        let account = SelectedWalletSettings.shared.currentAccount
        home.noticeItem.account = account
        home.noticeItem.onRestore = { [weak self] in
            guard let controller = self?.view?.controller, let account else { return }
            Task { @MainActor in
                WalletAccountCapability.presentRepair(account: account, from: controller)
            }
        }
        home.noticeItem.onCapabilityChange = { [weak self] showsOrHides in
            Task { @MainActor in
                guard let self else { return }
                if showsOrHides {
                    self.updateItems()
                } else {
                    self.reloadItem?([self.portfolioHome.noticeItem])
                }
            }
        }
        home.systemUpdateItem.onChange = { [weak self] in
            Task { @MainActor in self?.updateItems() }
        }
        home.systemUpdateItem.refresh()
        home.otherNetworksItem.onOpen = { [weak self] account in
            Task { @MainActor in self?.openNetwork(account: account) }
        }
        home.onOtherNetworksChange = { [weak self] in self?.refreshNetworkRows() }
        home.reloadOtherNetworks = { [weak self] in
            guard let self else { return }
            self.reloadItem?([self.portfolioHome.otherNetworksItem])
        }
    }
}
