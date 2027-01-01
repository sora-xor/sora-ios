// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraFoundation
@testable import SoraPassport
import XCTest
import UIKit

final class PortfolioMemorySlots: PortfolioSlotStoring {
    var store: [String: [String: Int]] = [:]

    func slots(scope: PortfolioScope, lens: PortfolioLens) -> [String: Int]? {
        store[scope.storageKey + "|" + lens.rawValue]
    }

    func setSlots(_ slots: [String: Int], scope: PortfolioScope, lens: PortfolioLens) {
        store[scope.storageKey + "|" + lens.rawValue] = slots
    }
}

@MainActor
final class PortfolioFakeSource: PortfolioDataSource {
    var snapshot: PortfolioSnapshot
    var onChange: ((PortfolioSnapshot) -> Void)?
    var isSample: Bool { false }
    private(set) var started = 0
    private(set) var stopped = 0
    private(set) var refreshed = 0

    init(_ snapshot: PortfolioSnapshot) {
        self.snapshot = snapshot
    }

    func start() { started += 1 }
    func stop() { stopped += 1 }
    func refreshAll() { refreshed += 1 }
    func asset(_ id: String) -> (symbol: String, icon: String?)? { nil }

    func publish(_ snapshot: PortfolioSnapshot) {
        self.snapshot = snapshot
        onChange?(snapshot)
    }
}

