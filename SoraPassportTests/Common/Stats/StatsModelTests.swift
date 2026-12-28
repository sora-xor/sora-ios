// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

@testable import SoraPassport
import XCTest

enum StatsFixtures {
    static let xor = "0x0200000000000000000000000000000000000000000000000000000000000000"
    static let val = "0x0200040000000000000000000000000000000000000000000000000000000000"
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func point(_ hoursAgo: Double, _ close: Double, volume: Double? = 1) -> PricePoint {
        PricePoint(time: now.timeIntervalSince1970 - hoursAgo * 3_600, close: close, low: close * 0.9, high: close * 1.1, volumeUSD: volume)
    }

    static func snapshot(_ time: Int, close: String?, low: String? = nil, high: String? = nil, volume: String? = nil) -> PIAssetSnapshot {
        func quantity(_ text: String?) -> PIQuantity? { text.flatMap { try? PIQuantity($0) } }
        return PIAssetSnapshot(id: "s\(time)", timestamp: time,
                               priceUSD: PISnapshotPrice(open: nil, high: quantity(high), low: quantity(low), close: quantity(close)),
                               volume: PISnapshotVolume(amountUSD: quantity(volume)))
    }

    /// A day of hourly prices for every window asked for.
    static func answer(_ windows: [PIAssetSnapshotWindow], price: Double = 2) -> [PIAssetSnapshotWindow: [PIAssetSnapshot]] {
        Dictionary(uniqueKeysWithValues: windows.map { window in
            (window, stride(from: window.from, to: window.to, by: window.bucket.seconds).map {
                snapshot($0 + 10, close: "\(price)", volume: "5")
            })
        })
    }
}

final class ValueSeriesTests: XCTestCase {
    private let now = StatsFixtures.now
    private func point(_ hoursAgo: Double, _ close: Double) -> PricePoint { StatsFixtures.point(hoursAgo, close) }

    func testOnlyUsablePricesBecomePointsInOrderAndOnce() {
        let end = Int(now.timeIntervalSince1970)
        let points = PriceHistory.points(from: [
            StatsFixtures.snapshot(end - 100, close: "3", low: "4", high: "2", volume: "7"),
            StatsFixtures.snapshot(end - 300, close: "1", low: "0.5", high: "1.5"),
            StatsFixtures.snapshot(end - 300, close: "9"),
            StatsFixtures.snapshot(end - 200, close: nil),
            StatsFixtures.snapshot(end - 150, close: "0"),
            StatsFixtures.snapshot(end + 500, close: "5")
        ], now: now)
        XCTAssertEqual(points.map(\.close), [1, 3])
        XCTAssertEqual(points[0].low, 0.5); XCTAssertEqual(points[0].high, 1.5)
        // A low above the close and a high below it are not a low and a high.
        XCTAssertEqual(points[1].low, 3); XCTAssertEqual(points[1].high, 3)
        XCTAssertNil(points[0].volumeUSD); XCTAssertEqual(points[1].volumeUSD, 7)
    }

    func testAPriceLineEndsAtThePriceShown() {
        let series = ValueSeries.price([point(30, 9), point(20, 1), point(10, 2)], range: .day, current: 3, now: now)
        XCTAssertEqual(series.points.map(\.value), [1, 2, 3], "what is older than the range is left out")
        XCTAssertEqual(series.points.last?.time, now.timeIntervalSince1970)
        XCTAssertEqual(series.relativeChange, 2)
        XCTAssertTrue(series.isDrawable)
        XCTAssertFalse(ValueSeries.price([], range: .day, current: 3, now: now).isDrawable, "a price alone is not a line")
    }

    func testACurrentQuoteReplacesTheFinalBucketAtTheSameInstant() {
        let series = ValueSeries.price([point(2, 1), point(1, 2), point(0, 3)], range: .day, current: 4, now: now)
        XCTAssertEqual(series.points.map(\.value), [1, 2, 4])
        XCTAssertEqual(Set(series.points.map(\.time)).count, 3)
    }

    func testAHoleIsMarked() {
        let series = ValueSeries.price([point(20, 1), point(19, 1), point(10, 1)], range: .day, current: nil, now: now)
        XCTAssertEqual(series.points.map(\.followsHole), [false, false, true])
    }

