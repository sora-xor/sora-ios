// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraFoundation
@testable import SoraPassport
import SoraUIKit
import UIKit
import XCTest

// Shared with the ordinary tab-bar behavior tests in WalletUXTests.
final class PortfolioCaptureTabPresenter: MainTabBarPresenterProtocol {
    func setup() {}
}

// This fixture-driven suite runs with the Debug unit-test host.
// Ordinary Release hosts exclude the sample helpers it exercises.
#if DEBUG
/// Opt-in native screenshots of the portfolio (`SORA_CAPTURE_PORTFOLIO=1`). Production cells,
/// sheets, screens and the real tab bar render the debug sample portfolio; a file handshake lets
/// `xcrun simctl io screenshot` capture each settled screen (the driver writes `capture-ack.txt`).
@MainActor
final class PortfolioCaptureTests: XCTestCase {
    private var output: URL!
    private var window: UIWindow?
    private var shots: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        guard ProcessInfo.processInfo.environment["SORA_CAPTURE_PORTFOLIO"] == "1" else {
            throw XCTSkip("Opt-in portfolio screenshots")
        }
        output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PortfolioCapture", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    func testCapturePortfolioScreens() async throws {
        let previousTheme = SoramitsuUI.shared.themeMode
        let previousLanguage = LocalizationManager.shared.selectedLocalization
        let previousWindow = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        defer {
            PortfolioDebugOptions.sampleOverride = nil
            PortfolioDebugOptions.tiltOverride = nil
            SoramitsuUI.shared.themeMode = previousTheme
            LocalizationManager.shared.selectedLocalization = previousLanguage
            window?.isHidden = true
            window?.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        LocalizationManager.shared.selectedLocalization = "en"
        PortfolioFormat.locale = Locale(identifier: "en_US")
        let defaults = UserDefaults(suiteName: "portfolio.capture")!
        defaults.removePersistentDomain(forName: "portfolio.capture")

        let themes = ProcessInfo.processInfo.environment["SORA_CAPTURE_THEMES"]?.split(separator: ",").map(String.init)
            ?? ["dark", "light"]
        for themeName in themes {
            // The same number for a screen in both themes: 01-…-dark and 01-…-light.
            var index = 1
            let dark = themeName == "dark"
            SoramitsuUI.shared.themeMode = .manual(dark ? .dark : .light)
            AppearanceFactory.applyGlobalAppearance()
            let suffix = dark ? "dark" : "light"
            func name(_ base: String) -> String {
                defer { index += 1 }
                return String(format: "%02d-%@-%@", index, base, suffix)
            }

            // Hero and list, Tokens lens.
            var host = try await makeHost(variant: .full, defaults: defaults, dark: dark)
            try await capture(name("portfolio-tokens"), delay: 1.6)
            // A token and a network chosen on the ring chart.
            host.home.viewModel.tapGroup(PortfolioSampleData.val.id)
            try await capture(name("rings-token-chosen"))
            host.home.viewModel.tapGroup(PortfolioNetwork.minamoto.rawValue)
            try await capture(name("rings-network-chosen"))
            host.home.viewModel.tapGroup(PortfolioNetwork.minamoto.rawValue)
            try await settle()
            // An expanded token row (XOR lives on three networks in three wallets).
            host.home.viewModel.toggleRow(PortfolioSampleData.xor.id)
            try await settle()
            host.scrollList()
            try await capture(name("token-expanded"))
            host.home.viewModel.toggleRow(PortfolioSampleData.xor.id)
            host.scrollToTop()
            // Networks and Wallets lenses.
            host.home.viewModel.selectLens(.networks)
            host.home.viewModel.toggleRow(PortfolioNetwork.sora2.rawValue)
            try await settle()
            host.scrollList()
            try await capture(name("networks-lens"))
            host.scrollToTop()
            host.home.viewModel.selectLens(.wallets)
            // The first row, so its "Open Savings alone" link is on screen.
            host.home.viewModel.toggleRow(PortfolioSampleData.savingsId)
            try await settle()
            host.scrollList()
            try await capture(name("wallets-lens"))
            host.scrollToTop()
            host.home.viewModel.selectLens(.tokens)
            try await settle()
            // XOR on other networks, under the portfolio list.
            host.homeController.scroll(toShow: host.home.otherNetworksItem)
            try await capture(name("other-networks"))
            host.scrollToTop()
            // Wallets sheet.
            host.coordinator.showWallets()
            try await capture(name("wallets-sheet"), delay: 1.0)
            await host.dismissPresented()
            // Where it lives for XOR (the selected wallet's SORA2 holding).
            let xorMain = "\(PortfolioSampleData.mainId)|sora2|\(PortfolioSampleData.xor.id)"
            host.coordinator.showDetail(tokenId: PortfolioSampleData.xor.id, holdingId: xorMain)
            try await capture(name("where-it-lives-xor"), delay: 1.2)
            // The selected holding's panel: breakdown, route card, actions and the Polkaswap card.
            host.scrollDetail(to: 470)
            try await capture(name("where-it-lives-xor-panel"))
            host.scrollDetail(to: .greatestFiniteMagnitude)
            try await capture(name("where-it-lives-xor-polkaswap"))
            host.popToRoot()
            try await settle()
            // The orbit with an injected deflection (screenshots only).
            PortfolioDebugOptions.tiltOverride = (0.9, -0.5)
            host.coordinator.showDetail(tokenId: PortfolioSampleData.xor.id, holdingId: xorMain)
            try await capture(name("parallax-orbit-moved"), delay: 1.2)
            PortfolioDebugOptions.tiltOverride = nil
            host.popToRoot()
            try await settle()
            // Move and Swap sheets.
            host.coordinator.showMove(holdingId: xorMain)
            try await capture(name("move-sheet"), delay: 1.0)
            await host.dismissPresented()
            host.coordinator.showSwap(holdingId: xorMain)
            try await capture(name("swap-sheet"), delay: 1.0)
            await host.dismissPresented()
            // The Polkaswap swap screen after the hand-off (XOR to VAL, both prefilled).
            host.coordinator.perform(.swap(from: PortfolioSampleData.xor.id, to: PortfolioSampleData.val.id),
                                     walletId: PortfolioSampleData.mainId, confirmed: true)
            try await capture(name("swap-handoff"), delay: 1.4)
            await host.dismissPresented()
            // The parallax moved state (an injected deflection; screenshots only).
            PortfolioDebugOptions.tiltOverride = (0.9, -0.5)
            host = try await makeHost(variant: .full, defaults: defaults, dark: dark)
            try await capture(name("parallax-moved"))
            PortfolioDebugOptions.tiltOverride = nil
            // Empty wallet.
            host = try await makeHost(variant: .empty, defaults: defaults, dark: dark)
            try await capture(name("empty"))
            // The first read still running: no empty state and no OFFLINE yet.
            host = try await makeHost(variant: .loading, defaults: defaults, dark: dark)
            try await capture(name("first-read"))
            // Freshness: one wallet's SORA2 read failed (PARTIAL, and the chip's sheet), then nothing read.
            host = try await makeHost(variant: .partial, defaults: defaults, dark: dark)
            try await capture(name("freshness-partial"))
            host.coordinator.showFreshness(host.home.viewModel.snapshot.wallets.flatMap(\.freshness.unreachable))
            try await capture(name("freshness-partial-sheet"), delay: 1.0)
            await host.dismissPresented()
            host = try await makeHost(variant: .offline, defaults: defaults, dark: dark)
            try await capture(name("freshness-offline"))
            // Accessibility text size: the legend stacks and the quick actions take two rows.
            host = try await makeHost(variant: .full, defaults: defaults, dark: dark,
                                      contentSize: .accessibilityExtraLarge)
            try await capture(name("large-text"))
            _ = host
        }

        let receipt: [String: Any] = [
            "screenshots": shots,
            "data": "PortfolioSampleData (debug-only sample: invented wallets, amounts and prices)",
            "host": "The app on its simulator (unit-test host): MainTabBarViewController with the production "
                + "portfolio cells, sheets and Where it lives; the Polkaswap screen is the production "
                + "PolkaswapViewController with a capture presentation (no chain connection or account here)",
            "secretsIncluded": false
        ]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("capture-receipt.json"))
    }

    // MARK: Host

    private func makeHost(variant: PortfolioSampleData.Variant, defaults: UserDefaults, dark: Bool,
                          contentSize: UIContentSizeCategory? = nil) async throws -> PortfolioCaptureHost {
        window?.isHidden = true
        window?.rootViewController = nil
        let window = Self.makeWindow()
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        if let contentSize, #available(iOS 17.0, *) {
            window.traitOverrides.preferredContentSizeCategory = contentSize
        }
        let host = PortfolioCaptureHost(variant: variant, defaults: defaults)
        window.rootViewController = host.tabBar
        window.makeKeyAndVisible()
        self.window = window
        host.tabBar.loadViewIfNeeded()
        try await settle(1.0)
        return host
    }

    private static func makeWindow() -> UIWindow {
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let window = UIWindow(windowScene: scene)
            window.frame = scene.coordinateSpace.bounds
            return window
        }
        return UIWindow(frame: UIScreen.main.bounds)
    }

    private func settle(_ seconds: Double = 0.6) async throws {
        window?.layoutIfNeeded()
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        window?.layoutIfNeeded()
    }

    /// Waits for the screen to settle, then asks the driver for a simulator screenshot.
    private func capture(_ name: String, delay: Double = 0.8) async throws {
        try await settle(delay)
        shots.append(name)
        let acknowledgement = output.appendingPathComponent("capture-ack.txt")
        try? FileManager.default.removeItem(at: acknowledgement)
        try Data(name.utf8).write(to: output.appendingPathComponent("capture-request.txt"), options: .atomic)
        guard ProcessInfo.processInfo.environment["SORA_CAPTURE_NATIVE"] == "1" else { return }
        for _ in 0..<200 {
            if (try? String(contentsOf: acknowledgement, encoding: .utf8)) == name { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("The simulator capture did not acknowledge \(name)")
    }
}

/// The Wallet tab as the app builds it, around the production portfolio home.
@MainActor
final class PortfolioCaptureHost {
    let tabBar = MainTabBarViewController()
    let home: PortfolioHome
    let homeController: PortfolioCaptureHomeController
    let router = PortfolioCaptureRouter()
    var coordinator: PortfolioCoordinator { home.coordinator! }

    private let presenterStub = PortfolioCaptureTabPresenter()

    init(variant: PortfolioSampleData.Variant, defaults: UserDefaults) {
        home = PortfolioHome(dataSource: PortfolioSampleDataSource(variant: variant),
                             preferences: PortfolioPreferences(defaults: defaults))
        homeController = PortfolioCaptureHomeController(home: home, variant: variant)
        tabBar.presenter = presenterStub
        let wallet = SoraNavigationController(rootViewController: homeController)
        wallet.navigationBar.isHidden = true
        wallet.tabBarItem = UITabBarItem(title: R.string.localizable.walletTitle(preferredLanguages: ["en"]),
                                         image: R.image.tabBar.wallet(), selectedImage: nil)
        func placeholder(_ title: String, _ image: UIImage?) -> UIViewController {
            let controller = UIViewController()
            controller.view.backgroundColor = .clear
            controller.tabBarItem = UITabBarItem(title: title, image: image, selectedImage: nil)
            return controller
        }
        let swap = UIViewController()
        swap.tabBarItem.isEnabled = false
        tabBar.viewControllers = [
            wallet,
            placeholder(R.string.localizable.commonExplore(preferredLanguages: ["en"]), R.image.wallet.globe()),
            swap,
            placeholder(R.string.localizable.commonActivity(preferredLanguages: ["en"]), R.image.wallet.activity()),
            placeholder(R.string.localizable.commonMore(preferredLanguages: ["en"]), R.image.wallet.more())
        ]
        home.attach(host: homeController, router: router, switcher: PortfolioCaptureSwitcher())
        router.host = homeController
    }

    /// Shows the legend chips, the lens control and the first rows.
    func scrollList() {
        homeController.scroll(to: 330)
    }

    func scrollDetail(to offset: CGFloat) {
        guard let detail = homeController.navigationController?.topViewController as? PortfolioDetailViewController,
              let scrollView = detail.view.subviews.compactMap({ $0 as? UIScrollView }).first else { return }
        scrollView.layoutIfNeeded()
        let bottom = scrollView.contentSize.height + scrollView.adjustedContentInset.bottom - scrollView.bounds.height
        scrollView.setContentOffset(CGPoint(x: 0, y: max(0, min(offset, bottom))), animated: false)
        scrollView.layoutIfNeeded()
    }

    func scrollToTop() {
        homeController.scroll(to: 0)
    }

    func popToRoot() {
        homeController.navigationController?.popToRootViewController(animated: false)
    }

    func dismissPresented() async {
        guard let presented = homeController.navigationController?.presentedViewController ??
            homeController.presentedViewController else { return }
        await withCheckedContinuation { continuation in
            presented.dismiss(animated: false) { continuation.resume() }
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
    }
}

/// Mirrors `RedesignWalletViewController` for the portfolio: a clear table over the aurora, pinned
/// to the top so the sky runs under the status bar, with two of the home's secondary cards below.
/// Like the home it is `HiddableBarWhenPushed`: `SoraNavigationController` shows its bar over any other screen.
@MainActor
final class PortfolioCaptureHomeController: SoramitsuViewController, HiddableBarWhenPushed {
    let home: PortfolioHome
    private let tableView = SoramitsuTableView()
    private var binding: PortfolioTableBinding?

    private let variant: PortfolioSampleData.Variant
    private let estimatedRowHeight: CGFloat

    init(home: PortfolioHome, variant: PortfolioSampleData.Variant,
         estimatedRowHeight: CGFloat = UITableView.automaticDimension) {
        self.home = home
        self.variant = variant
        self.estimatedRowHeight = estimatedRowHeight
        super.init()
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        tableView.sora.backgroundColor = .custom(uiColor: .clear)
        tableView.sora.estimatedRowHeight = estimatedRowHeight
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 65, right: 0)
        tableView.sectionHeaderTopPadding = 0
        tableView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: 40)
        ])
        binding = PortfolioTableBinding(home: home, tableView: tableView, host: self)
        let friends = FriendsItem()
        let edit = EditViewItem()
        home.otherNetworksItem.rows = Self.networkRows(variant: variant)
        tableView.sora.sections = [SoramitsuTableViewSection(rows: home.items + [friends, edit])]
    }

    /// The selected wallet's XOR rows on SORA Nexus and Taira.
    private static func networkRows(variant: PortfolioSampleData.Variant) -> [NetworkAssetRow] {
        let snapshot = PortfolioSampleData.snapshot(variant, icon: PortfolioSampleDataSource.icon)
        let directory = snapshot.directory
        let main = snapshot.mainNetwork.networkId
        let icon = RemoteSerializer.shared.image(with: PortfolioSampleDataSource.icon(PortfolioSampleData.xor.id) ?? "")
        return [PortfolioNetwork.minamoto, .taira].compactMap { network in
            guard let address = snapshot.selectedWallet?.addresses[network] else { return nil }
            let amount = snapshot.holdings.first {
                $0.walletId == PortfolioSampleData.mainId && $0.network == network
            }?.amount ?? 0
            let account = NetworkAccount(walletId: PortfolioSampleData.mainId, networkId: network.networkId,
                                         derivationVersion: 1, publicKey: Data(repeating: 0x11, count: 32),
                                         address: address)
            return NetworkAssetRow(account: account,
                                   title: directory.rowLabel(for: network.networkId, main: main).map { "XOR · \($0)" } ?? "XOR",
                                   // While the first read runs there is no amount yet.
                                   amount: variant == .loading ? "" : PortfolioFormat.amount(amount, symbol: "XOR"),
                                   tag: directory.tag(for: network.networkId, main: main),
                                   icon: icon)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(true, animated: false)
        binding?.safeAreaDidChange()
        home.viewWillAppear()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        binding?.safeAreaDidChange()
        home.viewDidAppear()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        binding?.safeAreaDidChange()
    }

    func scroll(to offset: CGFloat) {
        tableView.setContentOffset(CGPoint(x: 0, y: offset), animated: false)
        tableView.layoutIfNeeded()
    }

    /// Scrolls the card that shows `item` to the middle of the screen.
    func scroll(toShow item: SoramitsuTableViewItemProtocol) {
        tableView.layoutIfNeeded()
        guard let row = tableView.sora.sections.first?.rows.firstIndex(where: { ($0 as AnyObject) === (item as AnyObject) })
        else { return }
        tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: .middle, animated: false)
        tableView.layoutIfNeeded()
    }
}

