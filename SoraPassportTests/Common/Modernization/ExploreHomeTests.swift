// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import Combine
import SoraFoundation
import SoraUIKit
import SSFUtils
import UIKit
import XCTest
@testable import SoraPassport

final class ExploreHighlightsTests: XCTestCase {
    private let xor = WalletAssetId.xor.rawValue
    private let xstusd = WalletAssetId.xstusd.rawValue

    private func pool(_ base: String, _ target: String, _ baseReserves: Decimal, _ targetReserves: Decimal) -> ExploreHighlights.Pool {
        ExploreHighlights.Pool(baseAssetId: base, targetAssetId: target, baseReserves: baseReserves, targetReserves: targetReserves)
    }

    func testTheLargestComeFirstAndSmallOrUnknownOnesStayOff() {
        XCTAssertEqual(ExploreHighlights.largest([1000, nil, 999, 5000, 0, 1000], limit: 12), [3, 0, 5])
        XCTAssertEqual(ExploreHighlights.largest(Array(repeating: 2000, count: 20), limit: 8), Array(0 ..< 8))
        XCTAssertEqual(ExploreHighlights.largest([], limit: 8), [])
    }

    func testXorPoolsAreAsDeepAsBothTheirSides() {
        XCTAssertEqual(ExploreHighlights.depths(of: [pool(xor, "a", 10, 3)], xor: xor), [20])
    }

    func testAnotherBaseIsMeasuredByItsOwnPoolWithXor() {
        // 100 XSTUSD stand against 4 XOR: one is 0.04 XOR.
        let pools = [pool(xor, xstusd, 4, 100), pool(xstusd, "dai", 1000, 990), pool(xor, "dai", 50, 5000)]
        XCTAssertEqual(ExploreHighlights.depths(of: pools, xor: xor), [8, 80, 100])
        XCTAssertEqual(ExploreHighlights.deepest(pools, xor: xor), [2, 1, 0])
    }

    func testWithoutSuchAPoolTheTokenWithTheMostXorIsTheBridge() {
        // Through "deep": 100 XOR for 200 of it, 400 of it for 800 of the base, so one of the base is 0.25 XOR.
        // Through "thin" it would be 10 XOR.
        let pools = [pool(xor, "deep", 100, 200), pool(xor, "thin", 1, 1),
                     pool(xstusd, "deep", 800, 400), pool(xstusd, "thin", 1, 10)]
        XCTAssertEqual(ExploreHighlights.depths(of: pools, xor: xor), [200, 2, 400, 0.5])
    }

    func testEqualBridgesUseTheSameTargetInEitherOrderAndDirectQuotesWin() {
        // Both bridges have 10 XOR. Target a wins the tie and gives the base a rate of 2.
        let bridges = [pool("base", "b", 1, 4), pool("base", "a", 1, 2),
                       pool(xor, "b", 10, 10), pool(xor, "a", 10, 10)]
        let probe = pool("base", "probe", 5, 1)
        for ordered in [bridges, Array(bridges.reversed())] {
            XCTAssertEqual(ExploreHighlights.depths(of: [probe] + ordered, xor: xor)[0], 20)
            let direct = pool(xor, "base", 3, 1)
            XCTAssertEqual(ExploreHighlights.depths(of: [probe] + ordered + [direct], xor: xor)[0], 30)
        }
    }

    func testInvalidReservesCannotRankOrImplyAnExchangeRate() {
        let pools = [pool(xor, "", 100, 1), pool("other", "", 500, 1),
                     pool(xor, xor, 50, 1), pool(xor, "bad", .nan, 1),
                     pool(xor, "huge", .greatestFiniteMagnitude, 1), pool(xor, "good", 1, 2)]
        XCTAssertEqual(ExploreHighlights.depths(of: pools, xor: xor), [nil, nil, nil, nil, nil, 2])
        let leaders = ExploreHighlights.leaders(pools, xor: xor)
        XCTAssertEqual(leaders.pools, [5])
        XCTAssertEqual(Set(leaders.tokens), [xor, "good"])
        XCTAssertEqual(ExploreHighlights.byDepth(pools, xor: xor), [5, 0, 1, 2, 3, 4])
        XCTAssertEqual(ExploreHighlights.largest([1000, .nan, 2000], limit: 2), [2, 0])
        XCTAssertEqual(ExploreHighlights.largest([1000], limit: -1), [])
        XCTAssertTrue(ExploreHighlights.deepest(pools, xor: xor, limit: -1).isEmpty)
    }

