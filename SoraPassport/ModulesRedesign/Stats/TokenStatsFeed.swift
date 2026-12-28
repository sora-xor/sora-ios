// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A token's price over time and its last day: the line, the low and the high, what was traded and what its pools hold.
@MainActor
final class TokenStatsFeed {
    struct Model: Equatable {
        var chart: StatsChartModel?
        var day: PriceDay?
        var liquidityUSD: Double?

        /// Without a line there is no card: the figures alone say little.
        var isShown: Bool { chart != nil }
    }

    var onChange: ((Model) -> Void)?
    private(set) var model = Model()

    private let assetId: String
    private let store: StatsStore
    private let now: () -> Date
    private let line: StatsLineFeed
    private var price: Double?
    private var hours: [PricePoint] = []
    private var dayTask: Task<Void, Never>?

    init(assetId: String, store: StatsStore, range: StatsRange = PortfolioPreferences().chartRange,
         now: @escaping () -> Date = Date.init) {
        self.assetId = assetId
        self.store = store
        self.now = now
        line = StatsLineFeed(store: store, range: range, now: now)
        line.onChange = { [weak self] chart in self?.change { $0.chart = chart } }
    }

    deinit { dayTask?.cancel() }

    /// - Parameter price: The price shown next to the line, which ends at it. Nil when the token has none: then there is
    ///   no line either, however long its history.
    func update(price newPrice: Decimal?, liquidityUSD: Decimal?) {
        price = newPrice.flatMap { $0 > 0 ? PortfolioChartFeed.double($0) : nil }
        change { $0.liquidityUSD = liquidityUSD.flatMap { $0 > 0 ? PortfolioChartFeed.double($0) : nil } }
        guard let price else {
            dayTask?.cancel()
            hours = []
            change { $0.day = nil }
            return line.update(ids: []) { _, _ in .empty }
        }
        let id = assetId, now = self.now
        line.update(ids: [id]) { histories, range in
            .price(histories[id]?.points ?? [], range: range, current: price, now: now())
        }
        showDay()
        dayTask?.cancel()
        dayTask = Task { [weak self, store] in
            let read = await store.history(of: [id], range: .day)
            guard !Task.isCancelled, let self else { return }
            self.hours = read[id]?.points ?? []
            self.showDay()
        }
    }

    func select(_ range: StatsRange) { line.select(range) }

    private func showDay() {
        let day = PriceDay(hours, current: price, now: now())
        change { $0.day = day }
    }

    private func change(_ edit: (inout Model) -> Void) {
        var next = model
        edit(&next)
        guard next != model else { return }
        model = next
        onChange?(next)
    }
}