    func testAPortfolioEndsAtTheTotalAndCarriesTheRest() {
        let series = ValueSeries.portfolio([
            .init(amount: 10, price: 2, history: [point(3, 1), point(2, 1.5), point(1, 2)]),
            // No history: it keeps today's price.
            .init(amount: 1, price: 5, history: [])
        ], total: 30, range: .day, now: now)
        // 25 is known; the 5 the card counts beyond that goes through the whole line.
        XCTAssertEqual(series.points.last?.value, 30)
        XCTAssertEqual(series.points.first?.value ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(series.points.map(\.time), series.points.map(\.time).sorted())
        XCTAssertEqual(Set(series.points.map(\.time)).count, series.points.count)
    }

    func testATokenListedLaterDoesNotLookLikeMoneyComingIn() {
        let series = ValueSeries.portfolio([
            .init(amount: 1, price: 1, history: [point(9, 1), point(5, 1), point(1, 1)]),
            .init(amount: 1, price: 4, history: [point(1, 4)])
        ], total: 5, range: .day, now: now)
        XCTAssertTrue(series.points.allSatisfy { abs($0.value - 5) < 1e-9 }, "\(series.points.map(\.value))")
        XCTAssertEqual(series.relativeChange, 0)
    }

    func testNoTotalNoLine() {
        let holding = ValueSeries.Holding(amount: 1, price: 1, history: [point(2, 1), point(1, 1)])
        XCTAssertEqual(ValueSeries.portfolio([holding], total: 0, range: .day, now: now), .empty)
        XCTAssertEqual(ValueSeries.portfolio([holding], total: .nan, range: .day, now: now), .empty)
        XCTAssertEqual(ValueSeries.portfolio([.init(amount: 1, price: 1, history: [])], total: 1, range: .day, now: now), .empty)
    }

    func testResamplingKeepsTheEndsAndTheShape() {
        let series = ValueSeries([(time: 0, value: 0), (time: 10, value: 10), (time: 20, value: 0)], longestStep: 100)
        XCTAssertEqual(series.resampled(to: 5), [0, 5, 10, 5, 0])
    }

    func testTheDayNeedsMostOfADay() {
        XCTAssertNil(PriceDay((0 ..< 11).map { point(Double($0), 1) }, current: 1, now: now))
        let day = PriceDay((0 ..< 20).map { point(Double($0), 1) }, current: 1.05, now: now)
        XCTAssertEqual(day?.low ?? 0, 0.9, accuracy: 1e-9)
        XCTAssertEqual(day?.high ?? 0, 1.1, accuracy: 1e-9)
        XCTAssertEqual(day?.position ?? 0, 0.75, accuracy: 1e-9)
        XCTAssertEqual(day?.volumeUSD, 20)
        let incomplete = (0 ..< 24).map { StatsFixtures.point(Double($0), 1, volume: $0 == 2 ? nil : 1) }
        XCTAssertNil(PriceDay(incomplete, current: 1, now: now)?.volumeUSD)
        // A price past the day's own high moves the high, and stands at its end.
        XCTAssertEqual(PriceDay((0 ..< 20).map { point(Double($0), 1) }, current: 3, now: now)?.position, 1)
    }

    func testWindowsCoverTheRangeWithoutAGapAndFitInAnAnswer() {
        for (bucket, seconds) in [(PIBucket.hour, 7 * 86_400), (.day, 365 * 86_400), (.hour, 3_600)] {
            let windows = PIAssetSnapshotWindow.covering(assetId: "a", bucket: bucket, from: 1_000, to: 1_000 + seconds)
            XCTAssertEqual(windows.first?.from, 1_000); XCTAssertEqual(windows.last?.to, 1_000 + seconds)
            for (one, next) in zip(windows, windows.dropFirst()) { XCTAssertEqual(one.to, next.from) }
            XCTAssertTrue(windows.allSatisfy { $0.to - $0.from <= 100 * bucket.seconds })
        }
        XCTAssertTrue(PIAssetSnapshotWindow.covering(assetId: "a", bucket: .day, from: 5, to: 5).isEmpty)
    }

    func testTheNetworksDayNeedsMostOfItsHours() throws {
        let end = Int(now.timeIntervalSince1970)
        func rows(_ count: Int) -> [PINetworkSnapshot] {
            (0 ..< count).reversed().map {
                PINetworkSnapshot(id: "h\($0)", timestamp: end - $0 * 3_600, transactions: 2,
                                  liquidityUSD: try? PIQuantity("900"), volumeUSD: try? PIQuantity("1.5"))
            }
        }
        let oversized = PINetworkSnapshot(id: "large", timestamp: end, transactions: Int.max, liquidityUSD: nil, volumeUSD: nil)
        let future = PINetworkSnapshot(id: "future", timestamp: end + 200, transactions: 1000, liquidityUSD: nil, volumeUSD: nil)
        XCTAssertNil(NetworkStatistics(.init(hours: rows(23) + [oversized], days: []), now: now).transactionsDay)
        XCTAssertEqual(NetworkStatistics(.init(hours: rows(23) + [future], days: []), now: now).transactionsDay, 46)
        let whole = NetworkStatistics(.init(hours: rows(24), days: rows(3)), now: now)
        XCTAssertEqual(whole.volumeDayUSD, 36); XCTAssertEqual(whole.transactionsDay, 48); XCTAssertEqual(whole.liquidityUSD, 900)
        XCTAssertEqual(whole.days.count, 3)
        let part = NetworkStatistics(.init(hours: rows(6), days: []), now: now)
        XCTAssertNil(part.volumeDayUSD, "six hours are not a day"); XCTAssertNil(part.transactionsDay)
        XCTAssertEqual(part.liquidityUSD, 900)
        XCTAssertTrue(NetworkStatistics(.init(hours: [], days: []), now: now).isEmpty)
    }
}

final class StatsStoreTests: XCTestCase {
    private actor Reads {
        var windows: [[PIAssetSnapshotWindow]] = []
        var fails = false
        func record(_ asked: [PIAssetSnapshotWindow]) throws {
            windows.append(asked)
            if fails { throw PIIndexerError.invalidResponse }
        }
        func fail(_ value: Bool) { fails = value }
        var count: Int { windows.count }
    }