final class PortfolioPresenterTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_031)
    private var language: String!

    override func setUp() {
        super.setUp()
        // These tests read the English copy; a new simulator starts in the Mac's language.
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        PortfolioFormat.locale = Locale(identifier: "en_US")
    }

    override func tearDown() {
        LocalizationManager.shared.selectedLocalization = language
        super.tearDown()
    }

    private func render(_ snapshot: PortfolioSnapshot = PortfolioFixtures.snapshot(),
                        scope: PortfolioScope = .allWallets, lens: PortfolioLens = .tokens,
                        expanded: Set<String> = [], highlighted: String? = nil) -> PortfolioRender {
        PortfolioPresenter.render(snapshot, state: PortfolioPresentationState(scope: scope, lens: lens, expanded: expanded,
                                                                              highlighted: highlighted),
                                  store: PortfolioMemorySlots(), now: now)
    }

    func testChartReceivesTheExactScopedTotalBeforeDisplayRounding() {
        let base = PortfolioFixtures.snapshot()
        let snapshot = PortfolioSnapshot(wallets: base.wallets, holdings: base.holdings + [
            PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.pswap, "1")
        ], networks: base.networks, swapsAvailable: true, swapDisclaimerAccepted: true, liveNetworks: base.liveNetworks)
        let result = render(snapshot, scope: .wallet("A"))
        XCTAssertEqual(result.total, Decimal(string: "400.0005"))
        XCTAssertEqual(result.hero.totalWhole + result.hero.totalFraction, "$400.00")
    }

    func testHeroShowsTotalChangeCaptionAndFreshness() {
        let hero = render().hero
        XCTAssertEqual(hero.scopeTitle, "All wallets")
        XCTAssertEqual(hero.totalWhole + hero.totalFraction, "$1,600.00")
        XCTAssertEqual(hero.totalFraction, ".00")
        XCTAssertEqual(hero.direction, .up)
        XCTAssertTrue(hero.changeAmount?.hasPrefix("+$") ?? false)
        XCTAssertEqual(hero.caption, "1 hidden, 1 unpriced, 1 testnet not included")
        XCTAssertEqual(hero.chipText, "LIVE · 31s")
        XCTAssertEqual(hero.chipTone, .live)
        XCTAssertTrue(hero.canChangeScope)
        XCTAssertEqual(hero.sky.rings.groups.map(\.title), ["ETH", "XOR"])
        XCTAssertEqual(hero.sky.rings.groups.map(\.sweep).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertTrue(hero.accessibilityTotal.contains("$1,600.00"))
    }

    func testLegendChipsCarryFullLabelsAndOpenTokensOnlyInTheTokenLens() {
        let tokens = render().hero.legend
        XCTAssertEqual(tokens.map(\.title), ["ETH", "XOR"])
        XCTAssertEqual(tokens.first?.percent, "63%")
        XCTAssertEqual(tokens.first?.accessibilityLabel, "ETH, 63%, $1,000.00")
        XCTAssertTrue(tokens.allSatisfy(\.opensToken))
        let networks = render(lens: .networks).hero.legend
        XCTAssertEqual(networks.map(\.title), ["SORA2"])
        XCTAssertFalse(networks.contains { $0.opensToken })
    }

    /// Wallet A: on SORA2 400 XOR and 100 VAL in dollars, on SORA Nexus 300 XOR.
    private func twoNetworks() -> PortfolioSnapshot {
        PortfolioSnapshot(wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true, networks: [.sora2, .minamoto])],
                          holdings: [PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.xor, "100000"),
                                     PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.val, "5000"),
                                     PortfolioFixtures.holding("A", .minamoto, PortfolioFixtures.xor, "75000")],
                          networks: [.sora2, .minamoto], swapsAvailable: true, swapDisclaimerAccepted: true,
                          liveNetworks: [.sora2, .minamoto])
    }

    func testTheOuterRingLaysEachTokenAlongTheNetworkItIsOn() throws {
        let rings = render(twoNetworks(), scope: .wallet("A")).hero.sky.rings
        XCTAssertEqual(rings.networks.map(\.network), [.sora2, .minamoto])
        XCTAssertEqual(rings.networks.map(\.title), ["SORA2", "SORA Nexus"])
        XCTAssertEqual(rings.groups.map(\.title), ["XOR", "VAL", "XOR"])
        XCTAssertEqual(rings.groups.map(\.network), [.sora2, .sora2, .minamoto])
        XCTAssertEqual(rings.groups.map(\.sweep), [0.5, 0.125, 0.375])
        XCTAssertEqual(rings.groups.map(\.start), [0, 0.5, 0.625])
        // A network spans exactly what lies on it, and the two rings close together.
        XCTAssertEqual(rings.networks.map(\.start), [0, 0.625])
        XCTAssertEqual(rings.networks.map(\.sweep), [0.625, 0.375])
        // The same token has the same colour wherever it is; a network's shade is never a token's.
        XCTAssertEqual(rings.groups[0].slot, rings.groups[2].slot)
        XCTAssertEqual(rings.networks.map(\.slot), [.network(0), .network(1)])
        XCTAssertNotNil(rings.groups[0].icon)
        XCTAssertNil(rings.networks[0].icon)
    }

    func testNetworkChipsFollowTheTokenChipsOnceThereIsMoreThanOneNetwork() {
        XCTAssertEqual(render().hero.legend.map(\.title), ["ETH", "XOR"], "everything is on SORA2: the ring says so")
        let legend = render(twoNetworks(), scope: .wallet("A")).hero.legend
        XCTAssertEqual(legend.map(\.title), ["XOR", "VAL", "SORA2", "SORA Nexus"])
        XCTAssertEqual(legend.map(\.percent), ["88%", "12%", "63%", "37%"])
        XCTAssertEqual(legend.last?.accessibilityLabel, "SORA Nexus, 37%, $300.00")
        XCTAssertEqual(legend.map(\.opensToken), [true, true, false, false])
    }

    func testAHighlightedNetworkKeepsWhatLiesOnItAndATokenKeepsItsNetworks() {
        let nexus = PortfolioNetwork.minamoto.rawValue
        let sky = render(twoNetworks(), scope: .wallet("A"), highlighted: nexus).hero.sky
        XCTAssertEqual(sky.highlightedKey, nexus)
        func lit(_ key: String?) -> ([Bool], [Bool]) {
            (sky.rings.groups.map { sky.rings.isLit($0, highlighting: key) },
             sky.rings.networks.map { sky.rings.isLit($0, highlighting: key) })
        }
        XCTAssertTrue(lit(nil) == ([true, true, true], [true, true]))
        XCTAssertTrue(lit(nexus) == ([false, false, true], [false, true]))
        XCTAssertTrue(lit(PortfolioFixtures.val.id) == ([false, true, false], [true, false]))
        XCTAssertTrue(lit(PortfolioFixtures.xor.id) == ([true, false, true], [true, true]))
        XCTAssertNil(render(twoNetworks(), scope: .wallet("A"), highlighted: PortfolioNetwork.taira.rawValue).hero.sky.highlightedKey)
    }

    private func stretch(_ network: PortfolioNetwork, _ values: [String]) -> PortfolioRings.Stretch {
        PortfolioRings.Stretch(network: network, slot: .network(0), title: network.rawValue, entries: values.enumerated().map {
            PortfolioRings.Entry(key: "\(network.rawValue)-\($0.offset)", slot: .slot(0), icon: nil, title: "",
                                 value: Decimal(string: $0.element)!)
        })
    }

    func testPiecesTooNarrowToSeeAreLeftOutAndTheRestClosesTheRing() {
        let rings = PortfolioRings(stretches: [stretch(.sora2, ["900", "97", "0.5", "0"]), stretch(.minamoto, ["2.5"])])
        XCTAssertEqual(rings.groups.map(\.key), ["sora2-0", "sora2-1"])
        XCTAssertEqual(rings.networks.map(\.network), [.sora2])
        XCTAssertEqual(rings.groups.last?.end ?? 0, 1, accuracy: 1e-9)
        XCTAssertEqual(rings.networks.last?.end ?? 0, 1, accuracy: 1e-9)
        XCTAssertTrue(PortfolioRings(stretches: [stretch(.sora2, ["0"])]).isEmpty)
        XCTAssertTrue(PortfolioRings(stretches: []).isEmpty)
        XCTAssertEqual(PortfolioRings(stretches: [stretch(.sora2, ["0.00000001"])]).groups.map(\.sweep), [1])
    }

    func testRingDoesNotRedistributeAnInvalidEntry() {
        let invalid = PortfolioRings.Entry(key: "invalid", slot: .slot(1), icon: nil, title: "", value: .nan)
        let broken = PortfolioRings.Stretch(network: .minamoto, slot: .network(1), title: "", entries: [invalid])
        XCTAssertTrue(PortfolioRings(stretches: [stretch(.sora2, ["1"]), broken]).isEmpty)
    }

    func testPastTheLimitTheSmallestPiecesGoWhicheverNetworkTheyAreOn() {
        let many = (1...9).map { String($0 * 10) }
        let rings = PortfolioRings(stretches: [stretch(.sora2, many), stretch(.minamoto, many)])
        XCTAssertEqual(rings.groups.count, PortfolioRings.groupLimit)
        XCTAssertEqual(rings.groups.map(\.sweep).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(rings.groups.map(\.key), (3...8).map { "sora2-\($0)" } + (3...8).map { "minamoto-\($0)" })
        XCTAssertEqual(rings.networks.map(\.sweep), [0.5, 0.5])
        for (piece, next) in zip(rings.groups, rings.groups.dropFirst()) { XCTAssertEqual(piece.end, next.start, accuracy: 1e-9) }
    }

    /// Token rows read like any asset list: the symbol over the token's name. A token whose name
    /// is its symbol keeps the network or wallet count instead of repeating itself.
    func testTokenRowsShowTheTokenName() {
        let sora = PortfolioToken(id: PortfolioFixtures.xor.id, symbol: "XOR", name: "SORA", icon: nil,
                                  priceUSD: Decimal(string: "0.004"), change24h: nil, isSwappable: true)
        let named = PortfolioSnapshot(
            wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true, networks: [.sora2, .taira])],
            holdings: [PortfolioFixtures.holding("A", .sora2, sora, "100000"),
                       PortfolioFixtures.holding("A", .taira, sora, "5000"),
                       PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.eth, "0.5")],
            networks: [.sora2, .minamoto, .taira], swapsAvailable: true, swapDisclaimerAccepted: true,
            liveNetworks: [.sora2, .taira])
        let rows = render(named, scope: .wallet("A")).list.rows
        XCTAssertEqual(rows.first { $0.key == sora.id }?.title, "XOR")
        XCTAssertEqual(rows.first { $0.key == sora.id }?.subtitle, "SORA")
        XCTAssertEqual(rows.first { $0.key == PortfolioFixtures.eth.id }?.subtitle, "SORA2")
    }

    func testWalletsLensOnlyInAllWallets() {
        XCTAssertEqual(render().list.lenses, [.tokens, .networks, .wallets])
        let single = render(scope: .wallet("A"), lens: .wallets)
        XCTAssertEqual(single.list.lenses, [.tokens, .networks])
        XCTAssertEqual(single.list.lens, .tokens)
    }

    func testTokenRowsSubtitleDotsAndExpansion() {
        let xorId = PortfolioFixtures.xor.id
        let rows = render(expanded: [xorId]).list.rows
        let xor = rows.first { $0.key == xorId }
        XCTAssertEqual(xor?.subtitle, "2 networks")
        XCTAssertEqual(xor?.walletDots.count, 2)
        XCTAssertEqual(xor?.isExpandable, true)
        XCTAssertEqual(xor?.children.map(\.title), ["SORA2", "SORA2", "Taira"])
        XCTAssertEqual(xor?.children.last?.tag, .network(.testnet), "The app's Testnet tag")
        XCTAssertEqual(xor?.children.first?.tag, .swapReady)
        XCTAssertEqual(xor?.change, "▲ +3.4%")
        let eth = rows.first { $0.key == PortfolioFixtures.eth.id }
        XCTAssertEqual(eth?.subtitle, "SORA2")
        XCTAssertEqual(eth?.isExpandable, false)
        XCTAssertEqual(eth?.value, "0.5 ETH", "The token amount is the row's number")
        XCTAssertEqual(eth?.detail, "$1,000.00", "The dollar value is the small line under it")
        XCTAssertEqual(xor?.value, "150,000 XOR", "Mainnet holdings add up; the testnet amount is not counted")
        XCTAssertEqual(xor?.detail, "$600.00")
        XCTAssertEqual(xor?.accessibilityLabel, "XOR, 150,000 XOR, $600.00, 2 networks, ▲ +3.4%",
                       "VoiceOver reads the amount before its dollar value")
        let sora2 = xor?.children.first { $0.detail == "$400.00" }
        XCTAssertEqual(sora2?.value, "100,000 XOR")
        XCTAssertEqual(xor?.children.last?.value, "5,000 XOR")
        XCTAssertEqual(xor?.children.last?.detail, "", "No dash under a testnet amount")
        let meme = rows.first { $0.key == PortfolioFixtures.meme.id }
        XCTAssertEqual(meme?.value, "77 MEME", "Without a price the amount stands alone")
        XCTAssertEqual(meme?.detail, "")
        XCTAssertNil(meme?.change, "Flat or unknown change is hidden")
        // A single wallet's scope shows no wallet dots.
        XCTAssertTrue(render(scope: .wallet("A")).list.rows.allSatisfy { $0.walletDots.isEmpty })
    }

    func testWalletRowsLinkToTheWalletAlone() {
        let rows = render(lens: .wallets, expanded: ["A"]).list.rows
        XCTAssertEqual(rows.map(\.title), ["Beta", "Alpha"])
        XCTAssertEqual(rows.last?.link, "Open Alpha alone")
        XCTAssertTrue(rows.last?.subtitle.hasPrefix("25% · ") ?? false, "Share and networks under the name")
        XCTAssertTrue(rows.last?.detail.hasPrefix("LIVE") ?? false, "Freshness under the total")
    }

    func testEmptyWalletShowsTheSkyWithoutTheFan() {
        let empty = PortfolioSnapshot(wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true)],
                                      holdings: [], networks: [.sora2], swapsAvailable: true,
                                      swapDisclaimerAccepted: false, liveNetworks: [.sora2])
        let result = render(empty, scope: .wallet("A"))
        XCTAssertTrue(result.hero.isEmpty)
        XCTAssertTrue(result.hero.sky.rings.isEmpty)
        XCTAssertTrue(result.hero.legend.isEmpty)
        XCTAssertTrue(result.hero.canChangeScope, "The Wallets sheet is the way to Manage wallets")
        XCTAssertEqual(result.list.emptyText, "No balance yet")
    }

    private func oneWallet(_ holdings: [PortfolioHolding], freshness: PortfolioFreshness = .live(Date(timeIntervalSince1970: 1_000)))
        -> PortfolioSnapshot {
        PortfolioSnapshot(wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true, freshness: freshness)],
                          holdings: holdings, networks: [.sora2], swapsAvailable: true,
                          swapDisclaimerAccepted: true, liveNetworks: [.sora2])
    }

    func testHoldingsWithoutAnyPriceNeverShowAZeroTotal() {
        let unpriced = PortfolioFixtures.token("0xaa", "XOR", nil, nil)
        let snapshot = oneWallet([PortfolioFixtures.holding("A", .sora2, unpriced, "100")])
        let result = render(snapshot, scope: .wallet("A"))
        XCTAssertEqual(result.hero.totalWhole + result.hero.totalFraction, "—")
        XCTAssertEqual(result.hero.caption, WalletUX.priceUnavailableText)
        XCTAssertTrue(result.hero.isDimmed)
        XCTAssertFalse(result.hero.isEmpty)
        XCTAssertNil(result.hero.changeAmount)
        XCTAssertTrue(result.hero.sky.rings.isEmpty)
        XCTAssertEqual(result.list.rows.first?.value, "100 XOR")
        XCTAssertEqual(result.list.rows.first?.detail, "", "No price note under the amount")
        XCTAssertEqual(PortfolioPresenter.totalText(snapshot, scope: .wallet("A")), "—")
    }

    /// A positive amount too small for the digits an amount is written with says so; it never reads
    /// "0", which would mean the holding is empty.
    func testAPositiveAmountBelowTheSmallestStepIsNotWrittenAsZero() {
        XCTAssertEqual(PortfolioFormat.smallestAmountStep, Decimal(string: "0.000001"))
        XCTAssertEqual(PortfolioFormat.amount(0, symbol: "XOR"), "0 XOR", "Zero stays zero")
        XCTAssertEqual(PortfolioFormat.amount(Decimal(string: "0.0000009")!, symbol: "XOR"), AmountThreshold.written(step: "0.000001") + " XOR")
        XCTAssertEqual(PortfolioFormat.amount(Decimal(string: "0.000000000000000001")!, symbol: "XOR"), AmountThreshold.written(step: "0.000001") + " XOR")
        XCTAssertEqual(PortfolioFormat.amount(Decimal(string: "0.000001")!, symbol: "XOR"), "0.000001 XOR",
                       "Exactly the step is written as it is")
        PortfolioFormat.locale = Locale(identifier: "de_DE")
        defer { PortfolioFormat.locale = Locale(identifier: "en_US") }
        XCTAssertEqual(PortfolioFormat.amount(Decimal(string: "0.0000001")!, symbol: "XOR"),
                       AmountThreshold.written(step: "0,000001") + " XOR",
                       "The locale's decimal separator")
    }

    /// A row, and VoiceOver, show the threshold for a dust holding; a negative amount never makes a row.
    func testADustHoldingRowShowsTheThresholdAndANegativeOneNoRow() {
        let snapshot = oneWallet([PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.eth, "0.0000001"),
                                  PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.val, "-1")])
        let rows = render(snapshot, scope: .wallet("A")).list.rows
        XCTAssertEqual(rows.map(\.title), ["ETH"], "A negative amount is not listed")
        XCTAssertEqual(rows.first?.value, AmountThreshold.written(step: "0.000001") + " ETH")
        let spoken = rows.first?.accessibilityLabel ?? ""
        XCTAssertTrue(spoken.contains("less than 0.000001 ETH"), spoken)
        XCTAssertFalse(spoken.contains(AmountThreshold.start), "VoiceOver gets words, not the sign")
    }

    /// In Arabic the sign and its number are one left-to-right isolate, so the line cannot flip them.
    func testTheThresholdKeepsItsOrderInARightToLeftLanguage() {
        PortfolioFormat.locale = Locale(identifier: "ar")
        defer { PortfolioFormat.locale = Locale(identifier: "en_US") }
        let text = PortfolioFormat.amount(Decimal(string: "0.0000001")!, symbol: "XOR")
        XCTAssertTrue(text.hasPrefix(AmountThreshold.start), text)
        XCTAssertTrue(text.hasSuffix(AmountThreshold.end + " XOR"), text)
        XCTAssertEqual(AmountThreshold.start, "\u{2066}<", "Left-to-right isolate, then the sign")
        XCTAssertEqual(AmountThreshold.end, "\u{2069}", "Pop directional isolate")
    }

    func testTheSpokenThresholdIsLocalized() {
        XCTAssertEqual(AmountThreshold.spoken(AmountThreshold.written(step: "0.001") + " XOR"), "less than 0.001 XOR")
        XCTAssertEqual(AmountThreshold.spoken("XOR " + AmountThreshold.written(step: "0.001")), "XOR less than 0.001")
        XCTAssertEqual(AmountThreshold.spoken("12 XOR"), "12 XOR", "Other text is left alone")
        LocalizationManager.shared.selectedLocalization = "de-DE"
        XCTAssertEqual(AmountThreshold.spoken(AmountThreshold.written(step: "0,001") + " XOR"), "weniger als 0,001 XOR")
        LocalizationManager.shared.selectedLocalization = "ja"
        XCTAssertEqual(AmountThreshold.spoken(AmountThreshold.written(step: "0.001") + " XOR"), "0.001未満 XOR")
        LocalizationManager.shared.selectedLocalization = "en"
    }

    func testRowNumbersPutTheTokenAmountOverItsDollarValue() {
        let priced = PortfolioPresenter.rowNumbers(value: "$400.00", amount: "100,000 XOR")
        XCTAssertEqual(priced.value, "100,000 XOR")
        XCTAssertEqual(priced.detail, "$400.00")
        let unpriced = PortfolioPresenter.rowNumbers(value: PortfolioStrings.noPrice, amount: "77 MEME")
        XCTAssertEqual(unpriced.value, "77 MEME")
        XCTAssertEqual(unpriced.detail, "", "No price note under the amount")
        let testnet = PortfolioPresenter.rowNumbers(value: "—", amount: "5,000 XOR")
        XCTAssertEqual(testnet.value, "5,000 XOR")
        XCTAssertEqual(testnet.detail, "", "No dash under a testnet amount")
        let zero = PortfolioPresenter.rowNumbers(value: "$0.00", amount: "10 ZED")
        XCTAssertEqual(zero.value, "10 ZED")
        XCTAssertEqual(zero.detail, "$0.00", "A priced holding worth nothing still says so")
        XCTAssertEqual(PortfolioPresenter.spokenNumbers(value: "$400.00", amount: "100,000 XOR"), "100,000 XOR, $400.00")
        XCTAssertEqual(PortfolioPresenter.spokenNumbers(value: "—", amount: "5,000 XOR"), "5,000 XOR")
    }

    func testRowBuildersPutTheAmountFirstForPricedUnpricedTestnetAndZeroValue() {
        let zed = PortfolioFixtures.token("0xbb", "ZED", "0", nil)
        let snapshot = PortfolioSnapshot(
            wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true, networks: [.sora2, .taira])],
            holdings: [PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.eth, "0.5"),
                       PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.meme, "77"),
                       PortfolioFixtures.holding("A", .taira, PortfolioFixtures.val, "300"),
                       PortfolioFixtures.holding("A", .sora2, zed, "10")],
            networks: [.sora2, .taira], swapsAvailable: true, swapDisclaimerAccepted: true,
            liveNetworks: [.sora2, .taira])
        func numbers(_ rows: [PortfolioRow], _ title: String) -> [String]? {
            rows.first { $0.title == title }.map { [$0.value, $0.detail] }
        }
        let tokens = render(snapshot, scope: .wallet("A")).list.rows
        XCTAssertEqual(numbers(tokens, "ETH"), ["0.5 ETH", "$1,000.00"])
        XCTAssertEqual(numbers(tokens, "MEME"), ["77 MEME", ""])
        XCTAssertEqual(numbers(tokens, "VAL"), ["300 VAL", ""])
        XCTAssertEqual(numbers(tokens, "ZED"), ["10 ZED", "$0.00"])

        func children(_ lens: PortfolioLens, key: String) -> [[String]] {
            let rows = render(snapshot, scope: .allWallets, lens: lens, expanded: [key]).list.rows
            return rows.first { $0.key == key }?.children.map { [$0.title, $0.value, $0.detail] } ?? []
        }
        let sora2 = children(.networks, key: PortfolioNetwork.sora2.rawValue)
        XCTAssertTrue(sora2.contains(["ETH", "0.5 ETH", "$1,000.00"]), "\(sora2)")
        XCTAssertTrue(sora2.contains(["MEME", "77 MEME", ""]), "\(sora2)")
        XCTAssertTrue(sora2.contains(["ZED", "10 ZED", "$0.00"]), "\(sora2)")
        let wallet = children(.wallets, key: "A")
        XCTAssertTrue(wallet.contains(["ETH", "0.5 ETH", "$1,000.00"]), "\(wallet)")
        XCTAssertTrue(wallet.contains(["VAL", "300 VAL", ""]), "\(wallet)")
        let network = render(snapshot, scope: .allWallets, lens: .networks).list.rows
            .first { $0.key == PortfolioNetwork.sora2.rawValue }
        XCTAssertEqual(network?.value, "$1,000.00", "A network's total stays its fiat sum")
    }

    func testTestnetHoldingsAloneShowADashAndTheNoteNotAZero() {
        let snapshot = oneWallet([PortfolioFixtures.holding("A", .taira, PortfolioFixtures.xor, "100")])
        let hero = render(snapshot, scope: .wallet("A")).hero
        XCTAssertEqual(hero.totalWhole + hero.totalFraction, "—")
        XCTAssertEqual(hero.caption, PortfolioStrings.testnetNoValue)
        XCTAssertTrue(hero.isDimmed)
        XCTAssertFalse(hero.isEmpty)
        XCTAssertNil(hero.changeAmount)
        XCTAssertTrue(hero.sky.rings.isEmpty)
        XCTAssertEqual(PortfolioPresenter.totalText(snapshot, scope: .wallet("A")), "—")
    }

    func testATestnetHoldingBesideACountedOneStaysANote() {
        let snapshot = oneWallet([PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.xor, "100000"),
                                  PortfolioFixtures.holding("A", .taira, PortfolioFixtures.xor, "100")])
        let hero = render(snapshot, scope: .wallet("A")).hero
        XCTAssertEqual(hero.totalWhole + hero.totalFraction, "$400.00")
        XCTAssertEqual(hero.caption, "1 testnet not included")
        XCTAssertEqual(PortfolioPresenter.totalText(snapshot, scope: .wallet("A")), "$400.00")
    }

    func testWithoutAnyTokensChangeTheHeroStatesNoChange() {
        let snapshot = oneWallet([PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.pswap, "100000")])
        let hero = render(snapshot, scope: .wallet("A")).hero
        XCTAssertEqual(hero.totalWhole + hero.totalFraction, "$50.00")
        XCTAssertNil(hero.changeAmount, "No \"+$0.00\" for a change nobody has seen")
        XCTAssertNil(hero.changePercent)
    }

    func testWithoutPricesXorAndTheDefaultTokensComeFirst() {
        func token(_ id: WalletAssetId?, _ symbol: String) -> PortfolioToken {
            PortfolioFixtures.token(id?.rawValue ?? "0x" + symbol, symbol, nil, nil)
        }
        let holdings = [token(nil, "APOLLO"), token(.val, "VAL"), token(nil, "CERES"), token(.xor, "XOR"), token(.pswap, "PSWAP")]
            .map { PortfolioFixtures.holding("A", .sora2, $0, "5") }
        XCTAssertEqual(render(oneWallet(holdings), scope: .wallet("A")).list.rows.map(\.title),
                       ["XOR", "VAL", "PSWAP", "APOLLO", "CERES"])
    }

    func testAWalletThatCouldNotBeReadIsNotAnEmptyWallet() {
        let snapshot = oneWallet([], freshness: PortfolioFreshness(state: .partial, updatedAt: nil, unreachable: [.sora2]))
        let result = render(snapshot, scope: .wallet("A"))
        XCTAssertFalse(result.hero.isEmpty, "No \"Your wallet is ready\" for a balance nobody has seen")
        XCTAssertEqual(result.hero.totalWhole + result.hero.totalFraction, "—")
        XCTAssertEqual(result.hero.caption, WalletUX.balanceUnavailableText)
        XCTAssertEqual(result.list.emptyText, WalletUX.balanceUnavailableText)
        XCTAssertEqual(PortfolioPresenter.totalText(snapshot, scope: .wallet("A")), "—")
    }

    func testAnEmptyWalletThatWasReadStillTotalsZero() {
        XCTAssertEqual(PortfolioPresenter.totalText(oneWallet([]), scope: .wallet("A")), "$0.00")
    }

    func testSavedBalancesShowWithTheirAgeDuringTheFirstRead() {
        var saved = PortfolioFixtures.snapshot(freshnessB: .saved(Date(timeIntervalSince1970: 0)))
        saved.isLoading = true
        let hero = render(saved).hero
        XCTAssertFalse(hero.isLoading)
        XCTAssertEqual(hero.totalWhole + hero.totalFraction, "$1,600.00")
        XCTAssertTrue(hero.chipText.hasPrefix("SAVED"), hero.chipText)
    }

    func testAWalletNotReadYetHasNoChipDuringTheFirstRead() {
        let unpriced = PortfolioFixtures.token("0xaa", "XOR", nil, nil)
        var snapshot = oneWallet([PortfolioFixtures.holding("A", .sora2, unpriced, "1")], freshness: .offline)
        snapshot.isLoading = true
        XCTAssertEqual(render(snapshot, scope: .wallet("A")).hero.chipText, "")
    }

    func testDetailWithoutAPriceShowsAmountsAndNoShare() {
        let unpriced = PortfolioFixtures.token("0xaa", "XOR", nil, nil)
        let model = PortfolioDetailPresenter.model(tokenId: unpriced.id, selectedHoldingId: nil,
                                                   snapshot: oneWallet([PortfolioFixtures.holding("A", .sora2, unpriced, "100")]),
                                                   scope: .wallet("A"), walletSlots: [:])
        XCTAssertEqual(model?.value, WalletUX.priceUnavailableText)
        XCTAssertEqual(model?.share, "", "No \"0% of this wallet\"")
        XCTAssertEqual(model?.holdings.first?.amount, "100 XOR")
        XCTAssertEqual(model?.holdings.first?.value, "", "No price note under the amount")
        XCTAssertEqual(model?.holdings.first?.accessibilityLabel, "SORA2, Alpha, 100 XOR, Transferable 100")
        let priced = PortfolioDetailPresenter.model(
            tokenId: PortfolioFixtures.eth.id, selectedHoldingId: nil,
            snapshot: oneWallet([PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.eth, "0.5")]),
            scope: .wallet("A"), walletSlots: [:])
        XCTAssertEqual(priced?.holdings.first?.amount, "0.5 ETH")
        XCTAssertEqual(priced?.holdings.first?.value, "$1,000.00")
        XCTAssertEqual(priced?.holdings.first?.accessibilityLabel, "SORA2, Alpha, 0.5 ETH, $1,000.00, Transferable 0.5")
    }

    func testOldPricesSayHowOldTheyAre() {
        var snapshot = PortfolioFixtures.snapshot()
        let date = Date(timeIntervalSince1970: 500)
        snapshot.pricesAsOf = date
        XCTAssertEqual(render(snapshot).hero.caption,
                       WalletUX.pricesAsOfText(date) + " · 1 hidden, 1 unpriced, 1 testnet not included")
    }

    func testNetworkRowsTakeTheAppsNamesTagsAndOrder() {
        let base = PortfolioFixtures.snapshot()
        let wallets = [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true, networks: [.sora2, .minamoto, .taira]),
                       PortfolioFixtures.wallet("B", "Beta", order: 1)]
        func snapshot(live: Set<PortfolioNetwork>) -> PortfolioSnapshot {
            PortfolioSnapshot(wallets: wallets, holdings: base.holdings, networks: [.taira, .minamoto, .sora2],
                              swapsAvailable: true, swapDisclaimerAccepted: true, liveNetworks: live)
        }
        let rows = render(snapshot(live: [.sora2, .taira]), lens: .networks).list.rows
        XCTAssertEqual(rows.map(\.title), ["SORA2", "SORA Nexus", "Taira"],
                       "WalletNetworkDirectory order: main, mainnets not live yet, testnets")
        XCTAssertEqual(rows.map(\.tag), [.network(.main), .network(.comingSoon), .network(.testnet)])
        XCTAssertEqual(rows[1].subtitle, WalletUX.text("Address ready"), "A network that is not live yet only has an address")
        let live = render(snapshot(live: [.sora2, .minamoto, .taira]), lens: .networks).list.rows
        XCTAssertNil(live.first { $0.key == PortfolioNetwork.minamoto.rawValue }?.tag, "A live mainnet has no tag")
    }

    func testFirstReadShowsNeitherTheEmptyStateNorOffline() {
        var loading = PortfolioSnapshot(wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true)],
                                        holdings: [], networks: [.sora2], swapsAvailable: true,
                                        swapDisclaimerAccepted: false, liveNetworks: [.sora2])
        loading.isLoading = true
        let result = render(loading, scope: .wallet("A"))
        XCTAssertTrue(result.hero.isLoading)
        XCTAssertFalse(result.hero.isEmpty, "No \"Your wallet is ready\" before the first read")
        XCTAssertEqual(result.hero.chipText, "", "No OFFLINE chip for a wallet not read yet")
        XCTAssertEqual(result.hero.totalWhole, "—")
        XCTAssertTrue(result.hero.sky.rings.isEmpty)
        XCTAssertEqual(result.list.emptyText, "Reading balances…")
        // Holdings already known (an earlier read) are shown as they are.
        var known = PortfolioFixtures.snapshot()
        known.isLoading = true
        XCTAssertFalse(render(known).hero.isLoading)
    }

    func testDetailModelForWhereItLives() {
        let model = PortfolioDetailPresenter.model(tokenId: PortfolioFixtures.xor.id, selectedHoldingId: nil,
                                                   snapshot: PortfolioFixtures.snapshot(), scope: .allWallets,
                                                   walletSlots: [:])
        XCTAssertEqual(model?.symbol, "XOR")
        XCTAssertEqual(model?.counts, "3 HOLDINGS · 2 NETWORKS")
        XCTAssertEqual(model?.share, "38% of all wallets")
        XCTAssertEqual(model?.places.map(\.network), [.sora2], "test money is in the list, not on the ring")
        XCTAssertEqual(model?.rings.groups.map(\.sweep), [1])
        XCTAssertEqual(model?.rings.groups.map(\.title), ["SORA2"])
        XCTAssertEqual(model?.rings.networks, [], "one ring says it")
        XCTAssertEqual(model?.panel?.primary.kind, .swap)
        XCTAssertEqual(model?.panel?.locked, "10,000 XOR")
        XCTAssertNil(model?.panel?.switchNote)
        let beta = PortfolioDetailPresenter.model(tokenId: PortfolioFixtures.xor.id,
                                                  selectedHoldingId: "B|sora2|\(PortfolioFixtures.xor.id)",
                                                  snapshot: PortfolioFixtures.snapshot(), scope: .allWallets,
                                                  walletSlots: [:])
        XCTAssertEqual(beta?.panel?.switchNote, "This is in Beta. We switch to it first.")
        // The Polkaswap card follows the selected SORA2 holding, not the largest one.
        XCTAssertEqual(beta?.polkaswap.holdingId, "B|sora2|\(PortfolioFixtures.xor.id)")
        XCTAssertEqual(beta?.polkaswap.checks.first?.text, "SORA2 account in Beta")
        let taira = PortfolioDetailPresenter.model(tokenId: PortfolioFixtures.xor.id,
                                                   selectedHoldingId: "A|taira|\(PortfolioFixtures.xor.id)",
                                                   snapshot: PortfolioFixtures.snapshot(), scope: .allWallets,
                                                   walletSlots: [:])
        XCTAssertEqual(taira?.panel?.route.style, .test)
        XCTAssertEqual(taira?.panel?.route.text, PortfolioStrings.testnetNoValue)
    }

    func testDetailShareIncludesOtherTokensAndObeysWalletScope() throws {
        let snapshot = PortfolioFixtures.snapshot()
        let detail = try XCTUnwrap(PortfolioDetailPresenter.model(tokenId: PortfolioFixtures.xor.id,
            selectedHoldingId: "B|sora2|\(PortfolioFixtures.xor.id)", snapshot: snapshot,
            scope: .wallet("A"), walletSlots: ["A": .slot(2)]))
        XCTAssertEqual(detail.share, "100% of this wallet")
        XCTAssertEqual(detail.panel?.holdingId, "A|sora2|\(PortfolioFixtures.xor.id)")
        XCTAssertEqual(detail.holdings.map(\.walletSlot), [.slot(2), .slot(2)])
        XCTAssertEqual(detail.places.map(\.holdingId), ["A|sora2|\(PortfolioFixtures.xor.id)"])
        XCTAssertNil(PortfolioDetailPresenter.model(tokenId: PortfolioFixtures.eth.id, selectedHoldingId: nil,
                                                     snapshot: snapshot, scope: .wallet("A"), walletSlots: [:]))
        let beta = try XCTUnwrap(PortfolioDetailPresenter.model(tokenId: PortfolioFixtures.xor.id, selectedHoldingId: nil,
            snapshot: snapshot, scope: .wallet("B"), walletSlots: [:]))
        XCTAssertEqual(beta.share, PortfolioStrings.shareOfScope(PortfolioFormat.share(Decimal(200) / 1200), allWallets: false))
    }

    func testNoRouteCopyNeverInventsARoute() {
        var snapshot = PortfolioFixtures.snapshot()
        snapshot = PortfolioSnapshot(wallets: snapshot.wallets,
                                     holdings: snapshot.holdings + [PortfolioFixtures.holding("A", .minamoto,
                                                                                              PortfolioFixtures.xor, "10")],
                                     networks: snapshot.networks, swapsAvailable: true, swapDisclaimerAccepted: true,
                                     liveNetworks: snapshot.liveNetworks)
        let model = PortfolioDetailPresenter.model(tokenId: PortfolioFixtures.xor.id,
                                                   selectedHoldingId: "A|minamoto|\(PortfolioFixtures.xor.id)",
                                                   snapshot: snapshot, scope: .allWallets, walletSlots: [:])
        XCTAssertEqual(model?.panel?.route.style, .noRoute)
        XCTAssertEqual(model?.panel?.route.text,
                       "Polkaswap swaps run on SORA2. There is no route from SORA Nexus in this version.")
        XCTAssertEqual(model?.panel?.primary.kind, .send)
        XCTAssertEqual(model?.panel?.primary.isEnabled, false, "SORA Nexus is not live in this version")
    }
}

