// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Combine
import SoraFoundation
@testable import SoraPassport
import SoraUIKit
import UIKit
import XCTest

#if DEBUG
/// Opt-in pictures of the charts on their screens (`SORA_CAPTURE_STATS=1`), taken with the same file handshake as
/// `PortfolioCaptureTests`. The figures are the debug sample's: made up.
@MainActor
final class StatsCaptureTests: XCTestCase {
    private var output: URL!
    private var window: UIWindow!
    private var keep: [AnyObject] = []

    func testCaptureStatsScreens() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SORA_CAPTURE_STATS"] == "1" else { throw XCTSkip("Opt-in pictures") }
        output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PortfolioCapture", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let previousTheme = SoramitsuUI.shared.themeMode, previousLanguage = LocalizationManager.shared.selectedLocalization
        defer {
            SoramitsuUI.shared.themeMode = previousTheme
            LocalizationManager.shared.selectedLocalization = previousLanguage
            window?.isHidden = true
            window?.rootViewController = nil
        }
        SoramitsuUI.shared.themeMode = .manual(.light)
        AppearanceFactory.applyGlobalAppearance()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for language in (environment["SORA_CAPTURE_LANGUAGES"] ?? "en,ja").split(separator: ",").map(String.init) {
            LocalizationManager.shared.selectedLocalization = language
            PortfolioFormat.locale = Locale(identifier: language == "en" ? "en_US" : language)
            for size in language == "en" ? [nil, UIContentSizeCategory.accessibilityLarge] : [nil] {
                window?.isHidden = true
                window = UIWindow(windowScene: scene)
                window.overrideUserInterfaceStyle = .light
                if let size, #available(iOS 17.0, *) { window.traitOverrides.preferredContentSizeCategory = size }
                try await captureHome(language + (size == nil ? "" : "-large"))
                try await captureExplore(language + (size == nil ? "" : "-large"))
                try await captureActivity(language + (size == nil ? "" : "-large"))
                try await captureToken(language + (size == nil ? "" : "-large"))
            }
        }
    }

    /// The token page's ring: a token with a coin of its own, one network picked, and the dark page.
    func testCaptureTokenRings() async throws {
        guard ProcessInfo.processInfo.environment["SORA_CAPTURE_STATS"] == "1" else { throw XCTSkip("Opt-in pictures") }
        output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PortfolioCapture", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let previousTheme = SoramitsuUI.shared.themeMode, previousLanguage = LocalizationManager.shared.selectedLocalization
        defer {
            SoramitsuUI.shared.themeMode = previousTheme
            LocalizationManager.shared.selectedLocalization = previousLanguage
            window?.isHidden = true
            window?.rootViewController = nil
        }
        LocalizationManager.shared.selectedLocalization = "en"
        PortfolioFormat.locale = Locale(identifier: "en_US")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for isDark in [false, true] {
            SoramitsuUI.shared.themeMode = .manual(isDark ? .dark : .light)
            AppearanceFactory.applyGlobalAppearance()
            window?.isHidden = true
            window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = isDark ? .dark : .light
            let defaults = UserDefaults(suiteName: "stats.capture")!
            defaults.removePersistentDomain(forName: "stats.capture")
            let host = PortfolioCaptureHost(variant: .full, defaults: defaults)
            present(host.tabBar)
            try await pause(1.5)
            for asset in isDark ? [PortfolioSampleData.xor] : [PortfolioSampleData.val, PortfolioSampleData.xor] {
                host.coordinator.showDetail(tokenId: asset.id, holdingId: nil)
                let tag = asset.symbol.lowercased() + (isDark ? "-dark" : "")
                try await capture("rings-\(tag)", delay: 3)
                let detail = try XCTUnwrap(host.homeController.navigationController?.topViewController)
                let sky = try XCTUnwrap(descendants(PortfolioSkyView.self, in: detail.view).first)
                if asset.id == PortfolioSampleData.xor.id {
                    sky.onPieceTap?(PortfolioNetwork.minamoto.rawValue)
                    try await capture("rings-\(tag)-picked", delay: 1.5)
                }
                host.popToRoot()
                try await pause(0.6)
            }
        }
    }

    private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? [] + descendants(type, in: $0) }
    }

    private func present(_ controller: UIViewController) {
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
    }

    private func captureHome(_ tag: String) async throws {
        let defaults = UserDefaults(suiteName: "stats.capture")!
        defaults.removePersistentDomain(forName: "stats.capture")
        let host = PortfolioCaptureHost(variant: .full, defaults: defaults)
        present(host.tabBar)
        try await capture("home-\(tag)", delay: 3)
        guard let chart = descendants(StatsChartView.self, in: host.homeController.view).first(where: { !$0.isHidden }) else {
            return XCTFail("no chart on the home")
        }
        chart.onRange?(.month)
        try await capture("home-month-\(tag)", delay: 2)
        let line = chart.chart
        line.onScrub?(line.points.count / 3)
        try await capture("home-scrub-\(tag)", delay: 0.6)
        line.onScrub?(nil)
        try await pause(0.5)
        descendants(PortfolioSkyView.self, in: host.homeController.view).first?.ripple()
        try await capture("home-ripple-\(tag)", delay: 0.45)
        host.coordinator.showDetail(tokenId: PortfolioSampleData.xor.id, holdingId: nil)
        try await capture("where-it-lives-\(tag)", delay: 3)
        host.popToRoot()
        try await pause(0.6)
    }

    private func captureExplore(_ tag: String) async throws {
        let network = await PortfolioSampleData.statsStore.networkStatistics()
        let tokens = [PortfolioSampleData.xor, PortfolioSampleData.val, PortfolioSampleData.pswap, PortfolioSampleData.eth]
        let histories = await PortfolioSampleData.statsStore.history(of: tokens.map(\.id), range: .month)
        var content = ExploreHomeContent()
        content.tokens = .loaded(tokens.enumerated().map { index, token in
            ExploreAssetViewModel(assetId: token.id, symbol: token.symbol, title: token.name, price: (token.price ?? 0).priceText(),
                                  serialNumber: "\(index + 1)", marketCap: .loaded("$\(120 - index * 27)K"),
                                  icon: UIImage(systemName: "circle.fill"), deltaPrice: .loaded((token.change ?? 0).priceDeltaAttributedText()))
        })
        content.pools = .loaded([])
        content.network = network.map { .loaded($0) } ?? .hidden
        content.histories = histories.mapValues { $0.points.map(\.close) }
        let home = StatsCaptureExplore(content)
        let controller = ExploreViewController(home: home, searchViewModel: StatsCapturePage())
        controller.title = R.string.localizable.commonExplore(preferredLanguages: .currentLocale)
        let navigation = SoraNavigationController(rootViewController: controller)
        navigation.view.backgroundColor = Lit.page
        present(navigation)
        try await capture("explore-\(tag)", delay: 2.5)
    }

    private func captureActivity(_ tag: String) async throws {
        let assets = StatsCaptureAssets()
        let model = ActivityViewModel(historyService: StatsCaptureHistory(), viewModelFactory: ActivityViewModelFactory(walletAssets: assets.list, assetManager: assets),
                                      wireframe: ActivityWireframe(), assetManager: assets, eventCenter: EventCenter.shared)
        model.title = R.string.localizable.activity(preferredLanguages: .currentLocale)
        let controller = ActivityViewController(viewModel: model)
        controller.localizationManager = LocalizationManager.shared
        model.view = controller
        keep.append(model)
        let navigation = SoraNavigationController(rootViewController: controller)
        navigation.view.backgroundColor = Lit.page
        present(navigation)
        try await capture("activity-\(tag)", delay: 3)
        if let bars = descendants(LitBarChart.self, in: controller.view).first {
            bars.onSelect?(20)
            try await capture("activity-scrub-\(tag)", delay: 0.6)
            bars.onSelect?(nil)
        }
    }

    private func captureToken(_ tag: String) async throws {
        let token = PortfolioSampleData.xor
        let feed = TokenStatsFeed(assetId: token.id, store: PortfolioSampleData.statsStore, range: .week)
        feed.update(price: token.price, liquidityUSD: 86_400)
        let item = PriceItem(icon: nil, tokenName: token.name, tokenSymbol: token.symbol,
                             priceText: token.price?.assetDetailPriceText() ?? "", deltaPriceText: (token.change ?? 0).priceDeltaAttributedText())
        item.stats = feed
        let table = SoramitsuTableView()
        table.sora.backgroundColor = .custom(uiColor: .clear)
        table.sora.estimatedRowHeight = UITableView.automaticDimension
        let controller = UIViewController()
        controller.view.backgroundColor = Lit.page
        table.sora.context = SoramitsuTableViewContext(scrollView: table, viewController: controller)
        controller.view.addSubview(table)
        table.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 16),
            table.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -16),
            table.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor)
        ])
        table.sora.sections = [SoramitsuTableViewSection(rows: [item])]
        present(controller)
        try await capture("token-\(tag)", delay: 3)
    }

    private func pause(_ seconds: Double) async throws {
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private func capture(_ name: String, delay: Double) async throws {
        window.layoutIfNeeded()
        try await pause(delay)
        let acknowledgement = output.appendingPathComponent("capture-ack.txt")
        try? FileManager.default.removeItem(at: acknowledgement)
        try Data(name.utf8).write(to: output.appendingPathComponent("capture-request.txt"), options: .atomic)
        guard ProcessInfo.processInfo.environment["SORA_CAPTURE_NATIVE"] == "1" else { return }
        // A screen reader's walk over the page needs longer than a picture does.
        let seconds = ProcessInfo.processInfo.environment["SORA_CAPTURE_WAIT"].flatMap(Int.init) ?? 30
        for _ in 0 ..< seconds * 10 {
            if (try? String(contentsOf: acknowledgement, encoding: .utf8)) == name { return }
            try await pause(0.1)
        }
        XCTFail("The simulator capture did not acknowledge \(name)")
    }
}

