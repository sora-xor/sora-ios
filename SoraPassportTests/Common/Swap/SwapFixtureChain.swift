// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import RobinHood
import SSFUtils
import SoraFoundation
@testable import SoraPassport
import SoraUIKit
import UIKit
import XCTest

/// A disposable wallet on an invented chain, for the swap screen's tests: the production swap screen and
/// its production view model, pickers and review screen run against it. Tokens and their icons are the
/// bundled whitelist's; balances, prices, routes and quotes are made up here. Nothing in it can sign or
/// send: its wallet service records what it is asked and fails the test if a transfer is attempted.
@MainActor
final class SwapFixtureChain {
    nonisolated static let xor = WalletAssetId.xor.rawValue
    nonisolated static let val = WalletAssetId.val.rawValue
    nonisolated static let pswap = WalletAssetId.pswap.rawValue
    nonisolated static let xstusd = WalletAssetId.xstusd.rawValue
    nonisolated static let ceres = "0x008bcfd2387d3fc453333557eecb0efe59fcba128769b2feefdd306e98e66440"
    nonisolated static let dai = "0x0200060000000000000000000000000000000000000000000000000000000000"

    let assets = SwapFixtureAssets()
    let balances = SwapFixtureBalances()
    let fiat = SwapFixtureFiat()
    let fees = SwapFixtureFees()
    let market = SwapFixtureMarketCap()
    let interactor: SwapFixtureInteractor
    let wallet = SwapFixtureWalletService()
    let routes: SwapFixtureRoutes
    let events = EventCenter()

    init() {
        interactor = SwapFixtureInteractor(assets: assets)
        routes = SwapFixtureRoutes(wallet: wallet, assets: assets)
    }

    struct Screen {
        /// What the app presents: the page, the navigation bar and the swap screen in it.
        let container: BlurViewController
        let navigation: UINavigationController
        let swap: PolkaswapViewController
        let model: SwapViewModel
    }

    /// The swap screen as `SwapViewFactory` builds it, with this chain in place of the node.
    func makeSwap(from: String, to: String) -> Screen {
        let model = SwapViewModel(
            selectedTokenId: from, selectedSecondTokenId: to, wireframe: routes, fiatService: fiat,
            assetManager: assets, detailsFactory: DetailViewModelFactory(assetManager: assets),
            eventCenter: events, interactor: interactor, networkFacade: nil,
            assetsProvider: balances, lpServiceFee: SwapFixtureLPFee(), polkaswapNetworkFacade: nil,
            marketCapService: market, feeProvider: fees)
        interactor.presenter = model
        routes.reviewInteractor = SwapFixtureInteractor(assets: assets)
        let swap = PolkaswapViewController(viewModel: model)
        model.view = swap
        let container = BlurViewController()
        let navigation = UINavigationController(rootViewController: swap)
        navigation.navigationBar.backgroundColor = .clear
        navigation.addCustomTransitioning()
        container.add(navigation)
        return Screen(container: container, navigation: navigation, swap: swap, model: model)
    }
}

// MARK: - Tokens

final class SwapFixtureAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []

    /// Symbol, precision and icon of the tokens the fixture wallet can see, read from the bundled whitelist.
    let assets: [AssetInfo]

    init() {
        let wanted = [SwapFixtureChain.xor, SwapFixtureChain.val, SwapFixtureChain.pswap, SwapFixtureChain.xstusd,
                      SwapFixtureChain.ceres, SwapFixtureChain.dai]
        var entries: [String: [String: Any]] = [:]
        if let url = Bundle.main.url(forResource: "whitelist", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            for entry in list {
                if let id = entry["address"] as? String { entries[id] = entry }
            }
        }
        assets = wanted.map { id in
            let entry = entries[id] ?? [:]
            let symbol = entry["symbol"] as? String ?? "?"
            return AssetInfo(id: id, symbol: symbol, chainId: "", precision: UInt32(entry["decimals"] as? Int ?? 18),
                             icon: entry["icon"] as? String, displayName: entry["name"] as? String ?? symbol, visible: true)
        }
    }

    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.identifier == identifier } }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { UInt(assets.count) }
    func setup(for accountSettings: SelectedWalletSettings) {}
}