    func testEmptyPoolsAndBasesWithNoWayToXorHaveNoDepth() {
        let pools = [pool(xor, "a", 0, 5), pool(xor, "b", 5, 0), pool("other", "c", 9, 9), pool(xor, "d", 1, 1)]
        XCTAssertEqual(ExploreHighlights.depths(of: pools, xor: xor), [nil, nil, nil, 2])
        XCTAssertEqual(ExploreHighlights.deepest(pools, xor: xor), [3])
        XCTAssertEqual(ExploreHighlights.deepestTokens(pools, xor: xor), [xor, "d"])
    }

    func testEqualDepthsKeepOneOrderAndTheListIsShort() {
        let pools = ["c", "a", "b"].map { pool(xor, $0, 5, 5) }
        XCTAssertEqual(ExploreHighlights.deepest(pools, xor: xor), [1, 2, 0])
        XCTAssertEqual(ExploreHighlights.deepestTokens(pools, xor: xor), [xor, "a", "b", "c"])
        let many = (0 ..< 30).map { pool(xor, "t\($0)", Decimal($0 + 1), 1) }
        XCTAssertEqual(ExploreHighlights.deepest(many, xor: xor), Array((18 ..< 30).reversed()))
    }

    /// Search lists every pool: the ones that cannot be ranked come last, in the order they had.
    func testEveryPoolHasAPlaceByDepth() {
        let pools = [pool("lost", "a", 900, 1), pool(xor, "empty", 0, 0), pool(xor, "a", 1, 1), pool(xor, "b", 7, 1)]
        XCTAssertEqual(ExploreHighlights.byDepth(Array(pools.dropFirst()), xor: xor), [2, 1, 0])
        XCTAssertEqual(ExploreHighlights.byDepth(pools, xor: xor).count, pools.count)
        XCTAssertEqual(ExploreHighlights.byDepth(pools, xor: xor).last, 1)
        XCTAssertEqual(ExploreHighlights.byDepth([], xor: xor), [])
    }

    /// Half of each pool a token is in is the token's.
    func testATokensDepthAddsUpAcrossItsPools() {
        let pools = [pool(xor, xstusd, 10, 100), pool(xor, "a", 6, 1), pool(xstusd, "b", 200, 1)]
        // XOR 10 + 6, XSTUSD 10 + 20, "a" 6, "b" 20.
        XCTAssertEqual(ExploreHighlights.deepestTokens(pools, xor: xor), [xstusd, "b", xor, "a"])
    }
}

/// The reader that asks for every pool at once.
final class PoolReservesReaderTests: XCTestCase {
    private let xor = WalletAssetId.xor.rawValue

    private func token(_ index: Int) -> String {
        "0x" + String(format: "%064x", index)
    }

    private func key(_ target: String, base: String = WalletAssetId.xor.rawValue) throws -> Data {
        try StorageKeyFactory().poolReservesKey(baseAssetId: Data.sora(hex: base), targetAssetId: Data.sora(hex: target))
    }

    private func prefix() throws -> Data {
        try StorageKeyFactory().poolReservesPrefix()
    }

    func testThePrefixStartsTheKeyOfEveryPool() throws {
        XCTAssertTrue(try key(token(7)).starts(with: prefix()))
        XCTAssertTrue(try key(token(7), base: WalletAssetId.kusd.rawValue).starts(with: prefix()))
        // The main network listed all its 432 pools under this prefix on 2026-12-24.
        XCTAssertEqual(try prefix().toHex(includePrefix: true),
                       "0x7c2f67164deafeedd91e34da0331ade460c9ab7384f36f3de79a685fa22b4491")
    }

    func testTheValueIsTheBaseReserveAndThenTheTargets() throws {
        var value = Data([5]) + Data(count: 15)
        value += Data([0, 1]) + Data(count: 14)
        let entries = PoolReservesReader.decode([(key: try key(token(7)), value: value)], prefix: try prefix())
        XCTAssertEqual(entries, [PoolReservesEntry(baseAssetId: xor, targetAssetId: token(7), base: 5, target: 256)])
    }

