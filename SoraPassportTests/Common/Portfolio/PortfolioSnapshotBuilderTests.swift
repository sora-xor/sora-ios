// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

@testable import SoraPassport
import XCTest

/// The live source's snapshot: other wallets read by address, hidden rules per wallet, Nexus XOR.
final class PortfolioSnapshotBuilderTests: XCTestCase {
    private let xor = PortfolioSnapshotBuilder.xorId
    private let val = WalletAssetId.val.rawValue
    private let other = "0x00aabbccddeeff00112233445566778899aabbccddeeff001122334455667788"

    private var assets: [PortfolioAssetSource] {
        [PortfolioAssetSource(id: xor, symbol: "XOR", name: "SORA", icon: nil, precision: 18),
         PortfolioAssetSource(id: val, symbol: "VAL", name: "SORA Validator Token", icon: nil, precision: 18),
         PortfolioAssetSource(id: other, symbol: "OTH", name: "Other", icon: nil, precision: 18)]
    }

    private func wallet(_ id: String, selected: Bool = false, visible: [String]? = nil, ordered: [String]? = nil,
                        taira: String? = nil) -> PortfolioWalletSource {
        PortfolioWalletSource(id: id, name: id, order: 0, isSelected: selected, visibleAssetIds: visible,
                              orderedAssetIds: ordered, addresses: taira.map { [.taira: $0] } ?? [:])
    }

    func testEverythingHeldIsListedUnlessADefaultTokenWasTurnedOff() {
        let fresh = wallet("A")
        XCTAssertTrue(PortfolioSnapshotBuilder.isVisible(assetId: xor, wallet: fresh))
        XCTAssertTrue(PortfolioSnapshotBuilder.isVisible(assetId: val, wallet: fresh), "Default assets show")
        XCTAssertTrue(PortfolioSnapshotBuilder.isVisible(assetId: other, wallet: fresh), "So does any other token held")
        let customised = wallet("A", visible: [other], ordered: [xor, val, other])
        XCTAssertTrue(PortfolioSnapshotBuilder.isVisible(assetId: other, wallet: customised))
        XCTAssertFalse(PortfolioSnapshotBuilder.isVisible(assetId: val, wallet: customised), "The user turned it off")
        XCTAssertTrue(PortfolioSnapshotBuilder.isVisible(assetId: xor, wallet: customised), "XOR always shows")
        // AssetManager saves other tokens as not visible until they are turned on, chosen or not.
        let saved = wallet("A", visible: [xor, val], ordered: [xor, val, other])
        XCTAssertTrue(PortfolioSnapshotBuilder.isVisible(assetId: other, wallet: saved))
    }

    func testBuildsHoldingsFromReadsWithTotalsTransferableAndNexusXor() {
        let now = Date(timeIntervalSince1970: 10_000)
        let reads: [String: PortfolioWalletReadState] = [
            "A": PortfolioWalletReadState(sora2: [xor: PortfolioRawBalance(free: 100, reserved: 5, frozen: 10),
                                                  val: .zero, other: PortfolioRawBalance(free: 7, reserved: 0, frozen: 0)],
                                          nexus: [.taira: 42], lastRead: now.addingTimeInterval(-30), lastAttempt: now,
                                          failed: []),
            "B": PortfolioWalletReadState(sora2: nil, lastRead: nil, lastAttempt: now, failed: [.sora2])
        ]
        let snapshot = PortfolioSnapshotBuilder.build(
            .init(wallets: [wallet("A", selected: true, taira: "taira-a"), wallet("B")], assets: assets, reads: reads,
                  prices: PortfolioPriceSource(usd: [xor: 2], change: [xor: 1])),
            settings: .init(networks: [.sora2, .taira], liveNetworks: [.sora2, .taira], swapsAvailable: true,
                            disclaimerAccepted: false),
            now: now)

        let xorA = snapshot.holdings.first { $0.walletId == "A" && $0.network == .sora2 && $0.token.id == xor }
        XCTAssertEqual(xorA?.amount, 105, "Total is free plus reserved")
        XCTAssertEqual(xorA?.transferable, 90, "Transferable is free minus frozen")
        XCTAssertEqual(xorA?.locked, 15)
        XCTAssertEqual(xorA?.token.priceUSD, 2)
        XCTAssertNil(snapshot.holdings.first { $0.token.id == val }, "Zero balances are not holdings")
        XCTAssertEqual(snapshot.holdings.first { $0.token.id == other }?.isHidden, false, "Everything held is listed")
        XCTAssertEqual(snapshot.holdings.first { $0.network == .taira }?.amount, 42)
        XCTAssertEqual(snapshot.wallet("A")?.networks, [.sora2, .taira])
        XCTAssertEqual(snapshot.wallet("A")?.addresses[.sora2], "A")
        XCTAssertEqual(snapshot.wallet("A")?.freshness.state, .live)
        XCTAssertEqual(snapshot.wallet("B")?.freshness.state, .partial)
        XCTAssertEqual(snapshot.wallet("B")?.networks, [.sora2], "No Taira account, no Taira network")
        XCTAssertEqual(PortfolioAggregator.summary(snapshot, scope: .allWallets).total, 210)
    }

