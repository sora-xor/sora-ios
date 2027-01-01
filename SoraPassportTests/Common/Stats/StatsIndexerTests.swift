// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

@testable import SoraPassport
import XCTest

/// What the app reads while PI vouches for its statistics but not for everything.
final class StatsIndexerTests: XCTestCase {
    private var directory: URL!
    private let row = #"{"id":"0x0200000000000000000000000000000000000000000000000000000000000000"}"#

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        PIStubIndexerProtocol.uninstall()
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func client() -> PIIndexerClient {
        PIIndexerClient(session: PIStubIndexerProtocol.session(), historyShapeMemory: PIHistoryShapeMemory(),
                        capabilityMemory: PICapabilityMemory(), cacheDirectory: directory, retryPause: { _ in })
    }

    private static let certified: [String: Any] = [
        "schemaVersion": 1, "genesisHash": PIIndexerClient.soraMainnetGenesis, "mode": PIIndexerCapabilities.certifiedMode,
        "policyHash": PIIndexerCapabilities.certifiedPolicyHash, "statsReady": true, "historyReady": true, "coreViewsReady": true
    ]

    private static func health(ok: Bool, _ capabilities: [String: Any]?) -> String {
        let now = Int(Date().timeIntervalSince1970)
        var body = PIAdvancingIndexer.health(indexed: 100, finalized: 101, indexedAt: now)
        if !ok { body = body.replacingOccurrences(of: #""ok":true"#, with: #""ok":false"#) }
        guard let capabilities, let data = try? JSONSerialization.data(withJSONObject: capabilities),
              let text = String(data: data, encoding: .utf8) else { return body }
        return body.replacingOccurrences(of: #"{"data":{"#, with: #"{"data":{"indexerCapabilities":\#(text),"#)
    }

    private func serve(ok: Bool, _ capabilities: [String: Any]?, _ answer: @escaping (PIStubIndexerProtocol.Request) -> String = { _ in "{}" }) {
        PIStubIndexerProtocol.install { request in
            request.operation == "MobileHealth" ? .init(body: Self.health(ok: ok, capabilities)) : .init(body: answer(request))
        }
    }

    private func isReady(_ access: PIReadAccess) async -> Bool {
        (try? await client().health(access: access)) != nil
    }

    func testAnIndexerThatIsOkServesEverything() async {
        serve(ok: true, nil)
        for access in [PIReadAccess.everything, .core, .statistics, .history] {
            let ready = await isReady(access)
            XCTAssertTrue(ready, "\(access)")
        }
    }

    func testTheCertifiedPartialModeOpensStatisticsButNeverEverything() async {
        serve(ok: false, Self.certified)
        let ready = await [isReady(.core), isReady(.statistics), isReady(.history), isReady(.everything)]
        XCTAssertEqual(ready, [true, true, true, false])
    }

    func testAnythingUnknownInThePartialModeOpensNothing() async {
        let changes: [(String, Any)] = [("schemaVersion", 2), ("genesisHash", "0x00"), ("mode", "canonical-everything"),
                                        ("policyHash", "0x00"), ("statsReady", false), ("statsReady", "yes")]
        for (field, value) in changes {
            var capabilities = Self.certified
            capabilities[field] = value
            serve(ok: false, capabilities)
            let ready = await isReady(.statistics)
            XCTAssertFalse(ready, "\(field) = \(value)")
        }
        for field in Self.certified.keys where field != "historyReady" && field != "coreViewsReady" {
            var capabilities = Self.certified
            capabilities[field] = nil
            serve(ok: false, capabilities)
            let ready = await isReady(.statistics)
            XCTAssertFalse(ready, "without \(field)")
        }
        serve(ok: false, nil)
        let ready = await isReady(.statistics)
        XCTAssertFalse(ready, "no capabilities at all")
    }

    func testEachKindOfReadNeedsItsOwnFlag() async {
        for (field, access) in [("historyReady", PIReadAccess.history), ("coreViewsReady", .core)] {
            var capabilities = Self.certified
            capabilities[field] = false
            serve(ok: false, capabilities)
            let refused = await isReady(access), other = await isReady(.statistics)
            XCTAssertFalse(refused, field); XCTAssertTrue(other)
        }
    }

    func testPreviouslyCertifiedPricesCannotReopenAClosedView() async throws {
        let reader = client()
        serve(ok: false, Self.certified)
        _ = try await reader.health(requireLive: false, access: .core)
        var closed = Self.certified
        closed["coreViewsReady"] = false
        serve(ok: false, closed)
        do {
            _ = try await reader.health(requireLive: false, access: .core)
            XCTFail("The old status cannot qualify a new price read")
        } catch PIIndexerError.staleCheckpoint {}
    }

    func testAnOlderServerIsAskedTheOlderQuestionOnce() async throws {
        var asked = 0
        let lock = NSLock()
        PIStubIndexerProtocol.install { _ in
            lock.lock(); defer { lock.unlock() }
            asked += 1
            return asked == 1
                ? .init(status: 400, body: #"{"errors":[{"message":"Cannot query field \"indexerCapabilities\" on type \"Query\".","extensions":{"code":"GRAPHQL_VALIDATION_FAILED"}}]}"#)
                : .init(body: Self.health(ok: true, nil))
        }
        let client = client()
        let health = try await client.health(requireLive: true)
        XCTAssertNil(health.capabilities)
        _ = try await client.health(requireLive: true)
        XCTAssertEqual(asked, 3)
    }

    func testBetweenTwoBlocksIsARetryAndNotARefusal() {
        for code in ["STATS_CORE_NOT_READY", "stats_core_not_ready", "CHECKPOINT_VIEW_UNAVAILABLE"] {
            let body = Data(#"{"data":null,"errors":[{"message":"m","extensions":{"code":"\#(code)"}}]}"#.utf8)
            XCTAssertThrowsError(try PIIndexerClient.decodeResponse([String: String].self, from: body)) { error in
                guard case PIIndexerError.staleCheckpoint = error else { return XCTFail("\(code): \(error)") }
            }
        }
    }

    // MARK: Snapshots

    private let window = PIAssetSnapshotWindow(assetId: StatsFixtures.xor, bucket: .hour, from: 1_000, to: 5_000)

    private func rows(_ rows: String) -> (PIStubIndexerProtocol.Request) -> String {
        { _ in #"{"data":{"w0":{"nodes":[\#(rows)]}}}"# }
    }

    private func node(_ time: Int, id: String? = nil, price: String = #"{"open":"1","high":"2","low":"0.5","close":"1.5"}"#) -> String {
        #"{"id":"\#(id ?? "asset-\(StatsFixtures.xor)-HOUR-\(time)")","timestamp":\#(time),"priceUSD":\#(price),"volume":{"amount":"1","amountUSD":"3"}}"#
    }

    func testSnapshotsComeOldestFirstWithMissingPricesKeptAsMissing() async throws {
        serve(ok: false, Self.certified, rows([node(4_000), node(3_000, price: "null")].joined(separator: ",")))
        let answer = try await client().assetSnapshots([window])
        XCTAssertEqual(answer[window]?.map(\.timestamp), [3_000, 4_000])
        XCTAssertNil(answer[window]?.first?.priceUSD)
        XCTAssertEqual(answer[window]?.last?.priceUSD?.close?.rawValue, "1.5")
    }

    func testRowsOfAnotherTokenTimeOrOrderAreRefused() async {
        let bad = [node(4_000, id: "asset-\(StatsFixtures.val)-HOUR-1"), node(4_000, id: "asset-\(StatsFixtures.xor)-DAY-1"), node(9_000),
                   [node(2_000), node(3_000)].joined(separator: ","), [node(2_000), node(2_000)].joined(separator: ",")]
        for text in bad {
            serve(ok: true, nil, rows(text))
            do {
                _ = try await client().assetSnapshots([window])
                XCTFail("accepted \(text)")
            } catch {}
        }
    }

    func testNothingUnfitIsAsked() async {
        serve(ok: true, nil, rows(""))
        let client = client()
        let odd = [PIAssetSnapshotWindow(assetId: "xor\"}", bucket: .hour, from: 1, to: 2),
                   PIAssetSnapshotWindow(assetId: StatsFixtures.xor, bucket: .hour, from: 0, to: 101 * 3_600)]
        for windows in odd.map({ [$0] }) + [[], [window, window]] {
            do {
                _ = try await client.assetSnapshots(windows)
                XCTFail("asked \(windows)")
            } catch {}
        }
        XCTAssertTrue(PIStubIndexerProtocol.requests.isEmpty, "refused before a request")
    }

    func testTheNetworksFiguresAreReadInOneRequest() async throws {
        func node(_ kind: String, _ time: Int) -> String {
            #"{"id":"network-all-\#(kind)-\#(time)","timestamp":\#(time),"transactions":7,"liquidityUSD":"10.5","volumeUSD":"2"}"#
        }
        serve(ok: false, Self.certified) { _ in
            #"{"data":{"hours":{"nodes":[\#(node("HOUR", 20)),\#(node("HOUR", 10))]},"days":{"nodes":[\#(node("DAY", 20))]}}}"#
        }
        let read = try await client().networkStatistics()
        XCTAssertEqual(read.hours.map(\.timestamp), [10, 20]); XCTAssertEqual(read.days.first?.transactions, 7)
        XCTAssertEqual(PIStubIndexerProtocol.requests.filter { $0 != "MobileHealth" }, ["MobileNetworkStatistics"])
    }
}
