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
        struct Kind: Hashable {
            let id: String
            let price: Decimal
        }
        var amounts: [Kind: Decimal] = [:]
        for holding in PortfolioAggregator.visibleHoldings(snapshot, scope: scope) where PortfolioAggregator.isCounted(holding) {
            guard let price = holding.token.priceUSD, price > 0 else { continue }
            amounts[Kind(id: holding.token.id, price: price), default: 0] += holding.amount
        }
        return amounts
            .map { (kind: $0.key, amount: $0.value, value: $0.value * $0.key.price) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.kind.id < $1.kind.id }
            .prefix(tokenLimit)
            .map { Token(id: $0.kind.id, amount: double($0.amount), price: double($0.kind.price)) }
    }

    static func double(_ value: Decimal) -> Double { NSDecimalNumber(decimal: value).doubleValue }

    func update(_ snapshot: PortfolioSnapshot, scope: PortfolioScope) {
        let tokens = Self.tokens(in: snapshot, scope: scope)
        let total = Self.double(PortfolioAggregator.summary(snapshot, scope: scope).total)
        let now = self.now
        line.update(ids: total > 0 && total.isFinite ? tokens.map(\.id) : []) { histories, range in
            .portfolio(tokens.map {
                ValueSeries.Holding(amount: $0.amount, price: $0.price, history: histories[$0.id]?.points ?? [])
            }, total: total, range: range, now: now())
        }
    }

    func select(_ range: StatsRange) { line.select(range) }
}