private final class StatsCaptureExplore: ExploreHomeViewModelProtocol {
    @Published private var content: ExploreHomeContent
    var contentPublisher: AnyPublisher<ExploreHomeContent, Never> { $content.eraseToAnyPublisher() }
    init(_ content: ExploreHomeContent) { self.content = content }
    func setup() {}
    func select(token: ExploreAssetViewModel) {}
    func select(pool: ExplorePoolViewModel) {}
}

private final class StatsCapturePage: ExplorePageViewModelProtocol {
    @Published private var snapshot = ExplorePageSnapshot()
    var snapshotPublisher: Published<ExplorePageSnapshot>.Publisher { $snapshot }
    var isNeedHeaders: Bool { false }
    func setup() {}
    func didSelect(with item: ExplorePageSectionItem?) {}
    func searchTextChanged(with text: String) {}
}

private final class StatsCaptureAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    let list = [PortfolioSampleData.xor, PortfolioSampleData.val].map {
        AssetInfo(id: $0.id, symbol: $0.symbol, chainId: "", precision: 18, icon: nil, displayName: $0.name, visible: true)
    }
    func assetInfo(for identifier: String) -> AssetInfo? { list.first { $0.identifier == identifier } }
    func getAssetList() -> [AssetInfo]? { list }
    func updateAssetList(_ list: [AssetInfo]) {}
    func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { 2 }
    func setup(for accountSettings: SelectedWalletSettings) {}
}