@MainActor
final class PortfolioViewModelTests: XCTestCase {
    private var defaults: UserDefaults!
    private var language: String!

    override func setUp() {
        super.setUp()
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        PortfolioFormat.locale = Locale(identifier: "en_US")
        defaults = UserDefaults(suiteName: "portfolio.tests.\(UUID().uuidString)")
    }

    override func tearDown() {
        LocalizationManager.shared.selectedLocalization = language
        super.tearDown()
    }

    private func makeViewModel(_ snapshot: PortfolioSnapshot = PortfolioFixtures.snapshot())
        -> (PortfolioViewModel, PortfolioFakeSource) {
        let source = PortfolioFakeSource(snapshot)
        let viewModel = PortfolioViewModel(dataSource: source, preferences: PortfolioPreferences(defaults: defaults),
                                           now: { Date(timeIntervalSince1970: 1_031) })
        return (viewModel, source)
    }

    func testAllWalletsIsTheDefaultForTwoOrMoreWalletsAndTheChoiceSticks() {
        let (viewModel, _) = makeViewModel()
        XCTAssertEqual(viewModel.state.scope, .allWallets)
        viewModel.selectScope(.wallet("B"))
        viewModel.selectLens(.networks)
        let (again, _) = makeViewModel()
        XCTAssertEqual(again.state.scope, .wallet("B"))
        XCTAssertEqual(again.state.lens, .tokens, "The home has no lens switch: it always opens on Tokens")
    }