/// Records hand-offs. Swap opens the production swap screen in the container `SwapViewFactory`
/// builds, with a capture presentation: the test host has no chain connection and no account, which
/// the factory's live view model needs. The app's own hand-off goes through `SwapViewFactory`.
@MainActor
final class PortfolioCaptureRouter: PortfolioHandoffRouting {
    weak var host: UIViewController?
    private(set) var handoffs: [String] = []

    func showSend(from controller: UIViewController) {
        handoffs.append("send")
    }

    func showSora2Send(from controller: UIViewController, assetId: String?, recipient: String?,
                       amount: PortfolioAmountChoice?) {
        handoffs.append("sora2-send")
    }

    func showReceive(from controller: UIViewController) {
        handoffs.append("receive")
    }

    func showSora2Receive(from controller: UIViewController) {
        handoffs.append("sora2-receive")
    }

    func showSwap(from controller: UIViewController, fromAssetId: String, toAssetId: String) {
        handoffs.append("swap")
        let presentation = PortfolioCaptureSwapPresentation(fromAssetId: fromAssetId, toAssetId: toAssetId,
                                                            walletId: PortfolioSampleData.mainId)
        let swap = PolkaswapViewController(viewModel: presentation)
        presentation.view = swap
        let containerView = BlurViewController()
        let navigationController = UINavigationController(rootViewController: swap)
        navigationController.navigationBar.backgroundColor = .clear
        navigationController.addCustomTransitioning()
        containerView.add(navigationController)
        controller.present(containerView, animated: false)
    }

