// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import sorawallet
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

final class StatsSnapshotValidationTests: XCTestCase {
    func testAssetIdentifiersOnlyAllowLowercaseASCIIHex() {
        let prefix = "0x" + String(repeating: "a", count: 63)
        XCTAssertTrue(PIIndexerClient.isAssetIdentifier(prefix + "0"))
        XCTAssertTrue(PIIndexerClient.isAssetIdentifier(prefix + "f"))
        for suffix in ["", "00", "f\n", "F", "g", "ｆ", "０", "١", "\u{0}"] {
            XCTAssertFalse(PIIndexerClient.isAssetIdentifier(prefix + suffix))
        }
        XCTAssertFalse(PIIndexerClient.isAssetIdentifier("0X" + String(repeating: "1", count: 64)))
    }

    func testAssetSnapshotIDsMatchBucketStartOrObservationAndCannotRepeat() {
        let window = PIAssetSnapshotWindow(assetId: StatsFixtures.xor, bucket: .hour, from: 3_600, to: 10_800)
        func row(_ time: Int, _ suffix: String) -> PIAssetSnapshot {
            PIAssetSnapshot(id: "asset-\(window.assetId)-HOUR-\(suffix)", timestamp: time, priceUSD: nil, volume: nil)
        }
        XCTAssertNoThrow(try PIIndexerClient.validate([row(7_215, "7200"), row(4_000, "3600")], of: window))
        XCTAssertNoThrow(try PIIndexerClient.validate([row(7_215, "7215"), row(4_000, "4000")], of: window))
        for suffix in ["", "3600", "7201", "07200", "7200\n", "7215x"] {
            XCTAssertThrowsError(try PIIndexerClient.validate([row(7_215, suffix)], of: window))
        }
        XCTAssertThrowsError(try PIIndexerClient.validate([row(7_215, "7215"), row(7_215, "7200")], of: window))
        XCTAssertThrowsError(try PIIndexerClient.validate([row(7_215, "7200"), row(7_210, "7200")], of: window))
    }

    func testNetworkSnapshotsRejectWrongDayAndDuplicateObservations() {
        func row(_ time: Int, _ stamp: Int) -> PINetworkSnapshot {
            PINetworkSnapshot(id: "network-all-DAY-\(stamp)", timestamp: time, transactions: 2,
                              liquidityUSD: nil, volumeUSD: nil)
        }
        let latest = row(172_801, 172_800)
        XCTAssertNoThrow(try PIIndexerClient.validate([latest, row(86_409, 86_400)], atMost: 2, bucket: .day))
        XCTAssertThrowsError(try PIIndexerClient.validate([row(172_801, 86_400)], atMost: 2, bucket: .day))
        XCTAssertThrowsError(try PIIndexerClient.validate([row(172_801, 172_801), latest], atMost: 2, bucket: .day))
    }

