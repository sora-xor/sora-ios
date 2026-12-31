// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The network's figures as Explore shows them.
struct NetworkStatistics: Codable, Equatable {
    struct Day: Codable, Equatable {
        let time: TimeInterval
        let volumeUSD: Double
    }

    let liquidityUSD: Double?
    let volumeDayUSD: Double?
    let transactionsDay: Int?
    /// Oldest first; the last one is today, which is not over.
    let days: [Day]
    let readAt: Date

    init(_ source: PINetworkStatistics, now: Date) {
        let end = now.timeIntervalSince1970
        let hours = source.hours.filter { TimeInterval($0.timestamp) > end - 86_400 && TimeInterval($0.timestamp) <= end }
        let pastDays = source.days.filter { TimeInterval($0.timestamp) <= end }
        liquidityUSD = (hours.last ?? pastDays.last)
            .flatMap { PriceHistory.number($0.liquidityUSD) }
            .flatMap { $0 > 0 ? $0 : nil }
        // Most of the day has to be there, or the sum is not a day's.
        let isWhole = hours.count >= 20
        let volumes = hours.compactMap { PriceHistory.number($0.volumeUSD) }
        let volume = volumes.reduce(0, +)
        volumeDayUSD = isWhole && volumes.count == hours.count && volume.isFinite && volumes.allSatisfy({ $0 >= 0 }) ? volume : nil
        transactionsDay = isWhole ? hours.reduce(Optional(0)) { total, row -> Int? in
            guard let total, let count = row.transactions, count >= 0 else { return nil }
            let sum = total.addingReportingOverflow(count)
            return sum.overflow ? nil : sum.partialValue
        } : nil
        days = pastDays.compactMap { row in
            PriceHistory.number(row.volumeUSD).flatMap { volume in
                volume >= 0 ? Day(time: TimeInterval(row.timestamp), volumeUSD: volume) : nil
            }
        }
        readAt = now
    }

    var isEmpty: Bool { liquidityUSD == nil && volumeDayUSD == nil && transactionsDay == nil }
}