    func testMetadataIsResolvedOncePerSnapshotButVisibilityStaysWalletSpecific() {
        let now = Date(timeIntervalSince1970: 10_000)
        let one = PortfolioRawBalance(free: 1, reserved: 0, frozen: 0)
        let wallets = [wallet("A", visible: [xor], ordered: [xor, val], taira: "new"),
                       wallet("B", taira: "b")]
        let reads = [
            "A": PortfolioWalletReadState(sora2: [xor: one, val: one, other: .zero],
                                          nexus: [.taira: 9], nexusOwners: [.taira: PortfolioWalletReadState.owner("old")]),
            "B": PortfolioWalletReadState(sora2: [val: one], nexus: [.taira: 2])
        ]
        var lookups: [String: Int] = [:]
        var listed = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0) })
        let sources = PortfolioSnapshotBuilder.Sources(wallets: wallets, asset: { id in
            lookups[id, default: 0] += 1
            return listed[id]
        }, reads: reads, prices: PortfolioPriceSource(usd: [xor: 2, val: 3]))
        let settings = PortfolioSnapshotBuilder.Settings(networks: [.sora2, .taira], liveNetworks: [.sora2, .taira],
                                                         swapsAvailable: true, disclaimerAccepted: false)
        let snapshot = PortfolioSnapshotBuilder.build(sources, settings: settings, now: now)
        XCTAssertEqual(lookups, [xor: 1, val: 1])
        XCTAssertEqual(snapshot.holdings.filter { $0.token.id == val }.map(\.isHidden), [true, false])
        XCTAssertEqual(snapshot.holdings.filter { $0.network == .taira }.map(\.walletId), ["B"])
        XCTAssertEqual(PortfolioAggregator.summary(snapshot, scope: .allWallets).total, 5)

        listed[val]?.isBlacklisted = true
        let next = PortfolioSnapshotBuilder.build(sources, settings: settings, now: now)
        XCTAssertEqual(lookups, [xor: 2, val: 2])
        XCTAssertEqual(next.holdings.filter { $0.isBlacklisted }.count, 2)
        XCTAssertEqual(PortfolioAggregator.summary(next, scope: .allWallets).total, 2)
    }

    func testPriceRequestsStopOnceCoveredAndOnlyRepeatForNewListedHoldings() {
        let reserved = PortfolioRawBalance(free: 0, reserved: 2, frozen: 0)
        var reads = ["A": PortfolioWalletReadState(sora2: [val: reserved, other: .zero]),
                     "B": PortfolioWalletReadState(sora2: [val: reserved])]
        var visits = 0
        let ids = [val, val, xor, other, "unused"].lazy.map { id in
            visits += 1
            return id
        }
        let first = PortfolioPriceSource.requestedIds(in: ids, reads: reads)
        XCTAssertEqual(first, [val, xor])
        XCTAssertEqual(visits, 3)
        let asked = Set(first)
        XCTAssertTrue(PortfolioPriceSource.requestedIds(in: ids, reads: reads, after: asked).isEmpty)
        XCTAssertEqual(visits, 3)
        reads["B"]?.sora2 = ["unlisted": reserved]
        XCTAssertTrue(PortfolioPriceSource.requestedIds(in: ids, reads: reads, after: asked).isEmpty)
        reads["B"]?.sora2 = [other: reserved]
        XCTAssertEqual(PortfolioPriceSource.requestedIds(in: ids, reads: reads, after: asked), [val, xor, other])
    }

    func testPriceAnswerClearsWithdrawnQuotesAndUnusableChanges() throws {
        let now = Date(timeIntervalSince1970: 10_000)
        var prices = PortfolioPriceSource(usd: ["removed": 9, xor: 1, val: 2], change: [val: 5])
        let quote = try PIQuantity("3.25")
        let info = PriceInfo(fiatData: [
            .init(id: xor, priceUsd: quote), .init(id: val, priceUsd: quote),
            .init(id: val, priceUsd: nil), .init(id: other, priceUsd: try PIQuantity("0")),
            .init(id: "badChange", priceUsd: quote)
        ], marketCapInfo: [
            .init(assetId: xor, hourDelta: -5), .init(assetId: val, hourDelta: 3),
            .init(assetId: "badChange", hourDelta: .nan)
        ])
        prices.update(from: info, now: now)
        XCTAssertEqual(prices.usd, [xor: 3.25, "badChange": 3.25])
        XCTAssertEqual(prices.change, [xor: -5])
        XCTAssertEqual(prices.readAt, now)
        XCTAssertNil(prices.asOf)
    }

    func testFailedPriceReadsKeepTheOriginalAgeAndRecoveryReplacesTheSnapshot() throws {
        let now = Date(timeIntervalSince1970: 10_000)
        let original = now.addingTimeInterval(-90)
        var prices = PortfolioPriceSource(usd: [xor: 2], readAt: original)
        prices.update(from: nil, now: now)
        prices.update(from: PriceInfo(fiatData: [], marketCapInfo: []), now: now.addingTimeInterval(1))
        XCTAssertEqual(prices.usd, [xor: 2])
        XCTAssertEqual(prices.asOf, original)
        XCTAssertEqual(prices.readAt, original)

        let info = PriceInfo(fiatData: [.init(id: val, priceUsd: try PIQuantity("7"))], marketCapInfo: [])
        prices.update(from: info, now: now)
        XCTAssertEqual(prices.usd, [val: 7])
        XCTAssertEqual(prices.readAt, now)
        XCTAssertNil(prices.asOf)
    }

    func testOnlyHeldBalancesAreRetainedWithoutDroppingReservedOrLockedTokens() throws {
        let reserved = PortfolioRawBalance(free: 0, reserved: 7, frozen: 0)
        let locked = PortfolioRawBalance(free: 3, reserved: 0, frozen: 5)
        let rows = [xor: PortfolioRawBalance.zero, val: reserved, other: locked]
        let held = try PortfolioWalletReadState.heldBalances(rows)
        XCTAssertEqual(held, [val: reserved, other: locked])
        XCTAssertEqual(held[other]?.transferable, 0)
        XCTAssertEqual(try PortfolioWalletReadState.heldBalances([xor: .zero]), [:])
    }

    func testInvalidLiveBalancesFailTheReadInsteadOfMakingFundsTransferable() {
        for row in [PortfolioRawBalance(free: 1, reserved: 0, frozen: -1),
                    PortfolioRawBalance(free: -1, reserved: 2, frozen: 0),
                    PortfolioRawBalance(free: 2, reserved: -1, frozen: 0),
                    PortfolioRawBalance(free: .nan, reserved: 0, frozen: 0)] {
            XCTAssertThrowsError(try PortfolioWalletReadState.heldBalances([xor: .zero, val: row]))
        }
    }

    @MainActor
    func testRepeatedRosterEntriesCannotCountAWalletTwice() {
        let saved = [wallet("B"), wallet("A"), wallet("B", visible: [], ordered: [val])]
        func account(_ id: String, _ network: NetworkId) -> NetworkAccount {
            NetworkAccount(walletId: id, networkId: network, derivationVersion: 1, publicKey: Data(),
                           address: "\(id)-\(network.rawValue)")
        }
        let wallets = LivePortfolioDataSource.firstFrameWallets(
            saved: saved, selected: "A",
            stored: { [account("A", .taira), account("B", .minamoto), account("B", .taira), account("B", .sora2)] },
            shown: [.sora2, .taira])
        XCTAssertEqual(wallets.map(\.id), ["B", "A"])
        XCTAssertEqual(wallets.map(\.order), [0, 1])
        XCTAssertEqual(wallets.map(\.isSelected), [false, true])
        XCTAssertNil(wallets.first?.orderedAssetIds)
        XCTAssertEqual(wallets.first?.addresses, [.taira: "B-taira"])
        XCTAssertEqual(wallets.last?.addresses, [.taira: "A-taira"])

        let incomplete = LivePortfolioDataSource.firstFrameWallets(
            saved: saved, selected: "A",
            stored: { [account("A", .sora2), account("B", .sora2), account("C", .sora2)] },
            shown: [.sora2])
        XCTAssertTrue(incomplete.isEmpty, "A duplicate cannot stand in for a newly imported wallet")
    }

    func testOldPricesKeepTheirValueButLoseTheir24HourChange() {
        let now = Date(timeIntervalSince1970: 10_000)
        func build(_ prices: PortfolioPriceSource) -> PortfolioSnapshot {
            let reads = ["A": PortfolioWalletReadState(sora2: [xor: PortfolioRawBalance(free: 1, reserved: 0, frozen: 0)], lastRead: now)]
            return PortfolioSnapshotBuilder.build(
                .init(wallets: [wallet("A", selected: true)], assets: assets, reads: reads, prices: prices),
                settings: .init(networks: [.sora2], liveNetworks: [.sora2], swapsAvailable: true,
                                disclaimerAccepted: false),
                now: now)
        }

        let recent = build(PortfolioPriceSource(usd: [xor: 2], change: [xor: 1], readAt: now.addingTimeInterval(-60)))
        XCTAssertEqual(recent.holdings.first?.token.change24h, 1)
        XCTAssertNil(recent.pricesAsOf)

        // Saved by an earlier launch, or not read since: nothing has said so yet, but they are old.
        let lastRead = now.addingTimeInterval(-PortfolioSnapshotBuilder.pricesOldAfter - 1)
        let saved = build(PortfolioPriceSource(usd: [xor: 2], change: [xor: 1], readAt: lastRead))
        XCTAssertEqual(saved.holdings.first?.token.priceUSD, 2)
        XCTAssertNil(saved.holdings.first?.token.change24h)
        XCTAssertEqual(saved.pricesAsOf, lastRead)

        let marked = now.addingTimeInterval(-120)
        let catalog = build(PortfolioPriceSource(usd: [xor: 2], change: [xor: 1], asOf: marked, readAt: marked))
        XCTAssertNil(catalog.holdings.first?.token.change24h, "The price catalog already says they are old")
        XCTAssertEqual(catalog.pricesAsOf, marked)
    }

    func testDebugInputsStayOutOfReleaseBuilds() {
        // F_RELEASE is set on the app target only, so this bundle goes by its own DEBUG flag.
        #if DEBUG
        XCTAssertTrue(PortfolioFeature.allowsDebugInjection)
        #else
        XCTAssertFalse(PortfolioFeature.allowsDebugInjection, "Release builds never take the sample or an injected tilt")
        #endif
    }
}