// MARK: - Balances, prices, fees

final class SwapFixtureBalances: AssetProviderProtocol {
    var isAwaitingFirstRead = false
    var unavailable: Set<String> = []
    var unread: Set<String> = []
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { unavailable.intersection(assetIds) }

    /// The amounts on the owner's screenshot of 2026-11-22: 0.468 CERES and 0.899 XOR.
    var values: [String: Decimal] = [
        SwapFixtureChain.ceres: Decimal(string: "0.468")!,
        SwapFixtureChain.xor: Decimal(string: "0.899")!,
        SwapFixtureChain.val: Decimal(string: "12.5")!,
        SwapFixtureChain.pswap: 0,
        SwapFixtureChain.xstusd: 0,
        SwapFixtureChain.dai: 0
    ]
    private var observers: [AssetProviderObserver] = []

    func getBalances(with assetIds: [String]) -> [BalanceData] {
        assetIds.compactMap { id in
            if unread.contains(id) { return .unavailable(identifier: id) }
            return values[id].map { BalanceData(identifier: id, balance: AmountDecimal(value: $0)) }
        }
    }

    func add(observer: AssetProviderObserverProtocol) { observers.append(AssetProviderObserver(observer: observer)) }
    func remove(observer: AssetProviderObserverProtocol) { observers.removeAll { $0.observer === observer || $0.observer == nil } }

    /// A balance changed on the chain: everyone watching is told, as the app's provider tells them.
    func set(_ value: Decimal?, for assetId: String) {
        values[assetId] = value
        let data = getBalances(with: Array(values.keys))
        observers.forEach { $0.observer?.processBalance(data: data) }
    }
}

actor SwapFixtureFiat: FiatServiceProtocol {
    static let prices: [String: String] = [
        SwapFixtureChain.xor: "0.61", SwapFixtureChain.val: "0.021", SwapFixtureChain.pswap: "0.00052",
        SwapFixtureChain.xstusd: "1", SwapFixtureChain.ceres: "1.1", SwapFixtureChain.dai: "1"
    ]

    func getFiat() async -> [PIExactFiatData] {
        Self.prices.compactMap { id, price in (try? PIQuantity(price)).map { PIExactFiatData(id: id, priceUsd: $0) } }
    }
}

final class SwapFixtureFees: FeeProviderProtocol {
    /// The network fee of a swap, in XOR.
    var value = Decimal(string: "0.0007")!
    func getFee(for type: TransactionType, completion: @escaping (Decimal) -> Void) { completion(value) }
    func getFee(for type: InputRewardAmountType, completion: @escaping (Decimal) -> Void) { completion(value) }
    func getFee(for call: any RuntimeCallable) async -> Decimal { value }
    func getFee(for type: TransactionType) async -> Decimal { value }
}

final class SwapFixtureMarketCap: MarketCapServiceProtocol {
    func getMarketCap(for assetIds: [String]) async -> Set<MarketCapInfo> { [] }
}

final class SwapFixtureLPFee: LPFeeServiceProtocol {
    func getLpfee(with dexId: UInt32) -> String { "0.3%" }
}

// MARK: - Routes and quotes

/// Answers what the node answers: whether a pair can be routed, on which markets, and a quote for an amount.
/// Every answer arrives later on the main queue, as the app's interactor delivers them.
final class SwapFixtureInteractor: PolkaswapMainInteractorInputProtocol {
    weak var presenter: PolkaswapMainInteractorOutputProtocol?
    private let assets: SwapFixtureAssets