    func testOneWalletUsesItsOwnScope() {
        let single = PortfolioSnapshot(wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true)],
                                       holdings: [], networks: [.sora2], swapsAvailable: true,
                                       swapDisclaimerAccepted: false, liveNetworks: [.sora2])
        let (viewModel, _) = makeViewModel(single)
        XCTAssertEqual(viewModel.state.scope, .wallet("A"))
        var routes: [PortfolioRoute] = []
        viewModel.onRoute = { routes.append($0) }
        viewModel.tapScope()
        XCTAssertEqual(routes, [.walletsSheet], "The Wallets sheet is the way to Manage wallets")
    }

    func testASecondWalletOpensAllWalletsUnlessTheUserChoseOne() {
        let single = PortfolioSnapshot(wallets: [PortfolioFixtures.wallet("A", "Alpha", order: 0, selected: true)],
                                       holdings: [], networks: [.sora2], swapsAvailable: true,
                                       swapDisclaimerAccepted: false, liveNetworks: [.sora2])
        let (viewModel, source) = makeViewModel(single)
        XCTAssertEqual(viewModel.state.scope, .wallet("A"))
        source.publish(PortfolioFixtures.snapshot())
        XCTAssertEqual(viewModel.state.scope, .allWallets)
        viewModel.selectScope(.wallet("B"))
        source.publish(PortfolioFixtures.snapshot())
        XCTAssertEqual(viewModel.state.scope, .wallet("B"))
    }

    func testAWalletsListThatArrivesAfterLaunchKeepsTheSavedChoice() {
        let (first, _) = makeViewModel()
        first.selectScope(.wallet("B"))
        let (viewModel, source) = makeViewModel(.empty)
        source.publish(PortfolioFixtures.snapshot())
        XCTAssertEqual(viewModel.state.scope, .wallet("B"))
    }

    func testFirstTapHighlightsSecondTapOpensWhereItLives() {
        let (viewModel, _) = makeViewModel()
        var routes: [PortfolioRoute] = []
        viewModel.onRoute = { routes.append($0) }
        viewModel.viewWillAppear()
        let eth = PortfolioFixtures.eth.id
        viewModel.tapGroup(eth)
        XCTAssertEqual(viewModel.render?.hero.sky.highlightedKey, eth)
        XCTAssertEqual(viewModel.render?.hero.legend.first?.isSelected, true)
        viewModel.tapGroup(eth)
        XCTAssertEqual(routes, [.tokenDetail(tokenId: eth, holdingId: nil)])
        XCTAssertNil(viewModel.render?.hero.sky.highlightedKey)
        viewModel.viewDidDisappear()
    }

    func testANetworkIsHighlightedAndReleasedAndNeverOpensAToken() {
        let (viewModel, _) = makeViewModel()
        var routes: [PortfolioRoute] = []
        viewModel.onRoute = { routes.append($0) }
        viewModel.viewWillAppear()
        let sora2 = PortfolioNetwork.sora2.rawValue
        viewModel.tapGroup(sora2)
        XCTAssertEqual(viewModel.render?.hero.sky.highlightedKey, sora2)
        viewModel.tapGroup(sora2)
        XCTAssertNil(viewModel.render?.hero.sky.highlightedKey)
        XCTAssertTrue(routes.isEmpty)
        viewModel.viewDidDisappear()
    }

    func testRowsExpandAndSingleHoldingsOpenWhereItLives() {
        let (viewModel, _) = makeViewModel()
        var routes: [PortfolioRoute] = []
        viewModel.onRoute = { routes.append($0) }
        viewModel.update()
        let rows = viewModel.render?.list.rows ?? []
        let xor = rows.first { $0.key == PortfolioFixtures.xor.id }!
        viewModel.openRow(xor)
        XCTAssertEqual(viewModel.render?.list.rows.first { $0.key == xor.key }?.isExpanded, true)
        let eth = rows.first { $0.key == PortfolioFixtures.eth.id }!
        viewModel.openRow(eth)
        XCTAssertEqual(routes, [.tokenDetail(tokenId: eth.key, holdingId: "B|sora2|\(eth.key)")])
    }

    func testDataSourceRunsOnlyWhileVisibleAndUpdatesTheRender() {
        let (viewModel, source) = makeViewModel()
        var renders = 0
        viewModel.onRender = { _ in renders += 1 }
        viewModel.viewWillAppear()
        XCTAssertEqual(source.started, 1)
        let before = renders
        source.publish(PortfolioFixtures.snapshot(freshnessB: .saved(Date(timeIntervalSince1970: 0))))
        XCTAssertEqual(renders, before + 1)
        XCTAssertTrue(viewModel.render?.hero.chipText.hasPrefix("SAVED") ?? false)
        viewModel.viewDidDisappear()
        XCTAssertEqual(source.stopped, 1)
    }

    func testAgeTicksMatchFullRendersWithoutRebuildingTokenRows() throws {
        let source = PortfolioFakeSource(PortfolioFixtures.snapshot())
        var now = Date(timeIntervalSince1970: 1_031)
        let model = PortfolioViewModel(dataSource: source, preferences: PortfolioPreferences(defaults: defaults),
                                       now: { now })
        var headers: [PortfolioHeroModel] = []
        var fullRenders = 0
        model.onRender = { _ in fullRenders += 1 }
        model.onAgeChange = { headers.append($0) }
        model.viewWillAppear()
        model.viewWillAppear()
        XCTAssertEqual(source.started, 1)
        let original = try XCTUnwrap(model.render)
        now.addTimeInterval(30)
        model.refreshAge()
        let expected = PortfolioPresenter.render(source.snapshot, state: model.state, store: PortfolioMemorySlots(), now: now)
        XCTAssertEqual(model.render, expected)
        XCTAssertEqual(headers, [expected.hero])
        XCTAssertEqual(model.render?.list, original.list)
        XCTAssertTrue(expected.hero.accessibilityTotal.hasSuffix("LIVE · 1m"))
        now.addTimeInterval(15)
        model.refreshAge()
        XCTAssertEqual(headers.count, 1, "The displayed minute is unchanged")
        XCTAssertEqual(fullRenders, 1)
        model.viewDidDisappear()
        now.addTimeInterval(60)
        model.refreshAge()
        XCTAssertEqual(model.render, expected)
    }

    func testWalletAgesAndLoadingChipsSurviveTicksAndNewSnapshots() throws {
        var loading = PortfolioSnapshot.empty
        loading.isLoading = true
        let source = PortfolioFakeSource(loading)
        var now = Date(timeIntervalSince1970: 1_031)
        let model = PortfolioViewModel(dataSource: source, preferences: PortfolioPreferences(defaults: defaults),
                                       now: { now })
        model.viewWillAppear()
        defer { model.viewDidDisappear() }
        model.refreshAge()
        XCTAssertEqual(model.render?.hero.chipText, "")
        source.publish(PortfolioFixtures.snapshot(freshnessB: .saved(Date(timeIntervalSince1970: 900))))
        now.addTimeInterval(60)
        model.refreshAge()
        XCTAssertEqual(model.render?.hero.chipText, "SAVED · 3m")
        model.selectLens(.wallets)
        let old = try XCTUnwrap(model.render?.list)
        now.addTimeInterval(60)
        model.refreshAge()
        XCTAssertNotEqual(model.render?.list, old)
        XCTAssertEqual(model.render?.list.rows.first { $0.key == "B" }?.detail, "SAVED · 4m")
        model.selectScope(.wallet("A"))
        now.addTimeInterval(60)
        model.refreshAge()
        XCTAssertEqual(model.render?.hero.chipText, "LIVE · 3m")
    }

    func testTransferableChangeUpdatesDetailWhileTheDashboardStaysEqual() throws {
        let original = PortfolioFixtures.snapshot()
        let (viewModel, source) = makeViewModel(original)
        viewModel.update()
        var dashboardUpdates = 0
        viewModel.onRender = { _ in dashboardUpdates += 1 }
        var detail: PortfolioDetailModel?
        viewModel.onDetailChange = {
            detail = viewModel.detailModel(tokenId: PortfolioFixtures.xor.id, holdingId: original.holdings[0].id)
        }

        var holdings = original.holdings
        holdings[0] = PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.xor, "100000", transferable: "1")
        source.publish(PortfolioSnapshot(wallets: original.wallets, holdings: holdings, networks: original.networks,
                                         swapsAvailable: original.swapsAvailable, swapDisclaimerAccepted: original.swapDisclaimerAccepted,
                                         liveNetworks: original.liveNetworks))
        XCTAssertEqual(dashboardUpdates, 0)
        XCTAssertEqual(try XCTUnwrap(detail?.panel).transferable, "1 XOR")
        XCTAssertEqual(detail?.panel?.locked, "99,999 XOR")
        viewModel.selectScope(.wallet("B"))
        XCTAssertEqual(detail?.panel?.holdingId, "B|sora2|\(PortfolioFixtures.xor.id)")
    }

    func testSwappableHoldings() {
        let (viewModel, _) = makeViewModel()
        XCTAssertEqual(Set(viewModel.swappableHoldings.map(\.token.symbol)), ["XOR", "ETH"])
    }

    func testSwapPickerKeepsValueOrderAndSkipsInvalidOrOutOfScopeBalances() {
        let base = PortfolioFixtures.snapshot()
        let tooLarge = PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.pswap, "1", transferable: "2")
        let locked = PortfolioFixtures.holding("B", .sora2, PortfolioFixtures.val, "700", transferable: "0")
        let orphan = PortfolioFixtures.holding("missing", .sora2, PortfolioFixtures.eth, "100")
        let snapshot = PortfolioSnapshot(wallets: base.wallets, holdings: base.holdings + [tooLarge, locked, orphan],
                                         networks: base.networks, swapsAvailable: true,
                                         swapDisclaimerAccepted: true, liveNetworks: base.liveNetworks)
        let (model, _) = makeViewModel(snapshot)
        XCTAssertEqual(model.swappableHoldings, [base.holdings[5], base.holdings[0], base.holdings[4]])
        XCTAssertNil(model.holding(orphan.id))
        XCTAssertNil(model.holding(base.holdings[2].id))
        model.selectScope(.wallet("B"))
        XCTAssertEqual(model.swappableHoldings, [base.holdings[5], base.holdings[4]])
        XCTAssertNil(model.holding(base.holdings[0].id))
    }

    func testHandoffInboxOnlyRunsForTheWalletItWasMadeFor() {
        let inbox = PortfolioHandoffInbox()
        let start = Date(timeIntervalSince1970: 100)
        inbox.put(.receive, walletId: "B", now: start)
        XCTAssertNil(inbox.take(selectedWalletId: "A", now: start))
        XCTAssertEqual(inbox.take(selectedWalletId: "B", now: start.addingTimeInterval(5)), .receive)
        XCTAssertNil(inbox.take(selectedWalletId: "B", now: start.addingTimeInterval(6)))
        inbox.put(.receive, walletId: "B", now: start)
        XCTAssertNil(inbox.take(selectedWalletId: "B", now: start.addingTimeInterval(61)), "Expired hand-offs never run")
        // Only a send without a token, recipient or amount leaves the network choice to the Wallet tab.
        XCTAssertTrue(PortfolioHandoff.send(assetId: nil, recipient: nil, amount: nil).isPlainSend)
        XCTAssertFalse(PortfolioHandoff.send(assetId: "XOR", recipient: nil, amount: nil).isPlainSend)
    }
}