/// Price history and network figures for every screen that draws them: read once, kept for a few minutes, and shown
/// from the device while PI cannot be read. It asks for tokens by their public identifiers only; no address and no
/// amount is ever part of a request.
actor StatsStore {
    static let shared = StatsStore()

    /// The last good answer is shown for this long.
    static let lastGoodFor = TimeInterval(24 * 60 * 60)
    /// After a failure nothing is asked again for this long.
    static let restAfterFailure = TimeInterval(60)
    /// The most tokens a chart reads for.
    static let maximumTokens = 40

    struct Key: Codable, Hashable {
        let assetId: String
        let range: StatsRange
    }

    typealias SnapshotReader = ([PIAssetSnapshotWindow]) async throws -> [PIAssetSnapshotWindow: [PIAssetSnapshot]]
    typealias NetworkReader = () async throws -> PINetworkStatistics

    private struct Saved: Codable {
        var version = 1
        var histories: [Entry] = []
        var network: NetworkStatistics?
        struct Entry: Codable {
            let key: Key
            let history: PriceHistory
        }
    }

    private let readSnapshots: SnapshotReader
    private let readNetwork: NetworkReader
    private let file: URL?
    private let now: () -> Date
    private var histories: [Key: PriceHistory] = [:]
    private var network: NetworkStatistics?
    private var flights: [Key: Task<Void, Never>] = [:]
    private var networkFlight: Task<Void, Never>?
    private var failedAt: [Key: Date] = [:]
    private var networkFailedAt: Date?
    private var hasLoaded = false
    private var hasUnsavedChanges = false
    private static let maximumCacheBytes = 8 * 1024 * 1024

    init(
        readSnapshots: @escaping SnapshotReader = { try await PIIndexerClient.shared.assetSnapshots($0) },
        readNetwork: @escaping NetworkReader = { try await PIIndexerClient.shared.networkStatistics() },
        file: URL? = StatsStore.defaultFile,
        now: @escaping () -> Date = Date.init
    ) {
        self.readSnapshots = readSnapshots
        self.readNetwork = readNetwork
        self.file = file
        self.now = now
    }

    static var defaultFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("wallet-stats-v1.json")
    }

    // MARK: Price history

    /// What is known now, without a request.
    func savedHistory(of assetIds: [String], range: StatsRange) -> [String: PriceHistory] {
        loadOnce()
        return usable(assetIds, range: range)
    }

    /// The history of each token, read now if what is held is old. A token PI could not answer for keeps its last good
    /// history, or is left out.
    func history(of assetIds: [String], range: StatsRange) async -> [String: PriceHistory] {
        loadOnce()
        let wanted = Array(Set(assetIds).filter(PIIndexerClient.isAssetIdentifier).sorted().prefix(Self.maximumTokens))
        let moment = now()
        var waits = Set<Task<Void, Never>>()
        var missing: [String] = []
        for id in wanted {
            let key = Key(assetId: id, range: range)
            if let flight = flights[key] {
                waits.insert(flight)
            } else if let held = histories[key], isFresh(held.readAt, for: range.freshFor, at: moment) {
                continue
            } else if let failed = failedAt[key], isFresh(failed, for: Self.restAfterFailure, at: moment) {
                continue
            } else {
                missing.append(id)
            }
        }
        // All requests in a refresh must use the same bucket boundaries,
        // including when a task starts running just after the hour changes.
        if !missing.isEmpty, let spans = windows(for: range, at: moment) {
            let size = PIIndexerClient.maximumSnapshotWindows / spans.count
            for start in stride(from: 0, to: missing.count, by: size) {
                let batch = missing[start...].prefix(size)
                let task = Task { await self.read(batch, range: range, spans: spans, at: moment) }
                for id in batch { flights[Key(assetId: id, range: range)] = task }
                waits.insert(task)
            }
        }
        for task in waits { await task.value }
        // Each batch updates memory immediately. Write the complete snapshot
        // once when this read finishes, including any batches shared by screens.
        saveIfNeeded()
        return usable(wanted, range: range)
    }

    private func isFresh(_ date: Date, for seconds: TimeInterval, at moment: Date) -> Bool {
        let age = moment.timeIntervalSince(date)
        return age >= 0 && age < seconds
    }

    private func usable(_ assetIds: [String], range: StatsRange) -> [String: PriceHistory] {
        let moment = now()
        var result: [String: PriceHistory] = [:]
        for id in assetIds {
            guard let held = histories[Key(assetId: id, range: range)],
                  isFresh(held.readAt, for: Self.lastGoodFor, at: moment) else { continue }
            result[id] = held
        }
        return result
    }

    private func windows(for range: StatsRange, at moment: Date) -> [PIAssetSnapshotWindow]? {
        guard let seconds = Int(exactly: moment.timeIntervalSince1970.rounded(.down)),
              seconds >= 0, seconds <= Int.max - 60 else { return nil }
        let end = seconds + 60
        let length = range.bucket.seconds
        let from = max(0, end - range.seconds) / length * length
        let spans = PIAssetSnapshotWindow.covering(assetId: "", bucket: range.bucket, from: from, to: end)
        return spans.isEmpty ? nil : spans
    }

    private func read(
        _ assetIds: ArraySlice<String>, range: StatsRange, spans: [PIAssetSnapshotWindow], at moment: Date
    ) async {
        let wanted = assetIds.map { id in
            (id, spans.map { PIAssetSnapshotWindow(assetId: id, bucket: $0.bucket, from: $0.from, to: $0.to) })
        }
        do {
            let answer = try await readSnapshots(wanted.flatMap(\.1))
            for (id, windows) in wanted {
                let key = Key(assetId: id, range: range)
                // A complete, empty history is valid for a new token. An
                // unusable refresh must not displace an existing price line.
                guard let points = PriceHistory.points(in: windows, answer: answer, now: moment),
                      !points.isEmpty || histories[key]?.points.isEmpty != false else {
                    failedAt[key] = moment
                    continue
                }
                histories[key] = PriceHistory(points: points, readAt: moment)
                failedAt[key] = nil
                hasUnsavedChanges = true
            }
        } catch {
            for id in assetIds { failedAt[Key(assetId: id, range: range)] = moment }
        }
        for id in assetIds { flights[Key(assetId: id, range: range)] = nil }
    }

    // MARK: The network

    func savedNetwork() -> NetworkStatistics? {
        loadOnce()
        return network.flatMap { isFresh($0.readAt, for: Self.lastGoodFor, at: now()) ? $0 : nil }
    }

    func networkStatistics() async -> NetworkStatistics? {
        loadOnce()
        let moment = now()
        if let held = network, isFresh(held.readAt, for: StatsRange.day.freshFor, at: moment) { return held }
        if let failed = networkFailedAt, isFresh(failed, for: Self.restAfterFailure, at: moment) { return savedNetwork() }
        let flight = networkFlight ?? Task { await self.readNetworkNow() }
        networkFlight = flight
        await flight.value
        return savedNetwork()
    }

    private func readNetworkNow() async {
        let moment = now()
        do {
            let read = NetworkStatistics(try await readNetwork(), now: moment)
            if !read.isEmpty {
                network = read
                hasUnsavedChanges = true
                saveIfNeeded()
            }
            networkFailedAt = read.isEmpty ? moment : nil
        } catch {
            networkFailedAt = moment
        }
        networkFlight = nil
    }

    // MARK: On the device

    private func loadOnce() {
        guard !hasLoaded else { return }
        hasLoaded = true
        guard let file, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size < Self.maximumCacheBytes,
              let data = try? Data(contentsOf: file), data.count < Self.maximumCacheBytes,
              let saved = try? JSONDecoder().decode(Saved.self, from: data), saved.version == 1 else { return }
        let moment = now()
        for entry in saved.histories where isFresh(entry.history.readAt, for: Self.lastGoodFor, at: moment)
            && entry.history.isUsable {
            histories[entry.key] = entry.history
        }
        network = saved.network
    }

    private func saveIfNeeded() {
        guard hasUnsavedChanges else { return }
        hasUnsavedChanges = false
        guard let file else { return }
        let moment = now()
        histories = histories.filter { isFresh($0.value.readAt, for: Self.lastGoodFor, at: moment) }
        let saved = Saved(histories: histories.map { .init(key: $0.key, history: $0.value) }, network: network)
        guard let data = try? JSONEncoder().encode(saved), data.count < Self.maximumCacheBytes else { return }
        // Which tokens a chart was read for says something about what is held: the file is only readable while the
        // phone has been unlocked since it started, and stays out of backups (Caches).
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