    /// Pairs ("from>to") the chain cannot route at all.
    var unroutable: Set<String> = []
    /// Pairs ("from>to") with a route and no pool to quote from.
    var dry: Set<String> = []
    var sources = [LiquiditySourceType.xyk.rawValue, LiquiditySourceType.tbc.rawValue]
    /// How long the node takes to answer a quote.
    var quoteDelay: TimeInterval = 0.05
    /// Quotes are kept back until `release()` while this is set: the screen then shows what it shows while it waits.
    var holdsQuotes = false

    private let lock = NSLock()
    private var asked: [PolkaswapMainInteractorQuoteParams] = []
    private var held: [() -> Void] = []
    var quotes: [PolkaswapMainInteractorQuoteParams] { lock.lock(); defer { lock.unlock() }; return asked }

    init(assets: SwapFixtureAssets) {
        self.assets = assets
    }

    static func pair(_ from: String, _ to: String) -> String { from + ">" + to }

    func networkFeeValue(completion: @escaping (Decimal) -> Void) { completion(Decimal(string: "0.0007")!) }

    func checkIsPathAvailable(fromAssetId: String, toAssetId: String) {
        let available = !unroutable.contains(Self.pair(fromAssetId, toAssetId))
        DispatchQueue.main.async { [weak self] in
            self?.presenter?.didCheckPath(fromAssetId: fromAssetId, toAssetId: toAssetId, isAvailable: available)
        }
    }

    func loadMarketSources(fromAssetId: String, toAssetId: String) {
        let sources = self.sources
        DispatchQueue.main.async { [weak self] in
            self?.presenter?.didLoadMarketSources(sources, fromAssetId: fromAssetId, toAssetId: toAssetId)
        }
    }

    func quote(params: PolkaswapMainInteractorQuoteParams) {
        lock.lock()
        asked.append(params)
        lock.unlock()
        let answer = self.answer(for: params)
        let deliver: () -> Void = { [weak self] in
            self?.presenter?.didLoadQuote(answer, dexId: 0, params: params)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + quoteDelay) { [weak self] in
            guard let self else { return }
            if self.holdsQuotes { self.held.append(deliver) } else { deliver() }
        }
    }

    /// How many answers are kept back.
    var heldCount: Int { held.count }

    /// Lets the oldest answer kept back arrive, alone; the others stay kept back.
    func releaseOldest() {
        guard !held.isEmpty else { return }
        held.removeFirst()()
    }

    /// Lets the quotes kept back arrive.
    func release() {
        holdsQuotes = false
        let waiting = held
        held = []
        waiting.forEach { $0() }
    }

    /// What one unit of `from` buys of `to`: the fixture's prices less a 0.3 % pool fee. The bonding curve
    /// alone quotes one percent worse, so a change of market shows in the amounts.
    func rate(from: String, to: String, sources: [String], filter: FilterMode) -> Decimal? {
        guard let sold = SwapFixtureFiat.prices[from].flatMap({ Decimal(string: $0) }),
              let bought = SwapFixtureFiat.prices[to].flatMap({ Decimal(string: $0) }), bought > 0 else { return nil }
        var rate = sold / bought * Decimal(string: "0.997")!
        if filter == .allowSelected, sources == [LiquiditySourceType.tbc.rawValue] { rate *= Decimal(string: "0.99")! }
        return rate
    }

    func answer(for params: PolkaswapMainInteractorQuoteParams) -> SwapValues? {
        guard !dry.contains(Self.pair(params.fromAssetId, params.toAssetId)),
              let from = assets.assetInfo(for: params.fromAssetId), let to = assets.assetInfo(for: params.toAssetId),
              let fromPrecision = Int16(exactly: from.precision), let toPrecision = Int16(exactly: to.precision),
              let raw = BigUInt(params.amount), raw > 0,
              let rate = rate(from: from.assetId, to: to.assetId, sources: params.liquiditySources, filter: params.filterMode)
        else { return nil }
        let quoted: BigUInt?
        switch params.swapVariant {
        case .desiredInput:
            let entered = Decimal.fromSubstrateAmount(raw, precision: fromPrecision) ?? 0
            quoted = (entered * rate).toSubstrateAmountRoundingDown(precision: toPrecision)
        case .desiredOutput:
            let wanted = Decimal.fromSubstrateAmount(raw, precision: toPrecision) ?? 0
            quoted = (wanted / rate).toSubstrateAmountRoundingUp(precision: fromPrecision)
        }
        guard let quoted, quoted > 0 else { return nil }
        let xor = SwapFixtureChain.xor
        let route = from.assetId == xor || to.assetId == xor ? [from.assetId, to.assetId] : [from.assetId, xor, to.assetId]
        return SwapValues(amount: String(quoted), route: route)
    }

