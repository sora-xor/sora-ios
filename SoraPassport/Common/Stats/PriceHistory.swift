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

    /// Disk entries bypass the checks applied to fresh indexer rows. One bad
    /// entry must not invalidate a chart or prevent a new read for that token.
    var isUsable: Bool {
        let latest = readAt.timeIntervalSince1970
        guard latest.isFinite, points.count <= PIAssetSnapshotWindow.maximumBuckets * PIIndexerClient.maximumSnapshotWindows else {
            return false
        }
        var previous = 0.0
        for point in points {
            guard point.time > previous, point.time <= latest,
                  point.low > 0, point.low <= point.close, point.close <= point.high, point.high.isFinite else {
                return false
            }
            if let volume = point.volumeUSD, !volume.isFinite || volume < 0 { return false }
            previous = point.time
        }
        return true
    }

    /// Same carry-forward rule as the portfolio line. For a later listing
    /// use its first observed price, never a quote from after this read.
    func openingPrice(at time: TimeInterval) -> Double? {
        guard time.isFinite, !points.isEmpty else { return nil }
        var lower = 0
        var upper = points.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if points[middle].time <= time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        let point = points[max(0, lower - 1)]
        guard point.time <= readAt.timeIntervalSince1970, point.close.isFinite, point.close > 0 else { return nil }
        return point.close
    }

    /// Loose rows can arrive in any order. At a repeated timestamp keep
    /// the first usable close.
    static func points(from rows: [PIAssetSnapshot], now: Date) -> [PricePoint] {
        var points: [PricePoint] = []
        for row in rows.sorted(by: { $0.timestamp < $1.timestamp }) {
            if let point = point(from: row, through: now.timeIntervalSince1970),
               point.time > (points.last?.time ?? 0) {
                points.append(point)
            }
        }
        return points
    }

    /// The client returns disjoint windows oldest first. Consume each reply
    /// directly and reject incomplete or misordered reads before caching.
    static func points(
        in windows: [PIAssetSnapshotWindow],
        answer: [PIAssetSnapshotWindow: [PIAssetSnapshot]],
        now: Date
    ) -> [PricePoint]? {
        let latest = now.timeIntervalSince1970
        var points: [PricePoint] = []
        var previous = -1
        for window in windows {
            guard let rows = answer[window], rows.count <= PIAssetSnapshotWindow.maximumBuckets else { return nil }
            for row in rows {
                guard row.timestamp >= window.from, row.timestamp < window.to,
                      row.timestamp > previous else { return nil }
                previous = row.timestamp
                if let point = point(from: row, through: latest) { points.append(point) }
            }
        }
        return points
    }

    private static func point(from row: PIAssetSnapshot, through latest: TimeInterval) -> PricePoint? {
        let time = TimeInterval(row.timestamp)
        guard time > 0, time <= latest, let close = number(row.priceUSD?.close), close > 0 else { return nil }
        let low = number(row.priceUSD?.low).flatMap { $0 > 0 ? $0 : nil }
        let high = number(row.priceUSD?.high).flatMap { $0 > 0 ? $0 : nil }
        return PricePoint(
            time: time, close: close,
            low: min(low ?? close, close), high: max(high ?? close, close),
            volumeUSD: number(row.volume?.amountUSD).flatMap { $0 >= 0 ? $0 : nil }
        )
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
        let difference = last - first
        return difference.isFinite ? difference : nil
    }

    /// 0.05 is +5 %. The labels display this ratio scaled by 100.
    var relativeChange: Double? {
        guard let change, let first = points.first?.value else { return nil }
        let ratio = change / first
        return (ratio * 100).isFinite ? ratio : nil
    }

    let low: Double?
    let high: Double?

    init(points: [Point]) {
        // The line, its summary and its accessibility graph share the same
        // bounds. Reject broken time axes before constructing a closed range.
        var minimum = Double.infinity
        var maximum = -Double.infinity
        var previous = -Double.infinity
        for point in points {
            guard point.time.isFinite, point.time > previous, point.value.isFinite else {
                self.points = []
                low = nil
                high = nil
                return
            }
            minimum = min(minimum, point.value)
            maximum = max(maximum, point.value)
            previous = point.time
        }
        self.points = points
        low = points.isEmpty ? nil : minimum
        high = points.isEmpty ? nil : maximum
    }

    init(_ values: [(time: TimeInterval, value: Double)], longestStep: TimeInterval) {
        var points: [Point] = []
        points.reserveCapacity(values.count)
        for entry in values {
            let hole = points.last.map { entry.time - $0.time > longestStep } ?? false
            points.append(Point(time: entry.time, value: entry.value, followsHole: hole))
        }
        self.init(points: points)
    }

    /// A token's price over `range`, ending at the price shown next to it.
    static func price(
        _ points: [PricePoint],
        range: StatsRange,
        current: Double?,
        now: Date
    ) -> ValueSeries {
        let end = now.timeIntervalSince1970
        let start = end - TimeInterval(range.seconds)
        var values: [(time: TimeInterval, value: Double)] = []
        for point in points where point.time >= start && point.time <= end {
            guard point.close.isFinite, point.close > 0 else { continue }
            values.append((point.time, point.close))
        }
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
        guard end.isFinite, start < end, total > 0, total.isFinite else { return .empty }
        // Every range spans at most 366 buckets, including the partial end
        // buckets. Mark each once and visit in time order without hashing.
        let firstSlot = (start / step).rounded(.down)
        var slots = [Bool](repeating: false, count: range.seconds / range.bucket.seconds + 1)
        var hasPrices = false
        var known = 0.0
        for holding in holdings {
            guard holding.amount >= 0, holding.price > 0 else { return .empty }
            known += holding.amount * holding.price
            guard known.isFinite else { return .empty }
            var previous = -Double.infinity
            for point in holding.history {
                guard point.time.isFinite, point.time > previous,
                      point.close.isFinite, point.close > 0 else { return .empty }
                previous = point.time
                if point.time >= start && point.time <= end {
                    let offset = (point.time / step).rounded(.down) - firstSlot
                    guard let index = Int(exactly: offset), slots.indices.contains(index) else { return .empty }
                    slots[index] = true
                    hasPrices = true
                }
            }
        }
        guard hasPrices else { return .empty }
        // Tokens beyond the history limit keep their current contribution.
        let rest = max(total - known, 0)
        var cursors = [Int](repeating: 0, count: holdings.count)
        var values: [(time: TimeInterval, value: Double)] = []
        values.reserveCapacity(slots.count + 1)
        for index in slots.indices where slots[index] {
            let slot = firstSlot + Double(index)
            // A close exactly on the boundary belongs to the next bucket.
            let time = ((slot + 1) * step).nextDown
            guard time < end else { break } // The current total owns this instant.
            var sum = 0.0
            for (index, holding) in holdings.enumerated() {
                while cursors[index] < holding.history.count, holding.history[cursors[index]].time <= time {
                    cursors[index] += 1
                }
                let price: Double
                if cursors[index] > 0 {
                    price = holding.history[cursors[index] - 1].close
                } else if let first = holding.history.first, first.time <= end {
                    price = first.close
                } else {
                    price = holding.price
                }
                sum += holding.amount * price
            }
            sum += rest
            guard sum.isFinite else { return .empty }
            values.append((time: time, value: sum))
        }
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
        var count = 0
        var minimum = Double.infinity
        var maximum = -Double.infinity
        var last: PricePoint?
        var volume: Double? = 0
        for point in points where point.time > end - 86_400 && point.time <= end {
            guard point.close.isFinite, point.close > 0, point.low.isFinite, point.high.isFinite,
                  point.low > 0, point.low <= point.close, point.close <= point.high else { continue }
            count += 1
            minimum = min(minimum, point.low)
            maximum = max(maximum, point.high)
            if point.time > (last?.time ?? -.infinity) { last = point }
            if let subtotal = volume, let amount = point.volumeUSD, amount >= 0 {
                let total = subtotal + amount
                volume = total.isFinite ? total : nil
            } else {
                volume = nil
            }
        }
        guard count >= 12, let last else { return nil }
        let price = current.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } ?? last.close
        low = min(minimum, price)
        high = max(maximum, price)
        position = high > low ? (price - low) / (high - low) : 0.5
        volumeUSD = volume
    }
}