    func showBridge(from controller: UIViewController) -> Bool {
        handoffs.append("bridge")
        return true
    }

    func showNetwork(_ network: PortfolioNetwork, send: Bool, from controller: UIViewController) -> Bool {
        handoffs.append("network")
        return true
    }

    func showManageAssets(from controller: UIViewController) { handoffs.append("manage-assets") }

    func showManageWallets(from controller: UIViewController) {
        handoffs.append("manage")
    }
}

@MainActor
final class PortfolioCaptureSwitcher: PortfolioAccountSwitching {
    var selectedWalletId: String? { PortfolioSampleData.mainId }
    func switchTo(walletId: String, completion: @escaping (Bool) -> Void) { completion(false) }
}

/// The swap screen as `SwapViewModel` first draws it after a hand-off: both tokens prefilled, the
/// wallet's balances (here the sample's), no amount yet, Review disabled. Screenshots only.
final class PortfolioCaptureSwapPresentation: LiquidityViewModelProtocol {
    weak var view: PolkaswapViewController?
    var title: String? { nil }
    var imageName: String? { "Wallet/polkaswapLogo" }
    var firstFieldEmptyStateFullFiatText: String? { R.string.localizable.swapWantFrom(preferredLanguages: ["en"]) }
    var secondFieldEmptyStateFullFiatText: String? { R.string.localizable.swapWantTo(preferredLanguages: ["en"]) }
    var isSwap: Bool { true }
    var actionButtonImage: UIImage? { R.image.wallet.swapButton() }
    var inputedFirstAmount: Decimal = 0
    var inputedSecondAmount: Decimal = 0
    var middleButtonActionHandler: (() -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var focusedField: FocusedField = .one

    private let fromAssetId: String
    private let toAssetId: String
    private let snapshot: PortfolioSnapshot
    private let walletId: String

    init(fromAssetId: String, toAssetId: String, walletId: String) {
        self.fromAssetId = fromAssetId
        self.toAssetId = toAssetId
        self.walletId = walletId
        snapshot = PortfolioSampleData.snapshot(icon: PortfolioSampleDataSource.icon)
    }

    func viewDidLoad() {
        for (index, assetId) in [fromAssetId, toAssetId].enumerated() {
            let holding = snapshot.holdings.first {
                $0.walletId == walletId && $0.network == .sora2 && $0.token.id == assetId
            }
            let token = holding?.token ?? snapshot.holdings.first { $0.token.id == assetId }?.token
            let image = RemoteSerializer.shared.image(with: token?.icon ?? "")
            let balance = holding?.transferable ?? 0
            var text = NumberFormatter.polkaswapBalance.stringFromDecimal(balance) ?? ""
            if let price = token?.priceUSD {
                text += " ($" + (NumberFormatter.fiat.stringFromDecimal(balance * price) ?? "") + ")"
            }
            if index == 0 {
                view?.updateFirstAsset(symbol: token?.symbol ?? "", image: image)
                view?.updateFirstAsset(balance: text)
            } else {
                view?.updateSecondAsset(symbol: token?.symbol ?? "", image: image)
                view?.updateSecondAsset(balance: text)
            }
        }
        view?.update(slippageTolerance: PolkaswapSlippage.defaultValue.displayValue)
        view?.updateMiddleButton(isEnabled: true)
        view?.setupButton(isEnabled: false)
    }

    func choiсeBaseAssetButtonTapped() {}
    func choiсeTargetAssetButtonTapped() {}
    func changeSlippageTolerance() {}
    func reviewButtonTapped() {}
    func recalculate(field: FocusedField) {}
    func didSelect(variant: Decimal) {}
}

@MainActor
final class TokenIconDecoderTests: XCTestCase {
    private let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0,0,24,24"><rect id="base64" width="24" height="24" fill="red"/></svg>"#