    func testThePoolsOfEveryBaseTokenAreRead() throws {
        let bases = [xor, WalletAssetId.xstusd.rawValue, WalletAssetId.kusd.rawValue, token(99)]
        let entries = try bases.map { (key: try key(token(7), base: $0), value: Data(count: 32) as Data?) }
        let found = PoolReservesReader.decode(entries, prefix: try prefix())
        XCTAssertEqual(found.map(\.baseAssetId), bases)
        XCTAssertEqual(found.map(\.targetAssetId), Array(repeating: token(7), count: 4))
    }

    func testEntriesOfAnotherShapeAreLeftOut() throws {
        let good = Data(count: 32)
        let entries: [(key: Data, value: Data?)] = [
            (key: try key(token(1)), value: nil),
            (key: try key(token(2)), value: Data(count: 31)),
            (key: try key(token(3)) + Data([0]), value: good),
            (key: Data(repeating: 9, count: try key(token(4)).count), value: good)
        ]
        XCTAssertTrue(PoolReservesReader.decode(entries, prefix: try prefix()).isEmpty)
    }

    func testAFullPageIsFollowedByTheNextOne() async throws {
        let count = PoolReservesReader.pageSize + 2
        let node = try PoolListNode(prefix: prefix().toHex(includePrefix: true),
                                    keys: (0 ..< count).map { try key(token($0)).toHex(includePrefix: true) })
        let entries = try await PoolReservesReader(engine: node).allReserves()
        XCTAssertEqual(entries.count, count)
        XCTAssertEqual(Set(entries.map(\.targetAssetId)).count, count)
        XCTAssertEqual(node.methods, ["state_getKeysPaged", "state_queryStorageAt", "state_getKeysPaged", "state_queryStorageAt"])
    }

    func testANodeThatRepeatsItsPageDoesNotKeepTheReaderAskingForEver() async throws {
        let node = try PoolListNode(prefix: prefix().toHex(includePrefix: true),
                                    keys: (0 ..< PoolReservesReader.pageSize).map { try key(token($0)).toHex(includePrefix: true) },
                                    repeats: true)
        _ = try await PoolReservesReader(engine: node).allReserves()
        XCTAssertLessThanOrEqual(node.methods.count, 4)
    }

    func testAChainWithoutPoolsIsReadWithOneQuestion() async throws {
        let node = PoolListNode(prefix: "", keys: [])
        let entries = try await PoolReservesReader(engine: node).allReserves()
        XCTAssertTrue(entries.isEmpty)
        XCTAssertEqual(node.methods, ["state_getKeysPaged"])
    }

    func testAFailedReadIsAnError() async throws {
        let node = PoolListNode(prefix: "", keys: nil)
        do {
            _ = try await PoolReservesReader(engine: node).allReserves()
            XCTFail("Expected the read to fail")
        } catch {}
    }
}

final class ExploreHomeContentTests: XCTestCase {
    private let xor = WalletAssetId.xor.rawValue
    private let val = WalletAssetId.val.rawValue

    private func token(_ id: String, _ symbol: String, usd: Decimal? = nil) -> ExploreAssetViewModel {
        ExploreAssetViewModel(assetId: id, symbol: symbol, title: symbol + " token", price: usd == nil ? "" : "$2",
                              serialNumber: "99", marketCap: usd == nil ? .error : .loaded("$\(usd!)"),
                              deltaPrice: .error, liquidityUSD: usd)
    }

    private func pool(_ target: String, base: Decimal, usd: Decimal? = nil) -> ExplorePoolViewModel {
        ExplorePoolViewModel(poolId: "xor-" + target, title: "XOR", tvl: usd.map { "$\($0)" } ?? "", serialNumber: "99",
                             apy: "", baseAssetId: xor, targetAssetId: target, tvlUSD: usd, baseReserves: base, targetReserves: 1)
    }

    private func content(_ assets: [ExploreAssetViewModel], _ pools: [ExplorePoolViewModel], gaveUp: Bool = false) -> ExploreHomeContent {
        ExploreHomeViewModel.content(assets: assets, pools: pools, gaveUpWaiting: gaveUp) { $0 == self.xor ? "XOR" : nil }
    }