final class PortfolioAmountParsingTests: XCTestCase {
    func testUngroupedAmountsRoundTripAcrossDecimalSeparatorsAndDigits() throws {
        for identifier in ["en_US", "de_DE", "fr_FR", "ar_SA"] {
            let locale = Locale(identifier: identifier)
            for raw in ["0", "1.25", "0.000000000000000001", "9007199254740993"] {
                let amount = try XCTUnwrap(Decimal(string: raw))
                let text = PortfolioFormat.plain(amount, maxFraction: 18, locale: locale)
                XCTAssertEqual(PortfolioFormat.parseAmount(text, locale: locale), amount, "\(identifier): \(text)")
            }
        }
    }

    func testMaxTruncatesTowardZeroAndPreservesLargeBalancesAcrossLocales() throws {
        let amount = try XCTUnwrap(Decimal(string: "9007199254740993.123456789123456789"))
        let truncated = try XCTUnwrap(Decimal(string: "9007199254740993.12345678"))
        for id in ["en_US", "de_DE", "ar_SA", "en_US"] {
            let locale = Locale(identifier: id)
            let max = PortfolioFormat.plain(amount, maxFraction: 8, locale: locale)
            XCTAssertEqual(PortfolioFormat.parseAmount(max, locale: locale), truncated)
            let full = PortfolioFormat.plain(amount, maxFraction: 18, locale: locale)
            XCTAssertEqual(PortfolioFormat.parseAmount(full, locale: locale), amount)
        }
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(PortfolioFormat.plain(-1.999, maxFraction: 2, locale: english), "-1.99")
        XCTAssertEqual(PortfolioFormat.plain(1.999, maxFraction: -1, locale: english), "1")
        XCTAssertEqual(PortfolioFormat.plain(.nan, maxFraction: 8, locale: english), "")
    }

