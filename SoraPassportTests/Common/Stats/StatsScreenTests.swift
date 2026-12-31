// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Combine
import SoraFoundation
@testable import SoraPassport
import SoraUIKit
import UIKit
import XCTest

/// The charts on their screens: what they say, what they hide and what a finger on them does.
@MainActor
final class StatsScreenTests: XCTestCase {
    private var window: UIWindow!
    private var language: String!

    override func setUp() async throws {
        try await super.setUp()
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        PortfolioFormat.locale = Locale(identifier: "en_US")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIViewController()
        window.isHidden = false
    }

    override func tearDown() async throws {
        window.isHidden = true
        window = nil
        LocalizationManager.shared.selectedLocalization = language
        try await super.tearDown()
    }

    private func descendants<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { ($0 as? T).map { [$0] } ?? [] + descendants(type, in: $0) }
    }

    private func texts(in view: UIView) -> [String] {
        descendants(UILabel.self, in: view).filter { label in
            var parent: UIView? = label
            while let one = parent, one !== view { if one.isHidden { return false }; parent = one.superview }
            return true
        }.compactMap { $0.attributedText?.string ?? $0.text }.filter { !$0.isEmpty }
    }

    private func show(_ view: UIView, width: CGFloat = 358) {
        let host = window.rootViewController!.view!
        view.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(view)
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: host.centerXAnchor), view.widthAnchor.constraint(equalToConstant: width),
            view.topAnchor.constraint(equalTo: host.topAnchor, constant: 60)
        ])
        window.layoutIfNeeded()
    }

    private func series(_ values: [Double], over seconds: Double = 86_400) -> ValueSeries {
        let end = StatsFixtures.now.timeIntervalSince1970
        return ValueSeries(points: values.enumerated().map {
            .init(time: end - seconds + seconds * Double($0) / Double(values.count - 1), value: $1)
        })
    }

    // MARK: Home

    private func home(_ stats: StatsStore?) -> PortfolioHome {
        let suite = "stats.screen." + UUID().uuidString
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        return PortfolioHome(dataSource: PortfolioFakeSource(PortfolioFixtures.snapshot()),
                             preferences: PortfolioPreferences(defaults: UserDefaults(suiteName: suite)!), stats: stats)
    }

    private func heroCell(_ item: PortfolioHeroItem) -> PortfolioHeroCell {
        let cell = PortfolioHeroCell(style: .default, reuseIdentifier: nil)
        cell.set(item: item, context: nil)
        let host = window.rootViewController!.view!
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 900)
        host.addSubview(cell)
        cell.layoutIfNeeded()
        return cell
    }

    func testTheHomeHasNoChartWithoutAHistory() {
        let home = home(nil)
        home.viewModel.update()
        let cell = heroCell(home.heroItem)
        XCTAssertNil(home.heroItem.chart)
        XCTAssertEqual(descendants(StatsChartView.self, in: cell).map(\.isHidden), [true])
    }

    func testTheTotalFollowsTheFingerAndComesBack() throws {
        let home = home(nil)
        home.viewModel.update()
        let cell = heroCell(home.heroItem), chart = try XCTUnwrap(descendants(StatsChartView.self, in: cell).first)
        var heights = 0
        home.heroItem.onHeightChange = { heights += 1 }
        home.heroItem.chart = StatsChartModel(selected: .week, range: .week, series: series([800, 1234.5, 1600], over: 7 * 86_400))
        XCTAssertFalse(chart.isHidden); XCTAssertEqual(heights, 1)
        let before = texts(in: cell)
        XCTAssertTrue(before.contains { $0.contains("+100%") && $0.contains("7D") }, "\(before)")

        chart.chart.onScrub?(1)
        let during = texts(in: cell)
        XCTAssertTrue(during.contains("$1,234.50"), "\(during)")
        XCTAssertFalse(during.contains { $0.contains("7D") && $0.contains("%") })
        // Fresh figures while the finger is down do not pull the total away from under it.
        home.viewModel.update()
        XCTAssertTrue(texts(in: cell).contains("$1,234.50"))

        chart.chart.onScrub?(nil)
        XCTAssertEqual(texts(in: cell), before)
        home.heroItem.chart = nil
        XCTAssertTrue(chart.isHidden); XCTAssertEqual(heights, 2)
    }

    func testTheButtonsStayWhereTheyAreWhenTheLineArrives() throws {
        let home = home(nil)
        home.viewModel.update()
        let cell = heroCell(home.heroItem), chart = try XCTUnwrap(descendants(StatsChartView.self, in: cell).first)
        func layOut() -> CGFloat {
            let height = cell.contentView.systemLayoutSizeFitting(CGSize(width: 390, height: 0), withHorizontalFittingPriority: .required,
                                                                  verticalFittingPriority: .fittingSizeLevel).height
            cell.frame = CGRect(x: 0, y: 0, width: 390, height: height)
            cell.layoutIfNeeded()
            return height
        }
        func buttons() -> [CGRect] { descendants(PortfolioQuickActionView.self, in: cell).map { $0.convert($0.bounds, to: cell) } }
        let short = layOut(), before = buttons()
        XCTAssertEqual(before.count, 4)
        home.heroItem.chart = StatsChartModel(selected: .day, range: .day, series: series([1, 2, 1600]))
        XCTAssertGreaterThan(layOut(), short + 100)
        let after = buttons()
        XCTAssertEqual(after.count, before.count)
        for (old, new) in zip(before, after) {
            XCTAssertEqual(new.minX, old.minX, accuracy: 0.001)
            XCTAssertEqual(new.minY, old.minY, accuracy: 0.001)
            XCTAssertEqual(new.width, old.width, accuracy: 0.001)
            XCTAssertEqual(new.height, old.height, accuracy: 0.001)
        }
        XCTAssertLessThanOrEqual(chart.control.frame.maxY, chart.chart.frame.minY)
        XCTAssertGreaterThan(chart.convert(chart.bounds, to: cell).minY, before.map(\.maxY).max() ?? 0)
    }

    func testOverADayThePillKeepsTheAppsOwnFigure() throws {
        let home = home(nil)
        home.viewModel.update()
        let cell = heroCell(home.heroItem), before = texts(in: cell).filter { $0.contains("%") }
        home.heroItem.chart = StatsChartModel(selected: .day, range: .day, series: series([1, 2, 1600]))
        XCTAssertEqual(texts(in: cell).filter { $0.contains("%") }, before)
    }

    func testTheLineEndsAtTheTotalOnTheCard() async throws {
        let store = StatsStore(readSnapshots: { StatsFixtures.answer($0) }, readNetwork: { throw PIIndexerError.invalidResponse }, file: nil)
        let home = home(store)
        home.viewModel.update()
        for _ in 0 ..< 200 where home.heroItem.chart?.isWaiting != false { try await Task.sleep(nanoseconds: 20_000_000) }
        // XOR 150,000 at $0.004 and ETH 0.5 at $2,000.
        XCTAssertEqual(home.heroItem.chart?.series.points.last?.value ?? 0, 1_600, accuracy: 1e-6)
        XCTAssertEqual(home.heroItem.model?.totalWhole, "$1,600")
    }

    func testTheMarkTakesATapAndTheRestOfTheSkyDoesNot() {
        let sky = PortfolioSkyView(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
        window.rootViewController!.view.addSubview(sky)
        sky.layoutIfNeeded()
        let marked = stride(from: CGFloat(0), to: 400, by: 4).flatMap { y in
            stride(from: CGFloat(0), to: 390, by: 4).map { CGPoint(x: $0, y: y) }
        }.filter(sky.isMark)
        XCTAssertFalse(marked.isEmpty)
        XCTAssertTrue(marked.allSatisfy { sky.point(inside: $0, with: nil) })
        XCTAssertFalse(sky.point(inside: CGPoint(x: 2, y: 2), with: nil))
        sky.ripple()
    }

    // MARK: Token

    func testTheTokenCardShowsWhatIsKnownAndNothingElse() {
        let view = TokenStatsView(symbol: "XOR", bleed: 18)
        show(view)
        let line = StatsChartModel(selected: .day, range: .day, series: series([1, 3, 2]))
        view.show(.init(chart: line, day: nil, liquidityUSD: nil), animated: false)
        XCTAssertFalse(texts(in: view).contains { $0.contains("Volume") || $0.contains("Liquidity") || $0.contains("24h range") })
        let day = PriceDay((0 ..< 24).map { StatsFixtures.point(Double($0), 2, volume: 1_000) }, current: 2, now: StatsFixtures.now)
        view.show(.init(chart: line, day: day, liquidityUSD: 1_234_567), animated: false)
        let shown = texts(in: view)
        for text in ["24h range", "$1.80", "$2.20", "Volume (24h)", "$24K", "Liquidity", "$1.23M"] {
            XCTAssertTrue(shown.contains(text), "\(text) in \(shown)")
        }
        let chart = descendants(LitLineChart.self, in: view).first
        XCTAssertEqual(chart?.accessibilityLabel, "XOR, 24 hours: +100%. Lowest $1.00, Highest $3.00")
        XCTAssertNotNil(chart?.accessibilityChartDescriptor)
    }

    @available(iOS 17.0, *)
    func testTheRangeKeepsBothPricesLegibleAtAccessibilitySizes() throws {
        let view = TokenStatsView(symbol: "XOR", bleed: 18)
        show(view, width: 236)
        let points = (0 ..< 24).map { StatsFixtures.point(Double($0), 0.0042) }
        let day = try XCTUnwrap(PriceDay(points, current: 0.0042, now: StatsFixtures.now))
        view.show(.init(chart: nil, day: day, liquidityUSD: nil), animated: false)
        let labels = descendants(UILabel.self, in: view)
        let low = try XCTUnwrap(labels.first { $0.text == TokenStatsView.priceText(day.low) })
        let high = try XCTUnwrap(labels.first { $0.text == TokenStatsView.priceText(day.high) })
        view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraLarge
        view.updateTraitsIfNeeded()
        window.layoutIfNeeded()
        XCTAssertGreaterThan(high.frame.minY, low.frame.maxY)
        XCTAssertEqual(low.bounds.width, 236, accuracy: 0.5)
        XCTAssertEqual(high.bounds.width, low.bounds.width, accuracy: 0.5)
        view.traitOverrides.preferredContentSizeCategory = .large
        view.updateTraitsIfNeeded()
        window.layoutIfNeeded()
        XCTAssertGreaterThan(high.frame.minX, low.frame.maxX)
    }

    // MARK: Explore

    private func network(volume: Double? = 1_500) -> NetworkStatistics {
        let end = Int(StatsFixtures.now.timeIntervalSince1970)
        func row(_ back: Int, _ step: Int) -> PINetworkSnapshot {
            PINetworkSnapshot(id: "\(step)-\(back)", timestamp: end - back * step, transactions: 10, liquidityUSD: try? PIQuantity("50000"),
                              volumeUSD: volume.flatMap { try? PIQuantity("\($0 / 24)") })
        }
        return NetworkStatistics(.init(hours: (0 ..< 24).reversed().map { row($0, 3_600) }, days: (0 ..< 30).reversed().map { row($0, 86_400) }),
                                 now: StatsFixtures.now)
    }

    func testTheNetworkCardShowsADashForWhatIsNotKnown() {
        let card = NetworkStatsCard()
        show(card)
        card.show(.loaded(network()), animated: false)
        XCTAssertTrue(Set(["SORA network", "$1,500.00", "$50K", "240"]).isSubset(of: texts(in: card)), "\(texts(in: card))")
        XCTAssertEqual(descendants(LitBarChart.self, in: card).first?.bars.count, 30)
        XCTAssertEqual(descendants(LitBarChart.self, in: card).first?.bars.map(\.isPartial).last, true)
        card.show(.loaded(network(volume: nil)), animated: false)
        XCTAssertTrue(texts(in: card).contains("—")); XCTAssertFalse(texts(in: card).contains { $0.hasPrefix("$0") })
    }

    func testExploreHidesWhatItCannotRead() {
        let view = ExploreHomeView()
        show(view)
        let token = ExploreAssetViewModel(assetId: "xor", symbol: "XOR", title: "SORA", price: "$1", serialNumber: "1",
                                          marketCap: .loaded("$2"), deltaPrice: .error)
        view.show(ExploreHomeContent(tokens: .loaded([token]), pools: .loaded([])))
        XCTAssertTrue(view.networkCard.isHidden)
        XCTAssertTrue(view.tokensCard.rows[0].content.sparkline.isHidden)
        view.show(ExploreHomeContent(tokens: .loaded([token]), pools: .loaded([]), network: .loaded(network()), histories: ["xor": [1, 2, 3]]))
        XCTAssertFalse(view.networkCard.isHidden)
        window.layoutIfNeeded()
        let row = view.tokensCard.rows[0].content
        XCTAssertFalse(row.sparkline.isHidden)
        XCTAssertEqual(row.sparkline.bounds.height, 24, accuracy: 0.5)
        XCTAssertEqual(row.sparkline.frame.midY, row.assetImageView.frame.midY, accuracy: 0.5)
        XCTAssertEqual(view.tokensCard.rows[0].accessibilityLabel, "1, SORA, $2, $1", "the line has nothing to read out")
    }

    func testComparisonDisplaysTheSameRangeOnBothChartsAndKeepsBothSelectors() async throws {
        let store = StatsStore(readSnapshots: { StatsFixtures.answer($0) },
                               readNetwork: { throw PIIndexerError.invalidResponse }, file: nil)
        let logo = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 90)).image { $0.fill(CGRect(x: 0, y: 0, width: 90, height: 90)) }
        let assets = [ExploreAssetViewModel(assetId: StatsFixtures.xor, symbol: "XOR", title: "SORA", icon: logo, liquidityUSD: 2500, priceUSD: 2),
                      ExploreAssetViewModel(assetId: StatsFixtures.val, symbol: "VAL", title: "Validator", icon: logo, liquidityUSD: 1000, priceUSD: 3)]
        let pool = ExplorePoolViewModel(poolId: "pool", title: "XOR / VAL", tvl: "$1,000", serialNumber: "",
                                        baseAssetId: StatsFixtures.xor, targetAssetId: StatsFixtures.val,
                                        baseAssetIcon: logo, targetAssetIcon: logo)
        let sheet = ExploreComparisonSheet(title: "Compare tokens")
        sheet.source = .init(stats: store, updates: Just(ExploreComparison(assets: assets, pools: [pool])).eraseToAnyPublisher())
        window.rootViewController = sheet
        sheet.loadViewIfNeeded()
        for _ in 0 ..< 200 where descendants(LitLineChart.self, in: sheet.view).filter({ !$0.points.isEmpty }).count < 2 {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        window.layoutIfNeeded()
        let charts = descendants(LitLineChart.self, in: sheet.view)
        XCTAssertEqual(charts.count, 2)
        XCTAssertTrue(charts.allSatisfy { $0.points.count > 2 && $0.bounds.width > 0 })
        let logos = descendants(UIImageView.self, in: sheet.view).filter { $0.accessibilityIdentifier == "compare.logo" }
        XCTAssertEqual(logos.compactMap(\.image?.size), [CGSize(width: 28, height: 28), CGSize(width: 28, height: 28)])
        let pools = descendants(UIButton.self, in: sheet.view).filter { $0.configuration?.title == pool.title }
        XCTAssertEqual(pools.compactMap(\.configuration?.image).count, 2, "The pool is in both columns, with its pair of logos")
        let picker = ComparisonTokenPicker(style: .insetGrouped)
        picker.catalog = ExploreComparison(assets: assets, pools: [])
        picker.tokens = assets
        picker.loadViewIfNeeded()
        for row in assets.indices {
            let cell = picker.tableView(picker.tableView, cellForRowAt: IndexPath(row: row, section: 0))
            XCTAssertEqual(cell.imageView?.image?.size, CGSize(width: 36, height: 36))
        }
        let selector = try XCTUnwrap(descendants(LitRangeControl.self, in: sheet.view).first)
        selector.select(0, animated: false)
        selector.sendActions(for: .valueChanged)
        let current = try XCTUnwrap(descendants(LitRangeControl.self, in: sheet.view).first)
        XCTAssertEqual(current.selectedIndex, 0)
        XCTAssertEqual(descendants(UIButton.self, in: sheet.view).filter {
            $0.accessibilityIdentifier?.hasPrefix("compare.token.") == true
        }.count, 2)
    }

    func testCompareKeepsDistinctIdsAndFindsBothSidesOfThePair() {
        let a = ExploreAssetViewModel(assetId: "a", symbol: "XOR")
        let b = ExploreAssetViewModel(assetId: "b", symbol: "XOR")
        let c = ExploreAssetViewModel(assetId: "c", symbol: "VAL")
        let pool = ExplorePoolViewModel(poolId: "pool", serialNumber: "", baseAssetId: "b", targetAssetId: "c")
        let catalog = ExploreComparison(assets: [a, a, b, c], pools: [pool])
        XCTAssertEqual(catalog.identifier(for: a), "a")
        XCTAssertNil(catalog.identifier(for: c))
        let first = ExploreAssetViewModel(assetId: "0x123400009999", symbol: "VAL")
        let second = ExploreAssetViewModel(assetId: "0x123411119999", symbol: "VAL")
        XCTAssertEqual(ExploreComparison(assets: [first, second], pools: []).identifier(for: first), first.assetId)
        XCTAssertEqual(catalog.pair(keeping: []), [a, b])
        XCTAssertEqual(catalog.pair(keeping: ["c", "a"]), [c, a])
        XCTAssertEqual(catalog.pair(keeping: ["removed", "b"]), [b, a])
        XCTAssertEqual(catalog.pools(for: "b"), [pool])
        XCTAssertEqual(catalog.pools(for: "c"), [pool])
        XCTAssertTrue(catalog.pools(for: "a").isEmpty)
    }

    // MARK: Activity

    func testTheActivityCardNamesEachColourWithItsCount() throws {
        func base(_ days: Double) -> TransactionBase {
            TransactionBase(txHash: UUID().uuidString, blockHash: "", fee: Amount(value: 250_000_000_000_000_000), status: .success,
                            timestamp: "\(Int(Date().timeIntervalSince1970 - days * 86_400))")
        }
        let rows: [Transaction] = [
            TransferTransaction(base: base(0), amount: Amount(value: 1), peer: "", transferType: .outcoming, tokenId: ""),
            TransferTransaction(base: base(1), amount: Amount(value: 1), peer: "", transferType: .outcoming, tokenId: ""),
            Swap(base: base(1), fromTokenId: "", toTokenId: "", fromAmount: Amount(value: 1), toAmount: Amount(value: 1), market: .smart)
        ]
        let card = ActivityStatsCard()
        show(card)
        card.show(try XCTUnwrap(ActivityStatistics(rows, isComplete: true, now: Date())), animated: false)
        let shown = texts(in: card)
        XCTAssertTrue(Set(["Last 30 days", "Transactions", "3", "Network fees", "0.75 XOR", "Sent", "2", "Received", "0", "Swapped", "Other"])
            .isSubset(of: shown), "\(shown)")
        let bars = try XCTUnwrap(descendants(LitBarChart.self, in: card).first)
        XCTAssertEqual(bars.bars.count, 30)
        bars.onSelect?(28)
        XCTAssertFalse(texts(in: card).contains("Last 30 days"))
        XCTAssertTrue(texts(in: card).contains("2"))
        XCTAssertTrue(texts(in: card).contains("0.5 XOR"))
        bars.onSelect?(nil)
        XCTAssertEqual(texts(in: card), shown)
        XCTAssertNotNil(bars.accessibilityChartDescriptor)
        let day = try XCTUnwrap(card.statistics?.days[28].start)
        var last: ActivityStatistics.Filter?
        card.onFilter = { last = $0 }
        card.selectDay(day)
        card.toggle(.swapped)
        XCTAssertEqual(last, ActivityStatistics.Filter(day: day, kind: .swapped))
        bars.onSelect?(29)
        bars.onSelect?(nil)
        XCTAssertEqual(card.filter.day, day, "Previewing another day preserves the pinned selection")
        card.selectDay(day)
        card.toggle(.swapped)
        XCTAssertEqual(last?.isActive, false)
        card.toggle(.received)
        card.show(nil, animated: false)
        XCTAssertNil(card.statistics)
        XCTAssertFalse(card.filter.isActive)
    }

    // MARK: Text

    func testRangesAreNamedInTheAppsLanguage() {
        XCTAssertEqual(StatsRange.allCases.map { $0.title(locale: Locale(identifier: "en_US")) }, ["24H", "7D", "30D", "1Y"])
        XCTAssertEqual(StatsRange.allCases.map { $0.spoken(locale: Locale(identifier: "en_US")) }, ["24 hours", "7 days", "30 days", "1 year"])
        for language in LocalizationManager.shared.availableLocalizations {
            let titles = StatsRange.allCases.map { $0.title(locale: Locale(identifier: language)) }
            XCTAssertEqual(Set(titles).count, 4, language); XCTAssertTrue(titles.allSatisfy { $0.count <= 9 && !$0.isEmpty }, "\(language): \(titles)")
        }
    }

    func testNewTextIsTranslatedEverywhere() {
        let keys = ["Volume", "Volume (24h)", "24h range", "SORA network", "Last 30 days", "Transactions", "Transactions (24h)", "Network fees",
                    "Liquidity", "Lowest", "Highest", "Your tokens now, at past prices", "Price changes by token",
                    "Value at past prices", "Clear filters", "Compare", "Compare tokens", "Select two tokens", "Price impact"]
        for language in ["ar", "de-DE", "ja", "ru", "zh-Hans", "tr", "he"] {
            for key in keys { XCTAssertNotEqual(WalletUX.text(key, language: language), key, "\(language): \(key)") }
        }
    }

    func testChartLabelsFollowTheLocaleAndTimeZoneAcrossMidnight() throws {
        let time = 1_704_067_200.0 // 2024-01-01 00:00 UTC
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let west = try XCTUnwrap(TimeZone(secondsFromGMT: -8 * 3600))
        for language in ["en_US", "de_DE", "ja_JP", "ar_SA", "en_US"] {
            let locale = Locale(identifier: language)
            func reference(_ template: String, _ zone: TimeZone = .current) -> String {
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.timeZone = zone
                formatter.setLocalizedDateFormatFromTemplate(template)
                return formatter.string(from: Date(timeIntervalSince1970: time))
            }
            for zone in [utc, west, utc] {
                XCTAssertEqual(StatsFormat.day(time, timeZone: zone, locale: locale), reference("MMMd", zone))
            }
            XCTAssertEqual(StatsFormat.moment(time, range: .week, locale: locale), reference("MMMdjmm"))
            XCTAssertEqual(StatsFormat.moment(time, range: .month, locale: locale), reference("yMMMd"))
            XCTAssertEqual(StatsFormat.start(time, range: .day, locale: locale), reference("jmm"))
            XCTAssertEqual(StatsFormat.start(time, range: .year, locale: locale), reference("yMMMd"))
        }
    }

    func testUnusableChartValuesAndMismatchedBarsAreNotAnnounced() {
        for value in [Double.nan, .infinity, -.infinity] {
            XCTAssertEqual(StatsFormat.moment(value, range: .day), "—")
            XCTAssertEqual(StatsFormat.compactFiat(value), "—")
            XCTAssertEqual(StatsFormat.percent(value), "—")
        }
        XCTAssertEqual(StatsFormat.percent(.greatestFiniteMagnitude), "—")
        for values: [Double] in [[1], [0, -1], [0, .nan], [.infinity, 0]] {
            XCTAssertNil(StatsSpeech.bars(title: "Volume", days: ["Monday", "Tuesday"],
                                          series: [("USD", values)], value: StatsFormat.compactFiat))
        }
        XCTAssertNotNil(StatsSpeech.bars(title: "Volume", days: ["Monday", "Tuesday"],
                                         series: [("USD", [0, 0])], value: StatsFormat.compactFiat))
    }

    func testFiguresAreShortenedWithoutBecomingWrong() {
        // Match PortfolioFormat's half-even rounding at the 12.345K tie.
        XCTAssertEqual([0, 12.5, 9_999.99, 12_345, 1_320_000, 2_500_000_000].map(StatsFormat.compactFiat),
                       ["$0.00", "$12.50", "$9,999.99", "$12.34K", "$1.32M", "$2.5B"])
    }
}