    func loadBalance(asset: AssetInfo) {}
    func unsubscribePoolXYK() {}
    func unsubscribePoolTBC() {}
    func subscribePoolXYK(assetId1: String, assetId2: String) {}
    func subscribePoolTBC(assetId: String) {}
    func setup() {}
    func stop() {}
}

// MARK: - Screens the swap screen opens

/// The production token picker, slippage and market screens, opened as the app opens them. The review screen
/// is the production one too, on the fixture's wallet service, so nothing it could send leaves the test.
final class SwapFixtureRoutes: @MainActor LiquidityWireframeProtocol {
    private let real = LiquidityWireframe()
    private let wallet: SwapFixtureWalletService
    private let assets: SwapFixtureAssets
    var reviewInteractor: SwapFixtureInteractor?
    private(set) var review: ConfirmSwapViewModel?
    private(set) var reviewRequests = 0
    private(set) var alerts: [(message: String?, title: String?)] = []

    init(wallet: SwapFixtureWalletService, assets: SwapFixtureAssets) {
        self.wallet = wallet
        self.assets = assets
    }

    func present(message: String?, title: String?, closeAction: String?, from view: ControllerBackedProtocol?) {
        alerts.append((message, title))
    }

    @MainActor
    func showChoiсeBaseAsset(on controller: UIViewController?, assetManager: AssetManagerProtocol,
                             fiatService: FiatServiceProtocol, assetViewModelFactory: AssetViewModelFactory,
                             assetsProvider: AssetProviderProtocol?, assetIds: [String],
                             marketCapService: MarketCapServiceProtocol, completion: @escaping (String) -> Void) {
        real.showChoiсeBaseAsset(on: controller, assetManager: assetManager, fiatService: fiatService,
                                 assetViewModelFactory: assetViewModelFactory, assetsProvider: assetsProvider,
                                 assetIds: assetIds, marketCapService: marketCapService, completion: completion)
    }

    func showSlippageTolerance(on controller: UINavigationController?, currentLocale: PolkaswapSlippage,
                               completion: @escaping (PolkaswapSlippage) -> Void) {
        real.showSlippageTolerance(on: controller, currentLocale: currentLocale, completion: completion)
    }

    func showChoiсeMarket(on controller: UINavigationController?, selectedMarket: LiquiditySourceType,
                          markets: [LiquiditySourceType], completion: @escaping (LiquiditySourceType) -> Void) {
        real.showChoiсeMarket(on: controller, selectedMarket: selectedMarket, markets: markets, completion: completion)
    }

    func showSupplyLiquidityConfirmation(on controller: UINavigationController?, baseAssetId: String,
                                         targetAssetId: String, fiatService: FiatServiceProtocol,
                                         poolsService: PoolsServiceInputProtocol, assetManager: AssetManagerProtocol,
                                         firstAssetAmount: Decimal, secondAssetAmount: Decimal,
                                         slippageTolerance: PolkaswapSlippage, details: [DetailViewModel],
                                         transactionType: TransactionType, fee: Decimal,
                                         operationFactory: WalletNetworkOperationFactoryProtocol,
                                         feeChangeHandler: @escaping () -> Void) {}

