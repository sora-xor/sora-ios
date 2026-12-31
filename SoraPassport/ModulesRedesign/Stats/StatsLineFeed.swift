// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Reads the history a line is drawn from and keeps something true on screen while it does: the saved history first,
/// the line of the range before until the chosen one is there, and nothing at all when there is no history.
@MainActor
final class StatsLineFeed {
    typealias Build = ([String: PriceHistory], StatsRange) -> ValueSeries

    var onChange: ((StatsChartModel?) -> Void)?
    /// Nil when there is nothing to draw.
    private(set) var model: StatsChartModel?

    private let store: StatsStore
    private let now: () -> Date
    private let remember: (StatsRange) -> Void
    private var selected: StatsRange
    private var ids: [String] = []
    private var build: Build = { _, _ in .empty }
    private var histories: [StatsRange: [String: PriceHistory]] = [:]
    /// The ranges whose read has ended for these tokens.
    private var finished: Set<StatsRange> = []
    /// The range the line on screen belongs to.
    private var drawn: StatsRange?
    private var task: Task<Void, Never>?
    private var askedAt: Date?

    /// - Parameter remember: Told of each range that was drawn.
    init(store: StatsStore, range: StatsRange, now: @escaping () -> Date = Date.init,
         remember: @escaping (StatsRange) -> Void = { _ in }) {
        self.store = store
        self.now = now
        self.remember = remember
        selected = range
    }

    deinit { task?.cancel() }

    /// Draws again from what is known now, and reads when that is due. Without tokens there is no line.
    func update(ids newIds: [String], build newBuild: @escaping Build) {
        if newIds != ids {
            let wanted = Set(newIds)
            if wanted != Set(ids) {
                task?.cancel()
                task = nil
                // Keep history only for tokens still on this chart. A change
                // in ranking alone can reuse the same read.
                histories = histories.compactMapValues { history in
                    let kept = history.filter { wanted.contains($0.key) }
                    return kept.isEmpty ? nil : kept
                }
                ids = newIds
                finished = []
                askedAt = nil
            }
        }
        build = newBuild
        rebuild()
        // The store answers from what it holds until that is old, so asking again costs nothing.
        if askedAt.map({ now().timeIntervalSince($0) > 60 }) ?? true { read() }
    }

    func select(_ range: StatsRange) {
        guard range != selected else { return }
        // A previous failed read must not switch the control back before
        // the store has a chance to retry this selection.
        finished.remove(range)
        selected = range
        rebuild()
        read()
    }

    private func read() {
        guard !ids.isEmpty else { return }
        askedAt = now()
        let ids = self.ids, range = selected
        task?.cancel()
        task = Task { [weak self, store] in
            guard !Task.isCancelled else { return }
            let saved = await store.savedHistory(of: ids, range: range)
            guard !Task.isCancelled else { return }
            self?.receive(saved, of: ids, range: range, isFinal: false)
            guard !Task.isCancelled else { return }
            let read = await store.history(of: ids, range: range)
            guard !Task.isCancelled else { return }
            self?.receive(read, of: ids, range: range, isFinal: true)
        }
    }

    private func receive(_ read: [String: PriceHistory], of asked: [String], range: StatsRange, isFinal: Bool) {
        guard asked == ids, range == selected else { return }
        if isFinal { finished.insert(range) }
        // A fresh saved line and the store's final answer are often identical.
        // Empty final answers still have to resolve the waiting state.
        if drawn == range, histories[range] == read { return }
        histories[range] = read
        rebuild()
    }

    /// Use the history backing the visible line, even while a different range is loading.
    var displayedHistory: [String: PriceHistory] {
        guard let range = model?.range else { return [:] }
        return histories[range] ?? [:]
    }

    private func series(_ range: StatsRange) -> ValueSeries {
        histories[range].map { build($0, range) } ?? .empty
    }

    private func rebuild() {
        guard !ids.isEmpty else {
            drawn = nil
            return publish(nil)
        }
        let wanted = series(selected)
        if wanted.isDrawable {
            drawn = selected
            remember(selected)
            return publish(StatsChartModel(selected: selected, range: selected, series: wanted))
        }
        // The line before stays until the chosen one is there. If it is not to be had, the control goes back to it.
        if let drawn, drawn != selected {
            let before = series(drawn)
            if before.isDrawable {
                if finished.contains(selected) { selected = drawn }
                return publish(StatsChartModel(selected: selected, range: drawn, series: before))
            }
        }
        drawn = nil
        guard !finished.contains(selected) else { return publish(nil) }
        publish(StatsChartModel(selected: selected, range: selected, series: .empty))
    }

    private func publish(_ newModel: StatsChartModel?) {
        guard newModel != model else { return }
        model = newModel
        onChange?(newModel)
    }
}