    private final class Clock: @unchecked Sendable { var now = StatsFixtures.now }

    private func store(_ reads: Reads, _ clock: Clock, file: URL? = nil) -> StatsStore {
        StatsStore(readSnapshots: { windows in
            try await reads.record(windows)
            return StatsFixtures.answer(windows)
        }, readNetwork: { throw PIIndexerError.invalidResponse }, file: file, now: { clock.now })
    }

    func testAFreshHistoryIsNotReadAgainAndAnOldOneIs() async {
        let reads = Reads(), clock = Clock(), store = store(reads, clock)
        let first = await store.history(of: [StatsFixtures.xor], range: .day)
        XCTAssertGreaterThan(first[StatsFixtures.xor]?.points.count ?? 0, 20)
        _ = await store.history(of: [StatsFixtures.xor], range: .day)
        var count = await reads.count
        XCTAssertEqual(count, 1)
        clock.now += StatsRange.day.freshFor + 1
        _ = await store.history(of: [StatsFixtures.xor], range: .day)
        count = await reads.count
        XCTAssertEqual(count, 2)
    }

    func testTwoScreensShareOneRead() async {
        let reads = Reads(), store = store(reads, Clock())
        async let one = store.history(of: [StatsFixtures.xor], range: .day)
        async let two = store.history(of: [StatsFixtures.xor], range: .day)
        let answers = await [one, two]
        XCTAssertEqual(answers[0], answers[1])
        let count = await reads.count
        XCTAssertEqual(count, 1)
    }

    func testAFailureKeepsTheLastGoodHistoryAndRestsForAMinute() async {
        let reads = Reads(), clock = Clock(), store = store(reads, clock)
        let good = await store.history(of: [StatsFixtures.xor], range: .day)
        await reads.fail(true)
        clock.now += 600
        let kept = await store.history(of: [StatsFixtures.xor], range: .day)
        XCTAssertEqual(kept, good)
        _ = await store.history(of: [StatsFixtures.xor], range: .day)
        var count = await reads.count
        XCTAssertEqual(count, 2, "it rests after a failure")
        clock.now += StatsStore.restAfterFailure + 1
        _ = await store.history(of: [StatsFixtures.xor], range: .day)
        count = await reads.count
        XCTAssertEqual(count, 3)
        clock.now += StatsStore.lastGoodFor
        let old = await store.savedHistory(of: [StatsFixtures.xor], range: .day)
        XCTAssertTrue(old.isEmpty, "a day later it is not shown any more")
    }