    func showRemoveLiquidityConfirmation(on controller: UINavigationController?, poolInfo: PoolInfo,
                                         poolsService: PoolsServiceInputProtocol, assetManager: AssetManagerProtocol,
                                         firstAssetAmount: Decimal, secondAssetAmount: Decimal,
                                         slippageTolerance: PolkaswapSlippage, details: [DetailViewModel], fee: Decimal,
                                         operationFactory: WalletNetworkOperationFactoryProtocol,
                                         feeChangeHandler: @escaping () -> Void, completionHandler: (() -> Void)?) {}

    func showSwapConfirmation(on controller: UINavigationController?, baseAssetId: String, targetAssetId: String,
                              assetManager: AssetManagerProtocol, eventCenter: EventCenterProtocol,
                              firstAssetAmount: Decimal, secondAssetAmount: Decimal,
                              slippageTolerance: PolkaswapSlippage, market: LiquiditySourceType,
                              details: [DetailViewModel], amounts: SwapQuoteAmounts, fee: Decimal,
                              swapVariant: SwapVariant, networkFacade: WalletNetworkOperationFactoryProtocol?,
                              minMaxValue: Decimal, dexId: UInt32, quoteParams: PolkaswapMainInteractorQuoteParams,
                              assetsProvider: AssetProviderProtocol?, fiatData: [PIExactFiatData],
                              polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol?) {
        reviewRequests += 1
        let interactor = reviewInteractor ?? SwapFixtureInteractor(assets: assets)
        let viewModel = ConfirmSwapViewModel(wireframe: ConfirmWireframe(), firstAssetId: baseAssetId,
                                             secondAssetId: targetAssetId, assetManager: assetManager,
                                             eventCenter: eventCenter, firstAssetAmount: firstAssetAmount,
                                             secondAssetAmount: secondAssetAmount, slippageTolerance: slippageTolerance,
                                             details: details, market: market, amounts: amounts, walletService: wallet,
                                             fee: fee, swapVariant: swapVariant, minMaxValue: minMaxValue, dexId: dexId,
                                             interactor: interactor, quoteParams: quoteParams,
                                             assetsProvider: assetsProvider, fiatData: fiatData)
        interactor.presenter = viewModel
        let view = ConfirmViewController(viewModel: viewModel)
        viewModel.view = view
        review = viewModel
        controller?.pushViewController(view, animated: false)
    }
}

// MARK: - A wallet service that sends nothing

private final class SwapFixtureCall: CancellableCall {
    func cancel() {}
}

/// Nothing is signed or sent in these tests. A request to do so is recorded and fails the test that made it.
final class SwapFixtureWalletService: WalletServiceProtocol {
    private(set) var transfers: [TransferInfo] = []
    private(set) var submissions = 0
    private enum Refusal: Error { case fixtureSendsNothing }

    func fetchBalance(for assets: [String], runCompletionIn queue: DispatchQueue,
                      completionBlock: @escaping BalanceCompletionBlock) -> CancellableCall { SwapFixtureCall() }
    func fetchTransactionHistory(for filter: WalletHistoryRequest, pagination: Pagination,
                                 runCompletionIn queue: DispatchQueue,
                                 completionBlock: @escaping TransactionHistoryBlock) -> CancellableCall { SwapFixtureCall() }
    func fetchTransferMetadata(for info: TransferMetadataInfo, runCompletionIn queue: DispatchQueue,
                               completionBlock: @escaping TransferMetadataCompletionBlock) -> CancellableCall { SwapFixtureCall() }
    func transfer(info: TransferInfo, runCompletionIn queue: DispatchQueue,
                  completionBlock: @escaping DataResultCompletionBlock) -> CancellableCall {
        transfers.append(info)
        XCTFail("The swap fixture was asked to send a transfer")
        return SwapFixtureCall()
    }
    func prepareTransferSubmission(for info: TransferInfo,
                                   preSigningValidation: @escaping () throws -> Void) async throws -> PreparedSora2TransferSubmission {
        transfers.append(info)
        XCTFail("The swap fixture was asked to sign")
        throw Refusal.fixtureSendsNothing
    }
    func submitPreparedTransfer(_ submission: PreparedSora2TransferSubmission, info: TransferInfo,
                                preTransportValidation: @escaping () throws -> Void) async throws -> Data {
        submissions += 1
        XCTFail("The swap fixture was asked to submit")
        throw Refusal.fixtureSendsNothing
    }
    func search(for searchString: String, runCompletionIn queue: DispatchQueue,
                completionBlock: @escaping SearchCompletionBlock) -> CancellableCall { SwapFixtureCall() }
    func fetchContacts(runCompletionIn queue: DispatchQueue,
                       completionBlock: @escaping SearchCompletionBlock) -> CancellableCall { SwapFixtureCall() }
    func fetchWithdrawalMetadata(for info: WithdrawMetadataInfo, runCompletionIn queue: DispatchQueue,
                                 completionBlock: @escaping WithdrawalMetadataCompletionBlock) -> CancellableCall { SwapFixtureCall() }
    func withdraw(info: WithdrawInfo, runCompletionIn queue: DispatchQueue,
                  completionBlock: @escaping DataResultCompletionBlock) -> CancellableCall {
        XCTFail("The swap fixture was asked to withdraw")
        return SwapFixtureCall()
    }
}