    func testEncodingMarkerIsReadOnlyFromTheDataURLHeader() {
        let bytes = Data(svg.utf8)
        XCTAssertEqual(TokenIconDecoder.data(from: svg), bytes)
        XCTAssertEqual(TokenIconDecoder.data(from: "data:image/svg+xml," + svg), bytes)
        XCTAssertEqual(TokenIconDecoder.data(from: "data:image/svg+xml;charset=utf8,%3Csvg%2F%3E"), Data("<svg/>".utf8))
        XCTAssertEqual(TokenIconDecoder.data(from: "data:image/svg+xml;BASE64," + bytes.base64EncodedString()), bytes)
        XCTAssertNil(TokenIconDecoder.data(from: "data:image/png;base64,***"))
        XCTAssertNil(TokenIconDecoder.data(from: "data:image/png;base64,"))
    }

    func testRemoteAndPortfolioIconsRenderOnFirstUse() throws {
        let source = "data:image/svg+xml," + svg
        let remote = try XCTUnwrap(RemoteSerializer.shared.image(with: source))
        XCTAssertGreaterThan(remote.size.width, 0)
        let portfolio = try XCTUnwrap(PortfolioIconCache.image(for: source, size: 32))
        XCTAssertEqual(portfolio.size, CGSize(width: 32, height: 32))
    }

    func testBase64BitmapStillRendersInBothViews() throws {
        let size = CGSize(width: 16, height: 16)
        let bytes = UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor.blue.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let source = "data:image/png;base64," + bytes.base64EncodedString()
        XCTAssertEqual(TokenIconDecoder.data(from: source), bytes)
        XCTAssertNotNil(RemoteSerializer.shared.image(with: source))
        XCTAssertEqual(PortfolioIconCache.image(for: source, size: 16)?.size, size)
    }