    private func rows<Row>(_ rows: ExploreHomeRows<Row>) -> [Row]? {
        if case let .loaded(loaded) = rows { return loaded }
        return nil
    }

    func testPricedRowsAreRankedByValue() {
        let content = content([token(xor, "XOR", usd: 5000), token("dust", "DUST", usd: 3), token(val, "VAL", usd: 9000)],
                              [pool("a", base: 900, usd: 1200), pool(val, base: 1, usd: 8000), pool("b", base: 800, usd: 10)])
        XCTAssertEqual(rows(content.tokens)?.map(\.symbol), ["VAL", "XOR"])
        XCTAssertEqual(rows(content.tokens)?.map(\.serialNumber), ["1", "2"])
        XCTAssertEqual(rows(content.pools)?.map(\.targetAssetId), [val, "a"])
        XCTAssertEqual(rows(content.pools)?.map(\.serialNumber), ["1", "2"])
        XCTAssertEqual(rows(content.pools)?.first?.tvl, "$8000")
        XCTAssertFalse(content.pricesAreMissing)
    }

    func testWithoutPricesTheRowsHaveNoRankAndNoValue() {
        let content = content([token("other", "OTHER"), token(val, "VAL"), token(xor, "XOR")],
                              [pool("other", base: 20), pool(val, base: 1250)])
        XCTAssertTrue(content.pricesAreMissing)
        XCTAssertEqual(rows(content.tokens)?.map(\.symbol), ["XOR", "VAL", "OTHER"])
        XCTAssertEqual(rows(content.tokens)?.map(\.serialNumber), ["", "", ""])
        XCTAssertEqual(rows(content.tokens)?.map(\.marketCap.value), ["XOR", "VAL", "OTHER"])
        XCTAssertEqual(rows(content.tokens)?.map(\.price), ["", "", ""])
        XCTAssertEqual(rows(content.pools)?.map(\.targetAssetId), [val, "other"])
        XCTAssertEqual(rows(content.pools)?.map(\.serialNumber), ["", ""])
        XCTAssertEqual(rows(content.pools)?.first?.tvl, Decimal(1250).formatNumber() + " XOR")
    }

    /// A pool may carry a value worked out from a price saved on an earlier day.
    func testAnOldValueIsReplacedByTheReserves() {
        let content = content([token(xor, "XOR")], [pool(val, base: 40, usd: 90_000)])
        XCTAssertEqual(rows(content.pools)?.first?.tvl, Decimal(40).formatNumber() + " XOR")
    }

    func testNothingIsShownUntilItIsKnownWhetherThereArePrices() {
        XCTAssertEqual(content([ExploreAssetViewModel()], [pool(val, base: 5)]), ExploreHomeContent())
        XCTAssertEqual(content([token(xor, "XOR")], [ExplorePoolViewModel(serialNumber: "1")]), ExploreHomeContent())
        XCTAssertEqual(content([token(xor, "XOR")], []), ExploreHomeContent(), "an empty pool list is a read that failed")
    }

    func testPricedTokensDoNotWaitForThePools() {
        let content = content([token(xor, "XOR", usd: 5000)], [ExplorePoolViewModel(serialNumber: "1")])
        XCTAssertEqual(rows(content.tokens)?.map(\.symbol), ["XOR"])
        XCTAssertEqual(content.pools, .loading)
    }

    func testLoadingEndsEvenWhenNothingAnswers() {
        let nothing = content([ExploreAssetViewModel()], [ExplorePoolViewModel(serialNumber: "1")], gaveUp: true)
        XCTAssertEqual(nothing, ExploreHomeContent(tokens: .loaded([]), pools: .loaded([]), pricesAreMissing: true))
        let late = content([token(xor, "XOR")], [pool(val, base: 5)], gaveUp: true)
        XCTAssertEqual(rows(late.pools)?.count, 1, "what arrives later is shown")
    }

