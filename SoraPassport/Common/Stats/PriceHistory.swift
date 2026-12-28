// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How far back a chart looks.
enum StatsRange: String, CaseIterable, Codable {
    case day
    case week
    case month
    case year

    var bucket: PIBucket { self == .day || self == .week ? .hour : .day }

    var seconds: Int {
        switch self {
        case .day: return 86_400
        case .week: return 7 * 86_400
        case .month: return 30 * 86_400
        case .year: return 365 * 86_400
        }
    }

    /// A read younger than this is not repeated.
    var freshFor: TimeInterval { bucket == .hour ? 5 * 60 : 60 * 60 }

    /// Two points further apart than this have a hole between them.
    var longestStep: TimeInterval { 2.5 * TimeInterval(bucket.seconds) }
}

/// One bucket of a price. Numbers for drawing: amounts and totals are never
/// worked out from them.
struct PricePoint: Codable, Equatable {
    let time: TimeInterval
    let close: Double
    let low: Double
    let high: Double
    /// `nil` when PI did not say.
    let volumeUSD: Double?
}

struct PriceHistory: Codable, Equatable {
    /// Oldest first, each time once.
    let points: [PricePoint]
    let readAt: Date

    /// The points PI's buckets give: a bucket without a usable price, from
    /// the future, or out of order is left out.
    static func points(
        from rows: [PIAssetSnapshot],
        now: Date
    ) -> [PricePoint] {
        let latest = now.timeIntervalSince1970
        var points: [PricePoint] = []
        for row in rows.sorted(by: { $0.timestamp < $1.timestamp }) {
            let time = TimeInterval(row.timestamp)
            guard
                time <= latest, time > points.last?.time ?? 0,
                let close = number(row.priceUSD?.close), close > 0
            else { continue }
            let low = number(row.priceUSD?.low).flatMap { $0 > 0 ? $0 : nil }
            let high = number(row.priceUSD?.high).flatMap { $0 > 0 ? $0 : nil }
            points.append(PricePoint(
                time: time,
                close: close,
                low: min(low ?? close, close),
                high: max(high ?? close, close),
                volumeUSD: number(row.volume?.amountUSD).flatMap { $0 >= 0 ? $0 : nil }
            ))
        }
        return points
    }

    static func number(_ quantity: PIQuantity?) -> Double? {
        guard let quantity, let value = Double(quantity.rawValue), value.isFinite else {
            return nil
        }
        return value
    }
}

/// A line to draw: values over time, oldest first.
struct ValueSeries: Equatable {
    struct Point: Equatable {
        let time: TimeInterval
        let value: Double
        /// Nothing is known about the time between the point before and this one.
        var followsHole = false
    }

    static let minimumPoints = 3
    static let empty = ValueSeries(points: [])

    let points: [Point]

    /// Too short to say anything: no chart.
    var isDrawable: Bool { points.count >= Self.minimumPoints }

    var change: Double? {
        guard let first = points.first?.value, let last = points.last?.value, first > 0 else { return nil }
        return last - first
    }

    /// 0.05 is +5 %.
    var relativeChange: Double? {
        guard let change, let first = points.first?.value else { return nil }
        return change / first
    }

    var low: Double? { points.map(\.value).min() }
    var high: Double? { points.map(\.value).max() }

    init(points: [Point]) { self.points = points }

    init(_ values: [(time: TimeInterval, value: Double)], longestStep: TimeInterval) {
        var points: [Point] = []
        for entry in values {
            let hole = points.last.map { entry.time - $0.time > longestStep } ?? false
            points.append(Point(time: entry.time, value: entry.value, followsHole: hole))
        }
        self.points = points
    }

    /// A token's price over `range`, ending at the price shown next to it.
    static func price(
        _ points: [PricePoint],
        range: StatsRange,
        current: Double?,
        now: Date
    ) -> ValueSeries {
        let end = now.timeIntervalSince1970
        var values = points
            .filter { $0.time >= end - TimeInterval(range.seconds) && $0.time <= end }
            .map { (time: $0.time, value: $0.close) }
        if let current, current > 0, current.isFinite, !values.isEmpty {
            if values.last?.time == end { values.removeLast() }
            values.append((time: end, value: current))
        }
        return ValueSeries(values, longestStep: range.longestStep)
    }