    func testBalancePartsUseTheSameLocaleAndPrecisionAfterLanguageChanges() {
        let saved = PortfolioFormat.locale
        defer { PortfolioFormat.locale = saved }
        for (language, whole, fraction) in [("de_DE", "$1.234", ",50"), ("en_US", "$1,234", ".50"), ("de_DE", "$1.234", ",50")] {
            PortfolioFormat.locale = Locale(identifier: language)
            let parts = PortfolioFormat.fiatParts(1234.5)
            XCTAssertEqual(parts.whole, whole)
            XCTAssertEqual(parts.fraction, fraction)
            XCTAssertEqual(PortfolioFormat.fiat(1234.5), whole + fraction)
        }
        XCTAssertEqual(PortfolioFormat.fiatParts(.nan).whole, "—")
        XCTAssertEqual(PortfolioFormat.signedPercent(.nan), "—")
    }

    func testMalformedAndGroupedAmountsNeverBecomeAPartialNumber() {
        let english = Locale(identifier: "en_US")
        for raw in ["", ".", "1..2", "1.2.3", "1,000", "1,25", "1e2", "1XOR", "1 2", "NaN", "-1", "+1"] {
            XCTAssertNil(PortfolioFormat.parseAmount(raw, locale: english), raw)
        }
        let german = Locale(identifier: "de_DE")
        for raw in ["1.5", "1.234,5", "1,,2", "1,2,3"] {
            XCTAssertNil(PortfolioFormat.parseAmount(raw, locale: german), raw)
        }
    }