    func testThePageStaysShort() {
        let assets = (0 ..< 40).map { token("t\($0)", "T\($0)") } + [token(xor, "XOR")]
        let unpriced = content(assets, (0 ..< 40).map { pool("t\($0)", base: Decimal($0 + 1)) })
        XCTAssertEqual(rows(unpriced.tokens)?.count, 8)
        XCTAssertEqual(rows(unpriced.pools)?.count, 12)
        let priced = content((0 ..< 40).map { token("t\($0)", "T\($0)", usd: 2000) }, (0 ..< 40).map { pool("t\($0)", base: 1, usd: 2000) })
        XCTAssertEqual(rows(priced.tokens)?.count, 8)
        XCTAssertEqual(rows(priced.pools)?.count, 12)
    }
}

@MainActor
final class ExploreHomeViewTests: XCTestCase {
    private var language = "en"
    override func setUp() {
        super.setUp()
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
    }
    override func tearDown() {
        LocalizationManager.shared.selectedLocalization = language
        window?.isHidden = true
        window = nil
        super.tearDown()
    }

    private var window: UIWindow?

    /// The page on screen, as it is when prices arrive while someone looks at it. Only a window of the app's own
    /// scene gets its layout from the system.
    private func page() throws -> ExploreHomeView {
        let view = ExploreHomeView()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.isHidden = false
        host.view.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
            view.topAnchor.constraint(equalTo: host.view.topAnchor),
            view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor)
        ])
        window.layoutIfNeeded()
        self.window = window
        return view
    }

    /// One turn of the screen's own layout.
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    private let xor = ExploreAssetViewModel(assetId: "xor", symbol: "XOR", title: "SORA", price: "", marketCap: .loaded("XOR"), deltaPrice: .error)
    private let pool = ExplorePoolViewModel(poolId: "p", title: "XOR-VAL", tvl: "1.2K XOR", serialNumber: "", apy: "")

    func testLoadingRowsCannotBeTappedOrRead() throws {
        let view = try page()
        XCTAssertEqual(view.tokensCard.rows.count, LitMotion.allowed ? 3 : 0)
        XCTAssertTrue(view.tokensCard.rows.allSatisfy { !$0.isEnabled && !$0.isAccessibilityElement })
        XCTAssertEqual(view.tokensCard.messageLabel.isHidden, LitMotion.allowed)
        XCTAssertTrue(view.priceNote.isHidden)
    }

    func testMissingPricesAreSaidOnceAndTheRankColumnGoes() throws {
        let view = try page()
        view.show(ExploreHomeContent(tokens: .loaded([xor]), pools: .loaded([pool]), pricesAreMissing: true))
        settle()
        XCTAssertFalse(view.priceNote.isHidden)
        XCTAssertEqual(view.priceNote.sora.text, WalletUX.priceUnavailableText)
        XCTAssertTrue(view.tokensCard.rows[0].content.serialNumber.isHidden)
        XCTAssertTrue(view.poolsCard.rows[0].content.serialNumber.isHidden)
        let row = view.poolsCard.rows[0].content
        XCTAssertTrue(row.amountUpLabel.isHidden, "no pill without a rate")
        XCTAssertEqual(row.stackView.frame.maxX, row.bounds.maxX, accuracy: 0.5, "and no room kept for one")
        XCTAssertEqual(view.tokensCard.rows[0].accessibilityLabel, "SORA, XOR")
        XCTAssertTrue(view.tokensCard.rows[0].accessibilityTraits.contains(.button))
    }

    func testTheRankColumnComesBackWithPrices() throws {
        let view = try page()
        view.show(ExploreHomeContent(tokens: .loaded([xor]), pools: .loaded([pool]), pricesAreMissing: true))
        var paying = pool.ranked(12); paying.apy = "4% APY"
        view.show(ExploreHomeContent(tokens: .loaded([xor.ranked(1)]), pools: .loaded([paying])))
        settle()
        XCTAssertTrue(view.priceNote.isHidden)
        XCTAssertFalse(view.tokensCard.rows[0].content.serialNumber.isHidden)
        XCTAssertGreaterThan(view.tokensCard.rows[0].content.serialNumber.bounds.width, 20)
        XCTAssertEqual(view.poolsCard.rows[0].content.serialNumber.sora.text, "12")
        let row = view.poolsCard.rows[0].content
        XCTAssertFalse(row.amountUpLabel.isHidden)
        XCTAssertLessThan(row.stackView.frame.maxX, row.amountUpLabel.frame.minX)
    }

    func testAnEmptyCardSaysSo() throws {
        let view = try page()
        view.show(ExploreHomeContent(tokens: .loaded([]), pools: .loaded([pool])))
        XCTAssertTrue(view.tokensCard.rows.isEmpty)
        XCTAssertFalse(view.tokensCard.messageLabel.isHidden)
        XCTAssertEqual(view.tokensCard.messageLabel.sora.text, R.string.localizable.commonErrorNotFoundTitle(preferredLanguages: .currentLocale))
        XCTAssertTrue(view.poolsCard.messageLabel.isHidden)
    }

    /// VoiceOver loses its place when the row it is on is replaced.
    func testARefreshKeepsTheSameRows() throws {
        let view = try page()
        view.show(ExploreHomeContent(tokens: .loaded([xor, xor]), pools: .loading))
        let first = view.tokensCard.rows[0]
        var priced = xor; priced.price = "$2"
        view.show(ExploreHomeContent(tokens: .loaded([priced]), pools: .loading))
        XCTAssertEqual(view.tokensCard.rows.count, 1)
        XCTAssertTrue(view.tokensCard.rows[0] === first)
        XCTAssertEqual(first.accessibilityLabel, "SORA, XOR, $2")
    }
}