    func testNoRequestIsLargerThanTheIndexerTakesAndOddIdsAreNotAsked() async {
        let reads = Reads(), store = store(reads, Clock())
        let ids = (0 ..< 20).map { "0x" + String(format: "%064x", $0) }
        let answer = await store.history(of: ids + ["xor", "0xABC", ""], range: .year)
        XCTAssertEqual(Set(answer.keys), Set(ids))
        let windows = await reads.windows
        XCTAssertTrue(windows.allSatisfy { $0.count <= PIIndexerClient.maximumSnapshotWindows })
        XCTAssertEqual(Set(windows.flatMap { $0 }).count, windows.flatMap { $0 }.count)
    }

    func testTheHistoryIsThereAfterARestart() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let reads = Reads(), clock = Clock()
        let before = await store(reads, clock, file: file).history(of: [StatsFixtures.xor], range: .week)
        let after = await store(reads, clock, file: file).savedHistory(of: [StatsFixtures.xor], range: .week)
        XCTAssertEqual(before, after); XCTAssertFalse(after.isEmpty)
        try Data("not json".utf8).write(to: file)
        let broken = await store(reads, clock, file: file).savedHistory(of: [StatsFixtures.xor], range: .week)
        XCTAssertTrue(broken.isEmpty)
    }
}

@MainActor
final class StatsLineFeedTests: XCTestCase {
    private func wait(_ what: String, _ condition: () -> Bool) async {
        for _ in 0 ..< 200 where !condition() { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), what)
    }

    private func feed(answering ranges: Set<PIBucket>, remember: @escaping (StatsRange) -> Void = { _ in }) -> StatsLineFeed {
        let store = StatsStore(readSnapshots: { windows in
            guard let bucket = windows.first?.bucket, ranges.contains(bucket) else { throw PIIndexerError.invalidResponse }
            return StatsFixtures.answer(windows)
        }, readNetwork: { throw PIIndexerError.invalidResponse }, file: nil, now: { StatsFixtures.now })
        let feed = StatsLineFeed(store: store, range: .day, now: { StatsFixtures.now }, remember: remember)
        feed.update(ids: [StatsFixtures.xor]) { histories, range in
            .price(histories[StatsFixtures.xor]?.points ?? [], range: range, current: 2, now: StatsFixtures.now)
        }
        return feed
    }

    func testTheLineWaitsArrivesAndFollowsTheRange() async {
        var remembered: [StatsRange] = []
        let feed = feed(answering: [.hour, .day]) { if remembered.last != $0 { remembered.append($0) } }
        XCTAssertEqual(feed.model?.isWaiting, true)
        await wait("the day's line") { feed.model?.isWaiting == false }
        XCTAssertEqual(feed.model?.range, .day)
        feed.select(.month)
        // The day's line stays on screen while the month is read.
        XCTAssertEqual(feed.model?.selected, .month); XCTAssertEqual(feed.model?.range, .day)
        XCTAssertFalse(feed.model?.series.points.isEmpty ?? true)
        await wait("the month's line") { feed.model?.range == .month }
        XCTAssertEqual(remembered, [.day, .month])
    }

    func testARangeThatCannotBeHadGoesBackToTheOneBefore() async {
        let feed = feed(answering: [.hour])
        await wait("the day's line") { feed.model?.isWaiting == false }
        feed.select(.year)
        XCTAssertEqual(feed.model?.selected, .year)
        await wait("back to the day") { feed.model?.selected == .day }
        XCTAssertEqual(feed.model?.isWaiting, false)
    }

    func testWithoutAHistoryThereIsNoLineAtAll() async {
        let feed = feed(answering: [])
        await wait("no line") { feed.model == nil }
        feed.update(ids: []) { _, _ in .empty }
        XCTAssertNil(feed.model)
    }

    func testAPortfoliosTokensAreTheCountedOnesMostValuableFirst() {
        let tokens = PortfolioChartFeed.tokens(in: PortfolioFixtures.snapshot(), scope: .allWallets)
        // Hidden VAL, unpriced MEME, the zero PSWAP and the XOR on a testnet are not in the total, so not in the line.
        XCTAssertEqual(tokens.map(\.id), [PortfolioFixtures.eth.id, PortfolioFixtures.xor.id])
        XCTAssertEqual(tokens.map(\.amount), [0.5, 150_000])
    }
}