    func testLocaleParsingPreservesCanonicalValueWithoutSilentPrecisionLoss() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(PortfolioFormat.parseAmount(" 0001.2500\n", locale: locale), Decimal(string: "1.25"))
        XCTAssertEqual(PortfolioFormat.parseAmount(".5", locale: locale), Decimal(string: "0.5"))
        XCTAssertEqual(PortfolioFormat.parseAmount("1.", locale: locale), 1)
        XCTAssertNil(PortfolioFormat.parseAmount("123456789012345678901234567890123456789012345678901", locale: locale))
    }

    func testArabicDecimalDigitsAreAcceptedWithTheirDecimalSeparator() {
        XCTAssertEqual(PortfolioFormat.parseAmount("١٢٫٥", locale: Locale(identifier: "ar_SA")), Decimal(string: "12.5"))
        XCTAssertNil(PortfolioFormat.parseAmount("Ⅻ", locale: Locale(identifier: "ar_SA")))
    }

    func testLongPaddingNeverHidesAnInvalidOrSignificantSuffix() {
        let locale = Locale(identifier: "en_US_POSIX")
        let zeros = String(repeating: "0", count: 10_000)
        let padded = zeros + "7.25" + zeros
        XCTAssertEqual(PortfolioFormat.parseAmount(padded, locale: locale), Decimal(string: "7.25"))
        XCTAssertEqual(PortfolioFormat.parseAmount("." + zeros, locale: locale), 0)
        for tail in ["1", ".", "e0", "\u{0}", "\u{200B}"] {
            XCTAssertNil(PortfolioFormat.parseAmount(padded + tail, locale: locale))
        }
        XCTAssertNil(PortfolioFormat.parseAmount("1" + zeros, locale: locale))
    }

    func testExactDecimalRangeAndLastSignificantDigit() {
        let locale = Locale(identifier: "en_US_POSIX")
        let largest = Decimal.greatestFiniteMagnitude.stringWithPointSeparator
        let smallest = "0." + String(repeating: "0", count: 127) + "1"
        XCTAssertEqual(PortfolioFormat.parseAmount(largest, locale: locale), .greatestFiniteMagnitude)
        XCTAssertEqual(PortfolioFormat.parseAmount(smallest, locale: locale)?.stringWithPointSeparator, smallest)
        XCTAssertNil(PortfolioFormat.parseAmount(largest + "0", locale: locale))
        XCTAssertNil(PortfolioFormat.parseAmount(smallest + "1", locale: locale))
        XCTAssertNil(PortfolioFormat.parseAmount("340282366920938463463.374607431768211456", locale: locale))
    }

    func testOnlyDecimalDigitsAndTheSelectedSeparatorAreAccepted() {
        let locale = Locale(identifier: "de_DE")
        XCTAssertEqual(PortfolioFormat.parseAmount(" \t００١,٢५\n", locale: locale), Decimal(string: "1.25"))
        for text in ["¹,2", "Ⅲ", "1.0", "1,1,0", "١٫٢", "1 \n2", ",", "\t\n", "1\u{0301}"] {
            XCTAssertNil(PortfolioFormat.parseAmount(text, locale: locale), text)
        }
    }

    func testHalfCentNeverDisplaysAsAZeroBalance() {
        let saved = PortfolioFormat.locale
        defer { PortfolioFormat.locale = saved }
        PortfolioFormat.locale = Locale(identifier: "en_US")
        XCTAssertEqual(PortfolioFormat.fiat(0), "$0.00")
        XCTAssertEqual(PortfolioFormat.fiat(Decimal(string: "0.005")!), "<$0.01")
        XCTAssertEqual(PortfolioFormat.fiat(Decimal(string: "0.0051")!), "$0.01")
        let parts = PortfolioFormat.fiatParts(Decimal(string: "0.005")!)
        XCTAssertEqual(parts.whole, "<$0.01")
        XCTAssertEqual(parts.fraction, "")
    }

    func testFlatPercentMatchesBankersRoundingAtTheHalfStep() {
        XCTAssertTrue(PortfolioFormat.isFlat(nil))
        for raw in ["0", "0.0049", "0.005", "-0.005"] {
            XCTAssertTrue(PortfolioFormat.isFlat(Decimal(string: raw)), raw)
        }
        for raw in ["0.0051", "-0.0051"] {
            XCTAssertFalse(PortfolioFormat.isFlat(Decimal(string: raw)), raw)
        }
    }
}