/// A node with one base token's pools, each with 1 and 1 in it.
private final class PoolListNode: JSONRPCEngine {
    var url: URL? = URL(string: "wss://node.invalid")
    var pendingEngineRequests: [JSONRPCRequest] { [] }

    private let prefix: String
    private let keys: [String]?
    private let repeats: Bool
    private let lock = NSLock()
    private var asked: [String] = []

    /// - Parameter keys: `nil` for a node that does not answer.
    /// - Parameter repeats: The node answers every page with the first one.
    init(prefix: String, keys: [String]?, repeats: Bool = false) {
        self.prefix = prefix
        self.keys = keys?.sorted()
        self.repeats = repeats
    }

    var methods: [String] {
        lock.lock()
        defer { lock.unlock() }
        return asked
    }

    private func answer(_ method: String, _ params: [Any]) -> Any? {
        guard let keys else { return nil }
        if method == "state_getKeysPaged" {
            guard !keys.isEmpty else { return keys }
            guard params.count == 3, params[0] as? String == prefix, let limit = params[1] as? Int,
                  let start = params[2] as? String else { return nil }
            return Array(keys.filter { repeats || start == prefix || $0 > start }.prefix(limit))
        }
        let one = "0x01" + String(repeating: "0", count: 30) + "01" + String(repeating: "0", count: 30)
        return [["block": "0x" + String(repeating: "0", count: 64),
                 "changes": (params.first as? [String] ?? []).map { [$0, one] }]]
    }

    func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options _: JSONRPCOptions,
                                              completion closure: ((Result<T, Swift.Error>) -> Void)?) throws -> UInt16 {
        lock.lock()
        asked.append(method)
        lock.unlock()
        let values = params.flatMap { try? JSONEncoder().encode($0) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] } ?? []
        DispatchQueue.global().async {
            guard let answer = self.answer(method, values),
                  let data = try? JSONSerialization.data(withJSONObject: answer),
                  let value = try? JSONDecoder().decode(T.self, from: data) else {
                closure?(.failure(NSError(domain: "PoolListNode", code: 1)))
                return
            }
            closure?(.success(value))
        }
        return 1
    }

    func subscribe<P: Codable, T: Decodable>(_: String, params _: P?, updateClosure _: @escaping (T) -> Void,
                                             failureClosure _: @escaping (Swift.Error, Bool) -> Void) throws -> UInt16 {
        throw NSError(domain: "PoolListNode", code: 2)
    }

    func cancelForIdentifier(_: UInt16) {}
    func generateRequestId() -> UInt16 { 0 }
    func addSubscription(_: JSONRPCSubscribing) {}
    func reconnect(url _: URL) {}
    func connectIfNeeded() {}
    func disconnectIfNeeded() {}
    func unsubsribe(_: UInt16) throws {}
}