private final class StatsCaptureHistory: HistoryServiceProtocol {
    private let rows: [Transaction] = {
        let now = Date().timeIntervalSince1970, xor = PortfolioSampleData.xor.id, val = PortfolioSampleData.val.id
        return (0 ..< 46).map { index in
            let base = TransactionBase(txHash: "0x" + String(format: "%064x", index + 1), blockHash: "0x00", fee: Amount(value: 700_000_000_000_000),
                                       status: index == 9 ? .failed : .success,
                                       timestamp: "\(Int(now - pow(Double(index) / 46, 1.4) * 29 * 86_400 - 60))")
            let amount = Amount(value: Decimal(index * 7 % 23 + 1))
            switch index * 5 % 7 {
            case 0, 1: return Swap(base: base, fromTokenId: xor, toTokenId: val, fromAmount: amount, toAmount: amount, market: .smart)
            case 2, 5: return TransferTransaction(base: base, amount: amount, peer: "cnSampleRecipient", transferType: .outcoming, tokenId: xor)
            case 3, 6: return TransferTransaction(base: base, amount: amount, peer: "cnSampleSender", transferType: .incoming, tokenId: val)
            default: return ReferralBondTransaction(base: base, amount: amount, tokenId: xor, type: .bond)
            }
        }
    }()
    func getHistory(count: Int, assetId: String?) async throws -> [Transaction] { rows }
    func getPageHistory(count: Int, page: Int, assetId: String?) async throws -> HistoryPage { HistoryPage(transactions: page == 1 ? rows : [], endReached: true) }
    func getTransaction(by txHash: String) -> Transaction? { nil }
    func getHistory(count: Int, assetId: String?, completion: @escaping (Result<[Transaction], Error>) -> Void) { completion(.success(rows)) }
    func getPageHistory(count: Int, page: Int, assetId: String?, completion: @escaping (Result<HistoryPage, Error>) -> Void) {
        completion(.success(HistoryPage(transactions: rows, endReached: true)))
    }
}
#endif