@MainActor
final class PortfolioMoveSheetInputTests: XCTestCase {
    func testRepeatedDecimalSeparatorsDisableReviewInsteadOfSendingThePrefix() throws {
        let (sheet, field, button) = try makeSheet(locale: Locale(identifier: "en_US"))
        defer { withExtendedLifetime(sheet) {} }
        var reviews = 0
        sheet.onReview = { _, _ in reviews += 1 }
        for raw in ["1..2", "1.2.3", "1,25", "1e2"] {
            field.text = raw
            field.sendActions(for: .editingChanged)
            XCTAssertFalse(button.isEnabled, raw)
        }
        XCTAssertEqual(reviews, 0)
    }

    func testLocalizedAmountIsHandedToSendExactly() throws {
        let (sheet, field, button) = try makeSheet(locale: Locale(identifier: "de_DE"))
        defer { withExtendedLifetime(sheet) {} }
        var reviews: [PortfolioAmountChoice?] = []
        sheet.onReview = { destination, amount in
            XCTAssertEqual(destination.walletId, "B")
            reviews.append(amount)
        }
        field.text = "1,25"
        field.sendActions(for: .editingChanged)
        XCTAssertTrue(button.isEnabled)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(reviews, [.exact(Decimal(string: "1.25")!)])
        field.text = "1.5"
        field.sendActions(for: .editingChanged)
        XCTAssertFalse(button.isEnabled, "A foreign separator must not silently turn 1.5 into 15")
    }

    func testAmountMustBePositiveAndWithinTransferableBalance() throws {
        let (sheet, field, button) = try makeSheet(locale: Locale(identifier: "en_US"))
        defer { withExtendedLifetime(sheet) {} }
        for raw in ["0", "10.000000000000000001"] {
            field.text = raw
            field.sendActions(for: .editingChanged)
            XCTAssertFalse(button.isEnabled, raw)
        }
        field.text = "10"
        field.sendActions(for: .editingChanged)
        XCTAssertTrue(button.isEnabled)
    }

    func testArabicKeyboardDigitsAreAcceptedAndPreservedInTheHandoff() throws {
        let (sheet, field, button) = try makeSheet(locale: Locale(identifier: "ar_SA"))
        defer { withExtendedLifetime(sheet) {} }
        XCTAssertTrue(sheet.textField(field, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "١٫٢٥"))
        var amount: PortfolioAmountChoice?
        sheet.onReview = { _, choice in amount = choice }
        field.text = "١٫٢٥"
        field.sendActions(for: .editingChanged)
        XCTAssertTrue(button.isEnabled)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(amount, .exact(Decimal(string: "1.25")!))
    }

    private func makeSheet(locale: Locale) throws -> (PortfolioMoveSheet, UITextField, PortfolioPrimaryButton) {
        let sheet = PortfolioMoveSheet(title: "Move")
        sheet.amountLocale = locale
        sheet.holding = PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.xor, "20", transferable: "10")
        sheet.destinations = [.init(walletId: "B", name: "Beta", address: "destination")]
        sheet.loadViewIfNeeded()
        let views = descendants(sheet.view)
        return (sheet, try XCTUnwrap(views.compactMap { $0 as? UITextField }.first),
                try XCTUnwrap(views.compactMap { $0 as? PortfolioPrimaryButton }.first))
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}
