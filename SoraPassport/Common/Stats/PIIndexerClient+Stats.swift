// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// The size of PI's price and network buckets.
enum PIBucket: String, Codable {
    case hour = "HOUR"
    case day = "DAY"

    var seconds: Int { self == .hour ? 3_600 : 86_400 }
}

struct PISnapshotPrice: Decodable, Equatable {
    let open: PIQuantity?
    let high: PIQuantity?
    let low: PIQuantity?
    let close: PIQuantity?
}

struct PISnapshotVolume: Decodable, Equatable {
    let amountUSD: PIQuantity?
}

/// One bucket of an asset's price.
struct PIAssetSnapshot: Decodable, Equatable {
    let id: String
    /// The last time PI wrote the bucket: inside it, not its start.
    let timestamp: Int
    let priceUSD: PISnapshotPrice?
    let volume: PISnapshotVolume?
}

/// One bucket of what the whole network did.
struct PINetworkSnapshot: Decodable, Equatable {
    let id: String
    let timestamp: Int
    let transactions: Int?
    let liquidityUSD: PIQuantity?
    let volumeUSD: PIQuantity?
}

/// A stretch of one asset's history that fits in one answer: at most a
/// hundred buckets, from `from` up to but not including `to`.
struct PIAssetSnapshotWindow: Hashable {
    static let maximumBuckets = 100

    let assetId: String
    let bucket: PIBucket
    let from: Int
    let to: Int

    /// The windows that cover `from ..< to`, oldest first.
    static func covering(
        assetId: String,
        bucket: PIBucket,
        from: Int,
        to: Int
    ) -> [PIAssetSnapshotWindow] {
        guard from < to else { return [] }
        let length = maximumBuckets * bucket.seconds
        return stride(from: from, to: to, by: length).map {
            PIAssetSnapshotWindow(
                assetId: assetId,
                bucket: bucket,
                from: $0,
                to: min($0 + length, to)
            )
        }
    }
}

struct PINetworkStatistics: Equatable {
    let hours: [PINetworkSnapshot]
    let days: [PINetworkSnapshot]
}

extension PIIndexerClient {
    /// The most windows in one request: a query over four of them answers in
    /// about a second and stays far below the response limit.
    static let maximumSnapshotWindows = 8

    private struct Nodes<Node: Decodable>: Decodable {
        let nodes: [Node]
    }

    /// Price buckets for each window, oldest first. The indexer cannot filter
    /// by several assets at once, so each window is its own field of one
    /// query and they all describe the same moment.
    func assetSnapshots(
        _ windows: [PIAssetSnapshotWindow]
    ) async throws -> [PIAssetSnapshotWindow: [PIAssetSnapshot]] {
        guard
            (1 ... Self.maximumSnapshotWindows).contains(windows.count),
            Set(windows).count == windows.count,
            windows.allSatisfy({ window in
                Self.isAssetIdentifier(window.assetId) &&
                    window.from >= 0 && window.from < window.to &&
                    window.to - window.from <=
                    PIAssetSnapshotWindow.maximumBuckets * window.bucket.seconds
            })
        else {
            throw PIIndexerError.invalidResponse
        }
        let fields = windows.enumerated().map { index, window in
            """
              w\(index): assetSnapshots(
                first: \(PIAssetSnapshotWindow.maximumBuckets)
                orderBy: [TIMESTAMP_DESC]
                filter: {
                  assetId: {equalTo: "\(window.assetId)"}
                  type: {equalTo: \(window.bucket.rawValue)}
                  timestamp: {greaterThanOrEqualTo: \(window.from), lessThan: \(window.to)}
                }
              ) { nodes { id timestamp priceUSD volume } }
            """
        }.joined(separator: "\n")
        let result: PIQualifiedRead<[String: Nodes<PIAssetSnapshot>]> =
            try await executeQualified(
                operationName: "MobileAssetSnapshots",
                query: "query MobileAssetSnapshots {\n\(fields)\n}",
                cachePolicy: .none,
                access: .statistics,
                validateResponse: { payload, _ in
                    guard payload.count == windows.count else {
                        throw PIIndexerError.invalidResponse
                    }
                    for (index, window) in windows.enumerated() {
                        try Self.validate(
                            payload["w\(index)"]?.nodes,
                            of: window
                        )
                    }
                }
            )
        var answer: [PIAssetSnapshotWindow: [PIAssetSnapshot]] = [:]
        for (index, window) in windows.enumerated() {
            answer[window] = result.value["w\(index)"]?.nodes.reversed()
        }
        return answer
    }

    /// The network's last day by the hour and its last month by the day,
    /// oldest first.
    func networkStatistics() async throws -> PINetworkStatistics {
        struct Payload: Decodable {
            let hours: Nodes<PINetworkSnapshot>
            let days: Nodes<PINetworkSnapshot>
        }
        let fields = "id timestamp transactions liquidityUSD volumeUSD"
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobileNetworkStatistics",
            query: """
            query MobileNetworkStatistics {
              hours: networkSnapshots(first: 24, orderBy: [TIMESTAMP_DESC], filter: {type: {equalTo: HOUR}}) {
                nodes { \(fields) }
              }
              days: networkSnapshots(first: 30, orderBy: [TIMESTAMP_DESC], filter: {type: {equalTo: DAY}}) {
                nodes { \(fields) }
              }
            }
            """,
            cachePolicy: .none,
            access: .statistics,
            validateResponse: { payload, _ in
                try Self.validate(payload.hours.nodes, atMost: 24, bucket: .hour)
                try Self.validate(payload.days.nodes, atMost: 30, bucket: .day)
            }
        )
        return PINetworkStatistics(
            hours: result.value.hours.nodes.reversed(),
            days: result.value.days.nodes.reversed()
        )
    }

    static func isAssetIdentifier(_ value: String) -> Bool {
        value.range(
            of: #"^0x[0-9a-f]{64}$"#,
            options: .regularExpression
        ) == value.startIndex ..< value.endIndex
    }

    /// The rows must be this asset's buckets of this window, newest first
    /// and each once. What a bucket holds may be missing; the series leaves
    /// such a bucket out.
    static func validate(
        _ rows: [PIAssetSnapshot]?,
        of window: PIAssetSnapshotWindow
    ) throws {
        let prefix = "asset-\(window.assetId)-\(window.bucket.rawValue)-"
        guard
            let rows,
            rows.count <= PIAssetSnapshotWindow.maximumBuckets,
            Set(rows.map(\.id)).count == rows.count,
            rows.allSatisfy({
                $0.id.hasPrefix(prefix) &&
                    $0.timestamp >= window.from && $0.timestamp < window.to
            }),
            zip(rows, rows.dropFirst()).allSatisfy({
                $0.timestamp >= $1.timestamp
            })
        else {
            throw PIIndexerError.invalidResponse
        }
    }

    static func validate(
        _ rows: [PINetworkSnapshot],
        atMost limit: Int,
        bucket: PIBucket
    ) throws {
        guard
            rows.count <= limit,
            Set(rows.map(\.id)).count == rows.count,
            rows.allSatisfy({
                $0.id.hasPrefix("network-all-\(bucket.rawValue)-") &&
                    $0.timestamp > 0 && ($0.transactions ?? 0) >= 0
            }),
            zip(rows, rows.dropFirst()).allSatisfy({
                $0.timestamp >= $1.timestamp
            })
        else {
            throw PIIndexerError.invalidResponse
        }
    }
}