    /// RMRK's logo is a picture inside an SVG pattern, which SVGKit paints black.
    func testAPictureInsideAnSVGPatternIsTheLogo() throws {
        let size = CGSize(width: 16, height: 16)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let picture = UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.green.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        func pattern(_ extra: String) -> Data {
            Data("""
            <svg width='48' height='48' viewBox='0 0 48 48' xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink'>\
            <rect width='48' height='48' fill='url(#a)'/>\(extra)<defs><pattern id='a' width='1' height='1'><use xlink:href='#b'/></pattern>\
            <image id='b' width='16' height='16' xlink:href='data:image/png;base64,\(picture.base64EncodedString())'/></defs></svg>
            """.utf8)
        }
        XCTAssertEqual(TokenIconDecoder.onlyPicture(in: pattern("")), picture)
        XCTAssertNil(TokenIconDecoder.onlyPicture(in: pattern("<path d='M0,0h9v9z'/>")), "The picture is only a part of this logo")
        XCTAssertNil(TokenIconDecoder.onlyPicture(in: Data(svg.utf8)))
        XCTAssertNil(TokenIconDecoder.onlyPicture(in: picture))

        // Of the wallet's own list only RMRK is drawn this way; every other logo goes on as before.
        let list = try JSONDecoder().decode([Whitelist].self, from: Data(contentsOf: XCTUnwrap(R.file.whitelistJson())))
        let pictures = list.filter { TokenIconDecoder.data(from: $0.icon).flatMap(TokenIconDecoder.onlyPicture) != nil }
        XCTAssertEqual(pictures.map(\.symbol), ["RMRK"])
        let icon = try XCTUnwrap(pictures.first?.icon)
        let logo = try XCTUnwrap(TokenIconDecoder.data(from: icon).flatMap(TokenIconDecoder.onlyPicture))
        let drawn = try XCTUnwrap(PortfolioIconCache.image(for: icon, size: 40))
        let wanted = try XCTUnwrap(PortfolioIconCache.image(for: "data:image/png;base64," + logo.base64EncodedString(), size: 40))
        XCTAssertEqual(drawn.pngData(), wanted.pngData(), "The coin shows the picture itself, not a black disc")
        XCTAssertEqual(RemoteSerializer.shared.image(with: icon)?.pngData(), UIImage(data: logo)?.pngData())
    }
}

/// Regular functional tests of the production UIKit portfolio. These use only invented local
/// balances and exercise rendered controls; no screenshot driver or live wallet is required.
@MainActor
final class PortfolioScreenBehaviorTests: XCTestCase {
    private var window: UIWindow!
    private var previousWindow: UIWindow?
    private var cleanupGlobals: (() -> Void)?
    private var host: PortfolioCaptureHost?
    private var defaults: UserDefaults!
    private var defaultsName = ""

    override func setUp() async throws {
        try await super.setUp()
        let theme = SoramitsuUI.shared.themeMode
        let language = LocalizationManager.shared.selectedLocalization
        let locale = PortfolioFormat.locale
        let animations = UIView.areAnimationsEnabled
        cleanupGlobals = {
            SoramitsuUI.shared.themeMode = theme
            LocalizationManager.shared.selectedLocalization = language
            PortfolioFormat.locale = locale
            UIView.setAnimationsEnabled(animations)
        }
        LocalizationManager.shared.selectedLocalization = "en"
        PortfolioFormat.locale = Locale(identifier: "en_US")
        SoramitsuUI.shared.themeMode = .manual(.dark)
        UIView.setAnimationsEnabled(false)
        defaultsName = "portfolio.functional.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsName)!
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        previousWindow = scene?.windows.first { $0.isKeyWindow }
        window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: UIScreen.main.bounds)
        window.frame = scene?.coordinateSpace.bounds ?? UIScreen.main.bounds
    }

    override func tearDown() async throws {
        host?.home.viewDidDisappear()
        await host?.dismissPresented()
        host = nil
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        previousWindow?.makeKeyAndVisible()
        defaults?.removePersistentDomain(forName: defaultsName)
        defaults = nil
        cleanupGlobals?()
        cleanupGlobals = nil
        try await super.tearDown()
    }