    /// One token of a portfolio: what is held now and what one unit cost.
    struct Holding: Equatable {
        let amount: Double
        let price: Double
        let history: [PricePoint]
    }

    /// What is held now, at past prices, ending at the total on screen.
    ///
    /// Between two buckets a token keeps its last price; before its first one
    /// it has its first price, so a token that was listed later does not look
    /// like money that came in. One without any history keeps today's price.
    static func portfolio(
        _ holdings: [Holding],
        total: Double,
        range: StatsRange,
        now: Date
    ) -> ValueSeries {
        let end = now.timeIntervalSince1970
        let start = end - TimeInterval(range.seconds)
        let step = TimeInterval(range.bucket.seconds)
        guard total > 0, total.isFinite, holdings.contains(where: { !$0.history.isEmpty }) else { return .empty }
        // One moment per bucket in which any of the tokens has a price.
        let slots = Set(holdings.flatMap { holding in
            holding.history.filter { $0.time >= start && $0.time <= end }.map { Int(($0.time / step).rounded(.down)) }
        }).sorted()
        guard !slots.isEmpty else { return .empty }
        var cursors = [Int](repeating: 0, count: holdings.count)
        var values: [(time: TimeInterval, value: Double)] = []
        for slot in slots {
            // A close exactly on the boundary belongs to the next bucket.
            let time = min((TimeInterval(slot + 1) * step).nextDown, end)
            var sum = 0.0
            for (index, holding) in holdings.enumerated() {
                while cursors[index] < holding.history.count, holding.history[cursors[index]].time <= time {
                    cursors[index] += 1
                }
                let price = cursors[index] > 0 ? holding.history[cursors[index] - 1].close
                    : holding.history.first?.close ?? holding.price
                sum += holding.amount * price
            }
            guard sum.isFinite else { return .empty }
            values.append((time: time, value: sum))
        }
        if let last = values.last, last.time >= end { values.removeLast() }
        // What the card counts and the history cannot (tokens past the most valuable ones) is in the total: it
        // is carried through the whole line as it is now.
        let known = holdings.reduce(0) { $0 + $1.amount * $1.price }
        let rest = max(total - known, 0)
        values = values.map { (time: $0.time, value: $0.value + rest) }
        values.append((time: end, value: total))
        return ValueSeries(values, longestStep: range.longestStep)
    }

    /// The value at evenly spaced moments, for a shape that turns into another one.
    func resampled(to count: Int) -> [Double] {
        guard count > 1, let first = points.first, let last = points.last, last.time > first.time else {
            return Array(repeating: points.last?.value ?? 0, count: max(count, 0))
        }
        var index = 0
        return (0 ..< count).map { step in
            let time = first.time + (last.time - first.time) * Double(step) / Double(count - 1)
            while index + 2 < points.count, points[index + 1].time < time { index += 1 }
            let from = points[index], to = points[index + 1]
            let part = to.time > from.time ? (time - from.time) / (to.time - from.time) : 1
            return from.value + (to.value - from.value) * min(max(part, 0), 1)
        }
    }
}

/// The last 24 hours of a token, for the figures under its chart.
struct PriceDay: Equatable {
    let low: Double
    let high: Double
    /// Where the price stands between them, 0...1.
    let position: Double
    let volumeUSD: Double?

    /// Needs most of the day to be there: a low of three hours is not the day's.
    init?(_ points: [PricePoint], current: Double?, now: Date) {
        let end = now.timeIntervalSince1970
        let day = points.filter { $0.time > end - 86_400 && $0.time <= end }
        guard day.count >= 12, let last = day.last else { return nil }
        let price = current.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? last.close
        low = min(day.map(\.low).min() ?? price, price)
        high = max(day.map(\.high).max() ?? price, price)
        position = high > low ? (price - low) / (high - low) : 0.5
        let volumes = day.compactMap(\.volumeUSD)
        let total = volumes.reduce(0, +)
        volumeUSD = volumes.count == day.count && total.isFinite ? total : nil
    }
}