final class ActivityStatisticsTests: XCTestCase {
    private let now = StatsFixtures.now
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }()

    private func base(_ daysAgo: Double, fee: String = "0.5", _ status: TransactionBase.Status = .success) -> TransactionBase {
        TransactionBase(txHash: UUID().uuidString, blockHash: "", fee: Amount(value: Decimal(string: fee)!), status: status,
                        timestamp: "\(Int(now.timeIntervalSince1970 - daysAgo * 86_400))")
    }

    private func transfer(_ daysAgo: Double, _ type: TransferTransaction.TransferType, _ status: TransactionBase.Status = .success) -> Transaction {
        TransferTransaction(base: base(daysAgo, status), amount: Amount(value: 1), peer: "", transferType: type, tokenId: "")
    }

    private func swap(_ daysAgo: Double, _ status: TransactionBase.Status = .success) -> Transaction {
        Swap(base: base(daysAgo, status), fromTokenId: "", toTokenId: "", fromAmount: Amount(value: 1), toAmount: Amount(value: 1), market: .smart)
    }

    func testEachTransactionIsCountedOnceUnderWhatItDid() throws {
        let stats = try XCTUnwrap(ActivityStatistics([
            transfer(0, .outcoming), transfer(1, .incoming), swap(1), swap(2, .failed), swap(0, .pending), transfer(40, .outcoming),
            SetReferrerTransaction(base: base(3), who: "", isMyReferrer: false, tokenId: "")
        ], isComplete: true, now: now, calendar: calendar))
        XCTAssertTrue(stats.isWhole); XCTAssertEqual(stats.days.count, 30)
        XCTAssertEqual(stats.count, 5)
        XCTAssertEqual(ActivityStatistics.Kind.allCases.map(stats.count), [1, 1, 1, 2])
        XCTAssertEqual(stats.days.last?.total, 1, "today"); XCTAssertEqual(stats.days[28].total, 2)
        // The transfer, the swap and the failed swap: others paid for the one that came in and for the referral.
        XCTAssertEqual(stats.fees, Decimal(string: "1.5"))
    }

    func testAListThatGoesOnCountsOnlyWholeDays() throws {
        let rows = [transfer(0, .outcoming), transfer(3, .outcoming), transfer(6, .outcoming)]
        let part = try XCTUnwrap(ActivityStatistics(rows, isComplete: false, now: now, calendar: calendar))
        XCTAssertFalse(part.isWhole)
        XCTAssertEqual(part.days.count, 6)
        XCTAssertEqual(part.count, 2, "the oldest day may have more")
        XCTAssertNil(ActivityStatistics(Array(rows.prefix(2).dropLast()), isComplete: false, now: now, calendar: calendar),
                     "a list full of today says nothing about a month")
    }

    func testNothingInThirtyDaysNoCard() {
        XCTAssertNil(ActivityStatistics([], isComplete: true, now: now, calendar: calendar))
        XCTAssertNil(ActivityStatistics([transfer(31, .outcoming), swap(1, .pending)], isComplete: true, now: now, calendar: calendar))
    }

    func testAnUnknownFeeIsNotCountedAsNothing() throws {
        let rows: [Transaction] = [transfer(1, .outcoming), SubmittedTransaction(base: base(0, fee: "0"), outcome: .succeeded)]
        XCTAssertNil(try XCTUnwrap(ActivityStatistics(rows, isComplete: true, now: now, calendar: calendar)).fees)
        let never = SubmittedTransaction(base: base(0, fee: "0", .failed), outcome: .notIncluded)
        let stats = try XCTUnwrap(ActivityStatistics([rows[0], never], isComplete: true, now: now, calendar: calendar))
        XCTAssertEqual(stats.count, 1, "what never happened is not counted"); XCTAssertEqual(stats.fees, Decimal(string: "0.5"))
    }
}
