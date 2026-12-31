// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The hero card's line: what the wallets in scope hold now, at past prices, ending at the total on the card. It never
/// says what the owner had back then, only what these tokens were worth.
@MainActor
final class PortfolioChartFeed {
    /// The tokens a line is worked out from. The rest of the total is carried through it as it is now.
    static let tokenLimit = 12

    struct Token: Equatable {
        let id: String
        let amount: Double
        let price: Double
    }

    var onChange: ((StatsChartModel?) -> Void)? {
        get { line.onChange }
        set { line.onChange = newValue }
    }

    private let line: StatsLineFeed
    private let now: () -> Date

    init(store: StatsStore, preferences: PortfolioPreferences, now: @escaping () -> Date = Date.init) {
        self.now = now
        line = StatsLineFeed(store: store, range: preferences.chartRange, now: now) { range in
            if preferences.chartRange != range { preferences.chartRange = range }
        }
    }

    /// The counted holdings by token, the most valuable first.
    static func tokens(in snapshot: PortfolioSnapshot, scope: PortfolioScope) -> [Token] {
        tokens(from: PortfolioAggregator.countedByToken(snapshot, scope: scope))
    }

    private static func tokens(from groups: [String: [PortfolioHolding]]) -> [Token] {
        struct Candidate {
            let id: String
            let price: Decimal
            let amount: Decimal
            let value: Decimal

            func precedes(_ other: Self) -> Bool {
                if value != other.value { return value > other.value }
                if id != other.id { return id < other.id }
                return price < other.price
            }
        }
        var leaders: [Candidate] = []
        leaders.reserveCapacity(min(tokenLimit, groups.count))
        func consider(_ candidate: Candidate) {
            guard candidate.value.isFinite, candidate.value > 0 else { return }
            if leaders.count == tokenLimit {
                guard let last = leaders.last, candidate.precedes(last) else { return }
                leaders.removeLast()
            }
            let index = leaders.firstIndex(where: candidate.precedes) ?? leaders.endIndex
            leaders.insert(candidate, at: index)
        }
        var balances: [(price: Decimal, amount: Decimal)] = []
        for (id, holdings) in groups {
            // A token can carry distinct quotes across networks. Sum only equal
            // prices together, in descending amount order for Decimal precision.
            balances.removeAll(keepingCapacity: true)
            for holding in holdings {
                guard let price = holding.token.priceUSD, price.isFinite, price > 0 else { continue }
                balances.append((price, holding.amount))
            }
            balances.sort { $0.price == $1.price ? $0.amount > $1.amount : $0.price > $1.price }
            var index = 0
            while index < balances.count {
                let price = balances[index].price
                var amount = balances[index].amount
                index += 1
                while index < balances.count && balances[index].price == price {
                    amount += balances[index].amount
                    index += 1
                }
                consider(Candidate(id: id, price: price, amount: amount, value: amount * price))
            }
        }
        return leaders.map {
            Token(id: $0.id, amount: double($0.amount), price: double($0.price))
        }
    }

    static func double(_ value: Decimal) -> Double { NSDecimalNumber(decimal: value).doubleValue }

    func update(_ snapshot: PortfolioSnapshot, scope: PortfolioScope, total balance: Decimal) {
        let total = Self.double(balance)
        let tokens = total > 0 && total.isFinite ? Self.tokens(in: snapshot, scope: scope) : []
        let now = self.now
        line.update(ids: tokens.map(\.id)) { histories, range in
            .portfolio(tokens.map {
                ValueSeries.Holding(amount: $0.amount, price: $0.price, history: histories[$0.id]?.points ?? [])
            }, total: total, range: range, now: now())
        }
    }

    struct Contribution {
        let token: PortfolioToken
        let change: Decimal?

        /// Unknown prices carry no estimated change. A measured zero is still a value.
        static func summary(_ rows: [Self]) -> (total: Decimal?, hasUnknown: Bool) {
            var total: Decimal?
            var hasUnknown = false
            for row in rows {
                if let change = row.change {
                    total = (total ?? 0) + change
                } else {
                    hasUnknown = true
                }
            }
            return (total.flatMap { $0.isFinite ? $0 : nil }, hasUnknown)
        }
    }

    var displayedHistory: [String: PriceHistory] { line.displayedHistory }

    /// Same reference price as the first point of the chart. Only the 24h badge can use
    /// the market's published day change instead. Unknowns sort last and have no amount.
    static func contributions(_ snapshot: PortfolioSnapshot, scope: PortfolioScope, start: TimeInterval?,
                              history: [String: PriceHistory]) -> [Contribution] {
        let grouped = PortfolioAggregator.countedByToken(snapshot, scope: scope)
        var changes: [String: Decimal] = [:]
        if let start {
            for token in tokens(from: grouped) {
                guard let opening = history[token.id]?.openingPrice(at: start) else { continue }
                let delta = token.amount * (token.price - opening)
                // An overflow in one quote makes the whole token's change unknown.
                changes[token.id, default: 0] += delta.isFinite ? Decimal(delta) : .nan
            }
        }
        typealias Ranked = (id: String, magnitude: Decimal?, row: Contribution)
        var ranked = grouped.compactMap { id, members -> Ranked? in
            let token: PortfolioToken
            let change: Decimal?
            if start != nil {
                guard let leader = PortfolioAggregator.leadingToken(members) else { return nil }
                token = leader
                change = changes[id]
            } else {
                guard let day = PortfolioAggregator.dailyBreakdown(members) else { return nil }
                token = day.token
                change = day.change
            }
            let known = change.flatMap { $0.isFinite ? $0 : nil }
            return (id, known.map(abs), Contribution(token: token, change: known))
        }
        ranked.sort { lhs, rhs in
            switch (lhs.magnitude, rhs.magnitude) {
            case let (a?, b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return lhs.id < rhs.id
            }
        }
        return ranked.map(\.row)
    }

    func select(_ range: StatsRange) { line.select(range) }
}