// MARK: - Finding and working the controls on screen

@MainActor
enum SwapScreenProbe {
    static func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    /// The view controller on top of whatever `root` presents.
    static func top(of root: UIViewController) -> UIViewController {
        var top = root
        while let next = top.presentedViewController { top = next }
        return top
    }

    static func controller<T: UIViewController>(_ type: T.Type, in root: UIViewController?) -> T? {
        guard let root else { return nil }
        if let found = root as? T { return found }
        for child in root.children {
            if let found = controller(type, in: child) { return found }
        }
        return controller(type, in: root.presentedViewController)
    }

    /// Taps the row of the token picker on top that shows `symbol`, as a finger on the row does.
    static func pick(_ symbol: String, in root: UIViewController) -> Bool {
        guard let picker = controller(ProductListViewController.self, in: top(of: root)),
              let table = all(UITableView.self, in: picker.view).first else { return false }
        table.layoutIfNeeded()
        for section in 0..<table.numberOfSections {
            for row in 0..<table.numberOfRows(inSection: section) {
                let path = IndexPath(row: row, section: section)
                table.scrollToRow(at: path, at: .middle, animated: false)
                table.layoutIfNeeded()
                guard let cell = table.cellForRow(at: path),
                      all(UILabel.self, in: cell).contains(where: { $0.text == symbol }) else { continue }
                table.delegate?.tableView?(table, didSelectRowAt: path)
                return true
            }
        }
        return false
    }

    /// A control's actions for an event, as a finger would set them off. With no app (the direct runner),
    /// `sendActions` sends nothing, since UIKit routes it through the application: the actions are called here.
    static func fire(_ control: UIControl, _ event: UIControl.Event) {
        let hasApp = (UIApplication.self as AnyObject).perform(NSSelectorFromString("sharedApplication")) != nil
        guard !hasApp else {
            control.sendActions(for: event)
            return
        }
        for target in control.allTargets {
            for action in control.actions(forTarget: target, forControlEvent: event) ?? [] {
                _ = (target as AnyObject).perform(NSSelectorFromString(action), with: control)
            }
        }
    }

    /// Types into an amount field the way the keyboard does: the field's text changes and it says so.
    static func type(_ text: String, into field: UITextField) {
        // Off screen (no window, as in the direct runner) there is no keyboard to bring up.
        if field.window != nil, !field.isFirstResponder { field.becomeFirstResponder() }
        fire(field, .editingDidBegin)
        field.text = (field.text ?? "") + text
        fire(field, .editingChanged)
    }

    static func backspace(_ count: Int = 1, in field: UITextField) {
        for _ in 0..<count where !(field.text ?? "").isEmpty {
            field.text = String((field.text ?? "").dropLast())
            fire(field, .editingChanged)
        }
    }

    static func clear(_ field: UITextField) {
        field.text = ""
        fire(field, .editingChanged)
    }
}