    func testWindowBoundsDoNotOverflowAndNeverExceedTheRequestLimit() {
        func windows(_ start: Int, _ end: Int) -> [PIAssetSnapshotWindow] {
            PIAssetSnapshotWindow.covering(assetId: StatsFixtures.xor, bucket: .day, from: start, to: end)
        }
        XCTAssertEqual(windows(Int.max - 10, Int.max).last?.to, Int.max)
        XCTAssertTrue(windows(Int.min, Int.max).isEmpty)
        let limit = PIIndexerClient.maximumSnapshotWindows * PIAssetSnapshotWindow.maximumBuckets * PIBucket.day.seconds
        XCTAssertEqual(windows(0, limit).count, PIIndexerClient.maximumSnapshotWindows)
        XCTAssertTrue(windows(0, limit + 1).isEmpty)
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

    func testPortfolioIncludesBothPartialBucketsAndKeepsExactBoundaries() {
        for range in StatsRange.allCases {
            let step = Double(range.bucket.seconds)
            let end = 2_000 * step + 10
            let start = end - Double(range.seconds)
            let boundary = (start / step).rounded(.up) * step
            func quote(_ time: Double, _ value: Double) -> PricePoint {
                PricePoint(time: time, close: value, low: value, high: value, volumeUSD: nil)
            }
            let points = [quote(start, 1), quote(start + 1, 2), quote(boundary, 3),
                          quote(end - 11, 4), quote(end, 5)]
            let series = ValueSeries.portfolio([.init(amount: 2, price: 6, history: points)],
                                               total: 12, range: range, now: Date(timeIntervalSince1970: end))
            XCTAssertEqual(series.points.map(\.value), [4, 6, 8, 12])
            XCTAssertEqual(series.points.map(\.followsHole), [false, false, true, false])
            XCTAssertEqual(series.points.first?.time, boundary.nextDown)
            XCTAssertEqual(series.points.last?.time, end)
        }
    }

    func testOpeningQuoteAtABoundaryAndBeforeListing() {
        let points = [point(9, 1), point(4, 2), point(2, 3)]
        let history = PriceHistory(points: points, readAt: now)
        XCTAssertEqual(history.openingPrice(at: points[0].time - 100), 1)
        XCTAssertEqual(history.openingPrice(at: points[1].time.nextDown), 1)
        XCTAssertEqual(history.openingPrice(at: points[1].time), 2)
        XCTAssertEqual(history.openingPrice(at: now.timeIntervalSince1970), 3)
        XCTAssertNil(history.openingPrice(at: .nan))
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

    func testChartBoundsAndChangesRejectBrokenInputs() {
        let series = ValueSeries([(0, 4), (1, 1), (2, 8), (3, 3)], longestStep: 2)
        XCTAssertEqual(series.low, 1)
        XCTAssertEqual(series.high, 8)
        XCTAssertNil(ValueSeries.empty.low)
        XCTAssertNil(ValueSeries.empty.high)
        for bad: ValueSeries.Point in [.init(time: 2, value: .nan), .init(time: 2, value: .infinity),
                                       .init(time: .infinity, value: 1), .init(time: 0, value: 1),
                                       .init(time: 1, value: 2)] {
            XCTAssertEqual(ValueSeries(points: [.init(time: 1, value: 1), bad]), .empty)
        }
        let tiny = ValueSeries([(0, Double.leastNormalMagnitude), (1, 3)], longestStep: 2)
        XCTAssertNil(tiny.relativeChange)
    }

    func testUnusablePricesCannotPoisonALineOrFillThePastWithAFutureQuote() {
        let valid = [point(3, 1), point(2, 2), point(1, 3)]
        let line = ValueSeries.price([point(6, .nan), point(5, -1)] + valid, range: .day, current: nil, now: now)
        XCTAssertEqual(line.points.map(\.value), [1, 2, 3])
        let base = ValueSeries.Holding(amount: 1, price: 3, history: valid)
        let future = ValueSeries.Holding(amount: 2, price: 5, history: [point(-1, 999)])
        let portfolio = ValueSeries.portfolio([base, future], total: 13, range: .day, now: now)
        XCTAssertEqual(portfolio.points.map(\.value), [11, 12, 13, 13])
        for history in [[point(1, 1), point(2, 2)], [point(1, .nan)], [point(1, 0)]] {
            let broken = ValueSeries.Holding(amount: 1, price: 1, history: history)
            XCTAssertEqual(ValueSeries.portfolio([base, broken], total: 4, range: .day, now: now), .empty)
        }
    }

    func testDailyRangeUsesTheLatestCloseAndRequiresCompleteValidVolume() throws {
        let rows = (0..<12).map { point(Double($0), $0 == 0 ? 3 : 1) }
        let day = try XCTUnwrap(PriceDay(rows, current: nil, now: now))
        XCTAssertEqual(day.position, (3 - 0.9) / (3.3 - 0.9), accuracy: 1e-9)
        XCTAssertEqual(day.volumeUSD, 12)
        XCTAssertNil(PriceDay(Array(rows.dropFirst()) + [point(0, .nan)], current: nil, now: now))
        for amount in [-1.0, .infinity, .nan] {
            let partial = try XCTUnwrap(PriceDay(rows + [StatsFixtures.point(12, 1, volume: amount)], current: 2, now: now))
            XCTAssertNil(partial.volumeUSD)
        }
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

    func testARefreshUsesTheSameClockReadingForEveryBatch() async {
        let clock = Clock(), reads = Reads()
        let store = StatsStore(readSnapshots: { windows in
            try await reads.record(windows)
            return StatsFixtures.answer(windows)
        }, file: nil, now: {
            defer { clock.now += 3_600 }
            return clock.now
        })
        let ids = (0..<9).map { "0x" + String(format: "%064x", $0) }
        let histories = await store.history(of: ids, range: .year)
        let batches = await reads.windows
        XCTAssertGreaterThan(batches.count, 1)
        XCTAssertEqual(histories.count, ids.count)
        XCTAssertEqual(Set(histories.values.map(\.readAt)), [StatsFixtures.now])
        let latest = batches.compactMap { $0.last?.to }
        XCTAssertEqual(Set(latest), [Int(StatsFixtures.now.timeIntervalSince1970) + 60])
    }

    func testInvalidClockDoesNotStartAnUnboundedRequest() async {
        let reads = Reads(), clock = Clock()
        let store = store(reads, clock)
        for seconds in [Double.infinity, .nan, Double(Int.max), -1] {
            clock.now = Date(timeIntervalSince1970: seconds)
            let result = await store.history(of: [StatsFixtures.val], range: .year)
            XCTAssertTrue(result.isEmpty)
        }
        let count = await reads.count
        XCTAssertEqual(count, 0)
    }

    func testBrokenWindowKeepsTheOldChartAndOtherTokensRefresh() async {
        let clock = Clock(), reads = Reads()
        let store = StatsStore(readSnapshots: { windows in
            try await reads.record(windows)
            let pass = await reads.count
            var answer = StatsFixtures.answer(windows, price: Double(pass))
            if pass > 1, let window = windows.first(where: { $0.assetId == StatsFixtures.xor }) {
                if pass == 2 {
                    answer[window]?.reverse()
                } else {
                    answer[window] = [StatsFixtures.snapshot(window.to, close: "999")]
                }
            }
            return answer
        }, file: nil, now: { clock.now })
        let ids = [StatsFixtures.xor, StatsFixtures.val]
        let original = await store.history(of: ids, range: .year)
        let batches = await reads.windows
        let windows = batches.flatMap { $0 }.filter { $0.assetId == StatsFixtures.xor }
        let rows = StatsFixtures.answer(windows, price: 1).values.flatMap { $0 }
        XCTAssertGreaterThan(windows.count, 1)
        XCTAssertEqual(original[StatsFixtures.xor]?.points, PriceHistory.points(from: rows, now: clock.now))
        for pass in 2...3 {
            clock.now += StatsRange.year.freshFor + 1
            let update = await store.history(of: ids, range: .year)
            XCTAssertEqual(update[StatsFixtures.xor], original[StatsFixtures.xor])
            XCTAssertEqual(update[StatsFixtures.val]?.points.last?.close, Double(pass))
        }
    }

    func testSharedMultiBatchHistoryIsCompleteOnDiskWhenTheReadReturns() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let reads = Reads(), clock = Clock()
        let store = store(reads, clock, file: file)
        let ids = (0..<9).map { "0x" + String(format: "%064x", $0) }
        async let first = store.history(of: ids, range: .year)
        async let second = store.history(of: ids.reversed() + ids, range: .year)
        let (one, two) = await (first, second)
        XCTAssertEqual(one, two)
        XCTAssertEqual(Set(one.keys), Set(ids))
        let restored = await self.store(reads, clock, file: file).savedHistory(of: ids, range: .year)
        XCTAssertEqual(restored, one)
        let windows = await reads.windows
        XCTAssertGreaterThan(windows.count, 1)
        XCTAssertEqual(Set(windows.flatMap { $0 }).count, windows.flatMap { $0 }.count)
    }

    func testIncompleteRefreshRetainsOnlyTheLastUsableQuoteWithoutExtendingItsAge() async {
        let reads = Reads(), clock = Clock()
        let store = StatsStore(readSnapshots: { windows in
            try await reads.record(windows)
            let number = await reads.count
            if number == 2 { return StatsFixtures.answer(windows.filter { $0.assetId != StatsFixtures.xor }, price: 5) }
            if number >= 3 { return Dictionary(uniqueKeysWithValues: windows.map { ($0, []) }) }
            return StatsFixtures.answer(windows)
        }, readNetwork: { throw PIIndexerError.invalidResponse }, file: nil, now: { clock.now })
        let ids = [StatsFixtures.xor, StatsFixtures.val]
        let first = await store.history(of: ids, range: .day)
        clock.now += StatsRange.day.freshFor + 1
        let partial = await store.history(of: ids, range: .day)
        XCTAssertEqual(partial[StatsFixtures.xor], first[StatsFixtures.xor])
        XCTAssertEqual(partial[StatsFixtures.val]?.points.last?.close, 5)
        _ = await store.history(of: ids, range: .day)
        let count = await reads.count
        XCTAssertEqual(count, 2)
        clock.now += StatsStore.restAfterFailure + 1
        let empty = await store.history(of: ids, range: .day)
        XCTAssertEqual(empty, partial)
        clock.now += StatsStore.lastGoodFor
        let expired = await store.history(of: ids, range: .day)
        XCTAssertTrue(expired.isEmpty)
    }

    func testBrokenCachedSeriesIsRetriedWithoutDiscardingOtherTokens() async throws {
        struct Entry: Encodable {
            let key: StatsStore.Key
            let history: PriceHistory
        }
        struct Saved: Encodable {
            let version = 1
            let histories: [Entry]
        }
        let reads = Reads(), clock = Clock()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        func entry(_ id: String, _ hours: [Double]) -> Entry {
            let history = PriceHistory(points: hours.map { StatsFixtures.point($0, 1) }, readAt: clock.now)
            return Entry(key: .init(assetId: id, range: .day), history: history)
        }
        let ids = [StatsFixtures.xor, StatsFixtures.val]
        for hours in [[1.0, 2], [1, 1], [1, -1]] {
            let saved = Saved(histories: [entry(ids[0], [3, 2, 1]), entry(ids[1], hours)])
            try JSONEncoder().encode(saved).write(to: file)
            let store = store(reads, clock, file: file)
            let cached = await store.savedHistory(of: ids, range: .day)
            XCTAssertEqual(Set(cached.keys), [ids[0]])
            let updated = await store.history(of: ids, range: .day)
            XCTAssertEqual(Set(updated.keys), Set(ids))
            let requested = await reads.windows.last?.map(\.assetId)
            XCTAssertEqual(requested, [ids[1]])
        }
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

    func testARangeCanBeRetriedAfterTheStoreBackoff() async {
        final class Clock { var now = StatsFixtures.now }
        let clock = Clock()
        let store = StatsStore(readSnapshots: { windows in
            if windows.first?.bucket == .day, clock.now == StatsFixtures.now { throw PIIndexerError.invalidResponse }
            return StatsFixtures.answer(windows)
        }, readNetwork: { throw PIIndexerError.invalidResponse }, file: nil, now: { clock.now })
        let feed = StatsLineFeed(store: store, range: .day, now: { clock.now })
        feed.update(ids: [StatsFixtures.xor]) { history, range in
            .price(history[StatsFixtures.xor]?.points ?? [], range: range, current: 2, now: clock.now)
        }
        await wait("day available") { feed.model?.isWaiting == false }
        feed.select(.year)
        await wait("failed year falls back to day") { feed.model?.selected == .day }
        clock.now += StatsStore.restAfterFailure + 1
        feed.select(.year)
        XCTAssertEqual(feed.model?.selected, .year)
        await wait("year available after retry") { feed.model?.range == .year }
    }

    func testChangingTokensDropsRemovedHistoryBeforeTheNextAnswer() async {
        let feed = feed(answering: [.hour])
        await wait("first token drawn") { feed.model?.isWaiting == false }
        XCTAssertNotNil(feed.displayedHistory[StatsFixtures.xor])
        feed.update(ids: [StatsFixtures.val]) { history, range in
            XCTAssertNil(history[StatsFixtures.xor])
            return .price(history[StatsFixtures.val]?.points ?? [], range: range, current: 3, now: StatsFixtures.now)
        }
        XCTAssertTrue(feed.displayedHistory.isEmpty)
        await wait("second token drawn") { feed.model?.isWaiting == false }
        XCTAssertEqual(Set(feed.displayedHistory.keys), [StatsFixtures.val])
        feed.update(ids: []) { _, _ in .empty }
        XCTAssertNil(feed.model)
        XCTAssertTrue(feed.displayedHistory.isEmpty)
    }

    func testWithoutAHistoryThereIsNoLineAtAll() async {
        let feed = feed(answering: [])
        await wait("no line") { feed.model == nil }
        feed.update(ids: []) { _, _ in .empty }
        XCTAssertNil(feed.model)
    }

    func testContributionMatchesDisplayedRangeAndLeavesUnknownHistoryUnpriced() throws {
        let snapshot = PortfolioFixtures.snapshot()
        let daily = PortfolioChartFeed.contributions(snapshot, scope: .allWallets, start: nil, history: [:])
        XCTAssertEqual(daily.map { $0.token.symbol }, ["XOR", "ETH"])
        let total = PortfolioAggregator.summary(snapshot, scope: .allWallets)
        XCTAssertEqual(PortfolioFormat.signedFiat(daily.compactMap(\.change).reduce(0, +)), PortfolioFormat.signedFiat(total.change24h))
        let opening = StatsFixtures.point(5, 2090)
        let history = PriceHistory(points: [opening, StatsFixtures.point(2, 2120)], readAt: StatsFixtures.now)
        let ranked = PortfolioChartFeed.contributions(snapshot, scope: .allWallets, start: opening.time,
                                                       history: [PortfolioFixtures.eth.id: history])
        XCTAssertEqual(ranked.map { $0.token.symbol }, ["ETH", "XOR"])
        XCTAssertEqual(ranked.first?.change, -45)
        XCTAssertNil(ranked.last?.change)
        XCTAssertEqual(PortfolioChartFeed.contributions(snapshot, scope: .wallet("A"), start: nil,
                                                         history: [:]).map { $0.token.symbol }, ["XOR"])
    }

    func testContributionNeverUsesFutureOrInvalidOpeningPrices() {
        let id = PortfolioFixtures.eth.id
        let now = StatsFixtures.now
        for point in [StatsFixtures.point(-1, 800), StatsFixtures.point(1, 0), StatsFixtures.point(1, -1)] {
            let history = PriceHistory(points: [point], readAt: now)
            let rows = PortfolioChartFeed.contributions(PortfolioFixtures.snapshot(), scope: .allWallets,
                                                       start: now.timeIntervalSince1970 - 7200, history: [id: history])
            XCTAssertTrue(rows.allSatisfy { $0.change == nil })
        }
    }

    func testChartRanksCombinedBalancesAndResolvesTiesAtTheLimit() {
        let base = PortfolioFixtures.snapshot()
        let ids = (0..<16).map { "token-\($0)" }
        var holdings = ids.reversed().map { id in
            PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.token(id, id, "2", nil), "1")
        }
        let shared = PortfolioFixtures.token("shared", "A", "1", nil)
        holdings += [PortfolioFixtures.holding("A", .sora2, shared, "1"),
                     PortfolioFixtures.holding("B", .sora2, PortfolioFixtures.token("shared", "B", "1", nil), "2"),
                     PortfolioFixtures.holding("removed", .sora2, shared, "500")]
        let snapshot = PortfolioSnapshot(wallets: base.wallets, holdings: holdings, networks: base.networks,
                                         swapsAvailable: true, swapDisclaimerAccepted: true, liveNetworks: base.liveNetworks)
        let tokens = PortfolioChartFeed.tokens(in: snapshot, scope: .allWallets)
        XCTAssertEqual(tokens.map(\.id), ["shared"] + Array(ids.sorted().prefix(PortfolioChartFeed.tokenLimit - 1)))
        XCTAssertEqual(tokens.first?.amount, 3)
        let scoped = PortfolioChartFeed.tokens(in: snapshot, scope: .wallet("A"))
        XCTAssertEqual(scoped.map(\.id), Array(ids.sorted().prefix(PortfolioChartFeed.tokenLimit)))
        let rows = PortfolioChartFeed.contributions(snapshot, scope: .allWallets, start: nil, history: [:])
        XCTAssertEqual(rows.first { $0.token.id == "shared" }?.token.symbol, "B")
    }

    func testDistinctQuotesKeepTheirOwnAmountsAndShareOneBreakdownRow() {
        let base = PortfolioFixtures.snapshot()
        let id = String(format: "0x%064d", 42)
        var native = id
        native.makeContiguousUTF8()
        let first = PortfolioFixtures.token(id, "FIRST", "1", nil)
        let second = PortfolioFixtures.token(native, "SECOND", "2", nil)
        let holdings = [
            PortfolioFixtures.holding("A", .sora2, first, "4"),
            PortfolioFixtures.holding("B", .sora2, first, "1"),
            PortfolioFixtures.holding("A", .minamoto, second, "3"),
            PortfolioFixtures.holding("A", .sora2, PortfolioFixtures.val, "100", hidden: true)
        ]
        let snapshot = PortfolioSnapshot(wallets: base.wallets, holdings: holdings, networks: base.networks,
                                         swapsAvailable: true, swapDisclaimerAccepted: true, liveNetworks: base.liveNetworks)
        XCTAssertEqual(PortfolioChartFeed.tokens(in: snapshot, scope: .allWallets), [
            .init(id: id, amount: 3, price: 2), .init(id: id, amount: 5, price: 1)
        ])
        let point = StatsFixtures.point(1, 0.5)
        let history = PriceHistory(points: [point], readAt: StatsFixtures.now)
        let rows = PortfolioChartFeed.contributions(snapshot, scope: .allWallets, start: point.time, history: [id: history])
        XCTAssertEqual(rows.map(\.token.symbol), ["SECOND"])
        XCTAssertEqual(rows.first?.change, 7)
    }

    func testBreakdownMetadataSharesTheListTieRulesAcrossWalletsAndNetworks() {
        func holding(_ wallet: String, _ network: PortfolioNetwork, _ symbol: String,
                     amount: String = "2", price: String = "3") -> PortfolioHolding {
            PortfolioFixtures.holding(wallet, network, PortfolioFixtures.token("id", symbol, price, "100"), amount)
        }
        let holdings = [
            holding("A", .sora2, "SMALL", amount: "1", price: "6"),
            holding("A", .minamoto, "OTHER"),
            holding("B", .sora2, "B"),
            holding("A", .sora2, "FIRST"),
            holding("A", .sora2, "LAST")
        ]
        for count in 1...holdings.count {
            let group = Array(holdings.prefix(count))
            let first = PortfolioAggregator.sortedLargestFirst(group).first?.token
            XCTAssertEqual(PortfolioAggregator.leadingToken(group), first)
            let day = PortfolioAggregator.dailyBreakdown(group)
            XCTAssertEqual(day?.token, first)
            XCTAssertEqual(day?.change, Decimal(3 * count))
        }
        XCTAssertEqual(PortfolioAggregator.leadingToken(holdings)?.symbol, "FIRST")
    }

    func testOverflowInOneQuoteDoesNotLeaveAPartialTokenChange() {
        let base = PortfolioFixtures.snapshot()
        let small = PortfolioFixtures.token("id", "A", "2", nil)
        let large = PortfolioFixtures.token("id", "B", "1", nil)
        let holdings = [
            PortfolioFixtures.holding("A", .sora2, small, "1e-50"),
            PortfolioHolding(walletId: "B", network: .sora2, token: large, amount: .greatestFiniteMagnitude,
                             transferable: 0, isHidden: false)
        ]
        let snapshot = PortfolioSnapshot(wallets: base.wallets, holdings: holdings, networks: base.networks,
                                         swapsAvailable: true, swapDisclaimerAccepted: true, liveNetworks: base.liveNetworks)
        let point = StatsFixtures.point(1, 1e150)
        let history = PriceHistory(points: [point], readAt: StatsFixtures.now)
        XCTAssertEqual(PortfolioChartFeed.tokens(in: snapshot, scope: .allWallets).count, 2)
        let rows = PortfolioChartFeed.contributions(snapshot, scope: .allWallets, start: point.time, history: ["id": history])
        XCTAssertEqual(rows.count, 1)
        XCTAssertNil(rows.first?.change)
    }

    func testBreakdownDistinguishesUnknownFromFlatAndOverflow() {
        typealias Row = PortfolioChartFeed.Contribution
        let unknown = Row(token: PortfolioFixtures.xor, change: nil)
        let flat = Row(token: PortfolioFixtures.val, change: 0)
        let large = Row(token: PortfolioFixtures.eth, change: .greatestFiniteMagnitude)
        XCTAssertNil(Row.summary([]).total)
        XCTAssertNil(Row.summary([unknown]).total)
        XCTAssertTrue(Row.summary([unknown]).hasUnknown)
        XCTAssertEqual(Row.summary([flat, unknown]).total, 0)
        XCTAssertFalse(Row.summary([flat]).hasUnknown)
        XCTAssertNil(Row.summary([large, large]).total)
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
        // In XOR here, in the smallest unit in the transaction, as the history gives it.
        TransactionBase(txHash: UUID().uuidString, blockHash: "", fee: Amount(value: Decimal(string: fee)! * pow(10, 18)), status: status,
                        timestamp: "\(Int(now.timeIntervalSince1970 - daysAgo * 86_400))")
    }

    private func transfer(_ daysAgo: Double, _ type: TransferTransaction.TransferType, _ status: TransactionBase.Status = .success) -> Transaction {
        TransferTransaction(base: base(daysAgo, status), amount: Amount(value: 1), peer: "", transferType: type, tokenId: "")
    }

    private func swap(_ daysAgo: Double, _ status: TransactionBase.Status = .success) -> Transaction {
        Swap(base: base(daysAgo, status), fromTokenId: "", toTokenId: "", fromAmount: Amount(value: 1), toAmount: Amount(value: 1), market: .smart)
    }

    private func sent(at date: Date, fee: Decimal = 1_000_000_000_000_000_000) -> TransferTransaction {
        let base = TransactionBase(txHash: UUID().uuidString, blockHash: "", fee: Amount(value: fee),
                                   status: .success, timestamp: String(date.timeIntervalSince1970))
        return TransferTransaction(base: base, amount: Amount(value: 1), peer: "", transferType: .outcoming, tokenId: "")
    }

    func testSkippedMidnightDoesNotShiftOrDropTheFollowingDays() throws {
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Sao_Paulo"))
        // 2018-11-04 began at 01:00. November 5 began at midnight again.
        let transition = try XCTUnwrap(calendar.date(from: DateComponents(year: 2018, month: 11, day: 4, hour: 1)))
        let midnight = try XCTUnwrap(calendar.date(from: DateComponents(year: 2018, month: 11, day: 5)))
        let end = try XCTUnwrap(calendar.date(from: DateComponents(year: 2018, month: 11, day: 8, hour: 12)))
        let rows = [sent(at: midnight), sent(at: transition), sent(at: midnight.addingTimeInterval(-1)), sent(at: end)]
        let stats = try XCTUnwrap(ActivityStatistics(rows, isComplete: true, now: end, calendar: calendar))
        XCTAssertTrue(stats.isWhole)
        XCTAssertEqual(stats.days.last?.start, calendar.startOfDay(for: end))
        XCTAssertEqual(stats.days.first { $0.start == transition }?.total, 2)
        XCTAssertEqual(stats.days.first { $0.start == midnight }?.total, 1)
        XCTAssertEqual(stats.count, 4)
        XCTAssertEqual(stats.fees, 4)

        let partial = try XCTUnwrap(ActivityStatistics(rows, isComplete: false, now: end, calendar: calendar))
        XCTAssertEqual(partial.days.first?.start, midnight)
        XCTAssertEqual(partial.count, 2)
        XCTAssertEqual(partial.fees, 2)
    }

    func testRepeatedHourAndBothDayEdgesMatchTheChart() throws {
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 3)))
        let next = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 11, day: 4)))
        let rows = [start.addingTimeInterval(-1), start, start.addingTimeInterval(5_400),
                    start.addingTimeInterval(9_000), next.addingTimeInterval(-1), next].map { sent(at: $0) }
        let stats = try XCTUnwrap(ActivityStatistics(rows, isComplete: true, now: next, calendar: calendar))
        let selected = ActivityStatistics.Filter(day: start, kind: .sent)
        let matching = rows.filter { selected.includes($0, days: stats.days) }
        XCTAssertEqual(matching.map { $0.base.txHash }, rows[1...4].map { $0.base.txHash })
        XCTAssertEqual(stats.days.first { $0.start == start }?.total, matching.count)
        XCTAssertEqual(stats.days.last?.total, 1)
    }

    func testAFeeReadFromTheHistoryIsShownInXOR() throws {
        let item = TxHistoryItem(id: "0x1", blockHash: "0x2", module: "liquidityProxy", method: "swap",
                                 timestamp: String(Int(now.timeIntervalSince1970)), networkFee: "700000000000000", success: true, data: [
                                     TxHistoryItemParam(paramName: "baseAssetId", paramValue: "0x01"),
                                     TxHistoryItemParam(paramName: "targetAssetId", paramValue: "0x02"),
                                     TxHistoryItemParam(paramName: "baseAssetAmount", paramValue: "1"),
                                     TxHistoryItemParam(paramName: "targetAssetAmount", paramValue: "2"),
                                     TxHistoryItemParam(paramName: "selectedMarket", paramValue: "")
                                 ], nestedData: nil)
        let read = try HistoryTransactionMapper(myAddress: "cnTestOwner", assets: []).map(items: [item]).compactMap { $0 }
        XCTAssertEqual(read.count, 1)
        let stats = try XCTUnwrap(ActivityStatistics(read, isComplete: true, now: now, calendar: calendar))
        XCTAssertEqual(stats.fees, Decimal(string: "0.0007"))
        XCTAssertEqual(stats.summary(day: stats.days.last, kind: .swapped).fees, Decimal(string: "0.0007"))
        XCTAssertEqual(PortfolioFormat.amount(try XCTUnwrap(stats.fees), symbol: "XOR"), "0.0007 XOR")
    }

    func testInvalidFeesKeepCountsAndLeaveUnrelatedCategoriesUsable() throws {
        for invalid in [Decimal.nan, -1] {
            let stats = try XCTUnwrap(ActivityStatistics([sent(at: now, fee: invalid), swap(1)],
                                                         isComplete: true, now: now, calendar: calendar))
            XCTAssertEqual(stats.count, 2)
            XCTAssertNil(stats.fees)
            XCTAssertNil(stats.days.last?.fees)
            XCTAssertNil(stats.summary(day: nil, kind: .sent).fees)
            XCTAssertEqual(stats.summary(day: nil, kind: .swapped).fees, Decimal(string: "0.5"))
        }
    }

    func testAnInexactTotalAcrossDaysIsUnknownWithoutLosingDailyAmounts() throws {
        let rows = [sent(at: now, fee: .greatestFiniteMagnitude), sent(at: now.addingTimeInterval(-86_400), fee: 1)]
        let stats = try XCTUnwrap(ActivityStatistics(rows, isComplete: true, now: now, calendar: calendar))
        XCTAssertEqual(stats.days.last?.fees, try XCTUnwrap(ActivityStatistics.feeInXOR(rows[0].base)))
        XCTAssertNil(stats.fees)
        XCTAssertNil(stats.summary(day: nil, kind: .sent).fees)
    }

    func testUnrepresentableDailyFeesStayUnknownAfterFurtherTransactions() throws {
        let huge = Decimal.greatestFiniteMagnitude
        let rows = [sent(at: now, fee: huge), sent(at: now, fee: huge), sent(at: now)]
        let stats = try XCTUnwrap(ActivityStatistics(rows, isComplete: true, now: now, calendar: calendar))
        let day = try XCTUnwrap(stats.days.last)
        XCTAssertEqual(day.total, 3)
        XCTAssertNil(day.fees)
        XCTAssertNil(stats.summary(day: day, kind: .sent).fees)
        XCTAssertNil(stats.fees)
    }

    func testInvalidReportingTimeAndRowsOutsideTheWindowDoNotAppear() throws {
        for time in [Double.nan, .infinity, -.infinity] {
            XCTAssertNil(ActivityStatistics([sent(at: now)], isComplete: true,
                                            now: Date(timeIntervalSince1970: time), calendar: calendar))
        }
        let tomorrow = try XCTUnwrap(calendar.dateInterval(of: .day, for: now)).end
        let first = try XCTUnwrap(calendar.date(byAdding: .day, value: -30, to: tomorrow))
        let rows = [sent(at: first.addingTimeInterval(-1)), sent(at: first), sent(at: tomorrow)]
        let stats = try XCTUnwrap(ActivityStatistics(rows, isComplete: true, now: now, calendar: calendar))
        let filter = ActivityStatistics.Filter(kind: .sent)
        XCTAssertEqual(stats.count, 1)
        XCTAssertEqual(rows.filter { filter.includes($0, days: stats.days) }.map { $0.base.txHash }, [rows[1].base.txHash])
    }

    func testDayAndKindIntersectOnlyWithinTheReportedDays() throws {
        let rows = [transfer(0, .incoming), transfer(1, .incoming), swap(1), swap(1, .failed), swap(1, .pending), swap(9)]
        let stats = try XCTUnwrap(ActivityStatistics(rows, isComplete: false, now: now, calendar: calendar))
        var selection = ActivityStatistics.Filter(day: stats.days[stats.days.count - 2].start)
        func matches() -> [String] {
            rows.filter { selection.includes($0, days: stats.days) }.map { $0.base.txHash }
        }
        XCTAssertEqual(matches().count, 3)
        selection.kind = .swapped
        XCTAssertEqual(matches(), [rows[2].base.txHash])
        XCTAssertEqual(stats.summary(day: stats.days[stats.days.count - 2], kind: .swapped).fees, Decimal(string: "0.5"))
        XCTAssertEqual(stats.summary(day: nil, kind: .received).fees, 0)
        selection.day = nil
        XCTAssertEqual(matches(), [rows[2].base.txHash])
        selection.kind = .other
        XCTAssertEqual(matches(), [rows[3].base.txHash])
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

    func testPartialDayDoesNotContributeUnknownFeesEvenWhenInputIsUnordered() throws {
        let rows: [String: Transaction] = [
            "oldest": SubmittedTransaction(base: base(6, fee: "0"), outcome: .succeeded),
            "today": transfer(0, .outcoming),
            "pending": transfer(4, .incoming, .pending),
            "sameDay": transfer(6, .outcoming)
        ]
        let stats = try XCTUnwrap(ActivityStatistics(rows.values, isComplete: false, now: now, calendar: calendar))
        XCTAssertEqual(stats.days.count, 6)
        XCTAssertEqual(stats.count, 1)
        XCTAssertEqual(stats.fees, Decimal(string: "0.5"))
        let complete = try XCTUnwrap(ActivityStatistics(rows.values, isComplete: true, now: now, calendar: calendar))
        XCTAssertEqual(complete.count, 3)
        XCTAssertNil(complete.fees)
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