    private func show(_ variant: PortfolioSampleData.Variant = .full,
                      dark: Bool = true, largeText: Bool = false) async -> PortfolioCaptureHost {
        host?.home.viewDidDisappear()
        let next = PortfolioCaptureHost(variant: variant, defaults: defaults)
        host = next
        SoramitsuUI.shared.themeMode = .manual(dark ? .dark : .light)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        if #available(iOS 17.0, *) {
            window.traitOverrides.preferredContentSizeCategory = largeText ? .accessibilityExtraLarge : .large
        }
        window.rootViewController = next.tabBar
        window.makeKeyAndVisible()
        next.tabBar.loadViewIfNeeded()
        next.homeController.loadViewIfNeeded()
        next.home.viewWillAppear()
        await settle()
        return next
    }

    private func settle() async {
        await Task.yield()
        window.layoutIfNeeded()
        // UIKit presentation completion callbacks are scheduled on a later main-loop turn even
        // when animations are disabled; keep this bounded and independent of remote data.
        try? await Task.sleep(nanoseconds: 50_000_000)
        window.layoutIfNeeded()
    }

    private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, in: $0) }
    }

    private func labels(in view: UIView) -> [String] {
        descendants(UILabel.self, in: view).compactMap { $0.text ?? $0.attributedText?.string }
    }

    private func presented<T: UIViewController>(_ type: T.Type, from host: PortfolioCaptureHost) throws -> T {
        try XCTUnwrap((host.homeController.navigationController?.presentedViewController ??
                      host.homeController.presentedViewController) as? T)
    }

    private func mount(_ controller: UIViewController) {
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
    }

    func testWalletHomeRendersAllLensesAndExpandedRowsInBothThemes() async throws {
        for dark in [true, false] {
            let host = await show(dark: dark)
            let model = host.home.viewModel
            XCTAssertEqual(model.state.scope, .allWallets)
            for lens in PortfolioLens.allCases {
                host.home.lensItem.onSelect?(lens)
                await settle()
                XCTAssertEqual(model.render?.list.lens, lens)
                let rows = try XCTUnwrap(model.render?.list.rows)
                XCTAssertFalse(rows.isEmpty)
                let row = try XCTUnwrap(rows.first { $0.isExpandable })
                host.home.listItem.onRow?(row)
                host.scrollList()
                await settle()
                XCTAssertTrue(model.state.expanded.contains(row.key))
                XCTAssertTrue(labels(in: host.homeController.view).contains(row.title))
                host.home.listItem.onRow?(row)
                XCTAssertFalse(model.state.expanded.contains(row.key))
            }
            XCTAssertEqual(host.tabBar.viewControllers?.count, 5)
            XCTAssertEqual(host.tabBar.selectedIndex, 0)
            XCTAssertFalse(host.tabBar.viewControllers?[2].tabBarItem.isEnabled ?? true)
        }
    }

    func testEmptyLoadingPartialAndOfflineStatesRenderTheirDistinctMessage() async throws {
        for variant in [PortfolioSampleData.Variant.empty, .loading, .partial, .offline] {
            let host = await show(variant)
            let render = try XCTUnwrap(host.home.viewModel.render)
            XCTAssertEqual(host.home.heroItem.model, render.hero)
            XCTAssertEqual(host.home.listItem.model, render.list)
            if variant == .empty || variant == .loading {
                XCTAssertTrue(render.list.rows.isEmpty)
            } else {
                XCTAssertFalse(render.list.rows.isEmpty)
            }
            XCTAssertFalse(labels(in: host.homeController.view).isEmpty)
            host.coordinator.showFreshness(variant == .partial ? [.sora2] : [])
            await settle()
            let sheet = try presented(PortfolioInfoSheet.self, from: host)
            XCTAssertEqual(sheet.paragraphs.count, 1)
            XCTAssertTrue(labels(in: sheet.view).contains(sheet.paragraphs[0]))
            await host.dismissPresented()
        }
    }

    func testWalletSheetSelectionChangesScopeAndRemovesWalletLens() async throws {
        let host = await show()
        host.home.viewModel.selectLens(.wallets)
        host.home.heroItem.onScope?()
        await settle()
        let sheet = try presented(PortfolioWalletsSheet.self, from: host)
        XCTAssertEqual(sheet.entries.count, 4)
        let rows = descendants(PortfolioOptionRow.self, in: sheet.view)
        XCTAssertEqual(rows.count, 4)
        XCTAssertTrue(rows[0].accessibilityTraits.contains(.selected))
        rows[2].sendActions(for: .touchUpInside)
        await settle()
        XCTAssertEqual(host.home.viewModel.state.scope, .wallet(PortfolioSampleData.savingsId))
        XCTAssertEqual(host.home.viewModel.state.lens, .tokens)
        XCTAssertFalse(host.home.lensItem.lenses.contains(.wallets))
        XCTAssertEqual(PortfolioPreferences(defaults: defaults).scope, .wallet(PortfolioSampleData.savingsId))
    }

    func testWalletSheetManageAssetsAndWalletsDispatchCorrectRoutes() async throws {
        let host = await show()
        for (title, expected) in [(PortfolioStrings.text("Manage wallets"), "manage"),
                                  (PortfolioStrings.text("Manage selected wallet's assets"), "manage-assets")] {
            host.coordinator.showWallets()
            await settle()
            let sheet = try presented(PortfolioWalletsSheet.self, from: host)
            let button = try XCTUnwrap(descendants(UIButton.self, in: sheet.view).first { $0.currentTitle == title || $0.configuration?.attributedTitle.map { String($0.characters) } == title })
            button.sendActions(for: .touchUpInside)
            await settle()
            XCTAssertEqual(host.router.handoffs.last, expected)
        }
        XCTAssertEqual(host.router.handoffs, ["manage", "manage-assets"])
    }

    func testCountingExplanationIncludesHiddenUnpricedAndTestnetExclusions() async throws {
        let host = await show()
        host.home.heroItem.onCaption?()
        await settle()
        let sheet = try presented(PortfolioInfoSheet.self, from: host)
        XCTAssertEqual(sheet.bullets.count, 3)
        for bullet in sheet.bullets {
            XCTAssertTrue(labels(in: sheet.view).contains("•  " + bullet))
        }
        XCTAssertTrue(sheet.bullets.contains { $0.contains("hidden") })
        XCTAssertTrue(sheet.bullets.contains { $0.contains("unpriced") })
        XCTAssertTrue(sheet.bullets.contains { $0.contains("testnet") })
    }

    func testDetailRendersEachHoldingAndSelectedActionsAtLargeTextSize() async throws {
        let host = await show(largeText: true)
        let holding = "\(PortfolioSampleData.mainId)|sora2|\(PortfolioSampleData.xor.id)"
        host.coordinator.showDetail(tokenId: PortfolioSampleData.xor.id, holdingId: holding)
        await settle()
        let detail = try XCTUnwrap(host.homeController.navigationController?.topViewController as? PortfolioDetailViewController)
        XCTAssertTrue(labels(in: detail.view).contains("XOR"))
        let rows = descendants(PortfolioDetailHoldingRow.self, in: detail.view)
        let expected = try XCTUnwrap(host.home.viewModel.detailModel(tokenId: PortfolioSampleData.xor.id, holdingId: holding))
        XCTAssertEqual(rows.count, expected.holdings.count)
        XCTAssertEqual(rows.filter { $0.accessibilityTraits.contains(.selected) }.count, 1)
        host.scrollDetail(to: .greatestFiniteMagnitude)
        XCTAssertNotNil(detail.navigationItem.title)
        for row in rows {
            row.sendActions(for: .touchUpInside)
            await settle()
            XCTAssertEqual(descendants(PortfolioDetailHoldingRow.self, in: detail.view)
                .filter { $0.accessibilityTraits.contains(.selected) }.count, 1)
            XCTAssertFalse(descendants(PortfolioPrimaryButton.self, in: detail.view).isEmpty)
        }
        host.popToRoot()
        await settle()
        XCTAssertTrue(host.homeController.navigationController?.topViewController === host.homeController)
    }

    func testSampleSendAndNetworkRoutesCannotReachWalletRouter() async throws {
        let host = await show()
        host.coordinator.perform(.send(assetId: PortfolioSampleData.xor.id, recipient: PortfolioSampleData.savingsId,
                                       amount: .exact(1)), walletId: PortfolioSampleData.mainId, confirmed: true)
        await settle()
        let alert = try presented(UIAlertController.self, from: host)
        XCTAssertTrue(alert.message?.contains("Send stays closed") == true)
        XCTAssertTrue(host.router.handoffs.isEmpty)
        await host.dismissPresented()
        host.coordinator.openNetwork(.taira)
        await settle()
        XCTAssertTrue(try presented(UIAlertController.self, from: host).message?.contains("real selected wallet") == true)
        XCTAssertTrue(host.router.handoffs.isEmpty)
    }

    func testSampleReceiveUsesSelectedWalletButRejectsUnselectedWallet() async throws {
        let host = await show()
        host.coordinator.perform(.receive, walletId: PortfolioSampleData.mainId, confirmed: true)
        XCTAssertEqual(host.router.handoffs, ["receive"])
        host.coordinator.perform(.receiveOnSora2, walletId: PortfolioSampleData.mainId, confirmed: true)
        XCTAssertEqual(host.router.handoffs, ["receive", "sora2-receive"])
        host.coordinator.perform(.receive, walletId: PortfolioSampleData.savingsId, confirmed: true)
        await settle()
        XCTAssertTrue(try presented(UIAlertController.self, from: host).message?.contains("cannot be selected") == true)
        XCTAssertEqual(host.router.handoffs.count, 2)
    }

    func testSwapSheetRebuildPreservesTargetAndDispatchesChosenToken() throws {
        let sheet = PortfolioSwapSheet(title: "Swap")
        sheet.holding = PortfolioSampleData.snapshot().holdings.first
        sheet.walletName = "Main"
        sheet.targets = [.init(id: "val", symbol: "VAL", icon: nil), .init(id: "pswap", symbol: "PSWAP", icon: nil)]
        sheet.checks = [.init(text: "Available on SORA2", isMet: true), .init(text: "Price pending", isMet: false)]
        var selected: PortfolioSwapSheet.Target?
        sheet.onOpen = { selected = $0 }
        mount(sheet)
        let chips = descendants(PortfolioTargetChip.self, in: sheet.view)
        XCTAssertEqual(chips.count, 2)
        XCTAssertTrue(chips[0].accessibilityTraits.contains(.selected))
        chips[1].sendActions(for: .touchUpInside)
        let updated = descendants(PortfolioTargetChip.self, in: sheet.view)
        XCTAssertTrue(updated[1].accessibilityTraits.contains(.selected))
        sheet.rebuild()
        try XCTUnwrap(descendants(PortfolioPrimaryButton.self, in: sheet.view).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(selected?.id, "pswap")
        XCTAssertEqual(descendants(PortfolioTargetChip.self, in: sheet.view).count, 2)
    }

    func testNonSoraSwapOffersReceiveWithoutSwapTargets() throws {
        let sheet = PortfolioSwapSheet(title: "Swap")
        sheet.holding = PortfolioSampleData.snapshot().holdings.first { $0.network == .taira }
        var receives = 0
        sheet.onReceiveOnSora2 = { receives += 1 }
        mount(sheet)
        XCTAssertTrue(descendants(PortfolioTargetChip.self, in: sheet.view).isEmpty)
        let button = try XCTUnwrap(descendants(PortfolioPrimaryButton.self, in: sheet.view).first)
        XCTAssertEqual(button.accessibilityLabel, PortfolioStrings.receiveOnSora2)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(receives, 1)
    }

    func testMoveDestinationChangePreservesExactAmountAndMaxChoice() throws {
        let sheet = PortfolioMoveSheet(title: "Move")
        sheet.holding = PortfolioSampleData.snapshot().holdings.first
        sheet.amountLocale = Locale(identifier: "en_US")
        sheet.sourceWalletName = "Main"
        sheet.destinations = [.init(walletId: "savings", name: "Savings", address: "savings-address"),
                              .init(walletId: "trading", name: "Trading", address: "trading-address")]
        var selections: [(String, PortfolioAmountChoice?)] = []
        sheet.onReview = { selections.append(($0.walletId, $1)) }
        mount(sheet)
        let field = try XCTUnwrap(descendants(UITextField.self, in: sheet.view).first)
        field.text = "123.4567"
        field.sendActions(for: .editingChanged)
        let destination = try XCTUnwrap(descendants(PortfolioOptionRow.self, in: sheet.view)
            .first { $0.accessibilityLabel?.hasPrefix("Trading,") == true })
        destination.sendActions(for: .touchUpInside)
        XCTAssertEqual(field.text, "123.4567")
        try XCTUnwrap(descendants(PortfolioPrimaryButton.self, in: sheet.view).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(selections.first?.0, "trading")
        XCTAssertEqual(selections.first?.1, .exact(Decimal(string: "123.4567")!))
        let maxButton = try XCTUnwrap(descendants(UIButton.self, in: sheet.view).first { $0.currentTitle == PortfolioStrings.max || $0.configuration?.attributedTitle.map { String($0.characters) } == PortfolioStrings.max })
        maxButton.sendActions(for: .touchUpInside)
        try XCTUnwrap(descendants(PortfolioPrimaryButton.self, in: sheet.view).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(selections.last?.1, .max)
        field.text = "10"
        field.sendActions(for: .editingChanged)
        try XCTUnwrap(descendants(PortfolioPrimaryButton.self, in: sheet.view).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(selections.last?.1, .exact(10))
    }

    func testNexusMoveCopiesOnlySelectedDestinationAndHasNoAmountInput() throws {
        let sheet = PortfolioMoveSheet(title: "Move")
        sheet.holding = PortfolioSampleData.snapshot().holdings.first { $0.network == .taira }
        sheet.availability = .nexusSend
        sheet.destinations = [.init(walletId: "first", name: "First", address: "first-address"),
                              .init(walletId: "second", name: "Second", address: "second-address")]
        var copied: [String] = []
        sheet.onCopyAddress = { copied.append($0) }
        mount(sheet)
        XCTAssertTrue(descendants(UITextField.self, in: sheet.view).isEmpty)
        try XCTUnwrap(descendants(PortfolioOptionRow.self, in: sheet.view)
            .first { $0.accessibilityLabel?.hasPrefix("Second,") == true }).sendActions(for: .touchUpInside)
        try XCTUnwrap(descendants(UIButton.self, in: sheet.view)
            .first { $0.currentTitle == "Copy address" }).sendActions(for: .touchUpInside)
        XCTAssertEqual(copied, ["second-address"])
    }

    func testUnavailableMoveAndMissingDestinationDisableReview() throws {
        for destinations in [[], [PortfolioMoveSheet.Destination(walletId: "other", name: "Other", address: "address")]] {
            let sheet = PortfolioMoveSheet(title: "Move")
            sheet.holding = PortfolioSampleData.snapshot().holdings.first
            sheet.destinations = destinations
            sheet.availability = destinations.isEmpty ? .send : .unavailable("Network is read-only")
            mount(sheet)
            let button = try XCTUnwrap(descendants(PortfolioPrimaryButton.self, in: sheet.view).first)
            XCTAssertFalse(button.isEnabled)
            XCTAssertTrue(button.accessibilityTraits.contains(.notEnabled))
            if !destinations.isEmpty { XCTAssertTrue(labels(in: sheet.view).contains("Network is read-only")) }
        }
    }

}

/// Opt-in (`SORA_RENDER_COST=1`): what the wallet's own thread spends on drawing, in the thread's CPU time,
/// which a busy Mac inflates far less than a stopwatch. Each figure is the main thread's work to build a
/// screen, to carry the light one step across everything lit, or to scroll the home one frame, with the
/// transaction flushed so Core Animation's commit is counted. The render server's own work is not in these.
@MainActor
final class RenderCostTests: XCTestCase {
    private func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    private func layers(in layer: CALayer, _ visit: (CALayer) -> Void) {
        visit(layer)
        layer.sublayers?.forEach { layers(in: $0, visit) }
    }

    func testRenderCost() async throws {
        guard ProcessInfo.processInfo.environment["SORA_RENDER_COST"] == "1" else { throw XCTSkip("Opt-in render cost") }
        let previousLanguage = LocalizationManager.shared.selectedLocalization
        let previousTheme = SoramitsuUI.shared.themeMode
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
            LocalizationManager.shared.selectedLocalization = previousLanguage
            SoramitsuUI.shared.themeMode = previousTheme
        }
        LocalizationManager.shared.selectedLocalization = "en"
        SoramitsuUI.shared.themeMode = .manual(.light)
        BrokenConstraints.install()
        var lines: [String] = ["window \(Int(window.bounds.width))x\(Int(window.bounds.height))"]
        func note(_ line: String) { lines.append(line); print("RENDER-COST " + line) }
        func ms(_ value: Double) -> String { String(format: "%.2f", value) }
        let defaults = UserDefaults(suiteName: "render.cost")!
        defaults.removePersistentDomain(forName: "render.cost")

        // The home: built, laid out and committed.
        BrokenConstraints.reset()
        var start = cpu()
        let host = PortfolioCaptureHost(variant: .full, defaults: defaults)
        window.rootViewController = host.tabBar
        window.makeKeyAndVisible()
        host.tabBar.loadViewIfNeeded()
        window.layoutIfNeeded()
        CATransaction.flush()
        note("home build + first layout: \(ms(cpu() - start)) ms, \(BrokenConstraints.log.count) constraints broken")
        try await Task.sleep(nanoseconds: 2_500_000_000)
        window.layoutIfNeeded()

        // A second home in a window of its own, with every baked image already made: what a home costs
        // each time, without what the first one pays once.
        do {
            BrokenConstraints.reset()
            let again = UIWindow(windowScene: scene)
            again.frame = scene.coordinateSpace.bounds
            start = cpu()
            let second = PortfolioCaptureHost(variant: .full, defaults: defaults)
            again.rootViewController = second.tabBar
            again.isHidden = false
            second.tabBar.loadViewIfNeeded()
            again.layoutIfNeeded()
            CATransaction.flush()
            note("home build + first layout, second time: \(ms(cpu() - start)) ms, \(BrokenConstraints.log.count) constraints broken")
            again.isHidden = true
            again.rootViewController = nil
        }
        window.makeKeyAndVisible()

        func census(_ label: String) {
            var plates = 0, all = 0, shadowsWithoutPath = 0, masked = 0
            layers(in: window.layer) { layer in
                all += 1
                if layer is LitPlateLayer { plates += 1 }
                if layer.shadowOpacity > 0, layer.shadowPath == nil, layer.contents == nil || layer.sublayers?.isEmpty == false { shadowsWithoutPath += 1 }
                if layer.mask != nil { masked += 1 }
            }
            note("\(label): \(all) layers, \(plates) lit plates, \(shadowsWithoutPath) shadows without a path, \(masked) masks")
        }
        census("home")

        // The light carried round, one step a frame, as a phone held in a hand moves it.
        func light(_ label: String, steps: Int = 240) {
            CATransaction.flush()
            let begin = cpu()
            for step in 0..<steps {
                let t = Double(step) / 30
                LitLightRig.shared.set(x: CGFloat(0.85 * sin(t * 2 * .pi / 6)), y: CGFloat(0.6 * sin(t * 2 * .pi / 9 + 1.1)))
                CATransaction.flush()
            }
            note("\(label): light step \(ms((cpu() - begin) / Double(steps))) ms")
            LitLightRig.shared.set(x: 0, y: 0)
            CATransaction.flush()
        }
        light("home")

        // The home scrolled a frame at a time, down a screen and a half and back.
        func scroll(_ label: String) {
            CATransaction.flush()
            let offsets = Array(stride(from: CGFloat(0), through: 900, by: 12)) + Array(stride(from: CGFloat(900), through: 0, by: -12))
            let begin = cpu()
            for offset in offsets {
                host.homeController.scroll(to: offset)
                CATransaction.flush()
            }
            note("\(label): scroll frame \(ms((cpu() - begin) / Double(offsets.count))) ms over \(offsets.count) frames")
        }
        scroll("home, first pass")
        scroll("home, second pass")

        // Swap opened over the home, as the wallet's Swap pad opens it.
        var opened: [Double] = []
        for round in 0..<5 {
            BrokenConstraints.reset()
            start = cpu()
            host.router.showSwap(from: host.homeController, fromAssetId: PortfolioSampleData.xor.id,
                                 toAssetId: PortfolioSampleData.val.id)
            window.layoutIfNeeded()
            host.homeController.presentedViewController?.view.layoutIfNeeded()
            CATransaction.flush()
            opened.append(cpu() - start)
            if round == 0 {
                note("swap open: \(BrokenConstraints.log.count) constraints broken")
                try await Task.sleep(nanoseconds: 1_200_000_000)
                census("swap over the home")
                light("swap over the home")
            }
            await host.dismissPresented()
        }
        note("swap open (build, layout, commit): first \(ms(opened[0])) ms, then \(ms(opened.dropFirst().reduce(0, +) / 4)) ms")

        // The light again with the home alone, after screens have come and gone.
        try await Task.sleep(nanoseconds: 600_000_000)
        census("home after swaps")
        light("home after swaps")

        let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("render-cost.txt")
        try lines.joined(separator: "\n").write(to: output, atomically: true, encoding: .utf8)
        print("RENDER-COST file " + output.path)
    }
}

#endif
