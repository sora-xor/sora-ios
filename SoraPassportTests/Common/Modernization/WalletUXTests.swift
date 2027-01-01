// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import UIKit
import XCTest
import SoraUIKit
import SoraKeystore
import SoraFoundation
import CoreData
import CryptoKit
import Darwin
@testable import NexusTransferCodec
import SSFUtils
import IrohaCrypto
import BigInt
import Combine
import RobinHood
@testable import SoraPassport

final class AnalyticsPriceAdmissionTests: XCTestCase {
    func testOnlyPositiveRecentQuotesAreUsable() throws {
        let now = Date(timeIntervalSince1970: 2_000_000)
        func quote(_ price: String, _ timestamp: String) throws -> CoingeckoPriceData {
            let json = "{\"usd\":\(price),\"last_updated_at\":\(timestamp)}"
            return try JSONDecoder().decode(CoingeckoPriceData.self, from: Data(json.utf8))
        }
        XCTAssertTrue(try quote("1.25", "1999990").isUsable(at: now))
        XCTAssertFalse(try quote("0", "1999990").isUsable(at: now))
        XCTAssertFalse(try quote("-1", "1999990").isUsable(at: now))
        XCTAssertFalse(try quote("1", "1999099").isUsable(at: now))
        XCTAssertFalse(try quote("1", "2000061").isUsable(at: now))
        XCTAssertFalse(try quote("1", "null").isUsable(at: now))
    }
}

final class TairaFaucetAppTests: XCTestCase {
    private let receiveAddress = "testQｹﾙwdﾋﾉYﾑC8ﾀｵヰﾎdｳb6QｷﾈKewﾐｴｽPKWCJL3vｲﾄｱU6pqLJﾚﾙﾘYzﾗｼDpXoﾎqﾆTH8RV8"

    private func account(network: NetworkId = .taira, key: Data? = nil) throws -> NetworkAccount {
        NetworkAccount(walletId: "faucet-test-wallet", networkId: network, derivationVersion: 1,
            publicKey: try key ?? Data(hex: "076247e3e97ab20c74cb766d948d0cb19b8f3b529112e4f80d06d32681937f5d"),
            address: receiveAddress)
    }

    func testNativeFaucetScryptMatchesIndependentKnownAnswer() throws {
        // Python hashlib.scrypt, using the live puzzle's work parameters.
        let derived = try TairaFaucetService.scrypt(Data(repeating: 0, count: 8), Data(0..<32), 8192, 8, 1)
        XCTAssertEqual(derived, try Data(hex: "a68d2ca8fc05956205688b5e8776085c3f73328aad71aaabbbd0a85114369d49"))
    }

    func testFaucetOnlyAcceptsMatchingCurrentTairaAccount() throws {
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let valid = try account()
        XCTAssertEqual(try TairaFaucetService.validatedPublicKey(account: valid, configuration: configuration), valid.nexusKey)
        XCTAssertThrowsError(try TairaFaucetService.validatedPublicKey(account: valid, configuration: .minamoto))
        XCTAssertThrowsError(try TairaFaucetService.validatedPublicKey(account: account(network: .minamoto), configuration: configuration))
        XCTAssertThrowsError(try TairaFaucetService.validatedPublicKey(account: account(key: Data(repeating: 7, count: 32)), configuration: configuration))
    }

    func testPersistedFaucetRequestResumesWithoutAnotherClaim() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = try account()
        let hash = String(repeating: "b", count: 64)
        let pending = TairaFaucetService.PendingClaim(network: TairaClient.networkLiteral, account: account.address, transactionHash: hash, amount: "25000")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let filename = SHA256.hash(data: Data((TairaClient.networkLiteral + "\n" + account.address).utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        let saved = directory.appendingPathComponent(filename)
        try JSONEncoder().encode(pending).write(to: saved)
        let client = TairaFaucetClient(scrypt: { _, _, _, _, _ in
            XCTFail("Recovery must never solve another claim")
            throw CancellationError()
        }, transport: { request, _ in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.url?.path, "/v1/pipeline/transactions/status")
            XCTAssertEqual(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value, hash)
            return .init(data: Data("{\"hash\":\"\(hash)\",\"scope\":\"global\",\"resolved_from\":\"state\",\"status\":{\"kind\":\"Applied\",\"block_height\":75}}".utf8))
        })
        let service = TairaFaucetService(client: client, directory: directory)
        let before = try await service.hasPending(account: account.address)
        XCTAssertTrue(before)
        let outcome = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira), contextIsCurrent: { true }, progress: { phase in
            guard case .checking = phase else { XCTFail("Recovery must only check the saved hash"); return }
        })
        XCTAssertEqual(outcome.state, .applied(blockHeight: 75))
        let after = try await service.hasPending(account: account.address)
        XCTAssertFalse(after)
        // A damaged journal fails closed instead of silently requesting more.
        try Data("broken".utf8).write(to: saved)
        do { _ = try await service.hasPending(account: account.address); XCTFail("Corrupt journal accepted") }
        catch { XCTAssertTrue(error is TairaFaucetService.Failure) }
    }

    @MainActor
    func testFaucetButtonIsVisibleOnlyOnTairaAndFitsNarrowLayout() throws {
        for configuration in [try XCTUnwrap(NexusNetworkConfiguration.taira), .minamoto] {
            let detail = NexusNetworkDetailViewController(account: try account(network: configuration.networkId),
                configuration: configuration, coordinator: nil, readClient: NexusToriiReadClient(), mutationUnavailableReason: nil)
            detail.loadViewIfNeeded()
            detail.view.frame = CGRect(x: 0, y: 0, width: 375, height: 812)
            detail.view.layoutIfNeeded()
            detail.tableView.layoutIfNeeded()
            func find(_ view: UIView) -> UIControl? {
                if view.accessibilityIdentifier == "taira.faucet.request", !view.isHidden { return view as? UIControl }
                return view.subviews.compactMap(find).first
            }
            let button = find(detail.tableView)
            if configuration.networkId == .taira {
                XCTAssertNotNil(detail.balanceItem?.faucet)
                let button = try XCTUnwrap(button)
                XCTAssertTrue(button.isEnabled)
                XCTAssertGreaterThanOrEqual(button.bounds.height, 48)
                XCTAssertLessThanOrEqual(button.bounds.width, 375)
                let image = UIGraphicsImageRenderer(bounds: detail.view.bounds).image { context in
                    detail.view.layer.render(in: context.cgContext)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "Taira faucet screen"
                attachment.lifetime = .keepAlways
                add(attachment)
            } else {
                XCTAssertNil(detail.balanceItem?.faucet)
                XCTAssertNil(button)
            }
        }
    }
}

final class WalletUXTests: XCTestCase {
    func testTairaPendingJournalRetainsAndCannotChangeSigningNetwork() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let store = try NexusPendingTransactionStore(baseURL: directory)
        let now = Date()
        var pending = NexusPendingTransaction(
            id: UUID(), idempotencyKey: UUID(), walletId: "test-wallet", networkId: .taira,
            chainId: configuration.chainId, signingNetworkId: TairaClient.networkLiteral,
            sender: "testQｹvﾗk39G3QﾃﾐRｲﾌ8ﾏﾜ7xvﾍｾｻEQoﾁCyﾇFzﾜﾚQﾛﾆHﾑﾙzC4qQﾂﾎｽpCﾐRt3HfﾅﾄHSFCFQ",
            receiver: "testQｹｳEﾉQHSﾆﾂﾊﾙWMuREｽkMｳkyﾒRｳKbtxｲGヰｹｼQKiﾖﾙﾅpﾄｱﾜﾚvｻCﾀXp9zﾏLﾜﾇ3CMJB9T",
            assetDefinitionID: TairaClient.xorDefinition, amount: try PIQuantity("0.001"),
            fee: try PIQuantity("0.01"), createdAt: now, updatedAt: now, hash: nil,
            state: .signing, terminalBlockHeight: nil, errorClass: nil, historyReconciledAt: nil)
        pending = try await store.put(pending)
        let reloaded = try await store.all()
        XCTAssertEqual(reloaded, [pending])
        XCTAssertTrue(pending.hasCurrentDeploymentIdentity(for: configuration))
        pending.signingNetworkId = nil
        do {
            _ = try await store.put(pending)
            XCTFail("A persisted send must not lose its signing network")
        } catch { XCTAssertTrue(error is NexusToriiError) }
        pending.signingNetworkId = "different-testnet-genesis"
        XCTAssertFalse(pending.hasCurrentDeploymentIdentity(for: configuration))
        do {
            _ = try await store.put(pending)
            XCTFail("A send from another genesis must not enter the current journal")
        } catch { XCTAssertTrue(error is NexusToriiError) }
        let retained = try await store.all()
        XCTAssertEqual(retained, reloaded)
    }

    /// The genesis Taira had before its reset of 2026-10-22.
    static let earlierTairaGenesis = "hash:5C3E66C94E079079FF4FC46F59810B9C4EC7B2646DD45CE937831C0FDCE20C9B#44D9"

    private func tairaRow(genesis: String?, state: NexusPendingState = .submitted, hash: String? = nil,
                          age: TimeInterval = 0) throws -> NexusPendingTransaction {
        let time = Date(timeIntervalSince1970: 1_792_000_000 - age)
        return NexusPendingTransaction(
            id: UUID(), idempotencyKey: UUID(), walletId: "test-wallet", networkId: .taira,
            chainId: TairaDeploymentBinding.canonicalChainId, signingNetworkId: genesis,
            sender: "testQｹvﾗk39G3QﾃﾐRｲﾌ8ﾏﾜ7xvﾍｾｻEQoﾁCyﾇFzﾜﾚQﾛﾆHﾑﾙzC4qQﾂﾎｽpCﾐRt3HfﾅﾄHSFCFQ",
            receiver: "testQｹｳEﾉQHSﾆﾂﾊﾙWMuREｽkMｳkyﾒRｳKbtxｲGヰｹｼQKiﾖﾙﾅpﾄｱﾜﾚvｻCﾀXp9zﾏLﾜﾇ3CMJB9T",
            assetDefinitionID: TairaClient.xorDefinition, amount: try PIQuantity("0.001"),
            fee: try PIQuantity("0.01"), createdAt: time, updatedAt: time,
            hash: state == .signing ? nil : hash ?? String(repeating: "ab", count: 32),
            state: state, terminalBlockHeight: nil, errorClass: nil, historyReconciledAt: nil)
    }

    private func store(holding rows: [NexusPendingTransaction]) throws -> (NexusPendingTransactionStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = try NexusPendingTransactionStore(baseURL: directory)
        let journal = directory.appendingPathComponent("SORA/PendingTransactions/nexus-v1.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try DurableFileWriter.write(encoder.encode(rows), to: journal, fileManager: .default, protection: .completeUntilFirstUserAuthentication)
        return (store, journal)
    }

    /// A send signed for a Taira that a reset has replaced can never be confirmed. Its row stays as it was
    /// written, and does not hold back the sends on today's Taira for good.
    func testASendFromBeforeATestnetResetDoesNotHoldBackNewSends() async throws {
        for state in [NexusPendingState.signing, .submitting, .submissionUnknown, .submitted, .approved, .rejected] {
            let old = try tairaRow(genesis: Self.earlierTairaGenesis, state: state)
            let (store, _) = try store(holding: [old])
            try await store.requireCurrentChainMutationAdmission()
            let new = try await store.put(try tairaRow(genesis: TairaClient.networkLiteral, state: .signing))
            let rows = try await store.all()
            XCTAssertEqual(rows, [old, new], "\(state)")
            let resumed = try await NexusTransactionCoordinator(pendingStore: store).resumePending()
            XCTAssertEqual(resumed.first, old, "The old row is never sent, settled or rewritten: \(state)")
            do { _ = try await store.put(old); XCTFail("The old row was accepted for a change") }
            catch { XCTAssertTrue(error is NexusToriiError) }
        }
    }

    /// Everything that does not prove an earlier genesis keeps the refusal.
    func testRowsThatNameNoEarlierGenesisStillHoldBackNewSends() async throws {
        let current = TairaClient.networkLiteral
        for genesis in ["", "different-testnet-genesis", current.lowercased(), current + "\n",
                        String(Self.earlierTairaGenesis.dropLast()) + "0"] {
            let (store, journal) = try store(holding: [try tairaRow(genesis: genesis)])
            let before = try Data(contentsOf: journal)
            let rows = try await store.all()
            let resumed = try await NexusTransactionCoordinator(pendingStore: store).resumePending()
            XCTAssertEqual(resumed, rows)
            do { try await store.requireCurrentChainMutationAdmission(); XCTFail("Admitted beside \(genesis)") }
            catch { XCTAssertTrue(error is NexusToriiError) }
            do { _ = try await store.put(try tairaRow(genesis: current, state: .signing)); XCTFail("Inserted beside \(genesis)") }
            catch { XCTAssertTrue(error is NexusToriiError) }
            XCTAssertEqual(try Data(contentsOf: journal), before)
        }
        // A build before the genesis was written into rows: the chain UUID alone identified the network, as before.
        XCTAssertFalse(try tairaRow(genesis: nil).isClosedTestnetHistory)
    }

    /// A full journal makes room with the oldest settled row. One from before a reset cannot be reconciled any
    /// more, so it can go too; an unfinished row stays, whichever network it was signed for.
    func testAFullJournalMakesRoomOnlyFromSettledRows() async throws {
        let live = try (0 ..< 499).map { try tairaRow(genesis: TairaClient.networkLiteral, hash: String(format: "%064x", $0 + 1), age: 1_000) }
        let unfinished = try live + [tairaRow(genesis: Self.earlierTairaGenesis)]
        let (kept500, _) = try store(holding: unfinished)
        do { _ = try await kept500.put(try tairaRow(genesis: TairaClient.networkLiteral, state: .signing)); XCTFail("An unfinished send was dropped") }
        catch { XCTAssertTrue(error is NexusToriiError) }
        let untouched = try await kept500.all()
        XCTAssertEqual(untouched, unfinished)
        let old = try tairaRow(genesis: Self.earlierTairaGenesis, state: .rejected)
        let (full, _) = try store(holding: live + [old])
        let new = try await full.put(try tairaRow(genesis: TairaClient.networkLiteral, state: .signing))
        let kept = try await full.all()
        XCTAssertEqual(kept, live + [new])
        do { _ = try await full.put(try tairaRow(genesis: TairaClient.networkLiteral, state: .signing)); XCTFail("An unsettled send was dropped") }
        catch { XCTAssertTrue(error is NexusToriiError) }
        let after = try await full.all()
        XCTAssertEqual(after, kept)
    }

    func testClosedTestnetHistoryNeedsAnotherWellFormedGenesisOnTaira() {
        let current = TairaClient.networkLiteral, chain = TairaDeploymentBinding.canonicalChainId
        func closed(_ network: NetworkId = .taira, chain: UUID? = TairaDeploymentBinding.canonicalChainId,
                    genesis: String? = WalletUXTests.earlierTairaGenesis, legacy: Bool = false) -> Bool {
            NexusClosedTestnetHistory.contains(networkId: network, chainId: chain, signingNetworkId: genesis,
                                               hasLegacyDeployment: legacy, currentNetworkId: current)
        }
        XCTAssertTrue(closed())
        XCTAssertFalse(closed(genesis: current)); XCTAssertFalse(closed(genesis: nil)); XCTAssertFalse(closed(genesis: "other"))
        XCTAssertFalse(closed(chain: nil)); XCTAssertFalse(closed(chain: UUID())); XCTAssertFalse(closed(legacy: true))
        for network in [NetworkId.minamoto, .sora2] {
            XCTAssertFalse(closed(network, chain: chain))
            XCTAssertFalse(closed(network, chain: NexusNetworkConfiguration.minamoto.chainId))
        }
        XCTAssertFalse(NexusClosedTestnetHistory.contains(networkId: .taira, chainId: chain, signingNetworkId: Self.earlierTairaGenesis,
                                                          hasLegacyDeployment: false, currentNetworkId: "unknown"))
    }

    func testASendFromBeforeATestnetResetDoesNotHoldBackTheRemovalOfItsAccount() throws {
        func check(_ row: NexusPendingTransaction) throws {
            try WalletPendingDeletionPolicy.validate(nexusTransactions: [row], polkamarktTransactions: [],
                                                     walletId: "test-wallet", soraAddress: "address")
        }
        for state in [NexusPendingState.signing, .submitted, .committed] {
            XCTAssertNoThrow(try check(tairaRow(genesis: Self.earlierTairaGenesis, state: state)), "\(state)")
            for genesis in [TairaClient.networkLiteral, nil, "different-testnet-genesis"] {
                XCTAssertThrowsError(try check(tairaRow(genesis: genesis, state: state)), "\(state) \(genesis ?? "none")") {
                    XCTAssertEqual($0 as? WalletPendingDeletionPreflightError, .unresolvedNexusTransaction)
                }
            }
        }
    }

    func testTairaSendQualificationDoesNotEnableProduction() throws {
        let signer = TairaTransactionSigner()
        let reader = TairaToriiConfirmationReader()
        let taira = try XCTUnwrap(NexusNetworkConfiguration.taira)
        XCTAssertTrue(signer.isQualified(for: taira))
        XCTAssertTrue(reader.isQualified(for: taira))
        XCTAssertFalse(signer.isQualified(for: .minamoto))
        XCTAssertFalse(reader.isQualified(for: .minamoto))
        let settings = InMemorySettingsManager()
        settings.nexusEnabled = true
        settings.isTairaEnabled = true
        XCTAssertTrue(settings.nexusSendsEnabled(for: .taira))
        XCTAssertFalse(settings.nexusSendsEnabled(for: .minamoto))
        settings.isTairaEnabled = false
        XCTAssertFalse(settings.nexusSendsEnabled(for: .taira))
        settings.isTairaEnabled = true
        settings.nexusEnabled = false
        XCTAssertFalse(settings.nexusSendsEnabled(for: .taira))
    }

    func testTairaCurrentLiveSubmissionReceiptAndChecksumBinding() throws {
        // Public controlled canary: 0.001 XOR, fee 0.01, applied at block 74.
        let fixture = #"""
        {"content":[{"type":"text","text":"http 200"}],"isError":false,"resultType":"complete","_meta":{"io.modelcontextprotocol/serverInfo":{"name":"iroha-torii-mcp","version":"2.0.0-rc.2.0"}},"structuredContent":{"attempts":3,"elapsed_ms":1489,"hash":"4a48384ad05a8e1669baf4cd0ed83773f006f178e486ad421bcf2abcadd658a1","status":200,"terminal_kind":"Applied","final":{"body":{"hash":"4a48384ad05a8e1669baf4cd0ed83773f006f178e486ad421bcf2abcadd658a1","resolved_from":"state","scope":"global","status":{"block_height":74,"kind":"Applied"}},"content_type":"application/json; charset=utf-8","headers":{"content-type":"application/json; charset=utf-8","vary":"Accept"},"status":200},"submit":{"body":{"payload":{"entrypoint_hash":"hash:4A48384AD05A8E1669BAF4CD0ED83773F006F178E486AD421BCF2ABCADD658A1#EC45","signed_transaction_hash":"hash:4A48384AD05A8E1669BAF4CD0ED83773F006F178E486AD421BCF2ABCADD658A1#EC45","signer":"e7012102B9A460EEDA8A8FE990F963BF58084A9D6E6DAB8C6267454A9DEE9A369BBD3D8B","submitted_at_height":73,"submitted_at_ms":1791874407875},"signature":"67A6412192176609480398C63614A09959B9FA853747FF3EC269519D3E8D6D760C339392AB80DCAA8BE58C263DFA40013DE6531EB19F08B19B37A9419F4526DD"},"content_type":"application/json; charset=utf-8","headers":{"content-type":"application/json; charset=utf-8","x-iroha-entrypoint-hash":"4a48384ad05a8e1669baf4cd0ed83773f006f178e486ad421bcf2abcadd658a1","x-iroha-route-dataspace-id":"0","x-iroha-route-lane-id":"0","x-iroha-routed-by":"local","x-iroha-signed-transaction-hash":"4a48384ad05a8e1669baf4cd0ed83773f006f178e486ad421bcf2abcadd658a1","vary":"Accept"},"status":202}}}
        """#
        let hash = "4a48384ad05a8e1669baf4cd0ed83773f006f178e486ad421bcf2abcadd658a1"
        func parse(_ json: String) throws -> NexusTairaAppliedSubmission {
            try NexusTairaTransactionSubmissionContract.appliedSubmission(
                from: JSONDecoder().decode(NexusJSONValue.self, from: Data(json.utf8)), expectedHash: hash)
        }
        XCTAssertEqual(try parse(fixture).blockHeight, 74)
        XCTAssertEqual(try parse(fixture).hash, hash)
        XCTAssertThrowsError(try parse(fixture.replacingOccurrences(of: "#EC45", with: "#EC44")))
        XCTAssertThrowsError(try parse(fixture.replacingOccurrences(of: "Applied", with: "Approved")))
        XCTAssertThrowsError(try parse(fixture.replacingOccurrences(of: "\"block_height\":74", with: "\"block_height\":0")))
    }

    func testNexusHistoryBrowsingBeyondFormerAccountLimit() throws {
        var cursor = NexusHistoryCursor()
        for pageNumber in 1...25 {
            let ids = (0..<100).map { "\(pageNumber):\($0)" }
            try cursor.accept(NexusCursorHistoryPage(items: [], sourceItemIDs: ids, nextCursor: pageNumber < 25 ? "cursor_\(pageNumber)" : nil))
        }
        XCTAssertNil(cursor.nextCursor)
        XCTAssertFalse(cursor.hasMore)
    }

    func testNexusHistoryCursorRejectsChangedSnapshotWithoutAdvancing() throws {
        var cursor = NexusHistoryCursor()
        try cursor.accept(NexusCursorHistoryPage(items: [], sourceItemIDs: ["first"], nextCursor: "next"))
        XCTAssertThrowsError(try cursor.accept(NexusCursorHistoryPage(items: [], sourceItemIDs: ["second"], nextCursor: "next")))
        XCTAssertEqual(cursor.nextCursor, "next")
        XCTAssertThrowsError(try cursor.accept(NexusCursorHistoryPage(items: [], sourceItemIDs: ["first"], nextCursor: "third")))
        XCTAssertEqual(cursor.nextCursor, "next")
        // Bounded scans can advance through empty pages.
        try cursor.accept(NexusCursorHistoryPage(items: [], sourceItemIDs: [], nextCursor: "third"))
        XCTAssertTrue(cursor.hasMore)
        try cursor.accept(NexusCursorHistoryPage(items: [], sourceItemIDs: ["second"], nextCursor: nil))
        XCTAssertFalse(cursor.hasMore)
    }

    func testNexusRecoveryHistoryRequiresCompleteExactHashProjection() throws {
        let hash = String(repeating: "a", count: 64)
        let request = try NexusTairaMCPToolContract.accountHistoryRequest(
            id: "exact-history", account: "test-account",
            assetDefinitionID: NexusAssetDefinitionIdentity.tairaXorDefinitionID,
            cursor: nil, transactionHash: hash
        )
        let filter = try XCTUnwrap(request.params.nexusTestObject?["arguments"]?.nexusTestObject?["filter"]?.nexusTestString)
        XCTAssertTrue(filter.contains("tx_hash = \"\(hash)\""))
        XCTAssertThrowsError(try NexusTairaMCPToolContract.accountHistoryRequest(
            id: "bad", account: "account", assetDefinitionID: NexusAssetDefinitionIdentity.tairaXorDefinitionID,
            cursor: nil, transactionHash: "invalid"
        ))
    }

    func testTairaCursorMovementProjectionAndLocalRoute() throws {
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let account = "testQﾌVｱVGvfﾐﾓﾕｾ9bgｿCeｻﾏﾁNwｾeﾁﾊwｿaYaｻｴﾚﾘﾖｹﾅk8ｾYﾇﾓEｲa2ﾓｴﾋﾎﾎPYﾜ9f9P5VCG"
        let receiver = "testQﾌrPSmｱxｱ2ﾒﾃｷoﾗiWｴﾚAｵ4EwBtﾎｴSｻjﾂ6ﾇG3ｷｺﾐﾅﾑb79bHUDｳfWNﾜヰﾓKﾏrSXJRLXN"
        let asset = NexusAssetDefinitionIdentity.tairaXorDefinitionID
        let hash = String(repeating: "a", count: 64)
        var row: [String: NexusJSONValue] = [
            "id": .string("\(hash):\(account):0"), "source": .string("transaction"),
            "type": .string("TRANSFER"), "timestamp_ms": .number("1775260800000"),
            "status": .string("SUCCESS"), "result_ok": .bool(true), "direction": .string("outgoing"),
            "account_id": .string(account), "counterparty_account_id": .string(receiver),
            "asset_id": .string("\(asset)#\(account)"), "asset_definition_id": .string(asset),
            "amount": .string("1.5"), "tx_hash": .string(hash),
            "block_height": .number("42"), "block_index": .number("0"), "movement_index": .number("0"),
        ]
        func projection(_ row: [String: NexusJSONValue]) -> NexusJSONValue {
            .object(["body": .object(["items": .array([.object(row)]), "next_cursor": .string("next_cursor")])])
        }
        let page = try NexusTransferHistoryParser.cursorPage(result: projection(row), configuration: configuration, account: account, assetDefinitionID: asset)
        XCTAssertEqual(page.items.count, 1)
        XCTAssertEqual(page.items.first?.amount.rawValue, "1.5")
        XCTAssertEqual(page.items.first?.transactionHash, hash)
        XCTAssertEqual(page.nextCursor, "next_cursor")
        row["amount"] = .string("1.0000000001")
        XCTAssertThrowsError(try NexusTransferHistoryParser.cursorPage(result: projection(row), configuration: configuration, account: account, assetDefinitionID: asset))
        row["amount"] = .string("1.5")
        row["account_id"] = .string(receiver)
        XCTAssertThrowsError(try NexusTransferHistoryParser.cursorPage(result: projection(row), configuration: configuration, account: account, assetDefinitionID: asset))
        row["account_id"] = .string(account)
        row["status"] = .string("FAILED")
        row["result_ok"] = .bool(false)
        XCTAssertThrowsError(try NexusTransferHistoryParser.cursorPage(result: projection(row), configuration: configuration, account: account, assetDefinitionID: asset))
        var headers = ["x-iroha-routed-by": "local", "x-iroha-route-lane-id": "0", "x-iroha-route-dataspace-id": "0"]
        XCTAssertNoThrow(try NexusToriiClient.validateFanoutHeaderValues({ headers[$0] }, allowsPublicLocalRoute: true))
        XCTAssertThrowsError(try NexusToriiClient.validateFanoutHeaderValues({ headers[$0] }))
        headers["x-iroha-fanout-routes-attempted"] = "1"
        XCTAssertThrowsError(try NexusToriiClient.validateFanoutHeaderValues({ headers[$0] }, allowsPublicLocalRoute: true))
    }

    func testTairaLiveAnonymousReads() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SORA_LIVE_TAIRA_READS"] == "1", "Opt-in public read-only integration check")
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let client = NexusToriiClient()
        let account = "testQﾌVｱVGvfﾐﾓﾕｾ9bgｿCeｻﾏﾁNwｾeﾁﾊwｿaYaｻｴﾚﾘﾖｹﾅk8ｾYﾇﾓEｲa2ﾓｴﾋﾎﾎPYﾜ9f9P5VCG"
        try await client.health(configuration: configuration)
        let definition = try await client.xorAssetDefinition(configuration: configuration)
        XCTAssertEqual(definition.id, NexusAssetDefinitionIdentity.tairaXorDefinitionID)
        let balances = try await client.accountAssets(account: account, configuration: configuration, asset: definition.id, limit: 100, offset: 0)
        XCTAssertNoThrow(try NexusBalanceValidator.xorBalance(in: balances, account: account, configuration: configuration, assetDefinitionID: definition.id))
        let history = try await client.transferHistoryPage(account: account, configuration: configuration, assetDefinitionID: definition.id, cursor: nil)
        XCTAssertLessThanOrEqual(history.items.count, 100)
    }

    func testNexusProductionAddressExistsWithoutLiveTransport() throws {
        let production = NexusNetworkConfiguration.minamoto
        XCTAssertFalse(production.isLive)
        XCTAssertFalse(NexusNetworkConfiguration.transportIsAdmitted(for: production.toriiURL))
        XCTAssertTrue(NexusNetworkConfiguration.admittedWalletNetworkIds.contains(.minamoto))
        XCTAssertTrue(try XCTUnwrap(NexusNetworkConfiguration.taira).isLive)
        let tairaReadOnly = NexusPortfolioPresentationPolicy.networkDetailAccess(
            networkId: .taira, nexusEnabled: true, tairaEnabled: true,
            tairaAdmitted: true, mutationCoordinatorAvailable: false
        )
        XCTAssertTrue(tairaReadOnly.readsAvailable)
        XCTAssertFalse(tairaReadOnly.mutationSurfaceAvailable)
        XCTAssertTrue(NexusPortfolioPresentationPolicy.networkDetailIsAvailable(
            networkId: .minamoto, nexusEnabled: true, tairaEnabled: false, tairaAdmitted: true
        ))
    }

    func testTairaMCPMetadataOnEveryRequestKind() throws {
        let requests = [
            NexusTairaMCPToolContract.initializeRequest(id: "init"),
            try NexusTairaMCPToolContract.discoveryRequest(id: "list", toolsetVersion: String(repeating: "a", count: 64), cursor: nil),
            NexusTairaMCPToolContract.healthRequest(id: "health"),
        ]
        for request in requests {
            let metadata = try XCTUnwrap(request.params.nexusTestObject?["_meta"]?.nexusTestObject)
            XCTAssertEqual(metadata["io.modelcontextprotocol/protocolVersion"], .string("2026-07-28"))
            XCTAssertEqual(metadata["io.modelcontextprotocol/clientCapabilities"], .object([:]))
        }
    }

    @MainActor
    func testAppearanceDefaultNeverMutatesRetainedUpgradePreferences() throws {
        let identifier = "sora-neon-appearance-tests-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: identifier))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(identifier)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let previousTheme = SoramitsuUI.shared.themeMode
        defer {
            defaults.removePersistentDomain(forName: identifier)
            try? FileManager.default.removeItem(at: directory)
            SoramitsuUI.shared.themeMode = previousTheme
        }
        defaults.set("retained-value", forKey: "retained-setting")
        let retained = defaults.persistentDomain(forName: identifier) ?? [:]
        AppDelegate.applyFreshInstallAppearance(defaults: defaults, identifier: identifier,
            storageDirectories: [directory], keychainIsEmpty: { XCTFail("Retained settings do not need a Keychain read"); return true })
        XCTAssertEqual(NSDictionary(dictionary: defaults.persistentDomain(forName: identifier) ?? [:]), NSDictionary(dictionary: retained))

        defaults.removePersistentDomain(forName: identifier)
        let snapshot = directory.appendingPathComponent("settings-backup.plist")
        try Data("public-fixture".utf8).write(to: snapshot)
        AppDelegate.applyFreshInstallAppearance(defaults: defaults, identifier: identifier,
            storageDirectories: [directory], keychainIsEmpty: { XCTFail("Retained files do not need a Keychain read"); return true })
        XCTAssertTrue((defaults.persistentDomain(forName: identifier) ?? [:]).isEmpty)
        try FileManager.default.removeItem(at: snapshot)

        AppDelegate.applyFreshInstallAppearance(defaults: defaults, identifier: identifier,
            storageDirectories: [directory], keychainIsEmpty: { false })
        XCTAssertTrue((defaults.persistentDomain(forName: identifier) ?? [:]).isEmpty,
            "Retained or unreadable Keychain data must not create a preference marker")
        AppDelegate.applyFreshInstallAppearance(defaults: defaults, identifier: identifier,
            storageDirectories: [directory], keychainIsEmpty: { true })
        XCTAssertTrue(defaults.bool(forKey: "sora.neon.appearance-default-reviewed"))
        XCTAssertEqual(SoramitsuUI.shared.themeMode, .manual(.dark))
    }

    @MainActor
    func testNeonPINKeysDeleteAndClearPreserveFourAndSixDigitInput() throws {
        for count in [4, 6] {
            let controller = PincodeViewController()
            let presenter = NeonPINVisualPresenter(view: controller, count: count)
            controller.presenter = presenter
            controller.loadViewIfNeeded()
            for digit in [1, 2, 0] { controller.numpadView.buttons[digit].sendActions(for: .touchUpInside) }
            XCTAssertEqual(presenter.input, "120")
            controller.numpadView.backspaceButton.sendActions(for: .touchUpInside)
            XCTAssertEqual(presenter.input, "12")
            controller.numpadViewDidClearInput(controller.numpadView)
            XCTAssertEqual(presenter.input, "")
            let dots = try XCTUnwrap(descendants(controller.view).first { $0.accessibilityIdentifier == "InputFieldAccessibilityId" })
            XCTAssertEqual(dots.accessibilityValue, R.string.localizable.neonPinCount(0, count, preferredLanguages: .currentLocale))
            for key in controller.numpadView.buttons {
                XCTAssertEqual(key.accessibilityLabel, String(key.tag))
                XCTAssertTrue(key.accessibilityTraits.contains(.button))
            }
        }
    }

    @MainActor
    func testBackupRequiresRevealAndClearsRenderedWordsOnBackground() throws {
        let controller = AccountCreateViewController()
        controller.localizationManager = LocalizationManager.shared
        controller.mode = .view
        controller.presenter = NeonBackupVisualPresenter()
        controller.loadViewIfNeeded()
        controller.set(mnemonic: ["public", "synthetic", "preview", "words"])
        controller.set(backupDerivationPath: "//public-preview")
        let reveal = try XCTUnwrap(descendants(controller.view).first { $0.accessibilityIdentifier == "wallet-backup-reveal" } as? UIButton)
        func renderedWords() -> [String] {
            descendants(controller.view).compactMap { ($0 as? UILabel)?.text }.filter { ["public", "synthetic", "preview", "words"].contains($0) }
        }
        XCTAssertTrue(renderedWords().isEmpty)
        reveal.sendActions(for: .touchUpInside)
        XCTAssertEqual(Set(renderedWords()), Set(["public", "synthetic", "preview", "words"]))
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertTrue(renderedWords().isEmpty)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(renderedWords().isEmpty, "returning never re-reveals a phrase")
        reveal.sendActions(for: .touchUpInside)
        XCTAssertEqual(renderedWords().count, 4, "the grid supports repeated hide/reveal")
        NotificationCenter.default.post(name: UIScreen.capturedDidChangeNotification, object: nil)
        XCTAssertTrue(renderedWords().isEmpty)
    }

    @MainActor
    func testMnemonicGridRemovesOldWordsWhenColumnsAndCountShrink() {
        let grid = MnemonicDisplayView(frame: .zero)
        grid.bind(words: ["old1", "old2", "old3", "old4"], columnsCount: 2)
        grid.bind(words: ["new1", "new2"], columnsCount: 1)
        let text = descendants(grid).compactMap { ($0 as? UILabel)?.text }
        XCTAssertTrue(text.contains("new1")); XCTAssertTrue(text.contains("new2"))
        XCTAssertFalse(text.contains { $0.hasPrefix("old") })
        grid.bind(words: [], columnsCount: 2)
        XCTAssertTrue(descendants(grid).compactMap { ($0 as? UILabel)?.text }.isEmpty)
    }

    @MainActor
    func testRecoveryPhraseAlsoRequiresASeparateRevealAfterThePIN() throws {
        let controller = WalletRecoveryPhraseViewController(entries: [
            .init(address: "public-preview", name: "Preview", words: ["public", "synthetic"], derivationPath: nil)
        ])
        controller.loadViewIfNeeded()
        let words = try XCTUnwrap(descendants(controller.view).first { $0.accessibilityIdentifier == "wallet-recovery-phrase-words" } as? UILabel)
        let reveal = try XCTUnwrap(descendants(controller.view).first { $0.accessibilityIdentifier == "wallet-recovery-phrase-reveal" } as? UIButton)
        XCTAssertNil(words.text)
        reveal.sendActions(for: .touchUpInside)
        XCTAssertTrue(words.text?.contains("synthetic") == true)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertNil(words.text)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertNil(words.text)
    }

    @MainActor
    func testRawSeedExportRequiresRevealAndHidesAgainAfterCapture() throws {
        let controller = AccountExportRawSeedViewController()
        controller.presenter = NeonRawSeedVisualPresenter()
        controller.loadViewIfNeeded()
        controller.set(rawSeed: "0xPUBLIC_SYNTHETIC_PREVIEW", derivationPath: "//public")
        let value = try XCTUnwrap(descendants(controller.view).first { $0.accessibilityIdentifier == "wallet-raw-seed-value" } as? UILabel)
        let reveal = try XCTUnwrap(descendants(controller.view).first { $0.accessibilityIdentifier == "wallet-raw-seed-reveal" } as? UIButton)
        XCTAssertNil(value.text)
        reveal.sendActions(for: .touchUpInside)
        XCTAssertEqual(value.text, "0xPUBLIC_SYNTHETIC_PREVIEW")
        NotificationCenter.default.post(name: UIScreen.capturedDidChangeNotification, object: nil)
        XCTAssertNil(value.text)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertNil(value.text)
    }

    @MainActor
    func testImportShieldCoversBackgroundWithoutDiscardingTypedMaterial() throws {
        let controller = UIViewController()
        controller.loadViewIfNeeded()
        let field = UITextField()
        field.text = "public-synthetic-import"
        controller.view.addSubview(field)
        let shield = WalletSensitiveScreenShield(controller: controller)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        let cover = try XCTUnwrap(controller.view.subviews.last)
        XCTAssertEqual(cover.accessibilityIdentifier, "wallet-secret-capture-shield")
        XCTAssertEqual(cover.backgroundColor?.cgColor.alpha, 1)
        XCTAssertEqual(field.text, "public-synthetic-import")
        shield.refresh()
        XCTAssertNil(controller.view.subviews.first { $0.accessibilityIdentifier == "wallet-secret-capture-shield" })
        XCTAssertEqual(field.text, "public-synthetic-import")
    }

    @MainActor
    func testClassicBodyTextIsDrawnInTheSystemFont() throws {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textM
        label.sora.text = "Body font"
        let renderedFont = try XCTUnwrap(label.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(renderedFont.familyName, UIFont.systemFont(ofSize: 16).familyName)
        XCTAssertEqual(renderedFont.pointSize, 16)
    }

    /// Store media uses production controllers; only their presentation data is synthetic.
    /// This opt-in path never imports keys, reads a selected wallet, or submits a transaction.
    @MainActor
    func testRecipientEditingClearsOnlyPreviousValueValidationAndClearRestoresSearch() {
        let model = StoreContactsPresentation()
        let controller = InputAssetAmountViewController(viewModel: StoreAmountPresentation(recipientSearch: model))
        controller.loadViewIfNeeded()
        let card = controller.recipientCard, field = card.textField
        XCTAssertEqual(field.placeholder, R.string.localizable.selectAccountAddress1(preferredLanguages: .currentLocale))
        XCTAssertEqual(field.autocapitalizationType, .none)
        XCTAssertEqual(field.autocorrectionType, .no)
        XCTAssertEqual(field.spellCheckingType, .no)
        controller.show(error: "Synthetic same-account error")
        XCTAssertEqual(card.errorText, "Synthetic same-account error")
        field.sendActions(for: .editingDidBegin)
        XCTAssertNotNil(card.errorText, "Focus alone must retain a validation result")
        field.text = "abc"
        field.sendActions(for: .editingChanged)
        XCTAssertEqual(model.searches, ["abc"])
        XCTAssertNil(card.errorText)
        controller.show(error: "Synthetic invalid-address error")
        card.fieldAction.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.searches, ["abc", ""])
        XCTAssertEqual(field.text, "")
        XCTAssertNil(card.errorText)
        card.fieldAction.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.qrRequests, 1)
    }

    @MainActor
    func testSendRecipientFieldSurvivesAnEmptyAddressAndShowsAPublicRecipient() throws {
        let controller = InputAssetAmountViewController(viewModel: StoreAmountPresentation())
        controller.loadViewIfNeeded()
        let card = controller.recipientCard
        controller.updateRecipientView(with: "")
        XCTAssertTrue(card.selectedRow.isHidden)
        let address = try SS58AddressFactory().address(fromAccountId: Data(repeating: 0x42, count: 32), type: SNAddressType(chain: .sora))
        controller.updateRecipientView(with: address)
        XCTAssertFalse(card.selectedRow.isHidden)
        XCTAssertEqual(card.chosenView.titleLabel.text, SendAddress.short(address))
        XCTAssertEqual(card.chosenView.accessibilityLabel, address)
        XCTAssertNotNil(card.chosenView.avatarView.image)
        controller.updateRecipientView(with: "")
        XCTAssertTrue(card.selectedRow.isHidden)
    }

    /// The button is the form's one action: what is missing is done by tapping it, and what cannot be done
    /// here cannot be tapped.
    @MainActor
    func testSendStepButtonSaysWhatIsMissingAndActsOnlyOnWhatCanBeDone() {
        let model = StoreAmountPresentation()
        let controller = InputAssetAmountViewController(viewModel: model)
        controller.loadViewIfNeeded()
        for (step, title, acts) in [
            (SendStep.needsRecipient, R.string.localizable.selectRecipient(preferredLanguages: .currentLocale), true),
            (.needsAmount, R.string.localizable.commonEnterAmount(preferredLanguages: .currentLocale), true),
            (.checking, WalletUX.text("Checking…"), false), (.notEnough("VAL"), WalletUX.format("Not enough %@", "VAL"), false),
            (.balanceUnavailable, WalletUX.balanceUnavailableText, false),
            (.blocked, R.string.localizable.commonRetry(preferredLanguages: .currentLocale), true),
            (.ready, R.string.localizable.review(preferredLanguages: .currentLocale), true),
            (.reviewing, R.string.localizable.review(preferredLanguages: .currentLocale), false)
        ] {
            controller.show(step: step)
            let button = controller.stepButton.button
            XCTAssertEqual(button.accessibilityLabel, title)
            XCTAssertEqual(button.isUserInteractionEnabled, acts, title)
            XCTAssertEqual(controller.stepButton.spinner.isAnimating, step.isBusy)
        }
        XCTAssertFalse(controller.recipientCard.isUserInteractionEnabled, "Nothing changes under a review that is being prepared")
        XCTAssertFalse(controller.assetView.isUserInteractionEnabled)
        controller.show(step: .ready)
        XCTAssertTrue(controller.recipientCard.isUserInteractionEnabled)
        controller.stepButton.onTap?(.ready)
        XCTAssertEqual(model.reviews, 1)
        controller.stepButton.onTap?(.blocked)
        XCTAssertEqual(model.retries, 1)
        controller.stepButton.onTap?(.notEnough("VAL"))
        XCTAssertEqual(model.reviews, 1)
    }

    @MainActor
    func testLaunchScreenIsThePageTheMarkComesDownOnto() throws {
        let launch = try XCTUnwrap(Bundle.main.loadNibNamed("LaunchScreen", owner: nil)?.compactMap { $0 as? UIView }.first)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let color = try XCTUnwrap(launch.backgroundColor).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            // The launch page is the light page the rings spread on (#ECE9E3) in either appearance, the
            // same as the splash behind it and as Android's launch window.
            XCTAssertEqual(red, 0xEC / 255, accuracy: 0.004)
            XCTAssertEqual(green, 0xE9 / 255, accuracy: 0.004)
            XCTAssertEqual(blue, 0xE3 / 255, accuracy: 0.004)
        }
        let splash = SplashViewController()
        splash.loadViewIfNeeded()
        XCTAssertEqual(splash.view.backgroundColor, Lit.page)
        XCTAssertEqual(SplashViewController.page, Lit.page)
        XCTAssertEqual(splash.preferredStatusBarStyle, .darkContent, "dark clock and battery on the light page")
    }

    @MainActor
    func testRestoredWalletReadyBeforeAppearanceShowsTheLandedMarkAndRoutesOnce() throws {
        let previousEffects = FxPolicy.reduceEffects
        FxPolicy.reduceEffects = false
        defer { FxPolicy.reduceEffects = previousEffects }
        let controller = SplashViewController()
        var routes = 0
        controller.finishStartup(hasSelectedAccount: true) { routes += 1 }
        controller.finishStartup(hasSelectedAccount: false) { XCTFail("Duplicate readiness") }
        XCTAssertNil(controller.flight)
        XCTAssertEqual(routes, 0)

        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        let still = try XCTUnwrap(controller.flight as? SacredRingsView)
        XCTAssertEqual(still.phase, .arrived)
        XCTAssertEqual(routes, 1)
        controller.showStorageSpaceRetry { XCTFail("Late prompt") }
        controller.finishStartup(hasSelectedAccount: true) { XCTFail("Already routed") }
        XCTAssertEqual(still.phase, .arrived)
    }

    @MainActor
    func testRestoredWalletEndsTheRunningIntroAsSoonAsSetupCompletes() throws {
        try XCTSkipIf(FxPolicy.current.reduceMotion, "The system has disabled the intro")
        let previousEffects = FxPolicy.reduceEffects
        let previousScene = SacredTenmonView.isEnabled
        FxPolicy.reduceEffects = false
        SacredTenmonView.isEnabled = false
        defer {
            FxPolicy.reduceEffects = previousEffects
            SacredTenmonView.isEnabled = previousScene
        }
        let controller = SplashViewController()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        let rings = try XCTUnwrap(controller.flight as? SacredRingsView)
        XCTAssertEqual(rings.phase, .intro)
        var routes = 0
        controller.finishStartup(hasSelectedAccount: true) {
            XCTAssertEqual(rings.phase, .arrived)
            routes += 1
            controller.finishStartup(hasSelectedAccount: true) { XCTFail("Reentrant readiness") }
        }
        XCTAssertEqual(routes, 1)
        XCTAssertNil(rings.layer.sublayers?.first { !($0.animationKeys() ?? []).isEmpty })
    }

    @MainActor
    func testRestoredWalletWaitingOnTheRingsSkipsTheOutro() async throws {
        try XCTSkipIf(FxPolicy.current.reduceMotion, "The system has disabled the intro")
        let previousEffects = FxPolicy.reduceEffects
        let previousScene = SacredTenmonView.isEnabled
        FxPolicy.reduceEffects = false
        SacredTenmonView.isEnabled = false
        defer {
            FxPolicy.reduceEffects = previousEffects
            SacredTenmonView.isEnabled = previousScene
        }
        let controller = SplashViewController()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        let rings = try XCTUnwrap(controller.flight as? SacredRingsView)
        try await waitForWalletOpening { rings.phase == .holding }
        XCTAssertEqual(rings.phase, .holding)
        var routes = 0
        controller.finishStartup(hasSelectedAccount: true) { routes += 1 }
        XCTAssertEqual(routes, 1)
        XCTAssertEqual(rings.phase, .arrived)
    }

    @MainActor
    func testRestoredWalletRequiresFreshReadinessAfterStorageRetry() throws {
        let controller = SplashViewController()
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        var retries = 0
        controller.showStorageSpaceRetry { retries += 1 }
        controller.finishStartup(hasSelectedAccount: true) { XCTFail("The prompt still blocks routing") }
        let retry = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "wallet-upgrade-storage-retry"
        })
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)
        var routes = 0
        controller.finishStartup(hasSelectedAccount: true) { routes += 1 }
        XCTAssertEqual(routes, 1)
        XCTAssertFalse(retry.isDescendant(of: controller.view))
    }

    @MainActor
    func testFastStartupStillSpreadsTheRingsBeforeLeaving() async throws {
        let previousTheme = SoramitsuUI.shared.themeMode
        let previousEffects = FxPolicy.reduceEffects
        let previousScene = SacredTenmonView.isEnabled
        defer {
            SoramitsuUI.shared.themeMode = previousTheme
            FxPolicy.reduceEffects = previousEffects
            SacredTenmonView.isEnabled = previousScene
        }
        SoramitsuUI.shared.themeMode = .manual(.dark)
        FxPolicy.reduceEffects = false
        // The plain scene has the same phases and times as the traced one and needs no shader.
        SacredTenmonView.isEnabled = false
        let controller = SplashViewController()
        let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
        let finished = expectation(description: "The scene finishes after fast startup")
        var completions = 0
        let start = CACurrentMediaTime()
        // Startup may be ready even before UIKit displays its root controller.
        controller.finishStartup(hasSelectedAccount: false) { completions += 1; finished.fulfill() }
        XCTAssertEqual(completions, 0)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 200_000_000)
        let rings = try XCTUnwrap(controller.flight as? SacredRingsView)
        XCTAssertEqual(rings.phase, .intro, "Fast readiness must not skip the rings")
        XCTAssertEqual(completions, 0)
        XCTAssertEqual(controller.view.backgroundColor, Lit.page,
                       "The splash is the light launch page whatever theme was stored")
        XCTAssertEqual(rings.backgroundColor, Lit.page)
        await fulfillment(of: [finished], timeout: 6)
        XCTAssertGreaterThan(CACurrentMediaTime() - start,
                             SacredTenmonScene.introDuration + SacredTenmonScene.outroDuration - 0.1)
        XCTAssertEqual(rings.phase, .arrived)
        XCTAssertEqual(completions, 1)
        controller.finishStartup(hasSelectedAccount: false) { XCTFail("Duplicate readiness must not navigate twice") }
    }

    @MainActor
    func testATracedSceneThatDrawsNothingGivesWayToThePlainOne() async throws {
        try XCTSkipUnless(SacredTenmonPipeline.shared.isAvailable, "no GPU on this machine")
        let previousEffects = FxPolicy.reduceEffects
        let previousScene = SacredTenmonView.isEnabled
        let previousCheck = SplashViewController.tracedSceneIsDrawing
        let previousWait = SplashViewController.sceneWait
        FxPolicy.reduceEffects = false
        SacredTenmonView.isEnabled = true
        defer {
            FxPolicy.reduceEffects = previousEffects
            SacredTenmonView.isEnabled = previousScene
            SplashViewController.tracedSceneIsDrawing = previousCheck
            SplashViewController.sceneWait = previousWait
        }
        try XCTSkipUnless(SacredTenmonView.canFly, "this simulator's settings do not draw the traced scene")
        // The shader is built before the splash asks, so the traced scene is the one chosen.
        let built = expectation(description: "the launch scene's shader builds")
        SacredTenmonPipeline.shared.whenReady(within: 90) { _ in built.fulfill() }
        await fulfillment(of: [built], timeout: 100)
        try XCTSkipUnless(SacredTenmonPipeline.shared.isReady, "the shader did not build here")
        SplashViewController.sceneWait = 5
        SplashViewController.tracedSceneIsDrawing = { _ in false }

        let controller = SplashViewController()
        let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(controller.flight is SacredTenmonView, "the traced scene starts")
        try await Task.sleep(nanoseconds: UInt64((SacredTenmonScene.introDuration + 0.4) * 1_000_000_000))
        let plain = try XCTUnwrap(controller.flight as? SacredRingsView, "the plain scene took its place")
        XCTAssertEqual(plain.phase, .holding, "with the rings already spread")
        XCTAssertEqual(plain.frame, controller.view.bounds)
        XCTAssertEqual(descendants(controller.view).filter { $0 is SacredTenmonView }.count, 0)
        let finished = expectation(description: "the plain scene carries the mark on")
        controller.finishStartup(hasSelectedAccount: false) { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(plain.phase, .arrived)
    }

    /// A GPU that drew the rings and fails while they wait: before the mark flies off the splash asks
    /// again, and the plain scene carries it on.
    @MainActor
    func testATracedSceneThatStopsDrawingWhileItWaitsGivesWayBeforeTheMarkFliesOff() async throws {
        try XCTSkipUnless(SacredTenmonPipeline.shared.isAvailable, "no GPU on this machine")
        let previousEffects = FxPolicy.reduceEffects
        let previousScene = SacredTenmonView.isEnabled
        let previousCheck = SplashViewController.tracedSceneIsDrawing
        let previousWait = SplashViewController.sceneWait
        FxPolicy.reduceEffects = false
        SacredTenmonView.isEnabled = true
        defer {
            FxPolicy.reduceEffects = previousEffects
            SacredTenmonView.isEnabled = previousScene
            SplashViewController.tracedSceneIsDrawing = previousCheck
            SplashViewController.sceneWait = previousWait
        }
        try XCTSkipUnless(SacredTenmonView.canFly, "this simulator's settings do not draw the traced scene")
        let built = expectation(description: "the launch scene's shader builds")
        SacredTenmonPipeline.shared.whenReady(within: 90) { _ in built.fulfill() }
        await fulfillment(of: [built], timeout: 100)
        try XCTSkipUnless(SacredTenmonPipeline.shared.isReady, "the shader did not build here")
        SplashViewController.sceneWait = 5
        SplashViewController.tracedSceneIsDrawing = { _ in true }

        let controller = SplashViewController()
        let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: UInt64((SacredTenmonScene.introDuration + 0.7) * 1_000_000_000))
        let traced = try XCTUnwrap(controller.flight as? SacredTenmonView, "the traced scene waits with the rings spread")
        XCTAssertEqual(traced.phase, .holding)
        // From here on the GPU fails every frame.
        SplashViewController.tracedSceneIsDrawing = { _ in false }
        let finished = expectation(description: "the plain scene carries the mark on")
        controller.finishStartup(hasSelectedAccount: false) { finished.fulfill() }
        let plain = try XCTUnwrap(controller.flight as? SacredRingsView, "the plain scene took its place at once")
        XCTAssertEqual(plain.phase, .outro, "and the mark flies off from it")
        XCTAssertEqual(descendants(controller.view).filter { $0 is SacredTenmonView }.count, 0)
        await fulfillment(of: [finished], timeout: 3)
        XCTAssertEqual(plain.phase, .arrived)
    }

    /// The next screen has the first tap while the scene that landed fades over it: a PIN digit or an
    /// onboarding button pressed during the fade is not swallowed. With motion and with Reduce Motion,
    /// over a light and over a dark first screen.
    @MainActor
    func testTheFirstTapReachesTheNextScreenWhileTheSceneFadesOverIt() async throws {
        final class Seen {
            var landed: SacredRingsView?
            var fading = false
            var hit: UIView?
        }
        final class FirstScreen: UIViewController {
            let key = UIButton(type: .system)
            var presses = 0
            override func viewDidLoad() {
                super.viewDidLoad()
                view.backgroundColor = .systemBackground
                key.frame = view.bounds
                key.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                key.addAction(UIAction { [weak self] _ in self?.presses += 1 }, for: .touchUpInside)
                view.addSubview(key)
            }
        }
        let previousEffects = FxPolicy.reduceEffects
        let previousScene = SacredTenmonView.isEnabled
        defer {
            FxPolicy.reduceEffects = previousEffects
            SacredTenmonView.isEnabled = previousScene
        }
        // The plain scene hands over the same way as the traced one and needs no shader.
        SacredTenmonView.isEnabled = false
        for reduced in [false, true] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let context = "\(reduced ? "Reduce Motion" : "motion"), \(style == .dark ? "dark" : "light")"
                FxPolicy.reduceEffects = reduced
                let controller = SplashViewController()
                let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
                window.overrideUserInterfaceStyle = style
                window.rootViewController = controller
                window.makeKeyAndVisible()
                defer { window.isHidden = true }
                let next = FirstScreen()
                let finished = expectation(description: "startup hands over, \(context)")
                let point = CGPoint(x: window.bounds.midX, y: window.bounds.midY)
                let seen = Seen()
                try await Task.sleep(nanoseconds: 200_000_000)
                controller.finishStartup(hasSelectedAccount: false) {
                    window.rootViewController = next
                    // Right after the hand-over, on the main thread's next turn: the first tap.
                    DispatchQueue.main.async {
                        window.layoutIfNeeded()
                        seen.landed = window.subviews.compactMap { $0 as? SacredRingsView }.first
                        seen.fading = seen.landed?.layer.animation(forKey: "opacity") != nil
                        seen.hit = window.hitTest(point, with: nil)
                        (seen.hit as? UIControl)?.sendActions(for: .touchUpInside)
                        finished.fulfill()
                    }
                }
                await fulfillment(of: [finished], timeout: 6)
                // What the scene ended on was still over the new screen, fading.
                let scene = try XCTUnwrap(seen.landed, context)
                XCTAssertEqual(scene.phase, .arrived, context)
                XCTAssertFalse(scene.isUserInteractionEnabled, context)
                XCTAssertEqual(scene.backgroundColor, Lit.page, "the light launch page fades, whatever is under it, \(context)")
                XCTAssertTrue(seen.fading, context)
                // The tap went through it to the key under it.
                let hit = seen.hit
                XCTAssertTrue(hit === next.key, "\(hit.map { String(describing: type(of: $0)) } ?? "nothing") took the first tap, \(context)")
                XCTAssertEqual(next.presses, 1, context)
                // And it is gone when the fade ends.
                try await Task.sleep(nanoseconds: UInt64((SacredGeometry.beat(2) + 0.7) * 1_000_000_000))
                XCTAssertNil(window.subviews.first { $0 is SacredRingsView }, context)
                XCTAssertTrue(window.hitTest(point, with: nil) === next.key, context)
            }
        }
    }

    @MainActor
    func testSlowStartupWaitsOnTheRingsUntilReady() async throws {
        let previousEffects = FxPolicy.reduceEffects
        let previousScene = SacredTenmonView.isEnabled
        FxPolicy.reduceEffects = false
        SacredTenmonView.isEnabled = false
        defer {
            FxPolicy.reduceEffects = previousEffects
            SacredTenmonView.isEnabled = previousScene
        }
        let controller = SplashViewController()
        let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        let rings = try XCTUnwrap(controller.flight as? SacredRingsView)
        XCTAssertEqual(rings.phase, .holding, "It waits with the rings spread")
        let finished = expectation(description: "Ready startup sends the mark on")
        let start = CACurrentMediaTime()
        controller.finishStartup(hasSelectedAccount: false) { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 2)
        XCTAssertLessThan(CACurrentMediaTime() - start, 1.5, "Slow startup must not replay the rings")
        XCTAssertEqual(rings.phase, .arrived)
    }

    @MainActor
    func testStoragePromptCancelsReadinessQueuedDuringSplash() async throws {
        let previousEffects = FxPolicy.reduceEffects
        FxPolicy.reduceEffects = false
        defer { FxPolicy.reduceEffects = previousEffects }
        let controller = SplashViewController()
        let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.finishStartup(hasSelectedAccount: false) { XCTFail("Old readiness must not bypass the storage prompt") }
        try await Task.sleep(nanoseconds: 200_000_000)
        var retries = 0
        controller.showStorageSpaceRetry { retries += 1 }
        try await Task.sleep(nanoseconds: 100_000_000)
        let retry = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "wallet-upgrade-storage-retry"
        })
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)
        let finished = expectation(description: "Only fresh readiness leaves the storage retry")
        controller.finishStartup(hasSelectedAccount: false) { finished.fulfill() }
        await fulfillment(of: [finished], timeout: 2)
    }

    @MainActor
    func testReducedEffectsSplashAndStorageRetryKeepStartupGated() async throws {
        let previousEffects = FxPolicy.reduceEffects
        FxPolicy.reduceEffects = true
        defer { FxPolicy.reduceEffects = previousEffects }
        let controller = SplashViewController()
        let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await waitForWalletOpening { controller.flight != nil }
        // Nothing moves: the mark stands where the scene would have set it down.
        let still = try XCTUnwrap(controller.flight as? SacredRingsView)
        XCTAssertEqual(still.phase, .arrived)
        XCTAssertNil(still.layer.sublayers?.first { !($0.animationKeys() ?? []).isEmpty })
        var retries = 0
        controller.showStorageSpaceRetry { retries += 1 }
        let retry = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }.first {
            $0.accessibilityIdentifier == "wallet-upgrade-storage-retry"
        })
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)
        var completions = 0
        controller.finishStartup(hasSelectedAccount: false) { completions += 1 }
        XCTAssertEqual(completions, 1)
        XCTAssertNil(still.layer.sublayers?.first { !($0.animationKeys() ?? []).isEmpty })
    }

    @MainActor
    func testLoadingShimmerIsTheSameInEveryStoredThemeWithoutFlashingLoadedContent() async throws {
        let previous = SoramitsuUI.shared.themeMode
        defer { SoramitsuUI.shared.themeMode = previous }
        let owner = SoramitsuLabel()
        owner.frame = CGRect(x: 0, y: 0, width: 220, height: 44)
        owner.sora.text = "Loaded public content"
        let placeholder = owner.sora.loadingPlaceholder
        placeholder.type = .shimmer
        var firstColors: [CGColor] = []
        for theme in [SoramitsuThemeType.dark, .light, .dark] {
            SoramitsuUI.shared.themeMode = .manual(theme)
            try await Task.sleep(nanoseconds: 50_000_000)
            owner.layoutIfNeeded()
            let shimmer = placeholder.shimmerview
            XCTAssertTrue(shimmer.superview === owner)
            let gradient = try XCTUnwrap(shimmer.layer.sublayers?.compactMap { $0 as? CAGradientLayer }.first)
            let colors = try XCTUnwrap(gradient.colors as? [CGColor])
            XCTAssertEqual(colors.count, 3)
            // The classic design is light only: a stored theme changes nothing.
            if firstColors.isEmpty { firstColors = colors }
            else { XCTAssertEqual(colors, firstColors, "\(theme)") }
        }
        placeholder.type = .none
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(placeholder.shimmerview.superview)
        XCTAssertEqual(owner.text, "Loaded public content")
        XCTAssertTrue(owner.layer.animationKeys()?.isEmpty ?? true)
        for _ in 0..<3 { placeholder.type = .none }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(placeholder.shimmerview.superview)
        XCTAssertTrue(owner.layer.animationKeys()?.isEmpty ?? true, "Repeated completed loads must not cross-dissolve the owner")
    }

    @MainActor
    func testAmountAccessoryKeepsContrastAndReplacesButtons() async throws {
        let previous = SoramitsuUI.shared.themeMode
        defer { SoramitsuUI.shared.themeMode = previous }
        func luminance(_ color: UIColor) -> CGFloat {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
            func channel(_ value: CGFloat) -> CGFloat { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
        }
        let accessory = InputAccessoryView(frame: CGRect(x: 0, y: 0, width: 393, height: 48))
        let delegate = StoreAccessoryDelegate()
        accessory.delegate = delegate
        for theme in [SoramitsuThemeType.dark, .light] {
            SoramitsuUI.shared.themeMode = .manual(theme)
            accessory.variants = [25, 50, 75, 100].map { InputAccessoryVariant(displayValue: "\($0)%", value: Decimal($0) / 100) }
            try await Task.sleep(nanoseconds: 100_000_000)
            accessory.layoutIfNeeded()
            let buttons = accessory.stackView.arrangedSubviews.compactMap { $0 as? SoramitsuButton }
            XCTAssertEqual(buttons.count, 4)
            XCTAssertEqual(accessory.stackView.arrangedSubviews.count, 7)
            // The bar is glass: read it with nothing but black behind it, and without the help of its blur.
            var white: CGFloat = 0, thickness: CGFloat = 0
            XCTAssertTrue(try XCTUnwrap(accessory.backgroundColor).getWhite(&white, alpha: &thickness))
            let background = luminance(UIColor(white: white * thickness, alpha: 1))
            for button in buttons {
                let label = try XCTUnwrap(descendants(button).compactMap { $0 as? UILabel }.first { !($0.text ?? "").isEmpty })
                let color = (label.attributedText?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor) ?? label.textColor!
                let foreground = luminance(color)
                XCTAssertGreaterThanOrEqual((max(foreground, background) + 0.05) / (min(foreground, background) + 0.05), 4.5)
            }
            accessory.variants = [InputAccessoryVariant(displayValue: "10%", value: 0.1), InputAccessoryVariant(displayValue: "100%", value: 1)]
            let replacement = accessory.stackView.arrangedSubviews.compactMap { $0 as? SoramitsuButton }
            XCTAssertEqual(replacement.count, 2)
            XCTAssertEqual(accessory.stackView.arrangedSubviews.count, 3)
            replacement.last?.sendActions(for: .touchUpInside)
            XCTAssertEqual(delegate.values.last, 1)
        }
        XCTAssertEqual(delegate.values.count, 2)
    }

    @MainActor
    func testSwapWordmarkStaysTheClassicOneWhateverThemeIsStored() async throws {
        let previous = SoramitsuUI.shared.themeMode
        defer { SoramitsuUI.shared.themeMode = previous }
        SoramitsuUI.shared.themeMode = .manual(.light)
        let model = StoreSwapPresentation()
        let controller = PolkaswapViewController(viewModel: model)
        model.view = controller
        controller.loadViewIfNeeded()
        // The red flower beside the name, never the brand asset's pink flower, in either appearance.
        let title = try XCTUnwrap(controller.navigationItem.titleView as? PolkaswapTitleView)
        XCTAssertEqual(title.accessibilityLabel, "Polkaswap")
        let flower = try XCTUnwrap(title.arrangedSubviews.compactMap { $0 as? UIImageView }.first?.image?.pngData())
        XCTAssertEqual(flower, PortfolioGlyphs.flowerImage(size: 20).pngData())
        SoramitsuUI.shared.themeMode = .manual(.dark)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(controller.navigationItem.titleView is PolkaswapTitleView, "An open swap screen keeps its title across appearance changes")
        SoramitsuUI.shared.themeMode = .manual(.light)
    }

    @MainActor
    func testAssetDetailsNavigationContainerOffersWorkingClose() async throws {
        let previousWindow = UIApplication.shared.keyWindow
        defer { previousWindow?.makeKeyAndVisible() }
        let presenter = UIViewController()
        let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
        window.rootViewController = presenter; window.makeKeyAndVisible()
        let details = AssetDetailsViewController(viewModel: StoreAssetDetailsPresentation())
        let navigation = SoraNavigationController(rootViewController: details)
        let container = BlurViewController()
        container.add(navigation)
        await withCheckedContinuation { continuation in
            presenter.present(container, animated: false) { continuation.resume() }
        }
        let item = try XCTUnwrap(details.navigationItem.rightBarButtonItem)
        XCTAssertEqual(item.accessibilityLabel, R.string.localizable.commonClose(preferredLanguages: nil))
        XCTAssertFalse(navigation.navigationBar.isHidden)
        XCTAssertTrue(UIApplication.shared.sendAction(try XCTUnwrap(item.action), to: item.target, from: item, for: nil))
        for _ in 0..<60 {
            if presenter.presentedViewController == nil { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertNil(presenter.presentedViewController)
        window.isHidden = true; window.rootViewController = nil
    }

    @MainActor
    func testLongAssetBalanceKeepsTokenNameReadable() async throws {
        let previousTheme = SoramitsuUI.shared.themeMode
        let previousWindow = UIApplication.shared.keyWindow
        defer { SoramitsuUI.shared.themeMode = previousTheme; previousWindow?.makeKeyAndVisible() }
        SoramitsuUI.shared.themeMode = .manual(.light)
        let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AssetLayoutDiagnostics", isDirectory: true)
        if ProcessInfo.processInfo.environment["SORA_CAPTURE_APP_STORE"] == "1" {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        }
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            for width in [CGFloat(320), 393, 428] {
                let row = MainScreenAssetView()
                row.titleLabel.sora.text = "SORA Validator Token with a long name"
                row.subtitleLabel.sora.text = "VAL"
                row.amountUpLabel.sora.text = "123,456,789,012,345.678901234567890123"
                row.amountDownLabel.sora.text = "$123,456,789,012,345.67"
                if let icon = R.image.wallet.emptyToken() { row.assetImageView.sora.picture = .logo(image: icon) }
                row.assetImageView.sora.loadingPlaceholder.type = .none
                for label in [row.titleLabel, row.subtitleLabel, row.amountUpLabel, row.amountDownLabel] { label.sora.loadingPlaceholder.type = .none }
                let controller = UIViewController()
                controller.view.backgroundColor = WalletUX.page
                controller.view.addSubview(row)
                NSLayoutConstraint.activate([
                    row.widthAnchor.constraint(equalToConstant: width),
                    row.centerXAnchor.constraint(equalTo: controller.view.centerXAnchor),
                    row.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor, constant: 24)
                ])
                let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
                let host = UIViewController()
                host.addChild(controller)
                host.view.addSubview(controller.view)
                controller.view.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    controller.view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
                    controller.view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
                    controller.view.topAnchor.constraint(equalTo: host.view.topAnchor),
                    controller.view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor)
                ])
                controller.didMove(toParent: host)
                host.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: controller)
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.view.layoutIfNeeded(); controller.view.layoutIfNeeded(); row.layoutIfNeeded(); controller.view.layoutIfNeeded()
                try await Task.sleep(nanoseconds: 300_000_000)
                controller.view.layoutIfNeeded(); row.layoutIfNeeded()
                XCTAssertEqual(row.traitCollection.preferredContentSizeCategory, category)
                if category.isAccessibilityCategory { XCTAssertGreaterThan(row.titleLabel.font.pointSize, 24) }
                for label in [row.titleLabel, row.subtitleLabel, row.amountUpLabel, row.amountDownLabel] {
                    let text = label.text ?? ""
                    let attributed = label.attributedText ?? NSAttributedString(string: text, attributes: [.font: label.font as Any])
                    let needed = attributed.boundingRect(with: CGSize(width: label.bounds.width, height: 10_000),
                        options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height
                    XCTAssertGreaterThanOrEqual(label.bounds.height + 1, needed, "Full label must be visible at width \(width): \(text)")
                }
                XCTAssertGreaterThanOrEqual(row.titleLabel.bounds.width, 80, "Token name must remain readable at width \(width)")
                XCTAssertGreaterThan(row.titleLabel.bounds.height, 10)
                for target in [row.titleLabel, row.amountUpLabel, row.assetImageView] as [UIView] {
                    let point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: row)
                    XCTAssertTrue(row.hitTest(point, with: nil) === row, "Tapping name, amount, or icon must activate the asset row")
                }
                let amountFrame = row.amountUpLabel.convert(row.amountUpLabel.bounds, to: row)
                XCTAssertLessThanOrEqual(amountFrame.maxX, row.bounds.width + 0.5)
                XCTAssertGreaterThanOrEqual(amountFrame.minX, -0.5)
                if ProcessInfo.processInfo.environment["SORA_CAPTURE_APP_STORE"] == "1" {
                    let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                    }
                    try XCTUnwrap(image.pngData()).write(to: output.appendingPathComponent("synthetic-large-balance-\(Int(width))-\(category.isAccessibilityCategory ? "AXXXL" : "normal").png"))
                }
                window.isHidden = true; window.rootViewController = nil
            }
        }
    }

    @MainActor
    func testCaptureAppStoreScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["SORA_CAPTURE_APP_STORE"] == "1" else {
            throw XCTSkip("Opt-in native App Store screenshots")
        }
        let previousWindow = UIApplication.shared.keyWindow
        let previousTheme = SoramitsuUI.shared.themeMode
        let previousLanguage = LocalizationManager.shared.selectedLocalization
        let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AppStoreScreenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer {
            previousWindow?.makeKeyAndVisible()
            SoramitsuUI.shared.themeMode = previousTheme
            LocalizationManager.shared.selectedLocalization = previousLanguage
        }
        LocalizationManager.shared.selectedLocalization = "en"
        // 428 × 926 points at native @3x: App Store 6.5-inch accepted 1284 × 2778 pixels.
        XCTAssertEqual(UIScreen.main.bounds.size, CGSize(width: 428, height: 926))
        XCTAssertEqual(UIScreen.main.scale, 3)
        let publicKey = Data(repeating: 0x42, count: 32)
        let address = try SS58AddressFactory().address(fromAccountId: publicKey, type: SNAddressType(chain: .sora))
        let encoder = WalletQREncoder(networkType: SNAddressType(chain: .sora), publicKey: publicKey, username: "Public demo wallet")
        let payload = try encoder.encode(receiverInfo: ReceiveInfo(accountId: publicKey.toHex(),
            assetId: WalletAssetId.xor.rawValue, amount: nil, details: ""))
        let operation = WalletQROperationFactory().createCreationOperation(for: payload,
            qrSize: CGSize(width: 300, height: 300))
        operation.start()
        let qrImage = try XCTUnwrap(operation.result).get()
        var records: [[String: Any]] = []
        for name in ["01-assets-dark", "02-receive-dark", "03-swap-dark", "04-pin-dark", "05-settings-dark", "06-settings-light", "07-assets-light", "08-receive-light", "09-swap-light", "10-pin-light"] {
            let light = name.hasSuffix("light")
            SoramitsuUI.shared.themeMode = .manual(light ? .light : .dark)
            AppearanceFactory.applyGlobalAppearance()
            let controller: UIViewController
            if name.contains("assets") {
                controller = UINavigationController(rootViewController: ProductListViewController(viewModel: StoreAssetPresentation()))
            } else if name.contains("receive") {
                controller = UINavigationController(rootViewController: GenerateQRViewController(
                    viewModel: StoreReceivePresentation(address: address, image: qrImage)))
            } else if name.contains("swap") {
                let model = StoreSwapPresentation()
                let swap = PolkaswapViewController(viewModel: model)
                model.view = swap
                controller = UINavigationController(rootViewController: swap)
            } else if name.contains("pin") {
                let pin = PincodeViewController()
                pin.mode = .securedInput
                pin.presenter = NeonPINVisualPresenter(view: pin, count: 6)
                controller = pin
            } else {
                controller = UINavigationController(rootViewController: AppSettingsFactory.createAppSettings().controller)
            }
            let window = makeSceneHostedWindow(frame: UIScreen.main.bounds)
            window.overrideUserInterfaceStyle = light ? .light : .dark
            window.backgroundColor = WalletUX.page
            window.rootViewController = controller
            window.makeKeyAndVisible()
            controller.loadViewIfNeeded()
            try await Task.sleep(nanoseconds: 700_000_000)
            window.layoutIfNeeded()
            if ProcessInfo.processInfo.environment["SORA_CAPTURE_NATIVE"] == "1" {
                let acknowledgement = output.appendingPathComponent("capture-ack.txt")
                try? FileManager.default.removeItem(at: acknowledgement)
                try Data(name.utf8).write(to: output.appendingPathComponent("capture-request.txt"), options: .atomic)
                var acknowledged = false
                for _ in 0..<150 {
                    if (try? String(contentsOf: acknowledgement, encoding: .utf8)) == name { acknowledged = true; break }
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
                XCTAssertTrue(acknowledged, "Native simulator capture must acknowledge \(name)")
            }
            let format = UIGraphicsImageRendererFormat()
            format.scale = UIScreen.main.scale
            format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            XCTAssertEqual(image.cgImage?.width, 1284)
            XCTAssertEqual(image.cgImage?.height, 2778)
            let file = output.appendingPathComponent(name + ".png")
            try XCTUnwrap(image.pngData()).write(to: file)
            records.append(["file": file.lastPathComponent, "rootController": String(describing: type(of: controller)),
                            "width": 1284, "height": 2778, "language": "en", "theme": light ? "light" : "dark"])
            window.isHidden = true
            window.rootViewController = nil
        }
        let receipt: [String: Any] = ["screenshots": records, "publicSyntheticAddress": address,
            "publicKeyHex": publicKey.toHex(), "fixtureBalances": "All zero; synthetic presentation data, no balance claim about a live account",
            "secretsIncluded": false, "networkOrWalletReadRequired": false,
            "capture": "Native production-controller UIWindow.drawHierarchy at native size; no postprocessing"]
        try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys])
            .write(to: output.appendingPathComponent("capture-receipt.json"))
    }

    @MainActor
    func testCaptureNeonReleaseVisualEvidence() async throws {
        guard ProcessInfo.processInfo.environment["SORA_CAPTURE_RECOVERY_UI"] == "1" else {
            throw XCTSkip("Opt-in production-screen capture")
        }
        let previousWindow = UIApplication.shared.keyWindow
        let previousTheme = SoramitsuUI.shared.themeMode
        let previousLanguage = LocalizationManager.shared.selectedLocalization
        let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NeonReleaseVisualEvidence", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer {
            previousWindow?.makeKeyAndVisible()
            SoramitsuUI.shared.themeMode = previousTheme
            LocalizationManager.shared.selectedLocalization = previousLanguage
        }
        for language in ["en", "ja", "ar"] {
            LocalizationManager.shared.selectedLocalization = language
            for theme in [SoramitsuThemeType.light, .dark] {
                SoramitsuUI.shared.themeMode = .manual(theme)
                for large in [false, true] {
                    let window = makeSceneHostedWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
                    window.overrideUserInterfaceStyle = theme == .dark ? .dark : .light
                    for count in [4, 6, 0, -1, -2, -3, -4] {
                        let controller: UIViewController
                        if count <= -3 {
                            let seed = AccountExportRawSeedViewController()
                            seed.localizationManager = LocalizationManager.shared
                            seed.presenter = NeonRawSeedVisualPresenter()
                            controller = UINavigationController(rootViewController: seed)
                            seed.loadViewIfNeeded()
                            seed.set(rawSeed: "0x" + String(repeating: "0123456789abcdef", count: 4), derivationPath: "//public-preview")
                        } else if count < 0 {
                            let backup = AccountCreateViewController()
                            backup.localizationManager = LocalizationManager.shared
                            backup.mode = .view
                            backup.presenter = NeonBackupVisualPresenter()
                            controller = UINavigationController(rootViewController: backup)
                            backup.loadViewIfNeeded()
                            backup.set(mnemonic: Array(repeating: "abandon", count: 11) + ["about"])
                            backup.set(backupDerivationPath: "//public-preview")
                        } else if count == 0 {
                            controller = UINavigationController(rootViewController: AppSettingsFactory.createAppSettings().controller)
                        } else {
                            let pin = PincodeViewController()
                            pin.mode = .securedInput
                            pin.presenter = NeonPINVisualPresenter(view: pin, count: count)
                            controller = pin
                        }
                        let host = UIViewController()
                        host.addChild(controller); host.view.addSubview(controller.view); controller.didMove(toParent: host)
                        controller.view.translatesAutoresizingMaskIntoConstraints = false
                        NSLayoutConstraint.activate([
                            controller.view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
                            controller.view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
                            controller.view.topAnchor.constraint(equalTo: host.view.topAnchor),
                            controller.view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor)
                        ])
                        host.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: large ? .accessibilityExtraExtraExtraLarge : .large), forChild: controller)
                        window.rootViewController = host; window.makeKeyAndVisible()
                        await drainPINCallbacks()
                        if count == -2 {
                            (descendants(controller.view).first { $0.accessibilityIdentifier == "wallet-backup-reveal" } as? UIButton)?.sendActions(for: .touchUpInside)
                        } else if count == -4 {
                            (descendants(controller.view).first { $0.accessibilityIdentifier == "wallet-raw-seed-reveal" } as? UIButton)?.sendActions(for: .touchUpInside)
                        }
                        window.layoutIfNeeded()
                        let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
                        let image = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                        let name = "\(language)-\(theme == .dark ? "dark" : "light")-\(large ? "AX5" : "normal")-\(count == 0 ? "settings" : (count < 0 ? "backup\(count)" : "pin\(count)")).png"
                        try XCTUnwrap(image.pngData()).write(to: output.appendingPathComponent(name))
                        if let scroll = ([controller.view!] + descendants(controller.view)).compactMap({ $0 as? UIScrollView }).first {
                            scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)), animated: false)
                            scroll.layoutIfNeeded()
                            let bottom = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                            try XCTUnwrap(bottom.pngData()).write(to: output.appendingPathComponent(name.replacingOccurrences(of: ".png", with: "-bottom.png")))
                        }
                    }
                    window.isHidden = true; window.rootViewController = nil
                }
            }
        }
    }

    /// Opt-in visual evidence from production controllers on the simulator.
    /// Synthetic states exercise layout only; routing is tested separately.
    @MainActor
    func testCaptureRecoveryVisualEvidence() async throws {
        guard ProcessInfo.processInfo.environment["SORA_CAPTURE_RECOVERY_UI"] == "1" else {
            throw XCTSkip("Enable SORA_CAPTURE_RECOVERY_UI for the isolated simulator visual audit")
        }
        let previousWindow = UIApplication.shared.keyWindow
        let previousTheme = SoramitsuUI.shared.themeMode
        let previousLanguage = LocalizationManager.shared.selectedLocalization
        let window = makeSceneHostedWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        defer {
            window.isHidden = true; window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
            SoramitsuUI.shared.themeMode = previousTheme
            LocalizationManager.shared.selectedLocalization = previousLanguage
        }
        let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("RecoveryVisualEvidence", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func capture(_ name: String, _ controller: UIViewController, category: UIContentSizeCategory,
                     configure: () -> Void = {}) async throws {
            let host = UIViewController()
            host.view.backgroundColor = WalletUX.page
            host.addChild(controller); host.view.addSubview(controller.view); controller.didMove(toParent: host)
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                controller.view.leadingAnchor.constraint(equalTo: host.view.leadingAnchor),
                controller.view.trailingAnchor.constraint(equalTo: host.view.trailingAnchor),
                controller.view.topAnchor.constraint(equalTo: host.view.topAnchor),
                controller.view.bottomAnchor.constraint(equalTo: host.view.bottomAnchor)
            ])
            host.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: controller)
            window.rootViewController = host; window.makeKeyAndVisible()
            await drainPINCallbacks()
            configure()
            window.layoutIfNeeded(); controller.view.layoutIfNeeded()
            let scroll = descendants(controller.view).compactMap { $0 as? UIScrollView }
                .first { !($0 is UITextView) }
            for bottom in [false, true] {
                if bottom, let scroll {
                    scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)), animated: false)
                    scroll.layoutIfNeeded()
                }
                let renderer = UIGraphicsImageRenderer(bounds: window.bounds)
                let rendered = renderer.image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
                let data = try XCTUnwrap(rendered.pngData())
                try data.write(to: output.appendingPathComponent(name + (bottom ? "-bottom.png" : "-top.png")))
            }
        }
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            for theme in [SoramitsuThemeType.light, .dark] {
                SoramitsuUI.shared.themeMode = .manual(theme)
                window.overrideUserInterfaceStyle = theme == .dark ? .dark : .light
                for large in [false, true] {
                    let category: UIContentSizeCategory = large ? .accessibilityExtraExtraExtraLarge : .large
                    let prefix = language + (theme == .dark ? "-dark" : "-light") + (large ? "-maximum" : "-normal")
                    for (label, state) in [
                        ("recovery", WalletRecoveryState.recovery(retryable: true, accountsMissingKeys: 1,
                            accountsWithPhrase: 1, retainedPinUsable: true)),
                        ("records", .recovery(retryable: true, accountsMissingKeys: 0,
                            accountsWithPhrase: 0, retainedPinUsable: false, transactionRecordsUnreadable: true)),
                        ("nonretryable", .recovery(retryable: false, accountsMissingKeys: 0,
                            accountsWithPhrase: 0, retainedPinUsable: false))
                    ] {
                        let screen = WalletRecoveryViewController(reason: nil, onRetry: {}, onSetAside: {}, onRestore: { _ in })
                        try await capture(prefix + "-" + label, screen, category: category) { screen.apply(state.options) }
                    }
                    for bound in [false, true] {
                        let welcome = WalletWelcomeBackViewController(keystore: InMemoryKeychain(), settings: InMemorySettingsManager(),
                            onContinueToOnboarding: {}, onWalletsRestored: {}, onRestore: { _ in })
                        try await capture(prefix + (bound ? "-welcome-bound" : "-welcome-unbound"), welcome, category: category) {
                            welcome.apply(WalletRecoveryState.welcomeBack(adoptableWallets: bound ? 1 : 0,
                                walletsWithPhrase: bound ? 1 : 0, retainedPinUsable: bound).options)
                        }
                    }
                    let keys = InMemoryKeychain(), settings = InMemorySettingsManager()
                    let gate = WalletRecoveryCapabilityGate(settings: settings, unresolvedMigrationJournal: { false },
                        unresolvedWalletCommitJournal: { false }, credentialRepairPending: { false })
                    let account = AccountItem(address: "cnPublicSyntheticPreviewAddress", cryptoType: .sr25519,
                        networkType: 69, username: "Public preview", publicKeyData: Data(repeating: 0, count: 32),
                        settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
                    let repair = WalletCredentialRepairViewController(account: account,
                        service: WalletCredentialRepair(keystore: keys, settings: settings, recoveryGate: gate,
                            activeSnapshot: { nil }), currentAccounts: { [account] }, onSuccess: { _ in })
                    try await capture(prefix + "-repair", UINavigationController(rootViewController: repair), category: category)
                    do {
                        let onboarding = WelcomeViewController()
                        onboarding.presenter = RecoveryOnboardingVisualPresenter()
                        try await capture(prefix + "-onboarding-return", onboarding, category: category) {
                            self.descendants(onboarding.view).first {
                                $0.accessibilityIdentifier == "wallet-onboarding-earlier-data"
                            }?.isHidden = false
                        }
                    }
                }
            }
        }
    }

    @MainActor
    func testRecoveryTextAndVisibleActionsUseTheSameFlags() throws {
        let controller = WalletRecoveryViewController(reason: nil, onRetry: {}, onSetAside: {}, onRestore: { _ in })
        controller.loadViewIfNeeded()
        let buttons = descendants(controller.view).compactMap { $0 as? UIButton }
        func button(_ suffix: String) throws -> UIButton {
            try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-recovery-" + suffix })
        }
        for bits in 0..<64 {
            var options = WalletRecoveryOptions()
            options.canRetry = bits & 1 != 0
            options.canRestoreFromPhrase = bits & 2 != 0
            options.canRestoreFromDrive = bits & 4 != 0
            options.canRestoreExistingKeys = bits & 8 != 0
            options.canSetAsideTransactionRecords = bits & 16 != 0
            options.canSetUpDeviceAgain = bits & 32 != 0
            controller.apply(options)
            XCTAssertEqual(try button("retry").isHidden, !options.canRetry)
            XCTAssertEqual(try button("restore-phrase").isHidden, !options.canRestoreFromPhrase)
            XCTAssertEqual(try button("restore-cloud-backup").isHidden, !options.canRestoreFromDrive)
            XCTAssertEqual(try button("restore-keys").isHidden, !options.canRestoreExistingKeys)
            XCTAssertEqual(try button("set-aside-transaction-records").isHidden, !options.canSetAsideTransactionRecords)
            XCTAssertEqual(try button("set-up-again").isHidden, !options.canSetUpDeviceAgain)
            let text = WalletRecoveryViewController.bodyText(diagnostic: nil, options: options)
            XCTAssertEqual(text.contains(WalletUX.text("Try again to run the wallet checks once more.")), options.canRetry)
            XCTAssertEqual(text.contains(WalletUX.text("Restore with your recovery phrase using the button below.")), options.canRestoreFromPhrase)
            XCTAssertEqual(text.contains(WalletUX.text("You can also restore from your encrypted Google Drive backup.")), options.canRestoreFromDrive)
            XCTAssertEqual(text.contains(WalletUX.text("Set up this iPhone again keeps the earlier files in a separate folder on this iPhone.")), options.canSetUpDeviceAgain)
        }
    }



    private final class OpenedWallet: UIViewController {
        private(set) var appeared = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
        }
    }

    @MainActor
    func testAuthenticatedWalletOpeningRetriesLateServicesAndLeavesPIN() async throws {
        let fixture = try makeWalletOpeningWindow()
        let window = fixture.window
        defer { fixture.cleanup() }
        let wallet = OpenedWallet()
        var attempts = 0
        var refreshes = 0
        var opened = 0
        let opening = WalletOpeningViewController(makeWallet: {
            attempts += 1
            if attempts < 3 { throw WalletOpeningError.assetsNotReady }
            return wallet
        }, refresh: { refreshes += 1 }, makeNodes: { nil }, recheckWallet: { XCTFail("No storage recovery required") }, opened: {
            opened += 1
            window.rootViewController = $0
        }, retryInterval: 0.01, maximumAttempts: 5)
        window.rootViewController = UINavigationController(rootViewController: opening)
        window.makeKeyAndVisible()
        try await waitForWalletOpening { wallet.appeared }
        XCTAssertTrue(wallet.appeared)
        XCTAssertTrue(window.rootViewController === wallet)
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(opened, 1)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(opened, 1, "Successful opening cancels pending retries")
    }

    @MainActor
    func testWalletOpeningStopsWaitingAndOffersRetryAndNodes() async throws {
        let fixture = try makeWalletOpeningWindow()
        let window = fixture.window
        defer { fixture.cleanup() }
        var attempts = 0
        var ready = false
        var nodeRequests = 0
        let wallet = OpenedWallet()
        let nodes = UIViewController()
        let opening = WalletOpeningViewController(makeWallet: {
            attempts += 1
            if !ready { throw WalletOpeningError.connectionNotReady }
            return wallet
        }, refresh: {}, makeNodes: {
            nodeRequests += 1
            return nodeRequests == 1 ? nil : nodes
        }, recheckWallet: { XCTFail("A node failure is not a storage failure") }, opened: {
            window.rootViewController = $0
        }, retryInterval: 0.01, maximumAttempts: 2)
        let navigation = UINavigationController(rootViewController: opening)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        try await waitForWalletOpening { attempts == 2 }
        XCTAssertEqual(attempts, 2)
        let buttons = descendants(opening.view).compactMap { $0 as? UIButton }
        let retry = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-retry" })
        let changeNode = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-nodes" })
        let status = try XCTUnwrap(descendants(opening.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "wallet-opening-status" })
        XCTAssertTrue(retry.isEnabled && !retry.isHidden)
        XCTAssertTrue(changeNode.isEnabled && !changeNode.isHidden)
        XCTAssertTrue(descendants(opening.view).compactMap { $0 as? UIActivityIndicatorView }.allSatisfy { !$0.isAnimating })
        XCTAssertEqual(status.text, WalletUX.text("Wallet services are not ready. Try again or choose another node."))
        retry.sendActions(for: .touchUpInside)
        try await waitForWalletOpening { attempts == 4 }
        XCTAssertEqual(attempts, 4)
        changeNode.sendActions(for: .touchUpInside)
        XCTAssertEqual(status.text, WalletUX.text("Node settings are still loading. Try again."))
        XCTAssertTrue(retry.isEnabled)
        changeNode.sendActions(for: .touchUpInside)
        XCTAssertTrue(navigation.topViewController === nodes)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(attempts, 4, "Do not replace a node picker with a background retry")
        ready = true
        navigation.popViewController(animated: false)
        try await waitForWalletOpening { wallet.appeared }
        XCTAssertTrue(wallet.appeared)
        XCTAssertTrue(window.rootViewController === wallet)
        XCTAssertEqual(attempts, 5)
    }

    @MainActor
    func testTairaRemainsReachableWhileSora2ServicesAreUnavailable() async throws {
        let fixture = try makeWalletOpeningWindow()
        let window = fixture.window
        defer { fixture.cleanup() }
        var attempts = 0
        let networks = UIViewController()
        let opening = WalletOpeningViewController(makeWallet: {
            attempts += 1
            throw WalletOpeningError.assetsNotReady
        }, refresh: {}, makeNodes: { nil }, recheckWallet: { XCTFail("No recovery required") },
           opened: { _ in XCTFail("SORA2 services are unavailable") },
           makeNetworks: { networks }, retryInterval: 0.5, maximumAttempts: 3)
        let navigation = UINavigationController(rootViewController: opening)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        try await waitForWalletOpening { attempts == 1 }
        XCTAssertEqual(attempts, 1, "Navigate while the next retry is still scheduled")
        let button = try XCTUnwrap(descendants(opening.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-opening-networks" })
        XCTAssertFalse(button.isHidden)
        button.sendActions(for: .touchUpInside)
        try await waitForWalletOpening { navigation.topViewController === networks }
        XCTAssertTrue(navigation.topViewController === networks)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(attempts, 1, "A scheduled SORA2 retry must not interrupt Taira navigation")
        XCTAssertTrue(navigation.topViewController === networks)
    }

    @MainActor
    func testWalletOpeningAccountNotReadyCannotNavigateToOtherNetworks() async throws {
        let fixture = try makeWalletOpeningWindow()
        let window = fixture.window
        defer { fixture.cleanup() }
        var attempts = 0
        var rechecks = 0
        let opening = WalletOpeningViewController(makeWallet: {
            attempts += 1
            throw WalletOpeningError.accountNotReady
        }, refresh: {}, makeNodes: { XCTFail("An unverified account cannot expose node settings"); return nil },
           recheckWallet: { rechecks += 1 }, opened: { _ in XCTFail("An unverified account cannot open the wallet") },
           makeNetworks: { XCTFail("An unverified account cannot expose other networks"); return UIViewController() },
           retryInterval: 0.01, maximumAttempts: 2)
        let navigation = UINavigationController(rootViewController: opening)
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        try await waitForWalletOpening { attempts == 1 }
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(attempts, 1)
        let buttons = descendants(opening.view).compactMap { $0 as? UIButton }
        let networks = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-networks" })
        XCTAssertTrue(networks.isHidden)
        networks.sendActions(for: .touchUpInside)
        XCTAssertTrue(navigation.topViewController === opening)
        XCTAssertTrue(try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-nodes" }).isHidden)
        XCTAssertTrue(try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-retry" }).isHidden)
        let recheck = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-recheck" })
        XCTAssertFalse(recheck.isHidden)
        recheck.sendActions(for: .touchUpInside)
        XCTAssertEqual(rechecks, 1)
    }

    @MainActor
    func testWalletOpeningNeverBypassesRetainedRecoveryForANodeError() async throws {
        let fixture = try makeWalletOpeningWindow()
        let window = fixture.window
        defer { fixture.cleanup() }
        let settings = InMemorySettingsManager()
        settings.setWalletMigrationRecovery(reason: "Retained fixture")
        let marker = WalletMigrationRecoveryMarker.capture(settings)
        let keys = InMemoryKeychain()
        try keys.addKey(Data([1, 2, 3]), with: "retained-fixture-key")
        let identifiers = try keys.allKeyIdentifiers()
        var attempts = 0
        var rechecks = 0
        let controller = WalletOpeningViewController(makeWallet: {
            attempts += 1
            throw WalletOpeningError.recoveryRequired
        }, refresh: {}, makeNodes: { XCTFail("Recovery cannot expose node settings"); return nil },
           recheckWallet: { rechecks += 1 }, opened: { _ in XCTFail("Recovery cannot open the wallet") },
           makeNetworks: { XCTFail("Recovery cannot expose other networks"); return UIViewController() },
           retryInterval: 0.01, maximumAttempts: 2)
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        try await waitForWalletOpening { attempts == 1 }
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(attempts, 1)
        let buttons = descendants(controller.view).compactMap { $0 as? UIButton }
        XCTAssertTrue(try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-networks" }).isHidden)
        XCTAssertTrue(try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-nodes" }).isHidden)
        XCTAssertTrue(try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-retry" }).isHidden)
        let recheck = try XCTUnwrap(buttons.first { $0.accessibilityIdentifier == "wallet-opening-recheck" })
        XCTAssertFalse(recheck.isHidden)
        recheck.sendActions(for: .touchUpInside)
        XCTAssertEqual(rechecks, 1)
        XCTAssertEqual(WalletMigrationRecoveryMarker.capture(settings), marker)
        XCTAssertEqual(try keys.allKeyIdentifiers(), identifiers)
        XCTAssertEqual(try keys.fetchKey(for: "retained-fixture-key"), Data([1, 2, 3]))
    }

    /// AirPlay mirroring or a wired display must never receive the wallet
    /// windows or its life-cycle events: only the interactive application
    /// roles get SceneDelegate, and every other role is left to system
    /// mirroring.
    @MainActor
    func testOnlyTheApplicationSceneHostsTheWallet() {
        let application = AppDelegate.sceneConfiguration(for: .windowApplication)
        XCTAssertTrue(application.delegateClass == SceneDelegate.self)
        XCTAssertEqual(application.role, .windowApplication)

        let externalDisplay = AppDelegate.sceneConfiguration(for: .windowExternalDisplayNonInteractive)
        XCTAssertNil(externalDisplay.delegateClass)
        XCTAssertEqual(externalDisplay.role, .windowExternalDisplayNonInteractive)

        XCTAssertTrue(UISceneSession.Role.windowApplication.isSoraWalletScene)
        XCTAssertFalse(UISceneSession.Role.windowExternalDisplayNonInteractive.isSoraWalletScene)

        // An Assistive Access scene is interactive: it must show the wallet,
        // never a blank screen.
        if #available(iOS 26.0, *) {
            let assistive = AppDelegate.sceneConfiguration(for: .windowAssistiveAccessApplication)
            XCTAssertTrue(assistive.delegateClass == SceneDelegate.self)
            XCTAssertEqual(assistive.role, .windowAssistiveAccessApplication)
            XCTAssertTrue(UISceneSession.Role.windowAssistiveAccessApplication.isSoraWalletScene)
        }

        if let walletScene = UIApplication.shared.soraWindowScene {
            XCTAssertEqual(walletScene.session.role, .windowApplication)
        }
    }

    @MainActor
    func testNetworkStatusLooksUpTheCurrentWindowOnlyWhenPresenting() {
        var window: WalletUXNetworkStatusSpy?
        var lookups = 0
        let presenter = NetworkAvailabilityLayerPresenter {
            lookups += 1
            return window
        }
        XCTAssertEqual(lookups, 0)
        presenter.didDecideUnreachableNodesAllertPresentation()
        XCTAssertEqual(lookups, 1)
        let first = WalletUXNetworkStatusSpy()
        window = first
        presenter.didDecideUnreachableNodesAllertPresentation()
        let second = WalletUXNetworkStatusSpy()
        window = second
        presenter.didDecideUnreachableNodesAllertPresentation()
        XCTAssertEqual(first.statuses.count, 1)
        XCTAssertEqual(second.statuses.count, 1)
    }

    @MainActor
    func testNodeFailureUsesStatusWithoutBlockingPINOrClaimingAccountCreation() {
        let view = WalletUXNetworkStatusSpy()
        let presenter = NetworkAvailabilityLayerPresenter()
        presenter.view = view
        presenter.didDecideUnreachableNodesAllertPresentation()
        XCTAssertEqual(view.alerts, 0)
        XCTAssertEqual(view.statuses, [WalletUX.text("SORA2 is not responding. Retrying…")])
    }

    /// The app uses the UIScene life cycle, so UIKit shows only windows that
    /// belong to a window scene; appearance callbacks never run otherwise.
    @MainActor
    private func makeSceneHostedWindow(frame: CGRect) -> UIWindow {
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: frame)
        }
        window.frame = frame
        return window
    }

    @MainActor
    private func makeWalletOpeningWindow() throws -> (window: UIWindow, cleanup: () -> Void) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = try XCTUnwrap(
            scenes.first { $0.activationState == .foregroundActive } ?? scenes.first,
            "Wallet opening requires the test host's connected window scene"
        )
        let previousWindow = scene.windows.first { $0.isKeyWindow }
        let animationsWereEnabled = UIView.areAnimationsEnabled
        // Finish navigation synchronously so an earlier test's appearance
        // callbacks cannot start another retry during the next test.
        UIView.setAnimationsEnabled(false)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        return (window, {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
            previousWindow?.makeKeyAndVisible()
            UIView.setAnimationsEnabled(animationsWereEnabled)
        })
    }

    @MainActor
    private func settleWindow() async throws {
        // UIKit completes a nonanimated appearance on a later display pass.
        try await Task.sleep(nanoseconds: 50_000_000)
    }

    @MainActor
    private func waitForWalletOpening(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(3)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @MainActor
    func testResumeAuthorizationPreservesRecoveryAndGoogleCompletionAfterTimeout() async throws {
        let previousKeyWindow = UIApplication.shared.keyWindow
        for pin in ["1234", "123456"] {
            let window = makeSceneHostedWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
            defer { window.isHidden = true; window.rootViewController = nil; previousKeyWindow?.makeKeyAndVisible() }
            let settings = InMemorySettingsManager()
            settings.biometryEnabled = false
            settings.setWalletMigrationRecovery(reason: "retained missing credentials")
            let marker = WalletMigrationRecoveryMarker.capture(settings)
            let store = InMemoryKeychainManager()
            try store.keychain.addKey(Data(pin.utf8), with: KeystoreTag.pincode.rawValue)
            let recovery = WalletRecoveryViewController(reason: "retained missing credentials", onRetry: {})
            let root = UINavigationController(rootViewController: recovery)
            window.rootViewController = root
            root.loadViewIfNeeded()
            recovery.loadViewIfNeeded()
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            root.view.layoutIfNeeded()
            // Establish an attached fixture before testing whether the lock preserves it.
            // Queued PIN callbacks alone do not complete UIKit appearance transactions.
            try await waitForWalletOpening { recovery.view.window === window }
            guard recovery.view.window === window else {
                XCTFail("Recovery fixture did not attach before the background transition")
                return
            }
            var pinPresenter: AuthorizationPresenter?
            let wireframe = SecurityLayerWireframe(windowProvider: { window }, pinFactory: { delegate in
                let view = PincodeViewController()
                view.mode = .securedInput
                let presenter = AuthorizationPresenter()
                let interactor = LocalAuthInteractor(secretManager: store, settingsManager: settings,
                    biometryAuth: WalletUXNoBiometry(), locale: .current,
                    ownerPINKeystore: store.keychain, accounts: { [] })
                view.presenter = presenter; presenter.view = view; presenter.interactor = interactor
                presenter.wireframe = delegate; interactor.presenter = presenter
                pinPresenter = presenter
                return view
            })
            defer {
                wireframe.authorizationWindow?.isHidden = true
                wireframe.authorizationWindow?.rootViewController = nil
            }
            var uptime: TimeInterval = 1_000
            let lifecycle = SecurityLayerInteractor(applicationHandler: ApplicationHandler(), settings: settings,
                keystore: store.keychain, pincodeDelay: 300, uptime: { uptime })
            let presenter = SecurityLayerPresenter()
            presenter.wireframe = wireframe; presenter.interactor = lifecycle; lifecycle.presenter = presenter
            lifecycle.didReceiveWillResignActive(notification: Notification(name: UIApplication.willResignActiveNotification))
            uptime += 301
            lifecycle.didReceiveWillEnterForeground(notification: Notification(name: UIApplication.willEnterForegroundNotification))
            lifecycle.didReceiveDidBecomeActive(notification: Notification(name: UIApplication.didBecomeActiveNotification))
            await drainPINCallbacks()
            let lockWindow = try XCTUnwrap(wireframe.authorizationWindow)
            XCTAssertTrue(window.rootViewController === root)
            XCTAssertTrue(recovery.view.window === window)
            XCTAssertFalse(window.isHidden)
            XCTAssertFalse(lockWindow.isHidden)
            XCTAssertGreaterThan(lockWindow.windowLevel.rawValue, window.windowLevel.rawValue)
            XCTAssertEqual(lockWindow.rootViewController?.view.backgroundColor, .systemBackground)
            XCTAssertEqual(lockWindow.rootViewController?.view.alpha, 1)
            XCTAssertTrue(lockWindow.rootViewController?.view.isUserInteractionEnabled == true)
            // A Google completion arrives while the lock is visible. Its result
            // stays attached to the original flow and remains covered by the PIN window.
            let backupPrompt = UIAlertController(title: "Backup password", message: "Synthetic callback", preferredStyle: .alert)
            backupPrompt.addAction(UIAlertAction(title: "Cancel", style: .cancel))
            recovery.present(backupPrompt, animated: false)
            XCTAssertTrue(recovery.presentedViewController === backupPrompt)
            wireframe.showAuthorization()
            XCTAssertTrue(wireframe.authorizationWindow === lockWindow, "Repeated foreground notifications cannot replace pending auth")
            let input = try XCTUnwrap(pinPresenter)
            for digit in String(repeating: "0", count: pin.count) { input.padButtonTapped(with: String(digit)) }
            await drainPINCallbacks()
            try await Task.sleep(nanoseconds: 600_000_000)
            XCTAssertTrue(wireframe.authorizationWindow === lockWindow, "An incorrect PIN cannot uncover recovery")
            for digit in pin { input.padButtonTapped(with: String(digit)) }
            try await waitForWalletOpening { wireframe.authorizationWindow == nil }
            XCTAssertNil(wireframe.authorizationWindow)
            XCTAssertTrue(window.rootViewController === root)
            XCTAssertTrue(recovery.presentedViewController === backupPrompt, "Successful PIN must resume the outstanding import result")
            XCTAssertEqual(WalletMigrationRecoveryMarker.capture(settings), marker)
            XCTAssertEqual(try store.keychain.allKeyIdentifiers(), [KeystoreTag.pincode.rawValue])
            XCTAssertEqual(try store.keychain.fetchKey(for: KeystoreTag.pincode.rawValue), Data(pin.utf8), "Resume authentication cannot rewrite even a legacy PIN")
            var didDismissPrompt = false
            backupPrompt.dismiss(animated: false) { didDismissPrompt = true }
            try await waitForWalletOpening { didDismissPrompt && recovery.presentedViewController == nil }
            XCTAssertTrue(didDismissPrompt)
            XCTAssertNil(recovery.presentedViewController)
            window.isHidden = true
            window.rootViewController = nil
            try await waitForWalletOpening { recovery.view.window == nil }
            XCTAssertNil(recovery.view.window)
        }
    }

    @MainActor
    func testPINSetupErrorClearsConfirmationAndPresentsFromTheVisibleView() async {
        let presenter = SetupPincodePresenter()
        let view = WalletUXPINViewSpy()
        let wireframe = WalletUXPINWireframeSpy()
        presenter.view = view
        presenter.wireframe = wireframe
        presenter.savedPinCode = "123456"
        presenter.inputedPinCode = "123456"
        presenter.padButtonTapped(with: "9")
        XCTAssertEqual(presenter.inputedPinCode, "123456", "A completed PIN must not accept a seventh digit")
        presenter.didReceiveConfigError(WalletOwnerPIN.Failure.authenticationRequired)
        await drainPINCallbacks()
        XCTAssertEqual(presenter.savedPinCode, "")
        XCTAssertEqual(presenter.inputedPinCode, "")
        XCTAssertEqual(view.titles.last, R.string.localizable.pincodeSetYourPinCode(preferredLanguages: .currentLocale).capitalized)
        XCTAssertTrue(wireframe.errorView === view)
        XCTAssertTrue(wireframe.fallbackView === view)
        XCTAssertEqual(wireframe.fallbackMessage, WalletUX.text("The PIN update could not be completed. Try again. Your wallet keys are unchanged."))
        XCTAssertEqual(wireframe.mainCount, 0)
    }

    @MainActor
    func testPINPresentersSubmitStoredLengthOnceAndKeepSixDigitUpgrade() async throws {
        for length in [4, 6] {
            let input = InputPincodePresenter()
            let inputView = WalletUXPINViewSpy()
            let inputAuth = WalletUXLocalAuthSpy()
            let inputWireframe = WalletUXPINWireframeSpy()
            input.view = inputView; input.interactor = inputAuth; input.wireframe = inputWireframe
            input.start()
            XCTAssertEqual(inputAuth.countRequests, 1)
            input.padButtonTapped(with: "1")
            XCTAssertTrue(inputAuth.submitted.isEmpty, "Do not guess the length before Keychain responds")
            input.setupPinCodeSymbols(with: 0)
            XCTAssertTrue(inputView.titles.last?.contains("PIN unavailable") == true)
            input.padButtonTapped(with: "1")
            XCTAssertEqual(inputAuth.countRequests, 2)
            XCTAssertTrue(inputAuth.submitted.isEmpty)
            input.setupPinCodeSymbols(with: length)
            for _ in 0 ..< length - 1 { input.padButtonTapped(with: "1") }
            XCTAssertTrue(inputAuth.submitted.isEmpty)
            input.padButtonTapped(with: "1")
            input.padButtonTapped(with: "9")
            XCTAssertEqual(inputAuth.submitted, [String(repeating: "1", count: length)])
            input.didEnterWrongPincode()
            await drainPINCallbacks()
            for _ in 0 ..< length { input.padButtonTapped(with: "2") }
            XCTAssertEqual(inputAuth.submitted.count, 2)
            input.didCompleteAuth()
            await drainPINCallbacks()
            if length == 4 {
                XCTAssertEqual(inputView.updateRequests, 1)
                XCTAssertEqual(inputWireframe.mainCount, 0)
                input.updatePinButtonTapped()
                for _ in 0 ..< 6 { input.padButtonTapped(with: "3") }
                for _ in 0 ..< 6 { input.padButtonTapped(with: "3") }
                XCTAssertEqual(inputAuth.updated, ["333333"])
                XCTAssertEqual(inputWireframe.mainCount, 1)
            } else {
                XCTAssertEqual(inputView.updateRequests, 0)
                XCTAssertEqual(inputWireframe.mainCount, 1)
                XCTAssertTrue(inputAuth.updated.isEmpty)
            }

            let authorization = AuthorizationPresenter()
            let auth = WalletUXLocalAuthSpy()
            let view = WalletUXPINViewSpy()
            let completion = WalletUXAuthorizationSpy()
            authorization.interactor = auth; authorization.view = view; authorization.wireframe = completion
            authorization.start()
            XCTAssertEqual(auth.countRequests, 1)
            authorization.setupPinCodeSymbols(with: 5)
            XCTAssertTrue(view.titles.last?.contains("PIN unavailable") == true)
            authorization.padButtonTapped(with: "1")
            XCTAssertEqual(auth.countRequests, 2)
            XCTAssertTrue(auth.submitted.isEmpty)
            authorization.setupPinCodeSymbols(with: length)
            XCTAssertEqual(view.symbolCounts.last, length)
            for _ in 0 ..< length { authorization.padButtonTapped(with: "4") }
            authorization.padButtonTapped(with: "5")
            XCTAssertEqual(auth.submitted, [String(repeating: "4", count: length)])
            authorization.didCompleteAuth()
            await drainPINCallbacks()
            XCTAssertEqual(completion.results, [true])
            XCTAssertTrue(auth.updated.isEmpty)

            let cooldownInput = InputPincodePresenter()
            let cooldownView = WalletUXPINViewSpy()
            let cooldownAuth = WalletUXLocalAuthSpy()
            cooldownAuth.blockDate = Date().addingTimeInterval(30)
            cooldownInput.view = cooldownView; cooldownInput.interactor = cooldownAuth
            cooldownInput.wireframe = inputWireframe
            cooldownInput.start()
            XCTAssertEqual(cooldownAuth.countRequests, 1, "Load the retained length even when reopening during cooldown")
            XCTAssertEqual(cooldownView.blockedDates.count, 1)
            cooldownInput.setupPinCodeSymbols(with: length)
            cooldownAuth.blockDate = nil
            for _ in 0 ..< length { cooldownInput.padButtonTapped(with: "7") }
            XCTAssertEqual(cooldownAuth.submitted, [String(repeating: "7", count: length)],
                "After cooldown, the first typed digit must not be consumed by a length reload")
        }

        let actualView = PincodeViewController()
        let actualPresenter = InputPincodePresenter()
        let actualAuth = WalletUXLocalAuthSpy()
        actualView.mode = .securedInput; actualView.presenter = actualPresenter
        actualPresenter.view = actualView; actualPresenter.interactor = actualAuth
        actualPresenter.wireframe = WalletUXPINWireframeSpy()
        actualView.loadViewIfNeeded()
        actualPresenter.setupPinCodeSymbols(with: 0)
        actualView.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        actualView.view.layoutIfNeeded()
        let feedback = try XCTUnwrap(descendants(actualView.view).compactMap { $0 as? SoramitsuLabel }
            .first { ($0.text ?? "").hasPrefix("PIN unavailable") })
        XCTAssertEqual(feedback.numberOfLines, 0)
        XCTAssertEqual(feedback.sora.lineBreakMode, .byWordWrapping)
        XCTAssertTrue(feedback.text?.contains("tap a number to retry") == true)
        XCTAssertLessThanOrEqual(feedback.frame.width, actualView.view.bounds.width)
        XCTAssertGreaterThan(feedback.frame.height, feedback.font.lineHeight)
    }

    /// A PIN check that fails for a reason other than a wrong PIN (the
    /// Keychain refused just now) says so and keeps the keypad working: the
    /// same PIN can be typed again at once.
    @MainActor
    func testAFailedPINCheckSaysSoAndKeepsTheKeypadWorking() async throws {
        let input = InputPincodePresenter()
        let view = WalletUXPINViewSpy()
        let auth = WalletUXLocalAuthSpy()
        let wireframe = WalletUXPINWireframeSpy()
        input.view = view; input.interactor = auth; input.wireframe = wireframe
        input.start()
        input.setupPinCodeSymbols(with: 6)
        for _ in 0 ..< 6 { input.padButtonTapped(with: "4") }
        XCTAssertEqual(auth.submitted, ["444444"])
        input.didUnexpectedFail()
        await drainPINCallbacks()
        XCTAssertEqual(wireframe.fallbackMessage,
                       WalletUX.text("The PIN could not be checked just now. Your wallet keys are unchanged. Try again."))
        XCTAssertTrue(wireframe.fallbackView === view)
        XCTAssertEqual(wireframe.mainCount, 0)
        for _ in 0 ..< 6 { input.padButtonTapped(with: "4") }
        XCTAssertEqual(auth.submitted, ["444444", "444444"], "The keypad still takes the PIN")
    }

    @MainActor
    func testResumeAuthorizationFailureKeepsOpaqueLockAndAllowsRetry() async throws {
        let previousKeyWindow = UIApplication.shared.keyWindow
        let window = makeSceneHostedWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let original = UIViewController()
        window.rootViewController = original
        window.makeKeyAndVisible()
        let delegate = try XCTUnwrap(UIApplication.shared.delegate as? AppDelegate)
        let previousAppWindow = delegate.window
        delegate.window = window
        let loadingWindow = makeSceneHostedWindow(frame: window.frame)
        loadingWindow.windowLevel = .alert
        let spinnerRoot = UIViewController()
        loadingWindow.rootViewController = spinnerRoot
        loadingWindow.makeKeyAndVisible()
        var attempts = 0
        let wireframe = SecurityLayerWireframe(pinFactory: { _ in attempts += 1; return nil })
        defer {
            wireframe.authorizationWindow?.isHidden = true
            loadingWindow.isHidden = true; loadingWindow.rootViewController = nil
            window.isHidden = true; window.rootViewController = nil
            delegate.window = previousAppWindow
            previousKeyWindow?.makeKeyAndVisible()
        }
        wireframe.showAuthorization()
        let lock = try XCTUnwrap(wireframe.authorizationWindow)
        let retry = try XCTUnwrap(descendants(try XCTUnwrap(lock.rootViewController?.view)).compactMap { $0 as? UIButton }.first)
        XCTAssertEqual(attempts, 1)
        XCTAssertFalse(lock.isHidden)
        XCTAssertEqual(lock.rootViewController?.view.backgroundColor, .systemBackground)
        // Finish each appearance before a retry replaces the lock controller.
        try await settleWindow()
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(attempts, 2)
        try await settleWindow()
        wireframe.showAuthorizationCompletion(with: false)
        try await settleWindow()
        XCTAssertEqual(attempts, 3)
        XCTAssertTrue(wireframe.authorizationWindow === lock)
        XCTAssertFalse(lock.isHidden)
        XCTAssertTrue(window.rootViewController === original)
        XCTAssertTrue(loadingWindow.rootViewController === spinnerRoot)
        XCTAssertGreaterThan(lock.windowLevel.rawValue, loadingWindow.windowLevel.rawValue)
        XCTAssertEqual((lock.rootViewController?.presentedViewController as? UIAlertController)?.title, WalletUX.text("PIN verification unavailable"))
    }

    @MainActor
    private func drainPINCallbacks() async {
        for _ in 0 ..< 5 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }


    func testStartupRetryReportsCurrentFailureWithoutReplacingRecoveryMarker() throws {
        let settings = InMemorySettingsManager()
        let reason = UserStorageMigrationError.privacySafeRecoveryDescription(for: KeystoreError.unexpectedFail)
        settings.setWalletMigrationRecovery(reason: reason)
        let original = WalletMigrationRecoveryMarker.capture(settings)
        let secret = "PRIVATE-wallet-address-path-and-phrase"
        let failures: [(Error, WalletStartupDiagnostic.Cause, Int?)] = [
            (UserStorageMigrationError.backupVerificationFailed(secret), .backupVerification, nil),
            (WalletNetworkMigrationError.legacyIdentityMismatch(secret), .legacyIdentityMismatch, nil),
            (WalletIntegrityError.selectedAccountSecretMissing(address: secret), .missingSecret, nil),
            (KeystoreSystemError(status: -25308), .keychainSystem, -25308),
            (NSError(domain: NSCocoaErrorDomain, code: 134100,
                userInfo: [NSLocalizedDescriptionKey: secret, NSFilePathErrorKey: secret]), .cocoa, 134100),
            (NSError(domain: secret, code: 7, userInfo: [NSLocalizedDescriptionKey: secret]), .unexpected, nil)
        ]
        for (error, cause, systemCode) in failures {
            var migrated = false
            XCTAssertEqual(WalletStorageStartup.run(settings: settings, accountCommitRecovery: {
                try WalletStartupDiagnostic.check(.databaseInventory) { throw error }
            }, migration: { migrated = true }), .recoveryRequired)
            XCTAssertFalse(migrated)
            XCTAssertEqual(WalletMigrationRecoveryMarker.capture(settings), original)
            let diagnostic = try XCTUnwrap(WalletStartupDiagnostic.current(settings))
            XCTAssertEqual(diagnostic.phase, .databaseInventory)
            XCTAssertEqual(diagnostic.cause, cause)
            XCTAssertEqual(diagnostic.systemCode, systemCode)
            XCTAssertFalse(diagnostic.summary.contains(secret))
            XCTAssertFalse(diagnostic.userMessage.isEmpty)
            XCTAssertFalse(diagnostic.userMessage.contains(secret))
            XCTAssertFalse(try String(decoding: JSONEncoder().encode(diagnostic), as: UTF8.self).contains(secret))
        }
        settings.setWalletMigrationRecovery(reason: "A newer integrity failure")
        XCTAssertNil(WalletStartupDiagnostic.current(settings), "A new marker must not display the previous attempt's diagnostic")

        let fresh = InMemorySettingsManager()
        XCTAssertEqual(WalletStorageStartup.run(settings: fresh, migration: {
            throw KeystoreSystemError(status: -34018)
        }), .recoveryRequired)
        XCTAssertEqual(WalletStartupDiagnostic.current(fresh)?.phase, .databaseMigration)
        XCTAssertEqual(WalletStartupDiagnostic.current(fresh)?.systemCode, -34018)
        XCTAssertEqual(fresh.walletMigrationRecoveryReason, reason)
    }

    @MainActor
    func testRecoveryDetailsIncludeLatestSafeDiagnosticAndRejectInvalidStoredCodes() throws {
        // Seed only local synthetic data. Reading an arbitrary pre-existing
        // host/universal clipboard item can wait for an external data provider.
        UIPasteboard.general.setItems([["public.utf8-plain-text": "Synthetic prior clipboard"]], options: [.localOnly: true])
        defer { UIPasteboard.general.setItems([], options: [.localOnly: true]) }
        let settings = InMemorySettingsManager()
        let reason = UserStorageMigrationError.privacySafeRecoveryDescription(for: KeystoreError.unexpectedFail)
        settings.setWalletMigrationRecovery(reason: reason)
        let marker = WalletMigrationRecoveryMarker.capture(settings)
        WalletStartupDiagnostic.record(KeystoreSystemError(status: -25308),
            phase: .networkBootstrap, settings: settings)
        let diagnostic = try XCTUnwrap(WalletStartupDiagnostic.current(settings))
        let controller = WalletRecoveryViewController(reason: reason, diagnostic: diagnostic)
        controller.loadViewIfNeeded()
        let copy = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-copy-details" })
        copy.sendActions(for: .touchUpInside)
        let details = try XCTUnwrap(UIPasteboard.general.string)
        let trigger = WalletUX.format("Original recovery trigger: %@", "unexpected_failure")
        XCTAssertTrue(details.contains(trigger))
        XCTAssertTrue(details.contains("Latest verification: network_bootstrap / keychain_system (-25308)"))
        XCTAssertTrue(details.contains(WalletUX.text("Recovery report format: 2")))
        XCTAssertTrue(details.contains(WalletUX.format("Protected data when copied: %@",
            UIApplication.shared.isProtectedDataAvailable ? WalletUX.text("Available") : WalletUX.text("Unavailable"))))
        XCTAssertTrue(details.contains("iOS: "))
        XCTAssertTrue(details.contains(WalletUX.format("Current failure: %@", diagnostic.userMessage)))
        let latestRange = try XCTUnwrap(details.range(of: "Latest verification:"))
        let originalRange = try XCTUnwrap(details.range(of: trigger))
        XCTAssertLessThan(latestRange.lowerBound, originalRange.lowerBound)
        let visibleDiagnostic = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "wallet-recovery-diagnostic" })
        XCTAssertEqual(visibleDiagnostic.text, diagnostic.summary)
        XCTAssertEqual(WalletMigrationRecoveryMarker.capture(settings), marker)

        let privateHistoricalText = "PRIVATE-ACCOUNT-ADDRESS-PHRASE-PATH"
        let historicalController = WalletRecoveryViewController(reason: privateHistoricalText, diagnostic: diagnostic)
        historicalController.loadViewIfNeeded()
        let historicalCopy = try XCTUnwrap(descendants(historicalController.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-copy-details" })
        historicalCopy.sendActions(for: .touchUpInside)
        let historicalDetails = try XCTUnwrap(UIPasteboard.general.string)
        XCTAssertFalse(historicalDetails.contains(privateHistoricalText))
        XCTAssertTrue(historicalDetails.contains(diagnostic.summary))
        XCTAssertTrue(historicalDetails.contains(WalletUX.text("Original recovery trigger: legacy record (details unavailable)")))

        let oldController = WalletRecoveryViewController(reason: reason, onRetry: {})
        oldController.loadViewIfNeeded()
        let oldDiagnostic = try XCTUnwrap(descendants(oldController.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "wallet-recovery-diagnostic" })
        XCTAssertTrue(try XCTUnwrap(oldDiagnostic.text).contains(WalletUX.text("No detailed check was recorded by the previous build.")))

        var stored = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(diagnostic)) as? [String: Any])
        stored["cause"] = "PRIVATE-ACCOUNT"
        let malformed = try JSONSerialization.data(withJSONObject: stored)
        settings.set(value: String(decoding: malformed, as: UTF8.self), for: "walletStartupDiagnostic")
        XCTAssertNil(WalletStartupDiagnostic.current(settings))
        XCTAssertEqual(WalletMigrationRecoveryMarker.capture(settings), marker)
    }

    @MainActor
    func testWalletRecoveryRetryRunsOnceWithoutClearingRecoveryState() throws {
        let settings = InMemorySettingsManager()
        let reason = UserStorageMigrationError.privacySafeRecoveryDescription(for: KeystoreError.invalidIdentifierFormat)
        settings.setWalletMigrationRecovery(reason: reason)
        let marker = WalletMigrationRecoveryMarker.capture(settings)
        var retries = 0
        let controller = WalletRecoveryViewController(reason: reason, onRetry: {
            XCTAssertEqual(WalletMigrationRecoveryMarker.capture(settings), marker)
            retries += 1
        })
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        controller.view.layoutIfNeeded()
        let retry = try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-retry" })
        XCTAssertEqual(retry.title(for: .normal), WalletUX.text("Try again"))
        XCTAssertTrue(retry.isEnabled)
        XCTAssertFalse(retry.isHidden)
        XCTAssertFalse(retry.frame.isEmpty)
        retry.sendActions(for: .touchUpInside)
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)
        XCTAssertFalse(retry.isEnabled)
        XCTAssertEqual(WalletMigrationRecoveryMarker.capture(settings), marker)
        let passiveController = WalletRecoveryViewController(reason: reason)
        passiveController.loadViewIfNeeded()
        XCTAssertTrue(try XCTUnwrap(descendants(passiveController.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-retry" }).isHidden)
        XCTAssertTrue(try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-restore-keys" }).isHidden)
        XCTAssertTrue(try XCTUnwrap(descendants(controller.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-restore-cloud-backup" }).isHidden)

        WalletStartupDiagnostic.record(UserStorageMigrationError.missingWalletSecret("fixture"),
            phase: .databaseMigration, settings: settings)
        let missingKeysController = WalletRecoveryViewController(reason: reason,
            diagnostic: WalletStartupDiagnostic.current(settings), onRetry: {})
        missingKeysController.loadViewIfNeeded()
        // Restore actions follow facts (accounts whose keys are missing), not
        // the recorded cause.
        missingKeysController.apply(WalletRecoveryState.recovery(retryable: true, accountsMissingKeys: 1,
            accountsWithPhrase: 0, retainedPinUsable: false).options)
        let restore = try XCTUnwrap(descendants(missingKeysController.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-restore-keys" })
        XCTAssertFalse(restore.isHidden)
        XCTAssertTrue(restore.isEnabled)
        let restoreCloud = try XCTUnwrap(descendants(missingKeysController.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-restore-cloud-backup" })
        XCTAssertFalse(restoreCloud.isHidden)
        XCTAssertTrue(restoreCloud.isEnabled)
        XCTAssertEqual(restoreCloud.title(for: .normal), WalletUX.text("Restore from Google Drive backup"))
        XCTAssertEqual(WalletCloudBackupRecoveryError.title(for: WalletCloudBackupRecoveryError.notFound),
            "Backup not found")
        XCTAssertTrue(WalletCloudBackupRecoveryError.userMessage(for: WalletCloudBackupRecoveryError.notFound)
            .contains("again to choose another Google account"))
        XCTAssertEqual(WalletCloudBackupRecoveryError.title(for: WalletCloudBackupRecoveryError.authorizationCanceled),
            "Google sign-in canceled")
        XCTAssertTrue(WalletCloudBackupRecoveryError.userMessage(for: WalletCloudBackupRecoveryError.authorizationCanceled)
            .contains("No wallet keys were changed"))
        XCTAssertEqual(WalletCloudBackupRecoveryError.title(for: WalletCloudBackupRecoveryError.incorrectPassword),
            "Wallet keys not restored")
        XCTAssertTrue(try XCTUnwrap(descendants(missingKeysController.view).compactMap { $0 as? UILabel }
            .first { $0.accessibilityIdentifier == "wallet-recovery-cloud-status" }).isHidden)
        let missingKeysRetry = try XCTUnwrap(descendants(missingKeysController.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-retry" })
        missingKeysRetry.sendActions(for: .touchUpInside)
        XCTAssertFalse(restore.isEnabled)
        XCTAssertFalse(restoreCloud.isEnabled)
        let missingKeysWithoutRetry = WalletRecoveryViewController(reason: reason,
            diagnostic: WalletStartupDiagnostic.current(settings))
        missingKeysWithoutRetry.loadViewIfNeeded()
        missingKeysWithoutRetry.apply(WalletRecoveryState.recovery(retryable: true, accountsMissingKeys: 1,
            accountsWithPhrase: 0, retainedPinUsable: false).options)
        XCTAssertTrue(try XCTUnwrap(descendants(missingKeysWithoutRetry.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-restore-keys" }).isHidden)
        XCTAssertTrue(try XCTUnwrap(descendants(missingKeysWithoutRetry.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-recovery-restore-cloud-backup" }).isHidden)
    }

    @MainActor
    func testStorageRetryRemainsAvailableAfterRepeatedLowSpace() throws {
        let window = SoraWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        let presenter = SplashPresenter(window: window)
        let controller = SplashViewController()
        controller.presenter = presenter
        presenter.view = controller
        var retries = 0
        for expected in 1 ... 2 {
            controller.showStorageSpaceRetry { retries += 1 }
            controller.view.layoutIfNeeded()
            let retry = try XCTUnwrap(descendants(controller.view)
                .compactMap { $0 as? UIButton }
                .first { $0.accessibilityIdentifier == "wallet-upgrade-storage-retry" })
            XCTAssertTrue(retry.isEnabled)
            XCTAssertFalse(retry.frame.isEmpty)
            retry.sendActions(for: .touchUpInside)
            XCTAssertEqual(retries, expected)
            XCTAssertFalse(retry.isEnabled)
        }
    }

    @MainActor
    func testEditableSoraTextRetainsDynamicTypeAfterChanges() async throws {
        let parent = UIViewController()
        let child = UIViewController()
        parent.addChild(child)
        parent.view.addSubview(child.view)
        child.didMove(toParent: parent)
        let window = makeSceneHostedWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        window.rootViewController = parent
        let previousWindow = window.windowScene?.windows.first { $0.isKeyWindow }
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKeyAndVisible()
        }
        try await settleWindow()
        let field = SoramitsuTextField()
        let textView = SoramitsuTextView()
        let unchanged = SoramitsuTextField()
        [field, textView, unchanged].forEach { child.view.addSubview($0) }
        field.sora.dynamicTextStyle = .body
        textView.sora.dynamicTextStyle = .body
        let base = FontType.textM.font
        for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
            if #available(iOS 17.0, *) {
                child.traitOverrides.preferredContentSizeCategory = category
                child.updateTraitsIfNeeded()
                child.view.updateTraitsIfNeeded()
                [field, textView, unchanged].forEach { $0.updateTraitsIfNeeded() }
            } else {
                parent.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: child)
            }
            parent.view.layoutIfNeeded()
            child.view.layoutIfNeeded()
            XCTAssertEqual(field.traitCollection.preferredContentSizeCategory, category)
            XCTAssertEqual(textView.traitCollection.preferredContentSizeCategory, category)
            for input in ["First", "Edited again"] {
                field.sora.text = input
                textView.sora.text = input
                unchanged.sora.text = input
                let expected = UIFontMetrics(forTextStyle: .body).scaledFont(for: base,
                    compatibleWith: UITraitCollection(preferredContentSizeCategory: category)).pointSize
                let fieldFont = try XCTUnwrap(field.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
                let viewFont = try XCTUnwrap(textView.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
                XCTAssertEqual(fieldFont.pointSize, expected, accuracy: 0.1)
                XCTAssertEqual(viewFont.pointSize, expected, accuracy: 0.1)
                let originalFont = try XCTUnwrap(unchanged.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
                XCTAssertEqual(originalFont.pointSize, base.pointSize, accuracy: 0.1)
            }
        }
    }

    @MainActor
    func testRecoveryChoicesExposeSelectionAndRequireAllAcknowledgements() throws {
        let controller = AccountWarningViewController(warningType: .passphrase)
        var completions = 0
        controller.completion = { completions += 1 }
        controller.loadViewIfNeeded()
        let choices = descendants(controller.view).compactMap { $0 as? CheckView }
        XCTAssertEqual(choices.count, 3)
        controller.completeTapped()
        XCTAssertEqual(completions, 0)
        for choice in choices {
            XCTAssertTrue(choice.isAccessibilityElement)
            XCTAssertFalse(choice.accessibilityLabel?.isEmpty ?? true)
            XCTAssertFalse(choice.accessibilityTraits.contains(.selected))
            XCTAssertTrue(choice.accessibilityActivate())
            XCTAssertTrue(choice.accessibilityTraits.contains(.selected))
        }
        controller.completeTapped()
        XCTAssertEqual(completions, 1)
        XCTAssertTrue(try XCTUnwrap(choices.first).accessibilityActivate())
        controller.completeTapped()
        XCTAssertEqual(completions, 1)
    }

    func testPristineCurrentSQLiteCanRelaunchWithOrdinarySidecars() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storeURL = directory.appendingPathComponent("UserDataModel.sqlite")
        let modelURL = try XCTUnwrap(Bundle.main.url(forResource: UserStorageParams.modelVersion.rawValue,
            withExtension: "omo", subdirectory: UserStorageParams.modelDirectory)
            ?? Bundle.main.url(forResource: UserStorageParams.modelVersion.rawValue,
                withExtension: "mom", subdirectory: UserStorageParams.modelDirectory))
        let model = try XCTUnwrap(NSManagedObjectModel(contentsOf: modelURL))
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let database = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
            at: storeURL, options: nil)
        defer { try? coordinator.remove(database) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeURL.path + "-shm"))
        let originalStore = try Data(contentsOf: storeURL)
        let settings = InMemorySettingsManager()
        let keychain = InMemoryKeychain()
        let gate = WalletRecoveryCapabilityGate(settings: settings,
            unresolvedMigrationJournal: { false }, unresolvedWalletCommitJournal: { false })
        let migrator = UserStorageMigrator(targetVersion: UserStorageParams.modelVersion, storeURL: storeURL,
            modelDirectory: UserStorageParams.modelDirectory, keystore: keychain, settings: settings,
            fileManager: .default, recoveryGate: gate, loadWalletNetworkSnapshot: { nil })
        for _ in 0 ..< 2 {
            try migrator.performMigration()
            XCTAssertFalse(settings.hasRetainedWalletSettings())
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("WalletMigrationSafety").path))
            XCTAssertEqual(try Data(contentsOf: storeURL), originalStore)
        }
        // A retained PIN alone is the reinstall signature (iOS keeps Keychain
        // items when the app is deleted): no recovery, nothing written.
        try keychain.addKey(Data([1]), with: KeystoreTag.pincode.rawValue)
        XCTAssertNoThrow(try migrator.performMigration())
        XCTAssertEqual(try Data(contentsOf: storeURL), originalStore)
        XCTAssertEqual(try keychain.fetchKey(for: KeystoreTag.pincode.rawValue), Data([1]))
        // A retained wallet setting beside the empty store is still a lost inventory.
        settings.set(value: true, for: SettingsKey.hasMigrated.rawValue)
        XCTAssertThrowsError(try migrator.performMigration()) { error in
            guard case UserStorageMigrationError.missingWalletStore = error else {
                return XCTFail("Unexpected retained-wallet admission: \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: storeURL), originalStore)
    }

    func testFirstLaunchKeepsPristineNamespaceAndReachesOnboarding() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try makeWalletNetworkStore(baseURL: directory)
        let settings = InMemorySettingsManager()
        let keychain = InMemoryKeychain()
        let root = RootInteractor(settings: settings, keystore: keychain, migrators: [],
            securityLayerInteractor: WalletUXSecurityLayerStub(),
            networkAvailabilityLayerInteractor: nil, legacyUpgradeSelectedAccount: { nil },
            legacyUpgradeSnapshotLoader: { try store.load() }, legacyUpgradeUnresolvedCommitLoader: { [] })
        let presenter = WalletUXRootPresenterSpy()
        root.presenter = presenter
        for _ in 0 ..< 2 {
            try SplashInteractor.initializeWalletNetworksIfNeeded(accounts: [], selectedAddress: nil,
                store: store, keystore: keychain, settings: settings)
            XCTAssertNil(try store.load())
            XCTAssertFalse(settings.hasRetainedWalletSettings())
            root.decideModuleSynchroniously()
        }
        XCTAssertEqual(presenter.decisions, [.onboarding, .onboarding])
    }

    func testEmptyBootstrapPreservesRetainedEvidenceAndRecovery() throws {
        for kind in ["pin", "watch-only", "version", "identity"] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = try makeWalletNetworkStore(baseURL: directory)
            let settings = InMemorySettingsManager()
            let keychain = InMemoryKeychain()
            switch kind {
            case "pin": try keychain.addKey(Data([1, 2, 3]), with: KeystoreTag.pincode.rawValue)
            case "watch-only": settings.set(value: true, for: "wallet.watchOnly.retained")
            case "version": settings.set(value: 3, for: SettingsKey.walletNetworkStoreVersion.rawValue)
            default: settings.set(value: "retained-id", for: SettingsKey.decentralizedId.rawValue)
            }
            let keysBefore = Set(settings.allKeys())
            let identifiersBefore = try keychain.allKeyIdentifiers()
            try SplashInteractor.initializeWalletNetworksIfNeeded(accounts: [], selectedAddress: nil,
                store: store, keystore: keychain, settings: settings)
            XCTAssertEqual(Set(settings.allKeys()), keysBefore)
            XCTAssertEqual(try keychain.allKeyIdentifiers(), identifiersBefore)
            XCTAssertNil(try store.load())
            let root = RootInteractor(settings: settings, keystore: keychain, migrators: [],
                securityLayerInteractor: WalletUXSecurityLayerStub(),
                networkAvailabilityLayerInteractor: nil, legacyUpgradeSelectedAccount: { nil },
                legacyUpgradeSnapshotLoader: { try store.load() }, legacyUpgradeUnresolvedCommitLoader: { [] })
            let presenter = WalletUXRootPresenterSpy()
            root.presenter = presenter
            root.decideModuleSynchroniously()
            // A PIN alone is not a wallet. This isolated Root check has not
            // run startup's stale-metadata preservation for the other cases.
            XCTAssertEqual(presenter.decisions, kind == "pin" ? [.onboarding] : [.broken], kind)
            XCTAssertEqual(try keychain.allKeyIdentifiers(), identifiersBefore, kind)
            XCTAssertEqual(settings.walletMigrationRecoveryRequired, kind != "pin", kind)
        }
    }

    func testEmptyBootstrapRejectsCorruptSnapshotWithoutChangingIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try makeWalletNetworkStore(baseURL: directory)
        let pointer = directory.appendingPathComponent("SORA/WalletNetworks/active.json")
        let retained = Data("interrupted-pointer".utf8)
        try retained.write(to: pointer)
        XCTAssertThrowsError(try SplashInteractor.initializeWalletNetworksIfNeeded(accounts: [], selectedAddress: nil,
            store: store, keystore: InMemoryKeychain(), settings: InMemorySettingsManager()))
        XCTAssertEqual(try Data(contentsOf: pointer), retained)
    }

    private func makeWalletNetworkStore(baseURL: URL) throws -> WalletNetworkStore {
        let gate = WalletRecoveryCapabilityGate(settings: InMemorySettingsManager(),
            unresolvedMigrationJournal: { false }, unresolvedWalletCommitJournal: { false })
        return try WalletNetworkStore(baseURL: baseURL, recoveryGate: gate)
    }

    @MainActor
    func testChartKeepsItsDescriptionAndExpandsForNarrowScreens() {
        let chart = PolkamarktLineChartView(frame: .zero)
        chart.caption = "Yes probability history"
        chart.context = "From 30% yesterday to 65% today. Vertical scale: 0% to 100%. Snapshots run from oldest to newest at equal spacing."
        chart.values = [0.3, 0.5, 0.65]
        XCTAssertTrue(chart.isAccessibilityElement)
        XCTAssertTrue(chart.accessibilityLabel?.contains(chart.context) == true)
        let wide = chart.sizeThatFits(CGSize(width: 600, height: 1000))
        let narrow = chart.sizeThatFits(CGSize(width: 320, height: 1000))
        XCTAssertGreaterThan(narrow.height, wide.height)
        XCTAssertGreaterThan(narrow.height, 180)
    }

    func testTotalRetainsExactPrecisionAndRejectsInvalidAmounts() throws {
        for (amount, fee, expected) in [
            ("12.5", "0.01", "12.51"),
            ("0.000000001", "0.000000009", "0.000000010"),
            ("999999999999999999999999999999999999999999.99", "0.01", "1000000000000000000000000000000000000000000.00")
        ] {
            XCTAssertEqual(WalletUX.total(amount: try PIQuantity(amount), fee: try PIQuantity(fee)), expected)
        }
        XCTAssertNil(WalletUX.total(amount: try PIQuantity("-1"), fee: try PIQuantity("0.01")))
        XCTAssertNil(WalletUX.total(amount: try PIQuantity("1"), fee: try PIQuantity("-0.01")))
    }

    func testLocalizationUsesSelectedLanguageThenEnglishFallback() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        for (language, content) in [
            ("en", "\"Greeting\" = \"Hello\";\n\"Fallback\" = \"English fallback\";\n\"Blank\" = \"English instead\";"),
            ("ja", "\"Greeting\" = \"こんにちは\";\n\"Blank\" = \"\";")
        ] {
            let directory = root.appendingPathComponent(language + ".lproj")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try content.write(to: directory.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        let bundle = try XCTUnwrap(Bundle(url: root))
        XCTAssertEqual(WalletUX.text("Greeting", language: "ja", bundle: bundle), "こんにちは")
        XCTAssertEqual(WalletUX.text("Fallback", language: "ja", bundle: bundle), "English fallback")
        XCTAssertEqual(WalletUX.text("Blank", language: "ja", bundle: bundle), "English instead")
        XCTAssertEqual(WalletUX.text("Greeting", language: "missing", bundle: bundle), "Hello")
    }

    func testGeneratedStringsChooseAValueBeforeFallingBackToEnglish() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let info = ["CFBundleDevelopmentRegion": "en", "CFBundleIdentifier": "org.sora.tests.localization"]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: root.appendingPathComponent("Info.plist"))

        for (language, strings, plural) in [
            ("en", "\"greeting.key\" = \"Hello\";\n\"blank.key\" = \"English value\";\n\"formatted.key\" = \"Welcome %@\";",
             "%d items"),
            ("ja", "\"greeting.key\" = \"こんにちは\";\n\"blank.key\" = \"\";", "%d 項目")
        ] {
            let directory = root.appendingPathComponent(language + ".lproj")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try strings.write(to: directory.appendingPathComponent("Localizable.strings"),
                              atomically: true, encoding: .utf8)
            let pluralEntry: [String: Any] = [
                "count.key": [
                    "NSStringLocalizedFormatKey": "%#@items@",
                    "items": [
                        "NSStringFormatSpecTypeKey": "NSStringPluralRuleType",
                        "NSStringFormatValueTypeKey": "d",
                        "one": plural,
                        "other": plural
                    ]
                ]
            ]
            let pluralData = try PropertyListSerialization.data(fromPropertyList: pluralEntry,
                                                                format: .xml, options: 0)
            try pluralData.write(to: directory.appendingPathComponent("Localizable.stringsdict"))
        }

        let fixture = try XCTUnwrap(Bundle(url: root))
        func value(_ key: String) throws -> (Locale, String) {
            let (locale, selectedBundle) = try XCTUnwrap(
                R.localeBundle(tableName: "Localizable", key: key,
                               preferredLanguages: ["ja"], in: fixture)
            )
            return (locale, selectedBundle.localizedString(forKey: key, value: nil, table: "Localizable"))
        }

        XCTAssertEqual(try value("greeting.key").1, "こんにちは")
        XCTAssertEqual(try value("blank.key").1, "English value")
        let englishFormat = try value("formatted.key")
        XCTAssertEqual(String(format: englishFormat.1, locale: englishFormat.0, "Sora"), "Welcome Sora")
        let japanesePlural = try value("count.key")
        XCTAssertEqual(String(format: japanesePlural.1, locale: japanesePlural.0, 2), "2 項目")
        XCTAssertNil(R.localeBundle(tableName: "Localizable", key: "absent.key",
                                   preferredLanguages: ["ja"], in: fixture))
    }

    func testGeneratedStringsFallbackInTheShippedCatalogs() {
        XCTAssertEqual(R.string.localizable.commonFarms(preferredLanguages: ["de-DE"]), "Farms")
        // The Nexus line still ships its tester locales (the 3.9.x App Store
        // line removed them), and each has its own value.
        XCTAssertEqual(R.string.localizable.commonFarms(preferredLanguages: ["egy-Egyp"]), "𓄿𓎛𓅱𓏏")
        XCTAssertEqual(R.string.localizable.commonFarms(preferredLanguages: ["akk"]), "Eqlū")
        XCTAssertEqual(R.string.localizable.askTouchidTitle(preferredLanguages: ["ja"]), "Touch ID認証")
        XCTAssertEqual(R.string.localizable.approveTheIrohaConnectConnectionFor(
            "Sora", preferredLanguages: ["ja"]), "Approve the IrohaConnect connection for Sora")
    }

    func testLegacyLocalizableErrorsUseEnglishWhenSelectedValueIsMissing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        for (language, strings) in [
            ("en", "\"selected.key\" = \"English selected\";\n\"missing.key\" = \"English fallback\";\n\"empty.key\" = \"English instead\";"),
            ("ja", "\"selected.key\" = \"日本語\";\n\"empty.key\" = \"\";")
        ] {
            let directory = root.appendingPathComponent(language + ".lproj")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try strings.write(to: directory.appendingPathComponent("Localizable.strings"),
                              atomically: true, encoding: .utf8)
        }
        let bundle = try XCTUnwrap(Bundle(url: root))
        func localize(_ key: String) -> String {
            L10n.getFormat(for: key, localization: "ja", bundle: bundle)
        }

        XCTAssertEqual(localize("selected.key"), "日本語")
        XCTAssertEqual(localize("missing.key"), "English fallback")
        XCTAssertEqual(localize("empty.key"), "English instead")
        XCTAssertEqual(localize("unshipped.key"), "")

        let activeFallbacks = [
            "amount.error.asset": "Sorry, we couldn't find asset information you want to send. Please, try again later.",
            "amount.error.balance": "Sorry, balance checking request failed. Please, try again later.",
            "amount.error.transfer": "Sorry, we couldn't contact transfer provider. Please, try again later.",
            "invoice_scan.error.camera_restricted_previously": "Unfortunately, you denied access to camera previously. Would you like to allow access now?",
            "invoice_scan.error.camera_title": "Camera Access",
            "invoice_scan.error.extract_fail": "Can't extract receiver's data",
            "invoice_scan.error.gallery_restricted_previously": "Unfortunately, you denied access to photos previously. Would you like to allow access now?",
            "invoice_scan.error.gallery_title": "Photos Access",
            "invoice_scan.error.match": "You can't send to yourself",
            "invoice_scan.error.no_internet": "Please, check internet connection",
            "invoice_scan.error.user_not_found": "Can't find a user from QR"
        ]
        for (key, expected) in activeFallbacks {
            XCTAssertEqual(localize(key), expected, key)
        }

        XCTAssertEqual(TransferPresenterError.missingAsset
            .toErrorContent(for: Locale(identifier: "ja")).title, "エラー")
        XCTAssertEqual(TransferPresenterError.missingAsset
            .toErrorContent(for: Locale(identifier: "ja")).message,
                       activeFallbacks["amount.error.asset"])
        XCTAssertEqual(L10n.InvoiceScan.Error.extractFail,
                       activeFallbacks["invoice_scan.error.extract_fail"])
    }

    @MainActor
    func testWalletSecondaryTextMeetsContrastInBothThemes() {
        let previous = SoramitsuUI.shared.themeMode
        defer { SoramitsuUI.shared.themeMode = previous }
        for mode in [SoramitsuThemeMode.manual(.light), .manual(.dark)] {
            SoramitsuUI.shared.themeMode = mode
            XCTAssertGreaterThanOrEqual(WalletUX.contrast(WalletUX.secondary, WalletUX.page), 4.5)
            XCTAssertGreaterThanOrEqual(WalletUX.contrast(WalletUX.secondary, WalletUX.surface), 4.5)
        }
    }

    @MainActor
    private func sendFlow() throws -> (NexusSendFlow, UINavigationController) {
        let flow = NexusSendFlow(network: "Taira · TESTNET", balance: "100",
                                 configuration: try XCTUnwrap(NexusNetworkConfiguration.taira),
                                 ownAddress: "own-address", xorAsset: nil)
        let navigation = flow.makeNavigation()
        navigation.loadViewIfNeeded()
        try XCTUnwrap(flow.amountController).loadViewIfNeeded()
        return (flow, navigation)
    }

    @MainActor
    private func enterAmount(_ amount: String, in flow: NexusSendFlow) throws {
        try XCTUnwrap(flow.amountController).assetView.textField.text = amount
        flow.amountViewModel.inputedFirstAmount = Decimal(string: amount) ?? 0
    }

    @MainActor
    func testBusySendCannotStartAnotherReview() throws {
        let (flow, navigation) = try sendFlow()
        defer { _ = navigation }
        flow.amountViewModel.set(recipient: "recipient")
        try enterAmount("1", in: flow)
        var reviews = 0
        flow.onReview = { _, _ in reviews += 1; flow.setBusy(true) }
        flow.amountViewModel.reviewButtonTapped()
        flow.amountViewModel.reviewButtonTapped()
        XCTAssertEqual(reviews, 1)
        flow.setBusy(false)
    }

    @MainActor
    func testEditingReviewPreservesDraftAndRequiresAnotherQuote() async throws {
        let (flow, navigation) = try sendFlow()
        flow.amountViewModel.set(recipient: "test-recipient-address")
        try enterAmount("12.5", in: flow)
        let quantity = try PIQuantity("12.5")
        let request = NexusTransferRequest(walletId: "test-wallet", networkId: .taira,
            sender: "test-sender", senderPublicKey: Data(repeating: 1, count: 32),
            receiver: "test-recipient-address", amount: quantity)
        let quote = NexusTransferFeeQuote(networkId: .taira, authority: "test-sender", receiver: "test-recipient-address",
            assetDefinitionId: "test-asset", amount: quantity, fee: try PIQuantity("0.01"), quoteIdentity: "test-quote", validUntilBlock: 100)
        let prepared = NexusPreparedTransfer(request: request, canonicalReceiver: "test-recipient-address",
            assetDefinitionID: "test-asset", availableBalance: try PIQuantity("100"), quote: quote)
        XCTAssertFalse(prepared.submissionMayHaveStarted)
        flow.showReview(prepared)
        await waitForNavigationUpdate()
        let review = try XCTUnwrap(flow.confirmViewModel)
        XCTAssertEqual(review.total, "12.51")
        XCTAssertTrue(navigation.topViewController is ConfirmViewController)
        // Back to Enter amount: the draft is kept and a new review asks for a new quote.
        navigation.popViewController(animated: false)
        XCTAssertEqual(flow.amountViewModel.recipient, "test-recipient-address")
        XCTAssertEqual(flow.amountViewModel.amountText, "12.5")
        var reviewedDraft: (String, String)?
        flow.onReview = { reviewedDraft = ($0, $1) }
        flow.onConfirm = { _ in XCTFail("Editing must invalidate the prepared quote") }
        flow.amountViewModel.reviewButtonTapped()
        XCTAssertEqual(reviewedDraft?.0, "test-recipient-address")
        XCTAssertEqual(reviewedDraft?.1, "12.5")

        flow.showReview(prepared)
        flow.setBusy(true)
        flow.showUnsentError(WalletUX.sendError(NexusToriiError.quoteExpired))
        XCTAssertNil(flow.confirmViewModel, "Nothing was sent: back to the draft")
        XCTAssertNotNil(flow.amountViewModel.warning)
        reviewedDraft = nil
        flow.amountViewModel.reviewButtonTapped()
        XCTAssertEqual(reviewedDraft?.0, "test-recipient-address")
        XCTAssertEqual(reviewedDraft?.1, "12.5")

        flow.showReview(prepared)
        var submissions = 0
        flow.onConfirm = { _ in submissions += 1; flow.setBusy(true) }
        let confirm = try XCTUnwrap(flow.confirmViewModel)
        confirm.confirm()
        confirm.confirm()
        XCTAssertEqual(submissions, 1, "A busy confirmation must not submit twice")
        XCTAssertEqual(confirm.confirmItem?.isEnable, false)
        prepared.markTransportStarted()
        XCTAssertTrue(prepared.submissionMayHaveStarted)
        flow.setBusy(false)
    }
    func testAmbiguousSendNeverLooksCompletedOrInvitesResubmission() {
        // The texts are judged in English, whatever the device speaks.
        let language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        defer { LocalizationManager.shared.selectedLocalization = language }
        XCTAssertNotEqual(WalletUX.status(.submissionUnknown), WalletUX.status(.committed))
        XCTAssertTrue(WalletUX.statusDetail(.submissionUnknown).contains("do not send it again"))
        XCTAssertTrue(WalletUX.sendError(NexusToriiError.ambiguousSubmission).contains("Activity"))
        // Applied by the node: it only ever becomes committed, so it is shown as done while the read-backs run.
        XCTAssertEqual(WalletUX.status(.committedPendingReconciliation), WalletUX.status(.committed))
        XCTAssertEqual(NexusSora2Presentation.status(of: .committedPendingReconciliation), .success)
        XCTAssertEqual(NexusSora2Presentation.status(of: .submissionUnknown), .pending)
        XCTAssertEqual(NexusSora2Presentation.status(of: .submitted), .pending)
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.ambiguousSubmission))
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.confirmationAlreadySubmitted))
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.transactionHashMismatch))
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.httpStatus(500)))
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.server))
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.invalidResponse))
        XCTAssertFalse(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.insufficientBalance))
        XCTAssertFalse(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.quoteExpired))
        XCTAssertFalse(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.httpStatus(500), submissionMayHaveStarted: false),
                       "A failed read before transport must restore the draft")
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.quoteExpired, submissionMayHaveStarted: true),
                      "The transport boundary takes precedence over an error classification")
        XCTAssertTrue(WalletUX.sendOutcomeNeedsChecking(NexusToriiError.confirmationAlreadySubmitted, submissionMayHaveStarted: false))
    }

    @MainActor
    func testUncertainSubmissionOnlyOffersActivity() async throws {
        let (flow, navigation) = try sendFlow()
        let (window, cleanup) = try makeWalletOpeningWindow()
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        defer {
            navigation.dismiss(animated: false)
            cleanup()
        }
        try await settleWindow()
        flow.amountViewModel.set(recipient: "recipient")
        try enterAmount("1", in: flow)
        flow.onConfirm = { _ in XCTFail("An uncertain submission must not be sent again") }
        flow.onReview = { _, _ in XCTFail("An uncertain submission must not be reviewed again") }
        let message = WalletUX.sendError(NexusToriiError.ambiguousSubmission)
        flow.showUncertainSubmission(message)
        let details = try XCTUnwrap(flow.resultViewModel?.view?.controller)
        try await waitForWalletOpening { details.viewIfLoaded?.window === window }
        XCTAssertTrue(details.viewIfLoaded?.window === window)
        XCTAssertTrue(flow.completed)
        XCTAssertEqual(flow.resultViewModel?.model.note, message)
        XCTAssertEqual(flow.resultViewModel?.model.statusText, WalletUX.status(.submissionUnknown))
        flow.amountViewModel.reviewButtonTapped()
        flow.recipientViewModel.select("another-recipient")
        XCTAssertEqual(flow.amountViewModel.recipient, "recipient", "A finished send takes no other recipient")
    }

    func testDurableAncestorSynchronizationStopsAtContainerBeforeSandboxDeniedParent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let container = root.appendingPathComponent("AppHome", isDirectory: true)
        let shallow = container.appendingPathComponent("Documents/CoreData", isDirectory: true)
        let deep = container.appendingPathComponent("Library/Application Support/SORA/WalletNetworks", isDirectory: true)
        try FileManager.default.createDirectory(at: shallow, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let alias = root.appendingPathComponent("AppHomeAlias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: container)
        let homeDescriptor = Darwin.open(container.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(homeDescriptor, 0)
        defer { _ = Darwin.close(homeDescriptor) }
        var homeIdentity = stat()
        XCTAssertEqual(Darwin.fstat(homeDescriptor, &homeIdentity), 0)
        let cases: [(URL, URL, Int)] = [
            (container, container, 0),
            (shallow, container, 2),
            (deep, container, 4),
            (alias.appendingPathComponent("Documents/CoreData"), container, 2),
            (shallow, alias, 2)
        ]
        for (start, boundary, expectedOpens) in cases {
            let descriptor = Darwin.open(start.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            XCTAssertGreaterThanOrEqual(descriptor, 0)
            defer { _ = Darwin.close(descriptor) }
            var opens = 0
            var outsideContainerAttempted = false
            try DurableFileWriter.synchronizeAncestorDirectoryEntries(from: descriptor,
                maximumDepth: 4, containerURL: boundary, openParent: { current in
                    var identity = stat()
                    guard Darwin.fstat(current, &identity) == 0 else { return -1 }
                    if identity.st_dev == homeIdentity.st_dev && identity.st_ino == homeIdentity.st_ino {
                        outsideContainerAttempted = true
                        errno = EACCES
                        return -1
                    }
                    opens += 1
                    return Darwin.openat(current, "..", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                })
            XCTAssertEqual(opens, expectedOpens)
            XCTAssertFalse(outsideContainerAttempted,
                "The app container must be recognized before openat attempts its forbidden parent")
        }
        let descriptor = Darwin.open(shallow.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        defer { _ = Darwin.close(descriptor) }
        var attempted = 0
        XCTAssertThrowsError(try DurableFileWriter.synchronizeAncestorDirectoryEntries(from: descriptor,
            maximumDepth: 4, containerURL: container, openParent: { _ in
                attempted += 1
                errno = EACCES
                return -1
            })) { error in
                guard case DurableFileWriter.Failure.fileSystemFailure = error else {
                    return XCTFail("An in-container durability failure must remain a failure")
                }
            }
        XCTAssertEqual(attempted, 1)
    }

    @MainActor
    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
    @MainActor
    private func button(_ title: String, in view: UIView) -> UIButton? {
        descendants(view).compactMap { $0 as? UIButton }.first {
            ($0.configuration?.title ?? $0.title(for: .normal)) == WalletUX.text(title)
        }
    }
}

private final class WalletUXSecurityLayerStub: SecurityLayerInteractorInputProtocol {
    func setup() {}
}

private final class WalletUXRootPresenterSpy: RootInteractorOutputProtocol {
    enum Decision: Equatable { case onboarding, legacyWalletUpgrade, localAuthentication, broken, pincodeSetup, welcomeBack }
    var decisions: [Decision] = []
    func didDecideOnboarding() { decisions.append(.onboarding) }
    func didDecideLegacyWalletUpgrade() { decisions.append(.legacyWalletUpgrade) }
    func didDecideLocalAuthentication() { decisions.append(.localAuthentication) }
    func didDecideBroken() { decisions.append(.broken) }
    func didDecidePincodeSetup() { decisions.append(.pincodeSetup) }
    func didDecideWelcomeBack() { decisions.append(.welcomeBack) }
}

private final class WalletUXNoBiometry: BiometryAuthProtocol {
    var availableBiometryType: AvailableBiometryType { .none }
    func authenticate(localizedReason: String, completionQueue: DispatchQueue, completionBlock: @escaping (Bool) -> Void) {
        completionQueue.async { completionBlock(false) }
    }
}

private final class WalletUXPINViewSpy: UIViewController, PinSetupViewProtocol {
    var controller: UIViewController { self }
    var symbolCounts: [Int] = []
    var updateRequests = 0
    var titles: [String] = []
    var blockedDates: [Date] = []
    func didRequestBiometryUsage(biometryType: AvailableBiometryType, completionBlock: @escaping (Bool) -> Void) { completionBlock(false) }
    func didChangeAccessoryState(enabled: Bool) {}
    func didReceiveWrongPincode() {}
    func updatePinCodeSymbolsCount(with count: Int) { symbolCounts.append(count) }
    func showUpdatePinRequestView() { updateRequests += 1 }
    func blockUserInputUntil(date: Date) { blockedDates.append(date) }
    func showLastChanceAlert() {}
    func updateInputedCircles(with count: Int) {}
    func setupDeleteButton(isHidden: Bool) {}
    func setupTitleLabel(text: String) { titles.append(text) }
    func resetTitleColor() {}
    func animateWrongInputError(with completion: @escaping (Bool) -> Void) { completion(true) }
    func askBiometryPermission() {}
}

private final class WalletUXLocalAuthSpy: LocalAuthInteractorInputProtocol {
    var allowManualBiometryAuth: Bool { false }
    var countRequests = 0
    var submitted: [String] = []
    var updated: [String] = []
    var blockDate: Date?
    func startAuth(completion: (() -> Void)?) {}
    func process(pin: String) { submitted.append(pin) }
    func getPinCodeCount() { countRequests += 1 }
    func getInputBlockDate() -> Date? { blockDate }
    func updatePin(pin: String, completion: (() -> Void)?) { updated.append(pin); completion?() }
}

private final class WalletUXPINWireframeSpy: PinSetupWireframeProtocol {
    weak var errorView: UIViewController?
    weak var fallbackView: UIViewController?
    var fallbackMessage: String?
    func present(error: Error, from view: ControllerBackedProtocol?, locale: Locale?) -> Bool {
        errorView = view?.controller
        return false
    }
    func present(message: String?, title: String?, closeAction: String?, from view: ControllerBackedProtocol?) {
        fallbackView = view?.controller
        fallbackMessage = message
    }
    var mainCount = 0
    func dismiss(from view: PinSetupViewProtocol?) {}
    func showMain(from view: PinSetupViewProtocol?) { mainCount += 1 }
    func showSignup(from view: PinSetupViewProtocol?) {}
    func showPinUpdatedNotify(from view: PinSetupViewProtocol?, completionBlock: @escaping () -> Void) { completionBlock() }
}

private final class WalletUXAuthorizationSpy: ScreenAuthorizationWireframeProtocol {
    var results: [Bool] = []
    func showAuthorizationCompletion(with result: Bool) { results.append(result) }
}

private final class WalletUXNetworkStatusSpy: ApplicationStatusPresentable {
    var alerts = 0
    var statuses: [String] = []
    func presentAlert(alert: UIAlertController, animated: Bool) { alerts += 1 }
    func presentStatus(title: String, style: ApplicationStatusStyle, animated: Bool) { statuses.append(title) }
    func dismissStatus(title: String?, style: ApplicationStatusStyle?, animated: Bool) {}
}

// Test-only projections leave the production JSON decoder's access control intact.
extension NexusJSONValue {
    var nexusTestObject: [String: NexusJSONValue]? {
        guard case let .object(value) = self else { return nil }
        return value
    }
    var nexusTestArray: [NexusJSONValue]? {
        guard case let .array(value) = self else { return nil }
        return value
    }
    var nexusTestString: String? {
        guard case let .string(value) = self else { return nil }
        return value
    }
}

/// SORA Neon foundation (design spec §2–§7): fonts, palettes, components and
/// theme plumbing.
final class SoraNeonDesignTests: XCTestCase {

    /// "Reduce effects" is the app's own preference, and only these tests
    /// write it. A run that is killed while a test holds it at `true` leaves
    /// it set on that simulator: tests that need the default effect tier
    /// then skipped themselves on every later run, and the installed app
    /// stayed in the MINIMAL tier. It is cleared before and after every test
    /// here, through the policy so that every observer follows.
    override func setUp() {
        super.setUp()
        MainActor.assumeIsolated { resetReduceEffects() }
    }

    override func tearDown() {
        MainActor.assumeIsolated { resetReduceEffects() }
        super.tearDown()
    }

    func testClassicStylesDrawInTheSystemFont() {
        // Up to 3.8.6 the font name was built from enum case names
        // ("headline-one"), so every style drew in the system font, Regular or
        // Bold. The classic design keeps that look.
        XCTAssertEqual(FontType.headline1.postScriptName, "Sora-Bold")
        let system = UIFont.systemFont(ofSize: 16).familyName
        for style in [FontType.headline1, FontType.buttonM, FontType.headline4, FontType.pinDigit, FontType.textM,
                      FontType.textBoldM] {
            XCTAssertEqual(style.font.familyName, system)
        }
        // Classic metrics: textM sets 16 on 16 and buttons are not tracked.
        XCTAssertEqual((FontType.textM.attributes[.paragraphStyle] as? NSParagraphStyle)?.lineSpacing, 0)
        XCTAssertEqual(FontType.buttonM.attributes[.kern] as? CGFloat, 0)
        XCTAssertTrue(FontType.mono.font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        // Fonts are cached.
        XCTAssertTrue(FontType.textS.font === FontType.textS.font)
    }

    /// The classic palette (3.8.6 and earlier), light only: primary text is
    /// readable on every surface and the accent meets 3:1 for controls.
    /// Secondary and tertiary text are the classic lighter browns, below
    /// 4.5:1 as they were in 3.8.6.
    func testClassicPaletteKeepsPrimaryTextReadable() {
        let palette = SoramitsuThemeType.light.palette
        func check(_ foreground: SoramitsuColor, _ background: SoramitsuColor, _ minimum: CGFloat,
                   line: UInt = #line) {
            let ratio = WalletUX.contrast(palette.color(foreground), palette.color(background))
            XCTAssertGreaterThanOrEqual(ratio, minimum, "\(foreground) on \(background)", line: line)
        }
        for background in [SoramitsuColor.bgPage, .bgSurface, .bgSurfaceVariant] {
            check(.fgPrimary, background, 4.5)
            check(.accentPrimary, background, 3)
        }
        check(.fgPrimary, .statusWarningContainer, 4.5)
        check(.fgPrimary, .statusSuccessContainer, 4.5)
        check(.fgPrimary, .statusErrorContainer, 4.5)
        check(.bgSurface, .accentPrimary, 3)
        // The dark palette is not used: the classic design is light only.
        XCTAssertEqual(SoramitsuUI.shared.theme, .light)
    }

    /// The 3.8.6 palettes had no skeleton or Polkaswap-text slots, so those
    /// fell back to black: loading rows were black bars and pool titles black.
    /// Polkaswap's controls and text are the app's red, as every control is.
    func testLoadingRowsAndPolkaswapTextHaveTheirOwnColours() {
        let palette = SoramitsuUI.shared.theme.palette
        XCTAssertEqual(palette.color(.skeletonBase), Lit.wellFloor)
        XCTAssertEqual(palette.color(.skeletonHighlight), Colors.white100.withAlphaComponent(0.7))
        XCTAssertEqual(palette.color(.additionalPolkaswap), palette.color(.accentPrimary))
        XCTAssertEqual(palette.color(.additionalPolkaswapText), Lit.lacquerText)
        XCTAssertGreaterThanOrEqual(WalletUX.contrast(palette.color(.additionalPolkaswapText), palette.color(.bgSurface)), 4.5)
    }

    /// The classic CTA is a solid SORA red fill. A background the caller
    /// chose used to be reset to the type's colour whenever the button was
    /// enabled or disabled.
    @MainActor
    func testButtonKeepsCallerBackground() {
        let palette = SoramitsuThemeType.light.palette
        let custom = SoramitsuButton()
        custom.sora.backgroundColor = .bgSurface
        let clear = SoramitsuButton()
        clear.sora.backgroundColor = .custom(uiColor: .clear)
        let cta = SoramitsuButton()
        for button in [custom, clear, cta] {
            button.sora.isEnabled = false
            button.sora.isEnabled = true
        }
        XCTAssertEqual(custom.backgroundColor, palette.color(.bgSurface))
        XCTAssertEqual(clear.backgroundColor?.cgColor.alpha, 0)
        XCTAssertEqual(cta.backgroundColor, palette.color(.accentPrimary))
        XCTAssertFalse(cta.layer.sublayers?.contains { $0 is CAGradientLayer } ?? false)
    }

    @MainActor
    func testWindowsStayLightWhateverThemeWasStored() {
        let previous = SoramitsuUI.shared.themeMode
        defer { SoramitsuUI.shared.themeMode = previous }
        let window = UIWindow.makeSoraSceneWindow()
        defer { window.isHidden = true }
        let detached = UIWindow(frame: .zero)
        for (mode, style) in [(SoramitsuThemeMode.manual(.dark), UIUserInterfaceStyle.light),
                              (.manual(.light), .light), (.system, .light)] {
            SoramitsuUI.shared.themeMode = mode
            XCTAssertEqual(SoramitsuUI.shared.userInterfaceStyle, style)
            SoramitsuUI.shared.applyInterfaceStyle(to: detached)
            XCTAssertEqual(detached.overrideUserInterfaceStyle, style)
            if window.windowScene != nil {
                // Windows in the scene are updated by the theme change itself.
                XCTAssertEqual(window.overrideUserInterfaceStyle, style)
            }
        }
    }

    /// Classic cards are opaque white with the classic corner radius and no
    /// outline; a border the caller sets still wins.
    @MainActor
    func testClassicCardsAreOpaqueWithoutAnOutline() {
        let card = SoramitsuView()
        card.sora.backgroundColor = .bgSurface
        card.sora.cornerRadius = .max
        card.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertEqual(card.backgroundColor, SoramitsuThemeType.light.palette.color(.bgSurface))
        XCTAssertEqual(card.layer.borderWidth, 0)
        XCTAssertEqual(card.layer.cornerRadius, 18)
        let outlined = SoramitsuView()
        outlined.sora.backgroundColor = .bgSurface
        outlined.sora.cornerRadius = .max
        outlined.sora.borderWidth = 2
        XCTAssertEqual(outlined.layer.borderWidth, 2, "a caller's border wins")
    }

    @MainActor
    func testRecoveryAndWelcomeBackScreensUseTheAppTheme() throws {
        let previous = SoramitsuUI.shared.themeMode
        defer { SoramitsuUI.shared.themeMode = previous }
        for theme in [SoramitsuThemeType.dark, .light] {
            SoramitsuUI.shared.themeMode = .manual(theme)
            let canvas = NeonTokens.tokens(for: theme).canvas
            let recovery = WalletRecoveryViewController(reason: "retained missing credentials", onRetry: {})
            recovery.loadViewIfNeeded()
            XCTAssertEqual(recovery.view.backgroundColor, canvas)
            let retry = try XCTUnwrap(descendants(recovery.view).compactMap { $0 as? WalletNeonButton }
                .first { $0.accessibilityIdentifier == "wallet-recovery-retry" })
            XCTAssertEqual(retry.neonStyle, .safe)
            XCTAssertFalse(descendants(recovery.view).contains { $0.backgroundColor == .systemBackground })

            let welcome = WalletWelcomeBackViewController(onContinueToOnboarding: {}, onWalletsRestored: {})
            welcome.loadViewIfNeeded()
            XCTAssertEqual(welcome.view.backgroundColor, canvas)
        }
    }

    // MARK: - Review fixes for the foundation

    /// Text bar buttons ("Add node", "Edit", "Skip", "Create pool") were red
    /// (`#EE2233` / `accentPrimary`), which is 3.3:1 on a light bar and
    /// reads as an error. The bar appearance now styles them in one place.
    @MainActor
    func testBarTextButtonsUseColoursThatAreReadableOnBars() throws {
        // Worst-case bars of spec §3: the bar tint over white content (dark
        // theme) or black content (light theme).
        let worstBar: [SoramitsuThemeType: UIColor] = [.dark: UIColor(hex: "#3B3B41"), .light: UIColor(hex: "#C2C2C6")]
        // The classic design is light only.
        for theme in [SoramitsuThemeType.light] {
            let tokens = NeonTokens.tokens(for: theme)
            let bar = try XCTUnwrap(worstBar[theme])
            let (standard, scrollEdge) = NeonChrome.navigationBarAppearances(tokens: tokens)
            for appearance in [standard, scrollEdge] {
                for button in [appearance.buttonAppearance, appearance.doneButtonAppearance] {
                    let color = try XCTUnwrap(button.normal.titleTextAttributes[.foregroundColor] as? UIColor)
                    XCTAssertGreaterThanOrEqual(WalletUX.contrast(color, bar), 4.5, "\(theme)")
                    XCTAssertEqual(color, NeonChrome.barButtonTitleColor(tokens: tokens))
                    let font = try XCTUnwrap(button.normal.titleTextAttributes[.font] as? UIFont)
                    XCTAssertEqual(font.fontName, FontType.textBoldS.font.fontName)
                }
                // Back titles stay hidden in every state.
                for state in [appearance.backButtonAppearance.normal, appearance.backButtonAppearance.highlighted,
                              appearance.backButtonAppearance.focused, appearance.backButtonAppearance.disabled] {
                    XCTAssertEqual(state.titleTextAttributes[.foregroundColor] as? UIColor, UIColor.clear)
                }
            }
        }

        // A screen no longer gives its bar button a colour of its own.
        let nodes = NodesViewController()
        nodes.presenter = NeonNodesPresenterStub()
        nodes.loadViewIfNeeded()
        nodes.setup(with: [])
        let addNode = try XCTUnwrap(nodes.navigationItem.rightBarButtonItem)
        XCTAssertNil(addNode.titleTextAttributes(for: .normal)?[.foregroundColor])
    }

    /// Opened from More, the node list is the root of a modal. Its only
    /// ways out were pull-down gestures; it now also has a Close button.
    @MainActor
    func testModalNodeListHasAVisibleCloseButton() throws {
        let host = UIViewController()
        let window = UIWindow.makeSoraSceneWindow()
        window.rootViewController = host
        window.isHidden = false
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        let modal = NodesViewController()
        modal.presenter = NeonNodesPresenterStub()
        let navigation = UINavigationController(rootViewController: modal)
        host.present(navigation, animated: false)
        modal.loadViewIfNeeded()
        modal.setup(with: [])
        let close = try XCTUnwrap(modal.navigationItem.leftBarButtonItem)
        XCTAssertEqual(close.accessibilityLabel, R.string.localizable.commonClose(preferredLanguages: nil))
        XCTAssertNotNil(modal.navigationItem.rightBarButtonItem, "Add node stays")

        // Pushed (as from the PIN screen) it keeps the Back arrow instead.
        let pushed = NodesViewController()
        pushed.presenter = NeonNodesPresenterStub()
        navigation.pushViewController(pushed, animated: false)
        pushed.loadViewIfNeeded()
        pushed.setup(with: [])
        XCTAssertNil(pushed.navigationItem.leftBarButtonItem)
    }

    /// An accessibility or power change used to re-apply the whole palette,
    /// rebuilding every label. It now sends one effects-only update, and
    /// nothing when the resulting policy did not change.
    @MainActor
    func testEffectChangesSendOneEffectsUpdate() throws {
        try requireDefaultEffectTier()
        let spy = NeonStyleSpy()
        SoramitsuUI.updates.addObserver(spy)
        defer { SoramitsuUI.updates.removeObserver(spy) }

        setReduceEffects(true)
        XCTAssertEqual(spy.received.map(\.rawValue), [UpdateOptions.effects.rawValue])
        XCTAssertFalse(UpdateOptions.effects.contains(.palette))

        // The same policy again (several system notifications arrive for one
        // change): nothing is posted.
        let quiet = expectation(forNotification: .neonFxChanged, object: nil)
        quiet.isInverted = true
        FxPolicy.reduceEffects = true
        wait(for: [quiet], timeout: 0.3)
        XCTAssertEqual(spy.received.count, 1)

        setReduceEffects(false)
        XCTAssertEqual(spy.received.map(\.rawValue), [UpdateOptions.effects.rawValue, UpdateOptions.effects.rawValue])
    }

    /// The classic bar draws its notched white chrome wherever the system
    /// bar is not Liquid Glass, marks the selected tab by its tint only, and
    /// the whole Polkaswap disc can move to the system bar if the custom bar
    /// cannot be installed.
    @MainActor
    func testTabBarChromeAndSwapDisc() throws {
        let frame = CGRect(x: 0, y: 0, width: 390, height: 83)
        XCTAssertEqual(TabBar(frame: frame).drawsLegacyChrome, !NeonChrome.usesLiquidGlass)
        // The bar's own drawing: plain layers, not the layers of UIKit's views.
        func chromeShapes(_ bar: TabBar) -> [CAShapeLayer] {
            bar.layer.sublayers?.compactMap { $0 as? CAShapeLayer }.filter { $0.delegate == nil } ?? []
        }
        func pills(_ bar: TabBar) -> Int {
            bar.layer.sublayers?.filter { !($0 is CAShapeLayer) && $0.cornerRadius == 1.5 && $0.delegate == nil }.count ?? 0
        }
        func items() -> [UITabBarItem] {
            (0 ..< 5).map { UITabBarItem(title: "Tab \($0)", image: UIImage(systemName: "circle.fill"), tag: $0) }
        }

        // Liquid Glass: nothing is painted over the system bar.
        let glass = TabBar(frame: frame, drawsLegacyChrome: false)
        glass.items = items()
        glass.selectedItem = glass.items?.first
        glass.draw(glass.bounds)
        glass.layoutIfNeeded()
        XCTAssertEqual(chromeShapes(glass).count, 0)
        XCTAssertEqual(pills(glass), 0)

        // Elsewhere: one notched fill in the surface colour, and no pill.
        let legacy = TabBar(frame: frame, drawsLegacyChrome: true)
        legacy.items = items()
        legacy.selectedItem = legacy.items?.first
        legacy.draw(legacy.bounds)
        legacy.layoutIfNeeded()
        let shapes = chromeShapes(legacy)
        XCTAssertEqual(shapes.count, 1, "the notched fill")
        XCTAssertEqual(shapes.first?.fillColor, SoramitsuUI.shared.theme.palette.color(.bgSurface).cgColor)
        XCTAssertEqual(pills(legacy), 0)

        // The swap-in itself (key-value coding on `_tabBar`) works on this
        // system. If a future iOS renames that storage this fails here
        // first; the app then keeps the system bar and moves the disc onto it.
        let controller = MainTabBarViewController()
        controller.loadViewIfNeeded()
        let bar = try XCTUnwrap(controller.tabBar as? TabBar)
        XCTAssertEqual(bar.drawsLegacyChrome, !NeonChrome.usesLiquidGlass)
        // The classic disc: cut red glass with the Polkaswap flower inlaid in white.
        XCTAssertEqual(bar.middleButton.backgroundColor, .clear)
        XCTAssertTrue(bar.middleButton.subviews.contains { $0 is LitCutGlassView })
        XCTAssertEqual(bar.tintColor, SoramitsuUI.shared.theme.palette.color(.accentPrimary))

        // Fallback: the disc moves as a whole.
        let system = UITabBar(frame: frame)
        glass.installSwapDisc(in: system)
        for view in [glass.coverButton, glass.middleButton, glass.middleButtonTitleLabel] as [UIView] {
            XCTAssertTrue(view.superview === system)
        }
        system.layoutIfNeeded()
        XCTAssertEqual(glass.middleButton.frame.midX, system.bounds.midX, accuracy: 0.5)
    }

    /// On a Liquid Glass system (iOS 27 ignores the request for the pre-26
    /// bars) the classic bar is drawn over the system one: four tabs around
    /// the Polkaswap disc's gap, the selected one marked, taps reported.
    @MainActor
    func testClassicCoverDrawsTheTabsAndReportsTaps() {
        let cover = ClassicTabBarCover(frame: CGRect(x: 0, y: 0, width: 390, height: 83))
        let items = (0 ..< 5).map { UITabBarItem(title: "Tab \($0)", image: UIImage(systemName: "circle.fill"), tag: $0) }
        var selected: [Int] = []
        cover.onSelect = { selected.append($0) }
        cover.update(items: items, selectedIndex: 3)
        cover.layoutIfNeeded()
        XCTAssertEqual(cover.itemControls.count, 5)
        XCTAssertTrue(cover.itemControls[2].isHidden, "the centre is the Polkaswap disc")
        XCTAssertTrue(cover.itemControls[3].isSelected)
        XCTAssertFalse(cover.itemControls[0].isSelected)
        XCTAssertEqual(cover.itemControls[1].frame.minX, 78, accuracy: 0.5)
        XCTAssertEqual(cover.itemControls[1].accessibilityLabel, "Tab 1")
        cover.itemControls[4].sendActions(for: .touchUpInside)
        XCTAssertEqual(selected, [4])
        // The same items keep their controls; new items rebuild them.
        let controls = cover.itemControls
        cover.update(items: items, selectedIndex: 4)
        XCTAssertTrue(cover.itemControls.elementsEqual(controls, by: ===))
        XCTAssertTrue(cover.itemControls[4].isSelected)
    }

    /// A tap on the cover does what a tap on a system tab does.
    @MainActor
    func testCoverTabSelectionMatchesTheSystemTabBar() {
        let controller = MainTabBarViewController()
        // The window makes the controller appear, which starts its presenter.
        controller.presenter = PortfolioCaptureTabPresenter()
        let navigation = UINavigationController(rootViewController: UIViewController())
        navigation.pushViewController(UIViewController(), animated: false)
        let swap = UIViewController()
        swap.tabBarItem.isEnabled = false
        controller.viewControllers = [navigation, UIViewController(), swap, UIViewController(), UIViewController()]
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        controller.selectedIndex = 0
        controller.selectTab(at: 0)
        // The pop is animated, as a tap on a system tab's selected item.
        let deadline = Date().addingTimeInterval(3)
        while navigation.viewControllers.count > 1, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(navigation.viewControllers.count, 1, "a selected tab goes back to its root")
        controller.selectTab(at: 2)
        XCTAssertEqual(controller.selectedIndex, 0, "the centre tab is the Polkaswap disc")
        controller.selectTab(at: 3)
        XCTAssertEqual(controller.selectedIndex, 3)
        // The porcelain bar is drawn over the system one on every system.
        XCTAssertNotNil(controller.classicCover)
    }

    /// iOS 26+ hosts the bar in a container that covers only the bar, so the
    /// top of the swap disc, which rises above it, sent taps to the tab
    /// behind (Account options or Edit view on the Wallet tab). The hit area
    /// gives the whole visible disc to its button, and nothing else.
    @MainActor
    func testSwapDiscTakesTapsAboveTheBarContainer() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        let root = UIView(frame: window.bounds)
        window.addSubview(root)
        let content = UIView(frame: root.bounds)
        root.addSubview(content)
        let bar = TabBar(frame: CGRect(x: 0, y: 0, width: 440, height: 83), drawsLegacyChrome: false)
        let container = UIView(frame: CGRect(x: 0, y: 873, width: 440, height: 83))
        container.addSubview(bar)
        root.addSubview(container)
        bar.layoutIfNeeded()
        // The container starts at the disc's centre, as the system one starts
        // at the top of the bar while the disc rises above it.
        let centre = bar.middleButton.frame.midY
        container.frame = CGRect(x: 0, y: 873 + centre, width: 440, height: 83 - centre)
        bar.frame.origin.y = -centre
        let disc = bar.middleButton.convert(bar.middleButton.bounds, to: root)
        let raised = CGPoint(x: disc.midX, y: disc.minY + disc.height / 4)
        let lower = CGPoint(x: disc.midX, y: disc.maxY - disc.height / 4)
        XCTAssertLessThan(raised.y, container.frame.minY)
        XCTAssertTrue(root.hitTest(raised, with: nil) === content, "without the hit area the tap goes behind")

        let hitArea = SwapDiscHitArea(frame: root.bounds)
        hitArea.disc = bar.middleButton
        root.addSubview(hitArea)
        XCTAssertTrue(root.hitTest(raised, with: nil) === bar.middleButton)
        XCTAssertTrue(root.hitTest(lower, with: nil) === bar.middleButton)
        // Beside the disc and outside its circle the content keeps its taps.
        XCTAssertTrue(root.hitTest(CGPoint(x: disc.minX - 40, y: raised.y), with: nil) === content)
        XCTAssertTrue(root.hitTest(CGPoint(x: disc.minX + 2, y: disc.minY + 2), with: nil) === content)
        XCTAssertTrue(root.hitTest(CGPoint(x: 220, y: 300), with: nil) === content)

        // A hidden bar, or one moved off screen for a pushed screen, claims nothing.
        bar.isHidden = true
        XCTAssertTrue(root.hitTest(raised, with: nil) === content)
        bar.isHidden = false
        container.frame.origin.y = window.bounds.maxY
        XCTAssertTrue(root.hitTest(raised, with: nil) === content)
    }

    /// On a small screen or at a large text size a Safe Mode panel once
    /// centred its content on the visible frame, so the content followed the
    /// scroll offset and its last actions could never be scrolled into view;
    /// the low-storage panel did not scroll at all.
    @MainActor
    func testSafeModePanelsScrollToTheirLastAction() throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
        defer { window.isHidden = true; window.rootViewController = nil }

        func assertReachable(_ view: UIView, in scroll: UIScrollView, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) {
            scroll.superview?.layoutIfNeeded()
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height, "content is taller than the screen",
                                 file: file, line: line)
            // Scroll to the end, as a user would, and lay out again.
            for _ in 0 ..< 3 {
                scroll.contentOffset = CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height))
                scroll.superview?.setNeedsLayout()
                scroll.superview?.layoutIfNeeded()
                scroll.layoutIfNeeded()
            }
            let visible = scroll.convert(scroll.bounds, to: nil).insetBy(dx: -1, dy: -1)
            XCTAssertTrue(visible.contains(view.convert(view.bounds, to: nil)), message, file: file, line: line)
        }

        window.isHidden = false
        let splashWindow = SoraWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
        let presenter = SplashPresenter(window: splashWindow)
        let splash = SplashViewController()
        splash.presenter = presenter
        presenter.view = splash
        window.rootViewController = splash
        splash.showStorageSpaceRetry {}
        splash.view.layoutIfNeeded()
        let retry = try XCTUnwrap(descendants(splash.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-upgrade-storage-retry" })
        let panelScroll = try XCTUnwrap(sequence(first: retry as UIView, next: \.superview)
            .compactMap { $0 as? UIScrollView }.first, "the low-storage panel scrolls")
        assertReachable(retry, in: panelScroll, "Check again can be scrolled into view")

        // And the top is still there after scrolling back.
        panelScroll.contentOffset = .zero
        splash.view.setNeedsLayout()
        splash.view.layoutIfNeeded()
        let emblem = try XCTUnwrap(sequence(first: retry as UIView, next: \.superview)
            .compactMap { $0 as? UIStackView }.first?.arrangedSubviews.first)
        XCTAssertTrue(panelScroll.convert(panelScroll.bounds, to: nil).insetBy(dx: -1, dy: -1)
            .contains(emblem.convert(emblem.bounds, to: nil)))

        // Content that fits is centred, not pinned to the top.
        let tall = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 1400))
        defer { tall.isHidden = true; tall.rootViewController = nil }
        let roomyPresenter = SplashPresenter(window: SoraWindow(frame: tall.bounds))
        let roomy = SplashViewController()
        roomy.presenter = roomyPresenter
        roomyPresenter.view = roomy
        tall.rootViewController = roomy
        tall.isHidden = false
        roomy.showStorageSpaceRetry {}
        roomy.view.layoutIfNeeded()
        let roomyRetry = try XCTUnwrap(descendants(roomy.view).compactMap { $0 as? UIButton }
            .first { $0.accessibilityIdentifier == "wallet-upgrade-storage-retry" })
        let roomyScroll = try XCTUnwrap(sequence(first: roomyRetry as UIView, next: \.superview)
            .compactMap { $0 as? UIScrollView }.first)
        let content = try XCTUnwrap(sequence(first: roomyRetry as UIView, next: \.superview)
            .first { $0.superview === roomyScroll })
        XCTAssertEqual(roomyScroll.contentSize.height, roomyScroll.bounds.height, accuracy: 0.5)
        XCTAssertEqual(content.frame.midY, roomyScroll.bounds.height / 2, accuracy: 1)
    }

    /// Terms links are SORA red and underlined, so colour is never the only
    /// signal; the rest of the terms is secondary text.
    @MainActor
    func testWelcomeTermsLinksAreRedAndUnderlined() throws {
        let welcome = WelcomeViewController()
        let tokens = NeonTokens.current
        welcome.decorate(label: welcome.termsLabel)
        let attributes = try XCTUnwrap(welcome.termsLabel.linkAttributes)
        XCTAssertEqual(attributes[.foregroundColor] as? UIColor, tokens.link)
        XCTAssertEqual(tokens.link, Lit.lacquerText, "the red as ink: a tone deeper than the red of fills, so it reads as text")
        XCTAssertEqual(attributes[.underlineStyle] as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertGreaterThanOrEqual(WalletUX.contrast(tokens.link, tokens.surface), 4.5)
        let text = try XCTUnwrap(welcome.termsLabel.attributedText)
        XCTAssertEqual(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, tokens.textSecondary)
    }

    /// Sets the app's "Reduce effects" preference and waits until the
    /// change has reached every observer. Nothing is posted, and nothing is
    /// waited for, when the resulting tier is the same (with Reduce
    /// Transparency on it is MINIMAL either way).
    @MainActor
    private func setReduceEffects(_ value: Bool) {
        guard FxPolicy.reduceEffects != value else { return }
        let tier = FxPolicy.current.tier
        // The policy posts on the next main-queue turn, so the expectation
        // below is in place before the notification.
        FxPolicy.reduceEffects = value
        guard FxPolicy.current.tier != tier else { return }
        let changed = expectation(forNotification: .neonFxChanged, object: nil)
        wait(for: [changed], timeout: 2)
    }

    /// Back to "never set", whatever an earlier test or a killed run left.
    @MainActor
    private func resetReduceEffects() {
        setReduceEffects(false)
        UserDefaults.standard.removeObject(forKey: FxPolicy.reduceEffectsKey)
    }

    /// Skips only for system settings a test cannot change. The app's own
    /// preference is cleared in `setUp`; if it ever is not, this fails
    /// instead of skipping.
    @MainActor
    private func requireDefaultEffectTier() throws {
        let power = ProcessInfo.processInfo
        try XCTSkipIf(UIAccessibility.isReduceTransparencyEnabled || UIAccessibility.isDarkerSystemColorsEnabled
                        || power.isLowPowerModeEnabled || power.thermalState == .serious
                        || power.thermalState == .critical,
                      "needs the default system settings (no Reduce Transparency, Increase Contrast, Low Power Mode or thermal pressure)")
        XCTAssertNil(UserDefaults.standard.object(forKey: FxPolicy.reduceEffectsKey),
                     "the app's own Reduce effects preference is cleared before every test")
        XCTAssertEqual(FxPolicy.current.tier, .full)
    }

    /// Lets pending button configuration updates and layout run.
    @MainActor
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }
}

private final class NeonNodesPresenterStub: NodesPresenterProtocol {
    func setup() {}
    func buttonTapped() {}
}

private final class NeonStyleSpy: NSObject, SoramitsuObserver {
    private(set) var received: [UpdateOptions] = []
    func styleDidChange(options: UpdateOptions) { received.append(options) }
}

private final class RecoveryOnboardingVisualPresenter: OnboardingMainPresenterProtocol {
    func setup() {}
    func viewWillAppear() {}
    func activateSignup() {}
    func activateAccountRestore() {}
    func activateCloudStorageConnection() {}
}

private final class NeonPINVisualPresenter: PinSetupPresenterProtocol {
    weak var view: PincodeViewController?
    let count: Int
    var input = ""
    init(view: PincodeViewController, count: Int) { self.view = view; self.count = count }
    func start() { view?.updatePinCodeSymbolsCount(with: count); view?.didChangeAccessoryState(enabled: true) }
    func cancel() { }
    func activateBiometricAuth() { }
    func submit(pin: String) { }
    func deleteButtonTapped() {
        if !input.isEmpty { input.removeLast() }
        update()
    }
    func padButtonTapped(with symbol: String) {
        guard input.count < count else { return }
        input += symbol; update()
    }
    func updatePinButtonTapped() { }
    private func update() {
        view?.updateInputedCircles(with: input.count)
        view?.setupDeleteButton(isHidden: input.isEmpty)
    }
}

private final class NeonBackupVisualPresenter: AccountCreatePresenterProtocol {
    func setup() { }
    func activateInfo() { }
    func proceed() { }
    func restoredApp() { }
    func skip() { }
    func backupToGoogle() { }
}

private final class NeonRawSeedVisualPresenter: AccountExportRawSeedPresenterProtocol {
    func exportRawSeed() { }
    func exportJSON() { }
}

// Test-only data adapters. All layout, typography, controls, and QR generation are production code.
private final class StoreAssetPresentation: Produtable {
    /// A list longer than any screen: its end is under the keyboard unless the list stops at the keyboard.
    let many: Bool
    init(many: Bool = false) { self.many = many }
    var searchBarPlaceholder: String { R.string.localizable.assetListSearchPlaceholder(preferredLanguages: ["en"]) }
    var searchText = ""
    var mode: WalletViewMode = .view
    var isActiveSearch = false
    var setupNavigationBar: ((WalletViewMode) -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var dismiss: ((Bool) -> Void)?
    func viewDidLoad() {
        setupNavigationBar?(mode)
        let assets: [(String, String, String)] = [("XOR", "SORA", "0x0200000000000000000000000000000000000000000000000000000000000000"),
                      ("VAL", "SORA Validator Token", "0x0200040000000000000000000000000000000000000000000000000000000000"),
                      ("PSWAP", "Polkaswap", "0x0200050000000000000000000000000000000000000000000000000000000000")]
            + (many ? ScreenFitTests.moreTokens.enumerated().map { index, token in
                (token.0, token.1, "0x03" + String(format: "%062lx", index + 1)) } : [])
        setupItems?(assets.map { symbol, name, id in
            let info = AssetInfo(id: id, symbol: symbol, chainId: "", precision: 18, icon: nil, displayName: name, visible: true)
            var model = AssetViewModel(identifier: id, title: name, subtitle: "0 " + symbol,
                fiatText: "", icon: R.image.wallet.emptyToken(), mode: .view)
            model.priceLoadFinished = true
            return AssetListItem(assetInfo: info, assetViewModel: model, balance: 0)
        })
    }
}

private final class StoreReceivePresentation: GenerateQRViewModelProtocol {
    var setupSwicherView: ((SwitcherViewModel) -> Void)?
    var setupReceiveView: ((ReceiveQRViewModel) -> Void)?
    var setupRequestView: ((InputSendInfoViewModel) -> Void)?
    var updateContent: ((GenerateQRMode) -> Void)?
    var showShareContent: (([Any]) -> Void)?
    var closeHadler: (() -> Void)?
    let address: String
    let image: UIImage?
    let generating: Bool
    init(address: String, image: UIImage?, generating: Bool = false) {
        self.address = address
        self.image = image
        self.generating = generating
    }
    func viewDidLoad() {
        setupSwicherView?(SwitcherViewModel(buttonViewModels: [
            SwitcherButtonViewModel(title: R.string.localizable.commonReceive(preferredLanguages: .currentLocale), isSelected: true),
            SwitcherButtonViewModel(title: R.string.localizable.commonRequest(preferredLanguages: .currentLocale), isSelected: false)]))
        setupReceiveView?(ReceiveQRViewModel(name: "Public demo wallet", address: address, qrImage: image,
                                              shareHandler: image == nil ? nil : {}, scanQRHandler: {}, accountTapHandler: {},
                                              isGenerating: generating, retryHandler: image == nil && !generating ? {} : nil))
        updateContent?(.receive)
    }
}

private final class StoreSwapPresentation: LiquidityViewModelProtocol {
    weak var view: PolkaswapViewController?
    var title: String? { nil }
    var imageName: String? { "Wallet/polkaswapLogo" }
    var firstFieldEmptyStateFullFiatText: String? { R.string.localizable.swapWantFrom(preferredLanguages: .currentLocale) }
    var secondFieldEmptyStateFullFiatText: String? { R.string.localizable.swapWantTo(preferredLanguages: .currentLocale) }
    var isSwap: Bool { true }
    var actionButtonImage: UIImage? { R.image.wallet.swapButton() }
    var inputedFirstAmount: Decimal = 0
    var inputedSecondAmount: Decimal = 0
    var middleButtonActionHandler: (() -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var focusedField: FocusedField = .one
    func viewDidLoad() {
        view?.update(slippageTolerance: PolkaswapSlippage.defaultValue.displayValue)
        view?.updateMiddleButton(isEnabled: false)
        view?.setupButton(isEnabled: false)
    }
    func choiсeBaseAssetButtonTapped() {}
    func choiсeTargetAssetButtonTapped() {}
    func changeSlippageTolerance() {}
    func reviewButtonTapped() {}
    func recalculate(field: FocusedField) {}
    func didSelect(variant: Decimal) {}
}

private final class StoreAssetDetailsPresentation: AssetDetailsViewModelProtocol {
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    func viewDidLoad() { setupItems?([]) }
}

private final class StoreAccessoryDelegate: InputAccessoryViewDelegate {
    var values: [Decimal] = []
    func didSelect(variant: Decimal) { values.append(variant) }
}

private final class StoreContactsPresentation: ContactsViewModelProtocol {
    weak var view: ContactsViewProtocol?
    var rows: [SendRecipientRow] = []
    var setupItems: (([SendRecipientRow]) -> Void)?
    var searches: [String] = []
    var qrRequests = 0
    func viewDidLoad() { setupItems?(rows) }
    func search(_ pattern: String) { searches.append(pattern) }
    func openQR() { qrRequests += 1 }
}

private final class StoreAmountPresentation: InputAssetAmountViewModelProtocol {
    var inputedFirstAmount: Decimal = 0
    let recipientSearch: ContactsViewModelProtocol?
    var reviews = 0, retries = 0
    init(recipientSearch: ContactsViewModelProtocol? = nil) { self.recipientSearch = recipientSearch }
    var reportsSteps: Bool { true }
    func viewDidLoad() {}
    func choiceBaseAssetButtonTapped() {}
    func reviewButtonTapped() { reviews += 1 }
    func retryChecks() { retries += 1 }
    func didSelect(variant: Decimal) {}
}

@MainActor
final class WalletPresentationBoundaryTests: XCTestCase {
    private var window: UIWindow?, priorWindow: UIWindow?, host: UIViewController?
    private var animations = true
    override func setUp() {
        super.setUp(); animations = UIView.areAnimationsEnabled; UIView.setAnimationsEnabled(false)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        priorWindow = scene?.windows.first { $0.isKeyWindow }
        window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: UIScreen.main.bounds)
        host = UIViewController(); window?.rootViewController = host; window?.makeKeyAndVisible()
    }
    override func tearDown() {
        host?.dismiss(animated: false); window?.isHidden = true; window?.rootViewController = nil; host = nil; window = nil
        priorWindow?.makeKeyAndVisible(); priorWindow = nil; UIView.setAnimationsEnabled(animations); super.tearDown()
    }
    private func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<150 { if condition() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }; XCTFail("Local screen did not finish")
    }
    private func present(_ view: UIViewController) async {
        let nav = UINavigationController(rootViewController: view)
        await withCheckedContinuation { continuation in host!.present(nav, animated: false) { continuation.resume() } }
        view.loadViewIfNeeded()
    }
    private func labels(_ view: UIViewController) -> [String] { descendants(view.view).compactMap { ($0 as? UILabel)?.text } }
    func testScannerRequestsCameraAdmissionOnlyOnceAndShowsReadableDenial() async {
        var requests = 0; var reply: ((Bool) -> Void)?
        let scanner = WalletAddressScanner(requestCameraAccess: { requests += 1; reply = $0 }, makeCameraInput: { XCTFail("Denied permission cannot open a camera"); return nil }, completion: { _ in XCTFail("Denial must not fill a draft") })
        await present(scanner); scanner.loadViewIfNeeded(); XCTAssertEqual(requests, 1)
        reply?(false); await wait { self.labels(scanner).contains(WalletUX.text("Camera access is unavailable. Close this screen to paste the address, or enable Camera in Settings.")) }
        XCTAssertEqual(scanner.title, WalletUX.text("Scan receive address")); XCTAssertNotNil(scanner.navigationItem.leftBarButtonItem)
    }
    func testApprovedCameraWithoutAnInputShowsTheSameRecoverableFallback() async {
        var reply: ((Bool) -> Void)?, attempts = 0
        let scanner = WalletAddressScanner(requestCameraAccess: { reply = $0 }, makeCameraInput: { attempts += 1; return nil }, completion: { _ in XCTFail() })
        await present(scanner); reply?(true)
        await wait { attempts == 1 && !self.labels(scanner).isEmpty }; scanner.viewDidLayoutSubviews()
        XCTAssertTrue(labels(scanner).contains(WalletUX.text("Camera access is unavailable. Close this screen to paste the address, or enable Camera in Settings.")))
    }
    func testCameraPermissionReturningAfterDismissalDoesNotStartCapture() async {
        var reply: ((Bool) -> Void)?, attempts = 0
        let scanner = WalletAddressScanner(requestCameraAccess: { reply = $0 }, makeCameraInput: { attempts += 1; return nil }, completion: { _ in XCTFail() })
        await present(scanner)
        await withCheckedContinuation { continuation in host!.dismiss(animated: false) { continuation.resume() } }
        reply?(true); try? await Task.sleep(nanoseconds: 30_000_000); XCTAssertEqual(attempts, 0)
    }
    func testCameraPermissionCallbackDoesNotRetainTheDismissedScanner() async {
        var reply: ((Bool) -> Void)?
        weak var released: WalletAddressScanner?
        autoreleasepool {
            let scanner = WalletAddressScanner(
                requestCameraAccess: { reply = $0 },
                makeCameraInput: { XCTFail(); return nil },
                completion: { _ in XCTFail() }
            )
            scanner.loadViewIfNeeded()
            released = scanner
        }
        // UIKit can hold temporary references until the next main-loop turn. Keep the permission
        // reply alive and unanswered while checking that it does not own the controller.
        XCTAssertNotNil(reply)
        await wait { released == nil }
        XCTAssertNil(released)
        reply?(false)
        try? await Task.sleep(nanoseconds: 30_000_000)
    }
    func testMissingDecodedQRValueDoesNotCloseTheScreenOrFillTheDraft() async {
        let scanner = WalletAddressScanner(requestCameraAccess: { _ in }, makeCameraInput: { nil }, completion: { _ in XCTFail() })
        await present(scanner); scanner.acceptScannedAddress(nil)
        XCTAssertNotNil(host?.presentedViewController); XCTAssertNotNil(scanner.view.window)
    }
    func testScannerReturnsOnlyTheFirstDecodedValueWithoutChangingItsNetworkSyntax() async {
        var values = [String]()
        let scanner = WalletAddressScanner(requestCameraAccess: { _ in }, makeCameraInput: { nil }, completion: { values.append($0) })
        await present(scanner); scanner.acceptScannedAddress("exact-public-address?network=taira")
        scanner.acceptScannedAddress("second-address"); await wait { values.count == 1 }
        XCTAssertEqual(values, ["exact-public-address?network=taira"]); XCTAssertNil(host?.presentedViewController)
    }
    func testInlineNoticeUsesTheAccessibleMultilineLabelAndExactMessage() throws {
        let item = WalletInlineNoticeItem("Price unavailable\nTry again later"), cell = WalletInlineNoticeCell(style: .default, reuseIdentifier: "notice")
        XCTAssertTrue(item.cellType == WalletInlineNoticeCell.self); cell.set(item: item, context: nil)
        let label = try XCTUnwrap(descendants(cell.contentView).compactMap { $0 as? UILabel }.first)
        XCTAssertEqual(label.text, item.message); XCTAssertEqual(label.numberOfLines, 0); XCTAssertTrue(label.adjustsFontForContentSizeCategory)
    }
    func testReusedNoticeCellReplacesItsPreviousMessage() throws {
        let cell = WalletInlineNoticeCell(style: .default, reuseIdentifier: "notice")
        cell.set(item: WalletInlineNoticeItem("Previous"), context: nil); cell.set(item: WalletInlineNoticeItem("Current"), context: nil)
        XCTAssertEqual(descendants(cell.contentView).compactMap { ($0 as? UILabel)?.text }, ["Current"])
    }
    func testReadableAttributedTextRepairsOnlyTheLowContrastRunAndKeepsOtherFormatting() throws {
        let input = NSMutableAttributedString(string: "ab")
        input.addAttributes([.foregroundColor: WalletUX.page, .underlineStyle: NSUnderlineStyle.single.rawValue], range: NSRange(location: 0, length: 1))
        input.addAttribute(.foregroundColor, value: WalletUX.foreground, range: NSRange(location: 1, length: 1))
        let output = WalletUX.readableAttributedText(input)
        XCTAssertEqual(output.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, WalletUX.foreground)
        XCTAssertEqual(output.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? UIColor, WalletUX.foreground)
        XCTAssertEqual(output.attribute(.underlineStyle, at: 0, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
        XCTAssertEqual(input.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, WalletUX.page)
    }
    func testAttributedTextWithoutAnExplicitColorKeepsItsAttributesAndString() {
        let input = NSAttributedString(string: "Wallet", attributes: [.kern: 2])
        XCTAssertEqual(WalletUX.readableAttributedText(input), input)
    }
}

@MainActor
final class AccountBackupActionBoundaryTests: RootActionFixtureTests {
    private let words = ["public", "synthetic", "backup", "fixture"]
    private func make(_ mode: AccountCreateViewController.Mode = .view)
        -> (AccountCreateViewController, BackupActionPresenter) {
        let view = AccountCreateViewController()
        let presenter = BackupActionPresenter()
        view.mode = mode
        view.presenter = presenter
        view.localizationManager = LocalizationManager.shared
        mount(UINavigationController(rootViewController: view))
        view.set(mnemonic: words)
        view.set(backupDerivationPath: "//public-fixture")
        XCTAssertEqual(presenter.setups, 1)
        return (view, presenter)
    }
    private func renderedWords(_ view: AccountCreateViewController) -> [String] {
        all(UILabel.self, view.view).compactMap(\.text).filter { words.contains($0) }
    }
    private func soraButton(_ title: String, in view: AccountCreateViewController) throws -> SoramitsuButton {
        try XCTUnwrap(all(SoramitsuButton.self, view.view).first {
            $0.sora.title == title || $0.sora.attributedText?.attributedString.string == title
        })
    }
    private func tapBarAction(_ view: AccountCreateViewController) throws {
        let item = try XCTUnwrap(view.navigationItem.rightBarButtonItem)
        UIApplication.shared.sendAction(try XCTUnwrap(item.action), to: item.target, from: item, for: nil)
    }

    func testContinuingRegistrationClearsTheRevealedPhraseBeforeRouting() throws {
        let (view, presenter) = make(.registration)
        try tap("wallet-backup-reveal", view)
        XCTAssertEqual(renderedWords(view).count, words.count)
        try soraButton(view.mode.nextButtonTitle, in: view).sendActions(for: .touchUpInside)
        XCTAssertEqual(presenter.proceeds, 1)
        XCTAssertTrue(renderedWords(view).isEmpty)
    }

    /// Wallet-stealing malware reads the clipboard, so the phrase screen has no Copy in any mode.
    func testThePhraseScreenOffersNoCopyInAnyMode() throws {
        let copyTitles = [R.string.localizable.commonCopy(preferredLanguages: .currentLocale),
                          R.string.localizable.commonCopied(preferredLanguages: .currentLocale)]
        for mode in [AccountCreateViewController.Mode.view, .registration, .registrationWithoutAccessToGoogle] {
            let (view, _) = make(mode)
            try tap("wallet-backup-reveal", view)
            XCTAssertEqual(renderedWords(view).count, words.count)
            XCTAssertFalse(all(SoramitsuButton.self, view.view).contains {
                copyTitles.contains($0.sora.title ?? "") ||
                    copyTitles.contains($0.sora.attributedText?.attributedString.string ?? "")
            }, "\(mode)")
        }
    }

    func testCopyingTheDerivationPathRequiresARevealedNonemptyPath() throws {
        let (view, _) = make()
        UIPasteboard.general.string = "untouched fixture"
        let copy = try button("Copy derivation path", view)
        XCTAssertTrue(copy.isHidden)
        copy.sendActions(for: .touchUpInside)
        XCTAssertEqual(UIPasteboard.general.string, "untouched fixture")
        try tap("wallet-backup-reveal", view)
        XCTAssertFalse(copy.isHidden)
        copy.sendActions(for: .touchUpInside)
        XCTAssertEqual(UIPasteboard.general.string, "//public-fixture")
        view.set(backupDerivationPath: "")
        copy.sendActions(for: .touchUpInside)
        XCTAssertEqual(UIPasteboard.general.string, "//public-fixture")
        // The part after `///` is a password: the path is shown but never copied.
        view.set(backupDerivationPath: "//public-fixture///synthetic-password")
        XCTAssertTrue(copy.isHidden)
        copy.sendActions(for: .touchUpInside)
        XCTAssertEqual(UIPasteboard.general.string, "//public-fixture")
    }

    func testGoogleBackupHidesThePhraseAndDisablesDuplicateRequestsUntilLoadingEnds() throws {
        let (view, presenter) = make(.registrationWithoutAccessToGoogle)
        try tap("wallet-backup-reveal", view)
        let google = try soraButton(R.string.localizable.onboardingContinueWithGoogle(preferredLanguages: .currentLocale), in: view)
        XCTAssertFalse(google.isHidden)
        google.sendActions(for: .touchUpInside)
        XCTAssertEqual(presenter.googleBackups, 1)
        XCTAssertTrue(renderedWords(view).isEmpty)
        XCTAssertFalse(google.isUserInteractionEnabled)
        XCTAssertFalse(view.loadingView.isHidden)
        view.hideLoading()
        XCTAssertTrue(google.isUserInteractionEnabled)
        XCTAssertTrue(view.loadingView.isHidden)
        view.showLoading()
        XCTAssertFalse(view.loadingView.isHidden)
    }

    func testCancellingTheSkipWarningKeepsTheBackupFlowOpen() async throws {
        let (view, presenter) = make(.registrationWithoutAccessToGoogle)
        try tapBarAction(view)
        await wait { view.presentedViewController is UIAlertController }
        let warning = try alert(view)
        XCTAssertEqual(warning.actions.filter { $0.style == .destructive }.count, 1)
        try await choose(R.string.localizable.commonCancel(preferredLanguages: .currentLocale), view)
        XCTAssertEqual(presenter.skips, 0)
        XCTAssertTrue(view.navigationController?.topViewController === view)
    }

    func testSkipRequiresConfirmationBeforeThePresenterProceeds() async throws {
        let (view, presenter) = make(.registrationWithoutAccessToGoogle)
        try tapBarAction(view)
        await wait { view.presentedViewController is UIAlertController }
        XCTAssertEqual(presenter.skips, 0)
        try await choose(R.string.localizable.importAccountNotBackedUpAlertActionTitle(preferredLanguages: .currentLocale), view)
        XCTAssertEqual(presenter.skips, 1)
    }

    func testRetainedBackupInfoAndForegroundActionsReachThePresenter() throws {
        let (view, presenter) = make()
        try tapBarAction(view)
        XCTAssertEqual(presenter.infos, 1)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertEqual(presenter.foregrounds, 1)
        XCTAssertTrue(renderedWords(view).isEmpty)
    }

    func testLeavingTheScreenClearsThePhraseAndTraitChangesDoNotRevealItAgain() throws {
        let (view, _) = make()
        try tap("wallet-backup-reveal", view)
        XCTAssertEqual(renderedWords(view).count, words.count)
        view.viewWillDisappear(false)
        XCTAssertTrue(renderedWords(view).isEmpty)
        view.traitCollectionDidChange(UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraLarge))
        XCTAssertTrue(renderedWords(view).isEmpty)
    }
}

private final class BackupActionPresenter: AccountCreatePresenterProtocol {
    var setups = 0, infos = 0, proceeds = 0, foregrounds = 0, skips = 0, googleBackups = 0
    func setup() { setups += 1 }
    func activateInfo() { infos += 1 }
    func proceed() { proceeds += 1 }
    func restoredApp() { foregrounds += 1 }
    func skip() { skips += 1 }
    func backupToGoogle() { googleBackups += 1 }
}

extension TairaFaucetAppTests {
    private func journalURL(_ directory: URL, account: String) -> URL {
        let name = SHA256.hash(data: Data((TairaClient.networkLiteral + "\n" + account).utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json")
    }
    private func savePending(_ directory: URL, account: String, network: String = TairaClient.networkLiteral,
                             hash: String = String(repeating: "b", count: 64), amount: String = "25000") throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let value = TairaFaucetService.PendingClaim(network: network, account: account, transactionHash: hash, amount: amount)
        try JSONEncoder().encode(value).write(to: journalURL(directory, account: account))
    }
    private func claimFixture(mode: FaucetPersistenceFixture.Mode = .applied) throws -> FaucetPersistenceFixture {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("VendorPackages/NexusTransferCodec/Tests/NexusTransferCodecTests/faucet-prepared.json"))
        return try FaucetPersistenceFixture(data: data, mode: mode)
    }
    func testFreshFaucetClaimPersistsBeforeDispatchAndClearsAfterApplied() async throws {
        let fixture = try claimFixture(), account = try account()
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        let outcome = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira),
            contextIsCurrent: { true }, progress: { await fixture.record($0) })
        XCTAssertEqual(outcome.state, .applied(blockHeight: 73))
        let pending = try await service.hasPending(account: account.address)
        XCTAssertFalse(pending)
        let requests = await fixture.requests(), phases = await fixture.phases()
        XCTAssertEqual(phases, ["preparing", "submitting", "checking"])
        XCTAssertEqual(requests.filter { $0.url?.path == "/v1/accounts/faucet" }.count, 1)
        XCTAssertEqual(requests.last?.httpMethod, "GET")
    }
    func testFreshRejectedFaucetClaimClearsItsPendingRecord() async throws {
        let fixture = try claimFixture(mode: .rejected), account = try account()
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        let result = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira),
            contextIsCurrent: { true }, progress: { _ in })
        guard case .rejected = result.state else { return XCTFail("Rejected claim was not terminal") }
        let pending = try await service.hasPending(account: account.address); XCTAssertFalse(pending)
    }
    func testFaucetRateLimitClearsOnlyTheUndispatchedPendingClaim() async throws {
        let fixture = try claimFixture(mode: .rateLimited), account = try account()
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        do { _ = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira), contextIsCurrent: { true }, progress: { _ in }); XCTFail("Rate limit ignored") }
        catch { XCTAssertEqual(error as? TairaFaucetClient.Failure, .rateLimited(retryAfterSeconds: 75)) }
        let pending = try await service.hasPending(account: account.address); XCTAssertFalse(pending)
    }
    func testFaucetExpiredPreparedClaimIsRemovedWithoutDispatch() async throws {
        let fixture = try claimFixture(), account = try account()
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        do { _ = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira), contextIsCurrent: { true }, progress: { phase in
            if case .submitting = phase { fixture.clock.advance() }
        }); XCTFail("Expired claim dispatched") }
        catch { XCTAssertEqual(error as? TairaFaucetClient.Failure, .expired) }
        let pending = try await service.hasPending(account: account.address); XCTAssertFalse(pending)
        let requests = await fixture.requests(); XCTAssertFalse(requests.contains { $0.url?.path == "/v1/accounts/faucet" })
    }
    func testFaucetInvalidStatusKeepsThePersistedHashForReadOnlyRecovery() async throws {
        let fixture = try claimFixture(mode: .invalidStatus), account = try account()
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        do { _ = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira), contextIsCurrent: { true }, progress: { _ in }); XCTFail("Invalid status accepted") }
        catch { XCTAssertEqual(error as? TairaFaucetClient.Failure, .invalidResponse) }
        let pending = try await service.hasPending(account: account.address); XCTAssertTrue(pending)
        let record = try JSONDecoder().decode(TairaFaucetService.PendingClaim.self, from: Data(contentsOf: journalURL(fixture.directory, account: account.address)))
        XCTAssertEqual(record.transactionHash, fixture.hash)
    }
    /// A lost claim, by an earlier version (its file's date tells the age) and by this one: "Check faucet request"
    /// ends it long after its expiry and leaves a fresh one alone, and the next tap makes a new claim.
    func testAClaimTheNetworkNeverTookIsLetGoLongAfterItsExpiry() async throws {
        let account = try account(), configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let hour: UInt64 = 3_600_000, now: UInt64 = 1_793_578_885_193
        for (age, dated, isGone) in [(hour, false, true), (hour, true, true), (110_000, false, false), (110_000, true, false)] {
            let fixture = try claimFixture(mode: .missing)
            defer { fixture.remove() }
            var record: [String: Any] = ["network": TairaClient.networkLiteral, "account": account.address,
                                         "transactionHash": String(repeating: "b", count: 64), "amount": "25000"]
            if dated { record["expiresAt"] = now - age + 100_000 }
            let file = journalURL(fixture.directory, account: account.address)
            try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: record).write(to: file)
            let saved = Date(timeIntervalSince1970: TimeInterval(dated ? now : now - age) / 1000)
            try FileManager.default.setAttributes([.modificationDate: saved], ofItemAtPath: file.path)
            let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory, checkTimeout: 2.5)
            let outcome = try await service.request(account: account, configuration: configuration,
                                                    contextIsCurrent: { true }, progress: { _ in })
            XCTAssertEqual(outcome.state, isGone ? .neverIncluded : .pending, "age \(age), dated \(dated)")
            let pending = try await service.hasPending(account: account.address)
            XCTAssertEqual(pending, !isGone, "age \(age), dated \(dated)")
            let requests = await fixture.requests()
            XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" }, "a check only reads")
        }
    }
    func testFaucetContextChangedAfterPreparationCannotPersistOrSubmit() async throws {
        let fixture = try claimFixture(), account = try account(), checks = FaucetContextChecks()
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        do { _ = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira), contextIsCurrent: { await checks.firstOnly() }, progress: { _ in }); XCTFail("Stale wallet submitted") }
        catch { guard case TairaFaucetService.Failure.wrongAccount = error else { return XCTFail("Unexpected error: \(error)") } }
        let pending = try await service.hasPending(account: account.address); XCTAssertFalse(pending)
        let requests = await fixture.requests(); XCTAssertFalse(requests.contains { $0.url?.path == "/v1/accounts/faucet" })
    }
    func testFaucetContextAlreadyStaleMakesNoNetworkRequests() async throws {
        let fixture = try claimFixture(), account = try account()
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        do { _ = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira), contextIsCurrent: { false }, progress: { _ in XCTFail("Unexpected progress") }); XCTFail("Stale wallet admitted") }
        catch { guard case TairaFaucetService.Failure.wrongAccount = error else { return XCTFail("Unexpected error: \(error)") } }
        let requests = await fixture.requests(); XCTAssertTrue(requests.isEmpty)
    }
    func testFaucetCancellationAfterPreparationDoesNotPersistOrSubmit() async throws {
        let fixture = try claimFixture(), account = try account(), config = try XCTUnwrap(NexusNetworkConfiguration.taira)
        defer { fixture.remove() }
        let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
        let task = Task {
            try await service.request(account: account, configuration: config, contextIsCurrent: { true }, progress: { phase in
                if case .submitting = phase { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        do { _ = try await task.value; XCTFail("Cancelled claim submitted") } catch is CancellationError { }
        let pending = try await service.hasPending(account: account.address); XCTAssertFalse(pending)
        let requests = await fixture.requests(); XCTAssertFalse(requests.contains { $0.url?.path == "/v1/accounts/faucet" })
    }
    func testFaucetCorruptAndOversizedJournalCannotStartAnotherClaim() async throws {
        let fixture = try claimFixture(), account = try account()
        defer { fixture.remove() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        for bytes in [Data("invalid".utf8), Data(repeating: 32, count: 4097)] {
            try bytes.write(to: journalURL(fixture.directory, account: account.address))
            let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
            do { _ = try await service.request(account: account, configuration: XCTUnwrap(NexusNetworkConfiguration.taira), contextIsCurrent: { true }, progress: { _ in XCTFail("Damaged journal must not prepare") }); XCTFail("Damaged journal ignored") }
            catch { guard case TairaFaucetService.Failure.unreadableRequest = error else { return XCTFail("Unexpected error: \(error)") } }
        }
        let requests = await fixture.requests(); XCTAssertTrue(requests.isEmpty)
    }
    func testFaucetJournalRejectsWrongNetworkAmountAndHash() async throws {
        let fixture = try claimFixture(), account = try account()
        defer { fixture.remove() }
        for values in [("wrong", "25000", String(repeating: "b", count: 64)), (TairaClient.networkLiteral, "1", String(repeating: "b", count: 64)), (TairaClient.networkLiteral, "25000", "invalid")] {
            try savePending(fixture.directory, account: account.address, network: values.0, hash: values.2, amount: values.1)
            let service = TairaFaucetService(client: fixture.client(), directory: fixture.directory)
            do { _ = try await service.hasPending(account: account.address); XCTFail("Invalid claim accepted") }
            catch { guard case TairaFaucetService.Failure.unreadableRequest = error else { return XCTFail("Unexpected error: \(error)") } }
        }
    }
}
private actor FaucetContextChecks {
    private var count = 0
    func firstOnly() -> Bool { count += 1; return count == 1 }
}
private final class FaucetFixtureClock: @unchecked Sendable {
    private let lock = NSLock()
    private var expired = false
    func advance() { lock.lock(); expired = true; lock.unlock() }
    func now() -> UInt64 { lock.lock(); defer { lock.unlock() }; return expired ? 1_793_579_085_193 : 1_793_578_885_193 }
}
private actor FaucetFixtureRecords {
    var requests: [URLRequest] = [], phases: [String] = []
    func append(_ request: URLRequest) { requests.append(request) }
    func append(_ phase: TairaFaucetService.Phase) { switch phase { case .preparing: phases.append("preparing"); case .submitting: phases.append("submitting"); case .checking: phases.append("checking") } }
}
private final class FaucetPersistenceFixture: @unchecked Sendable {
    enum Mode { case applied, rejected, rateLimited, invalidStatus, missing }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let clock = FaucetFixtureClock()
    let hash: String, prepared: Data, policy: Data, puzzle: Data, status: Data
    let mode: Mode
    private let records = FaucetFixtureRecords()
    init(data: Data, mode: Mode) throws {
        prepared = data; self.mode = mode
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        hash = try XCTUnwrap(root["transaction_hash_hex"] as? String)
        policy = try JSONSerialization.data(withJSONObject: ["schema_version": 1, "network_id": TairaClient.networkLiteral,
            "network_prefix": 369, "authority": Self.faucet, "asset_definition_id": TairaClient.xorDefinition, "amount": TairaFaucetClient.amount])
        puzzle = try JSONSerialization.data(withJSONObject: ["algorithm": "scrypt-leading-zero-bits-v1", "network_id": TairaClient.networkLiteral,
            "chain_discriminant": 369, "difficulty_bits": 8, "anchor_height": 10085, "anchor_block_hash_hex": String(repeating: "01", count: 32),
            "challenge_salt_hex": NSNull(), "scrypt_log_n": 13, "scrypt_r": 8, "scrypt_p": 1, "max_anchor_age_blocks": 6])
        status = try JSONSerialization.data(withJSONObject: ["hash": hash, "scope": "global", "resolved_from": mode == .invalidStatus ? "cache" : "state",
            "status": ["kind": mode == .rejected ? "Rejected" : "Applied", "block_height": 73]])
    }
    func remove() { try? FileManager.default.removeItem(at: directory) }
    func requests() async -> [URLRequest] { await records.requests }
    func phases() async -> [String] { await records.phases }
    func record(_ phase: TairaFaucetService.Phase) async { await records.append(phase) }
    func client() -> TairaFaucetClient {
        TairaFaucetClient(scrypt: { nonce, _, _, _, _ in Data(repeating: nonce == Data([0x38, 0, 0, 0, 0, 0, 0, 0]) ? 0 : 255, count: 32) }, transport: { [self] request, _ in
            await records.append(request)
            switch request.url?.path {
            case "/v1/accounts/faucet/policy": return .init(data: policy)
            case "/v1/accounts/faucet/puzzle": return .init(data: puzzle)
            case "/v1/accounts/faucet/prepare": return .init(data: prepared)
            case "/v1/accounts/faucet":
                XCTAssertEqual(request.httpBody, prepared)
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                XCTAssertEqual(files.count, 1, "Persist the exact claim before dispatch")
                let saved = try JSONDecoder().decode(TairaFaucetService.PendingClaim.self, from: Data(contentsOf: XCTUnwrap(files.first)))
                XCTAssertEqual(saved.transactionHash, hash)
                if mode == .rateLimited { return .init(data: Data(), statusCode: 429, retryAfterSeconds: 75) }
                return .init(data: Data("{}".utf8), statusCode: 202)
            case "/v1/pipeline/transactions/status":
                return mode == .missing ? .init(data: Data(), statusCode: 404) : .init(data: status)
            default: XCTFail("Unexpected request"); throw URLError(.badURL)
            }
        }, clock: { [clock] in clock.now() }, requestID: { "6ddfcc7d143e4c88a6232812ab8de1d45038167b3baf4aedae245d6f534824f4" },
           authority: Self.faucet, authorityID: (try? IrohaAddressCodec.parse(Self.faucet).accountID?.bytes) ?? Data())
    }
    /// The test faucet that signed `faucet-prepared.json`; see the package's UPSTREAM.json.
    private static let faucet = "testQｴtｵ9ｳKvﾑkﾔﾀuwiﾕn7ｼYｼYﾅfSﾙﾊSEﾑｼmrﾈHﾍVﾂwﾃﾓ2ﾙｸwzﾌFﾁﾌ5ｶ5ﾗﾘ8csｱVWPPTR"
}

// MARK: - Every screen fits its window

/// Counts the constraints Auto Layout had to break. UIKit gets out of a conflict by dropping one
/// constraint and logging it; which one it drops is its own choice, and every recovery costs layout time.
enum BrokenConstraints {
    private static var installed = false
    private(set) static var log: [String] = []
    /// Who was laying out when the first constraint of a run broke.
    private(set) static var firstStack: [String] = []

    static func install() {
        guard !installed else { return }
        installed = true
        let selector = NSSelectorFromString("engine:willBreakConstraint:dueToMutuallyExclusiveConstraints:")
        guard let method = class_getInstanceMethod(UIView.self, selector) else { return }
        typealias Original = @convention(c) (AnyObject, Selector, AnyObject, AnyObject, AnyObject) -> Void
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let block: @convention(block) (AnyObject, AnyObject, AnyObject, AnyObject) -> Void = { view, engine, constraint, others in
            if BrokenConstraints.log.isEmpty {
                BrokenConstraints.firstStack = Thread.callStackSymbols.dropFirst(2).prefix(28).map {
                    $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ")
                }
            }
            BrokenConstraints.log.append(String(describing: constraint))
            original(view, selector, engine, constraint, others)
        }
        method_setImplementation(method, imp_implementationWithBlock(block))
    }

    static func reset() {
        log = []
        firstStack = []
    }
}

/// What "fits" means for a screen laid out in a window: nothing a person reads or taps hangs over the
/// window's sides, no label is cut short, a text field keeps room to type in, a button holds its own title,
/// the screen's main button is as wide as its column, and in a wide window nothing to tap or type in is
/// wider than the readable column.
enum ScreenFit {
    static func problems(in window: UIWindow) -> [String] {
        // A card that is coming in lies back (LitDepth), and its rows below the page's edge get wider. Where things
        // stand is the point here. LitMaterialsTests keeps what shows of such a card inside its margin.
        func standUp(_ view: UIView) {
            view.layer.sublayerTransform = CATransform3DIdentity
            view.subviews.forEach(standUp)
        }
        standUp(window)
        var found: [String] = []
        let width = window.bounds.width
        let column = min(width, LayoutCanvas.readableWidth)

        func text(in view: UIView) -> String? {
            if let label = view as? UILabel, let text = label.text, !text.isEmpty { return text }
            for child in view.subviews where !child.isHidden {
                if let found = text(in: child) { return found }
            }
            return nil
        }
        func name(_ view: UIView) -> String {
            var parts = [String(describing: type(of: view))]
            if let id = view.accessibilityIdentifier, !id.isEmpty { parts.append("#" + id) }
            if let text = text(in: view) { parts.append("\"" + String(text.prefix(26)) + "\"") }
            return parts.joined(separator: " ")
        }
        func place(_ frame: CGRect) -> String {
            String(format: "x %.0f…%.0f, %.0f wide", frame.minX, frame.maxX, frame.width)
        }
        func note(_ rule: String, _ view: UIView, _ frame: CGRect, _ more: String = "") {
            found.append(rule + ": " + name(view) + " (" + place(frame) + ")" + (more.isEmpty ? "" : " " + more))
        }
        func walk(_ view: UIView, sideways: Bool, control: UIControl?) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            let kind = String(describing: type(of: view))
            // What UIKit builds for its own bars, keyboards and effects is its business.
            if view is UINavigationBar || view is UITabBar || view is UISearchBar || view is UIVisualEffectView
                || kind.hasPrefix("_UI") || kind.hasPrefix("UIKeyboard") || kind.hasPrefix("UIInput")
                || kind.hasPrefix("UIRemote") || kind.hasPrefix("UITextSelection") { return }
            let frame = view.convert(view.bounds, to: window)
            let inWindow = frame.maxX > 0.5 && frame.minX < width - 0.5
            let readsOrTaps = view is UIControl || view is UITextView
                || ((view as? UILabel)?.text?.isEmpty == false)
            if readsOrTaps, inWindow, !sideways, frame.width > 0, frame.minX < -0.5 || frame.maxX > width + 0.5 {
                note("over the side", view, frame)
            }
            // Wholly past a side is no better than hanging over it.
            if readsOrTaps, !inWindow, !sideways, frame.width > 0, frame.height > 0 {
                note("off the side", view, frame)
            }
            if let label = view as? UILabel, let string = label.text, !string.isEmpty, frame.width > 0, inWindow,
               !(view.superview is UITextField) {
                let free = CGRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
                let oneLine = label.textRect(forBounds: free, limitedToNumberOfLines: 1).width
                let middle = label.lineBreakMode == .byTruncatingMiddle || label.lineBreakMode == .byTruncatingHead
                // A label that draws its own text (links) does not answer for its size this way.
                if !oneLine.isFinite || oneLine > 100_000 {
                } else if label.numberOfLines == 1 {
                    let shrinks = label.adjustsFontSizeToFitWidth ? max(label.minimumScaleFactor, 0.5) : 1
                    if oneLine * shrinks > label.bounds.width + 1, !middle {
                        note("cut short", view, frame, String(format: "needs %.0f", oneLine))
                    }
                } else {
                    let column = CGRect(x: 0, y: 0, width: label.bounds.width, height: CGFloat.greatestFiniteMagnitude)
                    let all = label.textRect(forBounds: column, limitedToNumberOfLines: 0).height
                    let allowed = label.textRect(forBounds: column, limitedToNumberOfLines: label.numberOfLines).height
                    if all.isFinite, allowed.isFinite, all > allowed + 1 || allowed > label.bounds.height + 1.5 {
                        note("cut short", view, frame, String(format: "needs %.0f high, has %.0f", all, label.bounds.height))
                    }
                }
                if let control, !sideways {
                    let home = control.convert(control.bounds, to: window)
                    if frame.minX < home.minX - 1 || frame.maxX > home.maxX + 1 {
                        note("title outside its button", control, home, String(format: "title %.0f wide", frame.width))
                    }
                }
            }
            if let field = view as? UITextField, inWindow, frame.width < 44 {
                note("no room to type", field, frame)
            }
            // A tall button with a small side inset is a screen's main button; a pill has a wide one. A button
            // that takes no touches (the symbol drawn on the token pad, which takes them) is no main button.
            if let button = view as? SoramitsuButton, inWindow, frame.height >= 48, button.isUserInteractionEnabled,
               let inset = button.sora.horizontalOffset, inset <= LayoutCanvas.pageMargin,
               text(in: button) != nil, frame.width < column * 0.6 {
                note("main button narrower than its column", button, frame)
            }
            if width > LayoutCanvas.readableWidth, !sideways, frame.height < 300,
               view is UIControl || view is UITextView, frame.width > LayoutCanvas.readableWidth + 1 {
                note("wider than the readable column", view, frame)
            }
            var scrollsSideways = sideways
            if let scroll = view as? UIScrollView, scroll.contentSize.width > scroll.bounds.width + 1 { scrollsSideways = true }
            let inner = (view as? UIControl) ?? control
            if view is UITextField || view is UITextView || view is UISwitch || view is UISegmentedControl
                || view is UIDatePicker || view is UIPickerView { return }
            for child in view.subviews { walk(child, sideways: scrollsSideways, control: inner) }
        }
        walk(window, sideways: false, control: nil)
        // The same view can be reached twice through reused cells: say each thing once.
        var seen = Set<String>()
        return found.filter { seen.insert($0).inserted }
    }
}

/// The screens with something to tap or type in, laid out with invented data at every size the wallet
/// ships for (iPhone SE, a 393-point iPhone, iPhone 16 Pro Max, iPad) in English and Japanese.
@MainActor
final class ScreenFitTests: XCTestCase {
    struct Device {
        let name: String
        let size: CGSize
        let insets: UIEdgeInsets
    }

    static let devices = [
        Device(name: "375x667", size: CGSize(width: 375, height: 667), insets: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)),
        Device(name: "393x852", size: CGSize(width: 393, height: 852), insets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)),
        Device(name: "402x874", size: CGSize(width: 402, height: 874), insets: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)),
        Device(name: "440x956", size: CGSize(width: 440, height: 956), insets: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)),
        Device(name: "820x1180", size: CGSize(width: 820, height: 1180), insets: UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0))
    ]

    struct Screen {
        let name: String
        let make: () throws -> UIViewController
        /// Gallery only: what is done once the screen is in the simulator's window (a keyboard brought up,
        /// a list scrolled to its end), before its picture is taken.
        var onScreen: (@MainActor (UIViewController) async -> Void)? = nil
    }

    private var windows: [UIWindow] = []
    private var language: String?
    private var theme: SoramitsuThemeMode?
    private var previousWindow: UIWindow?
    /// What a screen needs kept alive while it is shown (the home's host): let go when its window closes.
    private static var fixtures: [AnyObject] = []

    override func setUp() async throws {
        try await super.setUp()
        language = LocalizationManager.shared.selectedLocalization
        theme = SoramitsuUI.shared.themeMode
        previousWindow = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        SoramitsuUI.shared.themeMode = .manual(.light)
        BrokenConstraints.install()
    }

    override func tearDown() async throws {
        windows.forEach { $0.isHidden = true; $0.rootViewController = nil }
        windows = []
        WalletDisplay.canvasOverride = nil
        if let language { LocalizationManager.shared.selectedLocalization = language }
        if let theme { SoramitsuUI.shared.themeMode = theme }
        previousWindow?.makeKeyAndVisible()
        try await super.tearDown()
    }

    // MARK: The screens

    private static let address = "cnVkoGs3rEMqLqY27c2nfVXJRGdzNJk2ns78DcqtppaSRe8qm"

    /// A screen the app presents over the wallet: on a page of its own, in a navigation bar.
    private static func presented(_ screen: UIViewController) -> UIViewController {
        let container = BlurViewController()
        let navigation = UINavigationController(rootViewController: screen)
        navigation.navigationBar.backgroundColor = .clear
        container.add(navigation)
        return container
    }

    private static func swap(filled: Bool) -> UIViewController {
        let model = StoreSwapPresentation()
        let swap = PolkaswapViewController(viewModel: model)
        model.view = swap
        swap.loadViewIfNeeded()
        if filled {
            swap.updateFirstAsset(symbol: "XOR", image: R.image.soraLogoBig())
            swap.updateSecondAsset(symbol: "PSWAP", image: PortfolioGlyphs.flowerImage(size: 28))
            swap.updateMiddleButton(isEnabled: true)
            swap.updateFirstAsset(balance: "799,994.877 ($1,234,567.89)")
            swap.updateSecondAsset(balance: "12,345,678.123456 ($98,765.43)")
            swap.set(firstAmountText: "123456.123456789")
            swap.set(secondAmountText: "98765432.123456789")
            swap.updateFirstAsset(fiatText: "$1,234,567.89")
            swap.updateSecondAsset(fiatText: "$1,234,560.12")
            swap.update(selectedMarket: LiquiditySourceType.smart.displayTitle)
            swap.update(details: FitSwapQuote().details(large: true))
            swap.updateWarinignView(model: WarningViewModelFactory().insufficientBalanceViewModel(feeAssetSymbol: "XOR", feeAmount: FitSwapQuote.largeFee, isHidden: false))
            swap.setupButton(isEnabled: true)
        }
        return presented(swap)
    }

    private static func swapQuote() -> UIViewController {
        let model = StoreSwapPresentation()
        let swap = PolkaswapViewController(viewModel: model)
        model.view = swap
        swap.loadViewIfNeeded()
        swap.updateFirstAsset(symbol: "XOR", image: R.image.soraLogoBig())
        swap.updateSecondAsset(symbol: "PSWAP", image: PortfolioGlyphs.flowerImage(size: 28))
        swap.updateFirstAsset(balance: "2,540 ($254.00)")
        swap.updateSecondAsset(balance: "800 ($10.00)")
        swap.set(firstAmountText: "125")
        swap.set(secondAmountText: "1000")
        swap.updateFirstAsset(fiatText: "$12.50")
        swap.updateSecondAsset(fiatText: "$12.50")
        swap.updateMiddleButton(isEnabled: true)
        swap.update(selectedMarket: LiquiditySourceType.smart.displayTitle)
        swap.update(details: FitSwapQuote().details())
        swap.setupButton(isEnabled: true)
        return presented(swap)
    }

    private static func sendAmount(showRecipient: Bool = false) -> UIViewController {
        let model = StoreAmountPresentation()
        let screen = InputAssetAmountViewController(viewModel: model)
        screen.loadViewIfNeeded()
        screen.updateFirstAsset(symbol: "XOR", image: R.image.soraLogoBig())
        screen.updateFirstAsset(balance: "799,994.877 ($1,234,567.89)")
        screen.updateFirstAsset(fiatText: "$1,234,567.89")
        screen.updateRecipientView(with: address)
        screen.set(firstAmountText: "123456.123456789")
        screen.show(fee: "0.0007 XOR")
        screen.show(step: .ready)
        if showRecipient {
            model.inputedFirstAmount = Decimal(string: "123456.123456789")!
            screen.recipientCard.chosenView.sendActions(for: .touchUpInside)
        }
        return presented(screen)
    }

    private enum SendForm { case empty, networks, otherNetwork, checking, short, similar }

    private static func sendForm(_ form: SendForm) -> UIViewController {
        let search = StoreContactsPresentation()
        let model = StoreAmountPresentation(recipientSearch: search)
        let screen = InputAssetAmountViewController(viewModel: model)
        fixtures.append(search)
        let recents: [SendRecipientRow] = [
            .choice(SendRecipientChoice(address: address, name: "Savings") {}),
            .choice(SendRecipientChoice(address: "cnUVLAjzRsrXrzEiqjxMpBwvb6YgdBy8DKibonvZgtcQY5ZKe", name: nil) {})
        ]
        search.rows = form == .otherNetwork
            ? [.note(SendRecipientNote(text: WalletUX.format("%@ address", "Taira"), actionTitle: WalletUX.format("Send on %@", "Taira")) {})]
            : recents
        screen.loadViewIfNeeded()
        screen.updateFirstAsset(symbol: "XOR", image: R.image.soraLogoBig())
        screen.updateFirstAsset(balance: form == .checking ? WalletUX.text("Loading…") : "12,345.678 ($1,234.56)")
        screen.updateFirstAsset(fiatText: "$0")
        switch form {
        case .similar:
            let similar = String(address.prefix(8)) + "1284Bx79sqy11eWhwJmG2WpFmQgYk32Lp" + address.suffix(8)
            search.setupItems?([.choice(SendRecipientChoice(address: address, name: "Savings") {}),
                                .choice(SendRecipientChoice(address: similar, name: "Savings") {})])
            screen.show(step: .needsRecipient)
        case .empty:
            screen.show(step: .needsRecipient)
        case .networks:
            screen.show(fee: "0.0007 XOR")
            screen.show(step: .needsRecipient)
        case .otherNetwork:
            screen.recipientCard.setText("testQﾌrPSmｱxｱ2ﾒﾃｷoﾗiWｴﾚAｵ4EwBtﾎｴSｻjﾂ6ﾇG3ｷｺﾐﾅﾑb79bHUDｳfWNﾜヰﾓKﾏrSXJRLXN")
            search.setupItems?(search.rows)
            screen.show(step: .needsRecipient)
        case .checking:
            screen.recipientImage = { _ in NexusSora2Presentation.recipientImage }
            screen.updateRecipientView(with: "testQﾌrPSmｱxｱ2ﾒﾃｷoﾗiWｴﾚAｵ4EwBtﾎｴSｻjﾂ6ﾇG3ｷｺﾐﾅﾑb79bHUDｳfWNﾜヰﾓKﾏrSXJRLXN")
            screen.show(step: .checking)
        case .short:
            screen.updateRecipientView(with: address)
            screen.set(firstAmountText: "99999")
            screen.updateFirstAsset(fiatText: R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale))
            screen.updateFirstAsset(state: .fail, amountColor: .statusError, fiatColor: .statusError)
            screen.show(step: .notEnough("XOR"))
        }
        if form != .empty, form != .short, form != .similar {
            let taira = WalletNetworkDirectory.current.tag(for: .taira, main: .sora2)?.title
            screen.networkPills.show([SendNetworkOption(network: .sora2, title: "SORA2", tag: nil),
                                      SendNetworkOption(network: .taira, title: "Taira", tag: taira)],
                                     selected: form == .checking ? .taira : .sora2)
        }
        return presented(screen)
    }

    private static func sendReview(precise: Bool = false) -> UIViewController {
        presented(ConfirmViewController(viewModel: FitSendReviewModel(address: address, precise: precise)))
    }

    private static func sendStatus(_ step: SendStatusStep, precise: Bool = false) -> UIViewController {
        let value = precise ? "123,456.123456789123456789 XOR" : "12.5 XOR"
        let content = SendStatusContent(amount: value, tokenImage: R.image.soraLogoBig(), recipient: address)
        let screen = SendStatusViewController(content: content, sendSound: SendSound(play: { _ in }))
        screen.onDetails = {}
        screen.show(step)
        return presented(screen)
    }

    private static func choice(_ network: NetworkId, balance: String?) -> WalletNetworkChoice {
        let account = NetworkAccount(walletId: "fixture", networkId: network, derivationVersion: 1,
                                     publicKey: Data(repeating: 1, count: 32), address: address)
        return WalletNetworkChoice(account: account, network: WalletNetworkDirectory.current.info(network),
                                   tag: WalletNetworkDirectory.current.tag(for: network, main: .sora2),
                                   balance: balance, unavailableReason: nil)
    }

    private static func receiveCode(request: Bool = false) throws -> UIViewController {
        let publicKey = Data(repeating: 0x42, count: 32)
        let address = try SS58AddressFactory().address(fromAccountId: publicKey, type: SNAddressType(chain: .sora))
        let encoder = WalletQREncoder(networkType: SNAddressType(chain: .sora), publicKey: publicKey, username: "Public demo wallet")
        if request {
            let model = ReceiveViewModel(
                qrService: WalletQRService(operationFactory: WalletQROperationFactory(), encoder: encoder),
                sharingFactory: AccountShareFactory(address: address, assets: [], localizationManager: LocalizationManager.shared),
                accountId: publicKey.toHex(), address: address, selectedAsset: SwapReviewAssets().assets[0],
                amount: AmountDecimal(value: Decimal(string: "12.500000000000000001")!),
                fiatService: nil, assetProvider: nil, assetManager: nil)
            let screen = ReceiveViewController(viewModel: model)
            model.view = screen
            return presented(screen)
        }
        let payload = try encoder.encode(receiverInfo: ReceiveInfo(accountId: publicKey.toHex(),
            assetId: WalletAssetId.xor.rawValue, amount: nil, details: ""))
        let operation = WalletQROperationFactory().createCreationOperation(for: payload, qrSize: CGSize(width: 300, height: 300))
        operation.start()
        let image = try XCTUnwrap(operation.result).get()
        return presented(GenerateQRViewController(viewModel: StoreReceivePresentation(address: address, image: image)))
    }

    private static func quoteToggle(in view: UIView) -> UIButton? {
        if view.accessibilityIdentifier == "swap.details" { return view as? UIButton }
        return view.subviews.lazy.compactMap { quoteToggle(in: $0) }.first
    }

    private static func confirm(large: Bool = false) -> UIViewController {
        let model = FitConfirmModel(large: large)
        return presented(ConfirmViewController(viewModel: model))
    }

    private static func phrase() -> UIViewController {
        let backup = AccountCreateViewController()
        backup.localizationManager = LocalizationManager.shared
        backup.mode = .view
        backup.presenter = NeonBackupVisualPresenter()
        backup.loadViewIfNeeded()
        backup.set(mnemonic: Array(repeating: "abandon", count: 11) + ["about"])
        backup.set(backupDerivationPath: "//public-preview")
        return UINavigationController(rootViewController: backup)
    }

    private static func rawSeed() -> UIViewController {
        let seed = AccountExportRawSeedViewController()
        seed.localizationManager = LocalizationManager.shared
        seed.presenter = NeonRawSeedVisualPresenter()
        seed.loadViewIfNeeded()
        seed.set(rawSeed: "0x" + String(repeating: "0123456789abcdef", count: 4), derivationPath: "//public-preview")
        return UINavigationController(rootViewController: seed)
    }

    private static func importPhrase() -> UIViewController {
        let controller = ImportAccountViewController()
        let presenter = AccountImportPresenter(sourceType: .mnemonic, config: ApplicationConfig.shared)
        presenter.view = controller
        presenter.didReceiveAccountImport(metadata: AccountImportMetadata(
            availableSources: AccountImportSource.allCases, defaultSource: .mnemonic,
            availableNetworks: [.sora], defaultNetwork: .sora,
            availableCryptoTypes: CryptoType.allCases, defaultCryptoType: .sr25519))
        controller.loadViewIfNeeded()
        objc_setAssociatedObject(controller, &presenterKey, presenter, .OBJC_ASSOCIATION_RETAIN)
        return UINavigationController(rootViewController: controller)
    }

    private static var presenterKey = 0

    private static func accountName() -> UIViewController {
        let controller = SetupAccountNameViewController()
        controller.loadViewIfNeeded()
        controller.set(viewModel: InputViewModel(inputHandler: InputHandler(value: "Audit imported phrase", required: false,
            predicate: NSPredicate.notEmpty, processor: ByteLengthProcessor.username)))
        return UINavigationController(rootViewController: controller)
    }

    private static func recovery() -> UIViewController {
        let screen = WalletRecoveryViewController(reason: nil, onRetry: {}, onSetAside: {}, onRestore: { _ in })
        screen.loadViewIfNeeded()
        screen.apply(WalletRecoveryState.recovery(retryable: true, accountsMissingKeys: 1, accountsWithPhrase: 1,
                                                  retainedPinUsable: true).options)
        return screen
    }


    // MARK: Explore, the token picker's search, asset details

    /// Tokens as Explore and the token picker list them: long names, and prices from a dollar to a few millionths.
    static let moreTokens: [(String, String, String, String)] = [
        ("XOR", "SORA", "$0.0000412", "$1.23M"), ("VAL", "SORA Validator Token", "$0.0218", "$456.78K"),
        ("PSWAP", "Polkaswap", "$0.00008125", "$98.7K"), ("TBCD", "100x SORA TBC Dollar", "$0.0123", "$1.2K"),
        ("XSTUSD", "SORA Synthetic USD", "$1.00", "$345.6K"), ("KEN", "Kensetsu", "$0.000000012345", "$12.3K"),
        ("ETH", "Wrapped Ether", "$3,456.78", "$2.34M"), ("DAI", "Dai Stablecoin", "$1.00", "$56.7K"),
        ("CERES", "Ceres", "$0.0456", "$7.8K"), ("DEO", "Demeter", "$0.00123", "$4.5K"),
        ("HMX", "Hermes", "$0.000345", "$3.2K"), ("APOLLO", "Apollo", "$0.0000234", "$1.1K"),
        ("DOT", "Polkadot", "$4.56", "$123.4K"), ("KSM", "Kusama", "$12.34", "$45.6K"),
        ("USDT", "Tether USD", "$1.00", "$678.9K"), ("MGX", "Mangata X", "$0.00456", "$2.3K"),
        ("ACA", "Acala", "$0.0567", "$9.8K"), ("ASTR", "Astar", "$0.0345", "$6.7K"),
        ("GLMR", "Moonbeam", "$0.123", "$5.4K"), ("TLM", "Alien Worlds", "$0.00123", "$3.4K")
    ]

    private static func explore(priced: Bool = true) -> UIViewController {
        let icon = R.image.wallet.emptyToken()
        let change = SoramitsuTextItem(text: "+2.13%", fontData: FontType.textBoldXS, textColor: .statusSuccess, alignment: .right)
        let assets: [ExplorePageSectionItem] = moreTokens.enumerated().map { index, token in
            .asset(ExploreAssetItem(serialNumber: "\(index + 1)", assetViewModel: ExploreAssetViewModel(
                assetId: "asset-\(index)", symbol: token.0, title: token.1, price: token.2, serialNumber: "\(index + 1)",
                marketCap: .loaded(token.3), icon: icon, deltaPrice: .loaded(change))))
        }
        let tokens = moreTokens.prefix(8).enumerated().map { index, token in
            ExploreAssetViewModel(assetId: "asset-\(index)", symbol: token.0, title: token.1, price: priced ? token.2 : "",
                                  serialNumber: priced ? "\(index + 1)" : "", marketCap: .loaded(priced ? token.3 : token.0),
                                  icon: icon, deltaPrice: priced ? .loaded(change) : .error)
        }
        let pools = moreTokens.dropFirst().prefix(12).enumerated().map { index, token in
            ExplorePoolViewModel(poolId: "pool-\(index)", title: "XOR-" + token.0, tvl: priced ? token.3 : "1.25M XOR",
                                 serialNumber: priced ? "\(index + 1)" : "", apy: priced && index < 2 ? "123.45% APY" : "",
                                 baseAssetId: "xor", targetAssetId: token.0, baseAssetIcon: icon, targetAssetIcon: icon)
        }
        let home = FitExploreHome(ExploreHomeContent(tokens: .loaded(tokens), pools: .loaded(pools), pricesAreMissing: !priced))
        let farms: [ExplorePageSectionItem] = moreTokens.dropFirst().prefix(12).enumerated().map { index, token in
            .farm(ExploreFarmItem(serialNumber: "\(index + 1)", farmViewModel: ExploreFarmViewModel(
                farmId: "farm-\(index)", title: "XOR-" + token.0, tvl: token.3 + " TVL", serialNumber: "\(index + 1)",
                apr: "45.67% APR", baseAssetIcon: icon, targetAssetIcon: icon, rewardAssetIcon: icon)))
        }
        let screen = ExploreViewController(home: home, searchViewModel: FitExplorePage(assets + farms))
        screen.localizationManager = LocalizationManager.shared
        return UINavigationController(rootViewController: screen)
    }

    /// The first view controller of `type` in a container's tree.
    private static func controller<T: UIViewController>(_ type: T.Type, in root: UIViewController) -> T? {
        if let match = root as? T { return match }
        for child in root.children + [root.presentedViewController].compactMap({ $0 }) {
            if let found = controller(type, in: child) { return found }
        }
        return nil
    }

    private static func visibleTables(in view: UIView) -> [UITableView] {
        guard !view.isHidden else { return [] }
        return ((view as? UITableView).map { [$0] } ?? []) + view.subviews.flatMap { visibleTables(in: $0) }
    }

    /// The screen's search as a person starts one: the field focused with the keyboard up, then the list
    /// scrolled to its end, to see whether its last row can be reached above the keyboard.
    @MainActor
    private static func searchToTheEnd(of screen: UIViewController) async {
        guard let search = screen.navigationItem.searchController else { return }
        search.isActive = true
        search.searchBar.becomeFirstResponder()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        screen.view.layoutIfNeeded()
        for table in visibleTables(in: screen.view) where table.contentSize.height > table.bounds.height {
            if screen is ProductListViewController, table.numberOfSections == 1, table.numberOfRows(inSection: 0) > 0 {
                // Estimated heights are replaced as rows appear. Go to the actual last row.
                let end = IndexPath(row: table.numberOfRows(inSection: 0) - 1, section: 0)
                table.scrollToRow(at: end, at: .bottom, animated: false)
                table.layoutIfNeeded()
                table.scrollToRow(at: end, at: .bottom, animated: false)
                continue
            }
            let end = table.contentSize.height + table.adjustedContentInset.bottom - table.bounds.height
            table.setContentOffset(CGPoint(x: 0, y: max(-table.adjustedContentInset.top, end)), animated: false)
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    private static func assetDetails() -> UIViewController {
        presented(AssetDetailsViewController(viewModel: FitAssetDetails()))
    }

    private static func holdings() -> UIViewController {
        FitHoldingsController()
    }

    static var screens: [Screen] {
        var all: [Screen] = [
            Screen(name: "swap") { swap(filled: false) },
            Screen(name: "swap-filled") { swap(filled: true) },
            Screen(name: "swap-quote") { swapQuote() },
            Screen(name: "swap-typing", make: { swapQuote() }, onScreen: { root in
                let input = descendants(UITextField.self, of: root.view).first {
                    $0.accessibilityIdentifier == "swap.second.amount"
                }
                XCTAssertTrue(input?.becomeFirstResponder() == true)
            }),
            Screen(name: "send-amount") { sendAmount() },
            Screen(name: "send-recipient") { sendAmount(showRecipient: true) },
            Screen(name: "send-similar") { sendForm(.similar) },
            Screen(name: "swap-slippage") {
                let model = SlippageToleranceViewModel(value: .defaultValue)
                let screen = SlippageToleranceViewController(viewModel: model)
                model.view = screen
                return presented(screen)
            },
            Screen(name: "swap-market") {
                let model = ChoiceMarketViewModel(markets: [.smart, .xyk, .tbc], selectedMarket: .smart)
                let screen = ChoiceMarketViewController(viewModel: model)
                model.view = screen
                return presented(screen)
            },
            Screen(name: "confirm") { confirm() },
            Screen(name: "confirm-large") { confirm(large: true) },
            Screen(name: "confirm-short") {
                let (screen, fixture) = SwapConfirmationBehaviorTests.shortfallScreen()
                fixtures.append(fixture)
                return presented(screen)
            },
            Screen(name: "confirm-expanded", make: { confirm() }, onScreen: { root in
                try? await Task.sleep(nanoseconds: 200_000_000)
                root.view.layoutIfNeeded()
                guard let toggle = quoteToggle(in: root.view) else { return XCTFail("Missing quote details") }
                toggle.sendActions(for: .touchUpInside)
            }),
            Screen(name: "token-picker") { presented(previewTokenPicker()) },
            Screen(name: "token-picker-matches", make: {
                presented(previewTokenPicker(many: true))
            }, onScreen: { root in
                guard let screen = controller(ProductListViewController.self, in: root),
                      let search = screen.navigationItem.searchController else { return }
                search.isActive = true
                search.searchBar.becomeFirstResponder()
                try? await Task.sleep(nanoseconds: 600_000_000)
                search.searchBar.text = "DAI"
                screen.updateSearchResults(for: search)
            }),
            Screen(name: "token-picker-empty", make: {
                presented(previewTokenPicker())
            }, onScreen: { root in
                guard let screen = controller(ProductListViewController.self, in: root),
                      let search = screen.navigationItem.searchController else { return }
                search.isActive = true
                search.searchBar.becomeFirstResponder()
                try? await Task.sleep(nanoseconds: 600_000_000)
                search.searchBar.text = "Unknown"
                screen.updateSearchResults(for: search)
            }),
            Screen(name: "send-empty") { sendForm(.empty) },
            Screen(name: "send-networks") { sendForm(.networks) },
            Screen(name: "send-other-network") { sendForm(.otherNetwork) },
            Screen(name: "send-checking") { sendForm(.checking) },
            Screen(name: "send-short") { sendForm(.short) },
            Screen(name: "send-review") { sendReview() },
            Screen(name: "send-precise") { sendReview(precise: true) },
            Screen(name: "send-sent") { sendStatus(.succeeded) },
            Screen(name: "send-uncertain") { sendStatus(.unknown(WalletUX.statusDetail(.submissionUnknown)), precise: true) },
            Screen(name: "network-picker") {
                presented(WalletNetworkPickerViewController(
                    choices: [choice(.sora2, balance: "0"), choice(.minamoto, balance: nil), choice(.taira, balance: "799,994.877")],
                    onPick: { _ in }))
            },
            Screen(name: "receive-code") { try receiveCode() },
            Screen(name: "receive-copied", make: { try receiveCode() }, onScreen: { root in
                // GenerateQRViewController binds on the next main-queue turn.
                for _ in 0..<50 {
                    if let card = descendants(ReceiveQRView.self, of: root.view).first,
                       let value = card.viewModel?.address {
                        // Keep the confirmation visible while the screenshot driver responds.
                        card.addressCopied(value, resetAfter: 30)
                        return
                    }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                XCTFail("No address ready to copy")
            }),
            Screen(name: "receive-retry") {
                presented(GenerateQRViewController(viewModel: StoreReceivePresentation(address: address, image: nil)))
            },
            Screen(name: "receive-loading") {
                presented(GenerateQRViewController(viewModel: StoreReceivePresentation(address: address, image: nil, generating: true)))
            },
            Screen(name: "request-code") { try receiveCode(request: true) },
            Screen(name: "request") { presented(GenerateQRViewController(viewModel: RequestScreenFixture(address: address))) },
            Screen(name: "welcome") {
                let onboarding = WelcomeViewController()
                onboarding.presenter = RecoveryOnboardingVisualPresenter()
                return onboarding
            },
            Screen(name: "import-phrase") { importPhrase() },
            Screen(name: "account-name") { accountName() },
            Screen(name: "pin") {
                let pin = PincodeViewController()
                pin.mode = .securedInput
                pin.presenter = NeonPINVisualPresenter(view: pin, count: 6)
                return pin
            },
            Screen(name: "export-json") {
                let export = AccountExportViewController()
                export.presenter = FitExportPresenter()
                export.localizationManager = LocalizationManager.shared
                export.loadViewIfNeeded()
                export.applyLocalization()
                return UINavigationController(rootViewController: export)
            },
            Screen(name: "phrase") { phrase() },
            Screen(name: "raw-seed") { rawSeed() },
            Screen(name: "recovery") { recovery() },
            Screen(name: "settings") { UINavigationController(rootViewController: AppSettingsFactory.createAppSettings().controller) },
            Screen(name: "explore") { explore() },
            Screen(name: "explore-no-prices") { explore(priced: false) },
            Screen(name: "explore-search", make: { explore() }, onScreen: { root in
                if let screen = controller(ExploreViewController.self, in: root) { await searchToTheEnd(of: screen) }
            }),
            Screen(name: "token-picker-search", make: {
                presented(previewTokenPicker(many: true))
            }, onScreen: { root in
                if let screen = controller(ProductListViewController.self, in: root) { await searchToTheEnd(of: screen) }
            }),
            Screen(name: "asset-details") { assetDetails() },
            Screen(name: "holdings") { holdings() },
            Screen(name: "account-warning") {
                let warning = AccountWarningViewController(warningType: .passphrase)
                warning.localizationManager = LocalizationManager.shared
                return UINavigationController(rootViewController: warning)
            }
        ]
        #if DEBUG
        all.append(Screen(name: "home") {
            let defaults = UserDefaults(suiteName: "screen.fit")!
            defaults.removePersistentDomain(forName: "screen.fit")
            let host = PortfolioCaptureHost(variant: .full, defaults: defaults)
            fixtures.append(host)
            return host.tabBar
        })
        #endif
        return all
    }

    // MARK: Laying out

    /// A constraint's description without the addresses that differ from run to run.
    private static func plain(_ constraint: String) -> String {
        constraint.replacingOccurrences(of: "0x[0-9a-f]+", with: "", options: .regularExpression)
    }

    private func show(_ controller: UIViewController, size: CGSize, insets: UIEdgeInsets?,
                      makeKey: Bool = true) -> UIWindow {
        let window: UIWindow
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: CGRect(origin: .zero, size: size))
        }
        window.frame = CGRect(origin: .zero, size: size)
        window.backgroundColor = WalletUX.page
        window.tintColor = SoramitsuUI.shared.theme.palette.color(.accentPrimary)
        window.rootViewController = controller
        if makeKey {
            window.makeKeyAndVisible()
        } else {
            // Static measurements need a visible window. Keep keyboard input in the
            // host so an autofocused field cannot lay out the user's active IME.
            window.isHidden = false
        }
        windows.append(window)
        if let insets {
            // The host scene gives insets of its own to a window that reaches its edges (the simulator's status
            // bar and home bar). The screen gets the difference, so that its safe area is the device's, no more.
            window.layoutIfNeeded()
            let host = window.safeAreaInsets
            controller.additionalSafeAreaInsets = UIEdgeInsets(top: insets.top - host.top, left: insets.left - host.left,
                                                               bottom: insets.bottom - host.bottom, right: insets.right - host.right)
        }
        settle(window)
        if let insets {
            let safe = controller.view.safeAreaInsets
            XCTAssertEqual(window.bounds.size, size, "the host window is not the device's size")
            XCTAssertEqual(safe.top, insets.top, accuracy: 0.5, "the host's safe area, top, at \(size)")
            XCTAssertEqual(safe.bottom, insets.bottom, accuracy: 0.5, "the host's safe area, bottom, at \(size)")
        }
        return window
    }

    private func settle(_ window: UIWindow, seconds: TimeInterval = 0.05) {
        for _ in 0..<3 {
            window.setNeedsLayout()
            window.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(seconds))
        }
        window.layoutIfNeeded()
    }

    private func close(_ window: UIWindow) {
        // A screen that takes the keyboard (slippage) must not leave it up over the next one.
        UIView.performWithoutAnimation { _ = window.endEditing(true) }
        window.isHidden = true
        window.rootViewController = nil
        windows.removeAll { $0 === window }
        Self.fixtures = []
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }

    /// Swap and Send, empty and filled, at every size in both languages: nothing on them is cut or out of
    /// place, a long balance beside the card's title and Max included ("Balance 12,345,678.123456 ($…)").
    func testSwapAndSendFitEverySize() throws {
        try checkFit(["swap", "swap-filled", "send-amount", "send-empty", "send-networks",
                      "send-other-network", "send-checking", "send-short", "send-review",
                      "send-precise", "confirm-large"])
    }

    func testTokenPickerFitsEverySize() throws {
        try checkFit(["token-picker", "token-picker-search"])
    }

    func testRecipientsAndNetworkChoicesFitEverySize() throws {
        try checkFit(["send-recipient", "send-similar", "network-picker"])
    }

    func testFeesAndLimitsStayInViewAboveReviewOnShortScreens() throws {
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            // Keep the SE's status bar even in the space above its software keyboard.
            // Otherwise a host with a Dynamic Island takes 42 extra points from this form.
            let se = Self.devices[0], tall = Self.devices[1]
            for (height, insets) in [(CGFloat(395), se.insets), (se.size.height, se.insets),
                                     (tall.size.height, tall.insets)] {
                let size = CGSize(width: se.size.width, height: height)
                WalletDisplay.canvasOverride = LayoutCanvas(size: size)
                for screen in Self.screens where ["send-recipient", "swap-filled", "swap-quote"].contains(screen.name) {
                    let root = try screen.make()
                    let window = show(root, size: size, insets: insets)
                    defer { close(window) }
                    let isSend = screen.name == "send-recipient"
                    let button = try XCTUnwrap(Self.descendants(SoramitsuButton.self, of: window).first {
                        $0.accessibilityIdentifier == (isSend ? "send.step" : "swap.review")
                    })
                    let summary = try XCTUnwrap(Self.descendants(UIView.self, of: window).first {
                        $0.accessibilityIdentifier == (isSend ? "send.network-fee" : "swap.quote-summary")
                    })
                    func checkPosition() {
                        settle(window)
                        let frame = summary.convert(summary.bounds, to: window)
                        let review = button.convert(button.bounds, to: window)
                        let context = "\(screen.name) \(language) at \(height)"
                        XCTAssertFalse(summary.isHidden, context)
                        XCTAssertGreaterThan(frame.height, 0, context)
                        XCTAssertLessThanOrEqual(frame.maxY, review.minY - 4, context)
                        XCTAssertLessThanOrEqual(review.maxY, window.bounds.maxY, context)
                        var ancestor = summary.superview
                        while let view = ancestor {
                            if let scroll = view as? UIScrollView {
                                let viewport = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: window)
                                XCTAssertTrue(viewport.insetBy(dx: -1, dy: -1).contains(frame), "\(frame) outside \(viewport) \(context)")
                            }
                            ancestor = view.superview
                        }
                    }
                    checkPosition()
                    if isSend {
                        let form = try XCTUnwrap(Self.controller(InputAssetAmountViewController.self, in: root))
                        form.recipientCard.chosenView.sendActions(for: .touchUpInside)
                        checkPosition()
                        form.recipientCard.chosenView.sendActions(for: .touchUpInside)
                        checkPosition()
                        form.show(fee: nil)
                        XCTAssertTrue(summary.isHidden)
                        form.show(fee: "123,456,789,123,456.123456789123456789 XOR")
                        checkPosition()
                        assertLabelShowsAllItsText(form.feeRow.valueLabel)
                    } else {
                        let swap = try XCTUnwrap(Self.controller(PolkaswapViewController.self, in: root))
                        XCTAssertEqual(Self.descendants(DetailView.self, of: summary).count, 2)
                        if height == 667 {
                            let keyboard = CGRect(x: 0, y: height - 272, width: size.width, height: 272)
                            let frame = window.convert(keyboard, to: window.screen.coordinateSpace)
                            let info = [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame)]
                            let inputs = try XCTUnwrap(Self.descendants(InputAssetsView.self, of: window).first)
                            let card = inputs.secondAsset
                            XCTAssertTrue(card.textField.becomeFirstResponder())
                            settle(window, seconds: 0.15)
                            NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification,
                                                            object: nil, userInfo: info)
                            settle(window, seconds: 0.15)
                            checkPosition()
                            XCTAssertLessThanOrEqual(button.convert(button.bounds, to: window).maxY, keyboard.minY)
                            let scroll = try XCTUnwrap(Self.descendants(ScrollableContainerView.self, of: window).first?.scrollView)
                            let visible = scroll.bounds.inset(by: scroll.adjustedContentInset)
                            XCTAssertTrue(visible.insetBy(dx: -1, dy: -1).contains(card.convert(card.bounds, to: scroll)))
                            window.endEditing(true)
                            NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification,
                                                            object: nil, userInfo: info)
                            checkPosition()
                        }
                        swap.update(details: FitSwapQuote().details())
                        checkPosition()
                        XCTAssertEqual(Self.descendants(DetailView.self, of: window).count, 2)
                        swap.update(details: [])
                        XCTAssertNil(summary.superview)
                    }
                }
            }
        }
    }

    func testTransactionResultsAndRecoveryFitEverySize() throws {
        try checkFit(["send-sent", "send-uncertain", "confirm-short", "request-code", "receive-code",
                      "receive-loading", "receive-retry"])
    }

    func testReceiveKeepsAddressAndActionsStableThroughGenerationAndRetry() throws {
        let compact = Device(name: "320x568", size: CGSize(width: 320, height: 568), insets: Self.devices[0].insets)
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            for device in [compact, Self.devices[0], Self.devices[1], Self.devices[4]] {
                WalletDisplay.canvasOverride = LayoutCanvas(size: device.size)
                let controller = try Self.receiveCode()
                let window = show(controller, size: device.size, insets: device.insets)
                defer { close(window) }
                let context = "\(device.name) \(language)"
                let card = try XCTUnwrap(findReceiveCard(in: window))
                let ready = try XCTUnwrap(card.viewModel)
                let code = try XCTUnwrap(Self.descendants(UIImageView.self, of: card).first {
                    $0.accessibilityIdentifier == "receive.code"
                })
                let address = try XCTUnwrap(Self.descendants(UILabel.self, of: card).first {
                    $0.accessibilityIdentifier == "receive.address"
                })
                let scan = try XCTUnwrap(Self.descendants(UIControl.self, of: card).first {
                    $0.accessibilityIdentifier == "receive.scan"
                })
                let share = card.shareButton
                let retry = try XCTUnwrap(Self.descendants(UIButton.self, of: card).first {
                    $0.accessibilityIdentifier == "receive.retry"
                })
                func frame(_ view: UIView) -> CGRect { view.convert(view.bounds, to: window) }
                let initial = (frame(address), frame(scan), frame(share))
                let safe = window.bounds.inset(by: device.insets)
                XCTAssertTrue(safe.contains(initial.2), context)
                XCTAssertTrue(safe.contains(initial.1), context)
                XCTAssertGreaterThanOrEqual(initial.1.width, 44, context)
                XCTAssertEqual(code.bounds.height, code.bounds.width, accuracy: 0.5)
                XCTAssertGreaterThan(code.bounds.width, 200, context)
                XCTAssertGreaterThanOrEqual(initial.0.minY - frame(code).maxY, 24, context)
                XCTAssertEqual(address.text, ready.address)
                assertLabelShowsAllItsText(address, context)
                let pending = ReceiveQRViewModel(name: ready.name, address: ready.address, qrImage: nil,
                                                 scanQRHandler: ready.scanQRHandler,
                                                 accountTapHandler: ready.accountTapHandler,
                                                 isGenerating: true)
                var failure = pending
                failure.isGenerating = false
                failure.retryHandler = {}
                for state in [pending, failure, pending, ready] {
                    card.viewModel = state
                    settle(window)
                    XCTAssertEqual(code.image == nil, state.qrImage == nil)
                    XCTAssertEqual(frame(address), initial.0, context)
                    XCTAssertEqual(frame(scan), initial.1, context)
                    XCTAssertEqual(frame(state.retryHandler == nil ? share : retry), initial.2, context)
                    XCTAssertEqual(share.isEnabled, state.shareHandler != nil)
                    XCTAssertEqual(retry.isHidden, state.retryHandler == nil)
                }
                card.addressCopied(ready.address)
                settle(window)
                XCTAssertEqual(frame(address), initial.0, context)
                XCTAssertEqual(frame(share), initial.2, context)
            }
        }
    }

    func testReceiveAndRequestOnASmallPhoneAtTheLargestTextSize() throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Requires per-window text size") }
        let device = Self.devices[0]
        WalletDisplay.canvasOverride = LayoutCanvas(size: device.size)
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            for request in [false, true] {
                let window = show(try Self.receiveCode(request: request), size: device.size, insets: device.insets)
                defer { close(window) }
                window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
                settle(window)
                let card = try XCTUnwrap(findReceiveCard(in: window))
                let address = try XCTUnwrap(Self.descendants(UILabel.self, of: card).first {
                    $0.accessibilityIdentifier == "receive.address"
                })
                XCTAssertEqual(address.traitCollection.preferredContentSizeCategory, .accessibilityExtraExtraExtraLarge)
                assertLabelShowsAllItsText(address)
                for item in [address, card.shareButton] as [UIView] {
                    XCTAssertTrue(window.bounds.contains(item.convert(item.bounds, to: window)), language)
                }
                if request {
                    let amount = try XCTUnwrap(Self.descendants(UILabel.self, of: card).first {
                        $0.accessibilityIdentifier == "request.code.amount"
                    })
                    XCTAssertEqual(amount.text, "12.500000000000000001")
                    assertLabelShowsAllItsText(amount)
                    XCTAssertLessThanOrEqual(amount.bounds.height, ceil(amount.font.lineHeight) + 2)
                }
            }
            let editor = GenerateQRViewController(viewModel: RequestScreenFixture(address: Self.address))
            let window = show(Self.presented(editor), size: device.size, insets: device.insets)
            defer { close(window) }
            window.endEditing(true)
            // The SE's portrait decimal pad uses 216 points. Exercise the taller
            // keyboard below as well, where the wallet may need to scroll.
            editor.additionalSafeAreaInsets.bottom = 216
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            settle(window, seconds: 0.15)
            let form = try XCTUnwrap(Self.descendants(InputSendInfoView.self, of: window).first)
            let scroll = try XCTUnwrap(form.assetView.superview as? UIScrollView)
            let label = form.recipientView.contactView.accountTitle
            assertLabelShowsAllItsText(label)
            let frame = label.convert(label.bounds, to: scroll)
            XCTAssertTrue(scroll.bounds.contains(frame), "\(language) address \(frame) in \(scroll.bounds)")
            XCTAssertTrue(form.assetView.textField.accessibilityLabel?.contains("XOR") == true)
            XCTAssertTrue(form.assetView.titleLabel.isHidden)
            editor.additionalSafeAreaInsets.bottom = 288
            settle(window)
            scroll.setContentOffset(CGPoint(x: 0, y: max(0, scroll.contentSize.height - scroll.bounds.height)),
                                    animated: false)
            let bottom = label.convert(label.bounds, to: scroll)
            XCTAssertTrue(scroll.bounds.contains(bottom), "\(language) address \(bottom) after scrolling \(scroll.bounds)")
            XCTAssertLessThanOrEqual(form.createRequestButton.convert(form.createRequestButton.bounds, to: window).maxY,
                                     window.bounds.height - 288)
            window.traitOverrides.preferredContentSizeCategory = .large
            settle(window)
            XCTAssertFalse(form.assetView.titleLabel.isHidden)
            XCTAssertFalse(form.recipientView.contactView.accountImageView.isHidden)
        }
    }

    private func checkFit(_ names: Set<String>) throws {
        var report: [String] = []
        var checked = 0
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            for device in Self.devices {
                WalletDisplay.canvasOverride = LayoutCanvas(size: device.size)
                for screen in Self.screens where names.contains(screen.name) {
                    let window = show(try screen.make(), size: device.size, insets: device.insets)
                    if screen.name == "network-picker" {
                        let controls = Self.descendants(WalletNetworkChoiceControl.self, of: window)
                        XCTAssertEqual(controls.count, 3)
                        let balance = try XCTUnwrap(controls.first { $0.balance.text == "799,994.877 XOR" }?.balance)
                        assertLabelShowsAllItsText(balance)
                        XCTAssertLessThanOrEqual(balance.bounds.height, ceil(balance.font.lineHeight) + 1)
                    }
                    if screen.name == "send-recipient" || screen.name == "send-similar" {
                        let rows = Self.descendants(SendRecipientRowView.self, of: window).filter(\.isShowingAddress)
                        XCTAssertEqual(rows.count, screen.name == "send-recipient" ? 1 : 2)
                        for row in rows {
                            assertLabelShowsAllItsText(row.fullAddress)
                            XCTAssertNotNil(row.avatarView.image)
                        }
                    }
                    if screen.name == "token-picker" || screen.name == "token-picker-search" {
                        let rows = Self.descendants(TokenPickerCell.self, of: window)
                        XCTAssertFalse(rows.isEmpty)
                        XCTAssertTrue(rows.contains { $0.accessibilityTraits.contains(.selected) })
                    }
                    if screen.name == "receive-retry" {
                        let card = try XCTUnwrap(findReceiveCard(in: window))
                        let readable = min(device.size.width - 2 * LayoutCanvas.pageMargin, LayoutCanvas.readableWidth)
                        XCTAssertEqual(card.bounds.width, readable, accuracy: 1)
                    }
                    ScreenFit.problems(in: window).forEach { report.append("\(screen.name) \(device.name) \(language) — \($0)") }
                    checked += 1
                    close(window)
                }
            }
        }
        XCTAssertEqual(checked, 2 * Self.devices.count * names.count)
        XCTAssertTrue(report.isEmpty, report.joined(separator: "\n"))
    }

    private func findReceiveCard(in view: UIView) -> ReceiveQRView? {
        if let card = view as? ReceiveQRView { return card }
        for child in view.subviews {
            if let card = findReceiveCard(in: child) { return card }
        }
        return nil
    }

    func testRequestKeepsItsAmountAndCreateActionInReachWhileTheWalletScrolls() throws {
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            for device in [Self.devices[0], Self.devices[2], Self.devices[4]] {
                WalletDisplay.canvasOverride = LayoutCanvas(size: device.size)
                let fixture = RequestScreenFixture(address: Self.address)
                fixture.request.username = String(repeating: "Personal savings ", count: 6)
                let screen = GenerateQRViewController(viewModel: fixture)
                let window = show(Self.presented(screen), size: device.size, insets: device.insets)
                defer { close(window) }
                let form = try XCTUnwrap(screen.view.subviews.compactMap { $0 as? InputSendInfoView }.first)
                let scroller = try XCTUnwrap(form.assetView.superview as? UIScrollView)
                let button = form.createRequestButton
                XCTAssertTrue(button.isEnabled)
                XCTAssertFalse(form.isHidden)
                XCTAssertEqual(form.recipientView.accessibilityValue, Self.address)
                XCTAssertTrue(form.assetView.textField.isFirstResponder)
                XCTAssertEqual(scroller.keyboardDismissMode, .onDrag)
                XCTAssertTrue(scroller.alwaysBounceVertical)
                UIView.performWithoutAnimation { _ = window.endEditing(true) }
                settle(window, seconds: 0.12)
                // A simulated tablet window can extend below the host phone. UIKit
                // can clamp the keyboard guide to the visible screen in that case.
                let hostHeight = window.windowScene?.screen.bounds.height ?? device.size.height
                let overhang = max(0, device.size.height - hostHeight)
                var reducedHeight: CGFloat = 0
                for height in [overhang + 288, 0] {
                    // Use the same viewport as a docked keyboard even when the host has a hardware keyboard.
                    screen.additionalSafeAreaInsets.bottom = height
                    settle(window)
                    if height > 0 {
                        reducedHeight = scroller.bounds.height
                        XCTAssertGreaterThan(reducedHeight, 0)
                    } else {
                        XCTAssertGreaterThan(scroller.bounds.height, reducedHeight + 200, "\(device.name) \(language)")
                    }
                    let action = button.convert(button.bounds, to: screen.view)
                    let amount = form.assetView.textField.convert(form.assetView.textField.bounds, to: screen.view)
                    XCTAssertGreaterThanOrEqual(action.height, LayoutCanvas.primaryButtonHeight - 0.5)
                    XCTAssertEqual(action.maxY, screen.view.keyboardLayoutGuide.layoutFrame.minY - 12, accuracy: 1)
                    XCTAssertLessThanOrEqual(amount.maxY, action.minY)
                    XCTAssertGreaterThanOrEqual(amount.minY, screen.view.safeAreaLayoutGuide.layoutFrame.minY)
                    XCTAssertEqual(action.width, form.assetView.bounds.width, accuracy: 1)
                    let issues = ScreenFit.problems(in: window)
                    XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
                    scroller.setContentOffset(CGPoint(x: 0, y: max(0, scroller.contentSize.height - scroller.bounds.height)), animated: false)
                    XCTAssertEqual(button.convert(button.bounds, to: screen.view), action)
                    XCTAssertLessThanOrEqual(form.recipientView.convert(form.recipientView.bounds, to: screen.view).maxY, action.minY + 1)
                    scroller.setContentOffset(.zero, animated: false)
                }
            }
        }
    }

    func testSwapReviewResizesWhenRatesAndRouteAreToggled() throws {
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            for device in Self.devices {
                WalletDisplay.canvasOverride = LayoutCanvas(size: device.size)
                let window = show(Self.confirm(large: true), size: device.size, insets: device.insets)
                settle(window)
                let toggle = try XCTUnwrap(Self.quoteToggle(in: window))
                let cell = try XCTUnwrap(toggle.superview?.superview)
                let initial = cell.bounds.height
                let rows = Self.descendants(DetailView.self, of: cell)
                XCTAssertEqual(rows.count, 2)
                for row in rows {
                    let line = row.valueLabel.sizeThatFits(CGSize(width: 10_000, height: 10_000))
                    XCTAssertGreaterThanOrEqual(row.valueLabel.bounds.width + 1, line.width,
                                                "\(row.titleLabel.text ?? "") on \(device.name) in \(language)")
                }
                toggle.sendActions(for: .touchUpInside)
                settle(window, seconds: 0.12)
                XCTAssertGreaterThan(cell.bounds.height, initial + 60)
                XCTAssertTrue(toggle.accessibilityTraits.contains(.selected))
                let issues = ScreenFit.problems(in: window)
                XCTAssertTrue(issues.isEmpty, issues.joined(separator: "\n"))
                toggle.sendActions(for: .touchUpInside)
                settle(window, seconds: 0.12)
                XCTAssertEqual(cell.bounds.height, initial, accuracy: 1)
                close(window)
            }
        }
    }

    /// Review on Swap and on Send is exactly as wide as the content column, enabled or not, at every size.
    func testReviewFillsItsColumnOnSwapAndSend() throws {
        var checked = 0
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            let review = R.string.localizable.review(preferredLanguages: .currentLocale)
            for device in Self.devices {
                WalletDisplay.canvasOverride = LayoutCanvas(size: device.size)
                let column = LayoutCanvas.columnWidth(forWidth: device.size.width)
                for screen in Self.screens where ["swap", "swap-filled", "send-amount", "send-empty", "send-networks",
                                                  "send-other-network", "send-checking", "send-short", "send-review"].contains(screen.name) {
                    let window = show(try screen.make(), size: device.size, insets: device.insets)
                    func buttons(_ view: UIView) -> [SoramitsuButton] {
                        ((view as? SoramitsuButton).map { [$0] } ?? []) + view.subviews.flatMap(buttons)
                    }
                    func title(_ view: UIView) -> String? {
                        ((view as? UILabel)?.text).flatMap { $0.isEmpty ? nil : $0 } ?? view.subviews.lazy.compactMap(title).first
                    }
                    // Send's one button says what is missing until it says Review; its review's says what it sends.
                    let sends = WalletUX.format("Send %@", "1,250.5 XOR")
                    let button = try XCTUnwrap(buttons(window).first {
                        $0.bounds.height >= 48 && ($0.accessibilityIdentifier == "send.step" || [review, sends].contains(title($0)))
                    },
                                               "\(screen.name) \(device.name) \(language)")
                    let frame = button.convert(button.bounds, to: window)
                    XCTAssertEqual(frame.width, column, accuracy: 0.5, "\(screen.name) \(device.name) \(language)")
                    XCTAssertEqual(frame.midX, window.bounds.midX, accuracy: 0.5, "\(screen.name) \(device.name) \(language)")
                    XCTAssertEqual(frame.height, LayoutCanvas.primaryButtonHeight, accuracy: 0.5)
                    checked += 1
                    close(window)
                }
            }
        }
        XCTAssertEqual(checked, 2 * Self.devices.count * 9)
    }

    /// The token picker's list and Explore's search results end at the keyboard, not under it: their bottom is
    /// tied to the keyboard layout guide (the safe area's bottom when no keyboard is up).
    func testSearchListsEndAtTheKeyboard() throws {
        /// A required equality, with no offset, between `item`'s bottom and `other`'s `attribute`, either way round.
        func tied(_ item: UIView, to other: AnyObject, _ attribute: NSLayoutConstraint.Attribute) -> Bool {
            var owner: UIView? = item
            while let current = owner {
                if current.constraints.contains(where: { constraint in
                    guard constraint.isActive, constraint.relation == .equal, constraint.constant == 0,
                          constraint.priority == .required, constraint.multiplier == 1 else { return false }
                    return (constraint.firstItem === item && constraint.firstAttribute == .bottom
                                && constraint.secondItem === other && constraint.secondAttribute == attribute)
                        || (constraint.secondItem === item && constraint.secondAttribute == .bottom
                                && constraint.firstItem === other && constraint.firstAttribute == attribute)
                }) { return true }
                owner = current.superview
            }
            return false
        }
        let picker = previewTokenPicker(many: true)
        picker.loadViewIfNeeded()
        let table = try XCTUnwrap(Self.visibleTables(in: picker.view).first)
        XCTAssertTrue(tied(table, to: picker.view.keyboardLayoutGuide, .top), "the token picker's list")
        let navigation = try XCTUnwrap(Self.explore() as? UINavigationController)
        let explore = try XCTUnwrap(navigation.viewControllers.first)
        explore.loadViewIfNeeded()
        let results = try XCTUnwrap(explore.view.subviews.first { $0 is ExplorePageView && $0.isHidden } as? ExplorePageView)
        XCTAssertTrue(tied(results, to: explore.view.keyboardLayoutGuide, .top), "Explore's search results")
        XCTAssertTrue(tied(results.tableView, to: results, .bottom), "the results' list ends where the results do")
    }

    /// Explore's cards keep to the content column: 16 points from the sides on a phone, the readable width centred
    /// on an iPad, after the first layout and after the window changes width.
    func testExploreStandsInTheColumn() throws {
        // One window, made wide and narrow again: the column follows the screen's width both ways.
        let phone = Self.devices[0], wide = Self.devices[4]
        WalletDisplay.canvasOverride = LayoutCanvas(size: phone.size)
        let window = show(Self.explore(), size: phone.size, insets: phone.insets)
        let explore = try XCTUnwrap((window.rootViewController as? UINavigationController)?.viewControllers.first as? ExploreViewController)
        for size in [phone.size, wide.size, phone.size] {
            WalletDisplay.canvasOverride = LayoutCanvas(size: size)
            window.frame = CGRect(origin: .zero, size: size)
            settle(window)
            let column = LayoutCanvas.columnWidth(forWidth: size.width)
            XCTAssertEqual(explore.homeView.bounds.width, size.width, accuracy: 0.5, "the page at \(Int(size.width))")
            for card in [explore.homeView.tokensCard, explore.homeView.poolsCard] as [UIView] {
                let frame = card.convert(card.bounds, to: explore.homeView)
                XCTAssertEqual(frame.width, column, accuracy: 0.5, "a card at \(Int(size.width))")
                XCTAssertEqual(frame.midX, explore.homeView.bounds.midX, accuracy: 0.5, "a card's middle at \(Int(size.width))")
            }
        }
        close(window)
    }

    private static func descendants<T: UIView>(_ type: T.Type, of view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, of: $0) }
    }

    /// The JSON export card where it is taller than the room left above a keyboard (here a window that short):
    /// its top stays under the bar, never above it, and the rest scrolls up as far as Download.
    func testExportCardScrollsWhereItDoesNotFit() throws {
        func all<T: UIView>(_ type: T.Type, _ view: UIView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, $0) }
        }
        let screen = try XCTUnwrap(Self.screens.first { $0.name == "export-json" })
        for (height, scrolls) in [(CGFloat(340), true), (CGFloat(667), false)] {
            let window = show(try screen.make(), size: CGSize(width: 375, height: height),
                              insets: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
            let export = try XCTUnwrap((window.rootViewController as? UINavigationController)?.viewControllers.first)
            let scroll = try XCTUnwrap(all(UIScrollView.self, export.view).first { all(InputField.self, $0).count == 2 })
            let card = try XCTUnwrap(scroll.subviews.first { all(InputField.self, $0).count == 2 })
            let download = try XCTUnwrap(all(SoramitsuButton.self, card).last { $0.bounds.height >= 48 })
            let bar = export.view.safeAreaInsets.top
            XCTAssertEqual(card.convert(card.bounds, to: export.view).minY, bar, accuracy: 0.5, "\(height)")
            let room = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
            XCTAssertEqual(scroll.contentSize.height > room + 0.5, scrolls, "\(height): content \(scroll.contentSize.height), room \(room)")
            scroll.scrollRectToVisible(download.convert(download.bounds, to: scroll), animated: false)
            window.layoutIfNeeded()
            let frame = download.convert(download.bounds, to: export.view)
            XCTAssertGreaterThanOrEqual(frame.minY, bar - 0.5, "\(height)")
            XCTAssertLessThanOrEqual(frame.maxY, export.view.bounds.height + 0.5, "\(height)")
            close(window)
        }
    }

    /// Every screen at every size in both languages: nothing hangs over, is cut short or collapses, and
    /// Auto Layout breaks no constraint to get there.
    func testEveryScreenFitsEverySize() throws {
        var report: [String] = []
        var checked = 0
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            for device in Self.devices {
                WalletDisplay.canvasOverride = LayoutCanvas(size: device.size)
                for screen in Self.screens {
                    BrokenConstraints.reset()
                    let window = show(try screen.make(), size: device.size, insets: device.insets, makeKey: false)
                    XCTAssertFalse(window.isKeyWindow, "the static fit window took keyboard input")
                    let problems = ScreenFit.problems(in: window)
                    let broken = BrokenConstraints.log.count
                    checked += 1
                    let key = "\(screen.name) \(device.name) \(language)"
                    problems.forEach { report.append(key + " — " + $0) }
                    if broken > 0 {
                        report.append(key + " — \(broken) constraints broken to lay it out")
                        Set(BrokenConstraints.log.map(Self.plain)).sorted().prefix(30).forEach { report.append(key + " —   broke " + $0) }
                        BrokenConstraints.firstStack.forEach { report.append(key + " —   first from " + $0) }
                    }
                    close(window)
                }
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("screen-fit-report.txt")
        try? report.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        print("SCREEN-FIT checked \(checked) layouts, \(report.count) problems, report \(url.path)")
        report.forEach { print("SCREEN-FIT " + $0) }
        XCTAssertTrue(report.isEmpty, "\(report.count) fit problems in \(checked) layouts:\n" + report.prefix(60).joined(separator: "\n"))
    }

    /// Opt-in (`SORA_FIT_GALLERY=1`): each screen in the simulator's own window, in both languages, with a
    /// simulator screenshot of each through the capture driver's file handshake, and the fit report beside them.
    func testCaptureFitGallery() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["SORA_FIT_GALLERY"] == "1" else { throw XCTSkip("Opt-in fit gallery") }
        // SORA_FIT_SCREENS=a,b: only those screens (a picture of each changed screen without the whole catalogue).
        // Checked before anything is cleared: a filter that names no screen fails and leaves the last gallery.
        let filter = environment["SORA_FIT_SCREENS"] ?? ""
        let wanted = Set(filter.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        let unknown = wanted.subtracting(Self.screens.map(\.name))
        guard unknown.isEmpty else { return XCTFail("SORA_FIT_SCREENS names no screen: \(unknown.sorted())") }
        guard !wanted.isEmpty || filter.trimmingCharacters(in: .whitespaces).isEmpty else {
            return XCTFail("SORA_FIT_SCREENS names no screen: \"\(filter)\"")
        }
        let output = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FitGallery", isDirectory: true)
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let size = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.coordinateSpace.bounds.size
            ?? UIScreen.main.bounds.size
        var report: [String] = ["window \(Int(size.width))x\(Int(size.height))"]
        for language in (environment["SORA_FIT_LANGUAGES"] ?? "en,ja").split(separator: ",").map(String.init) {
            LocalizationManager.shared.selectedLocalization = language
            for screen in Self.screens where wanted.isEmpty || wanted.contains(screen.name) {
                BrokenConstraints.reset()
                let window = show(try screen.make(), size: size, insets: nil)
                if let onScreen = screen.onScreen, let root = window.rootViewController { await onScreen(root) }
                try await Task.sleep(nanoseconds: 900_000_000)
                window.layoutIfNeeded()
                let name = "\(screen.name)-\(language)"
                let problems = ScreenFit.problems(in: window)
                report.append("\(name): \(problems.count) problems, \(BrokenConstraints.log.count) broken constraints")
                problems.forEach { report.append("  " + $0) }
                Set(BrokenConstraints.log.map(Self.plain)).sorted().prefix(30).forEach { report.append("  broke " + $0) }
                try report.joined(separator: "\n").write(to: output.appendingPathComponent("fit-report.txt"), atomically: true, encoding: .utf8)
                let acknowledgement = output.appendingPathComponent("capture-ack.txt")
                try? FileManager.default.removeItem(at: acknowledgement)
                try Data(name.utf8).write(to: output.appendingPathComponent("capture-request.txt"), options: .atomic)
                var pictured = false
                for _ in 0..<300 where !pictured {
                    pictured = (try? String(contentsOf: acknowledgement, encoding: .utf8)) == name
                    if !pictured { try await Task.sleep(nanoseconds: 100_000_000) }
                }
                close(window)
                XCTAssertTrue(pictured, "no picture was taken of \(name)")
            }
        }
        try Data("done".utf8).write(to: output.appendingPathComponent("capture-request.txt"), options: .atomic)
    }
}

private final class FitExportPresenter: AccountExportPresenterProtocol {
    func exportWith(password: String) {}
}

/// A send about to be signed: what, to whom, what it costs and the button that sends it.
private final class FitSendReviewModel: ConfirmViewModelProtocol {
    var title: String? { R.string.localizable.confirmSending(preferredLanguages: .currentLocale) }
    var imageName: String? { nil }
    var keepsConfirmInReach: Bool { true }
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    private let address: String
    private let precise: Bool
    init(address: String, precise: Bool) {
        self.address = address
        self.precise = precise
    }
    func viewDidLoad() {
        func detail(_ title: String, _ value: String) -> DetailViewModel {
            DetailViewModel(title: title, assetAmountText: SoramitsuTextItem(text: value, fontData: FontType.textS, textColor: .fgPrimary, alignment: .right))
        }
        let amount = Decimal(string: precise ? "1.000000000000000001" : "1250.5")!
        let fee = Decimal(string: "0.0007")!
        let review = SendReviewItem(imageViewModel: FitImage(), symbol: "XOR", amount: amount.transactionAmountText,
                                    fiat: precise ? "" : "$1,234.56", recipient: address, recipientName: "Savings")
        let details = ConfirmDetailsItem(detailViewModels: [
            detail(R.string.localizable.networkFee(preferredLanguages: .currentLocale), "\(fee.transactionAmountText) XOR"),
            detail(WalletUX.text("Total including fee"), "\((amount + fee).transactionAmountText) XOR")])
        let button = SoramitsuButtonItem(
            title: SoramitsuTextItem(text: WalletUX.format("Send %@", "\(amount.transactionAmountText) XOR"), fontData: FontType.buttonM, textColor: .bgSurface, alignment: .center), handler: nil)
        let space = { SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)) }
        setupItems?([review, space(), details, space(), button])
    }
}

private final class FitImage: WalletImageViewModelProtocol {
    let image: UIImage?
    init(_ image: UIImage? = R.image.soraLogoBig()) { self.image = image }
    func loadImage(with completionBlock: @escaping (UIImage?, Error?) -> Void) { completionBlock(image, nil) }
    func cancel() {}
}

/// Generate the same rows, in the same order, as a live quote, including its info controls.
private final class FitSwapQuote: DetailViewModelDelegate {
    static let largeFee = Decimal(string: "0.000700000000000001")!
    func networkFeeInfoButtonTapped() {}
    func swapFeeInfoButtonTapped() {}
    func minMaxReceivedInfoButtonTapped() {}

    func details(large: Bool = false) -> [DetailViewModel] {
        let manager = SwapReviewAssets()
        let paid: Decimal = large ? Decimal(string: "123456.123456789")! : 125
        let received: Decimal = large ? Decimal(string: "98765432.123456789")! : 1000
        let quote = SwapQuoteAmounts(fromAmount: paid, toAmount: received, sourcePrecision: 18, destinationPrecision: 18)
        return DetailViewModelFactory(assetManager: manager).createSwapViewModels(
            fromAsset: manager.assetInfo(for: WalletAssetId.xor.rawValue)!,
            toAsset: manager.assetInfo(for: WalletAssetId.pswap.rawValue)!,
            slippage: .defaultValue, amount: paid, quote: quote, direction: .desiredInput, fiatData: [],
            swapFee: large ? Self.largeFee : Decimal(string: "0.0007")!, route: "XOR → PSWAP", viewModel: self)
    }
}

private final class FitConfirmModel: ConfirmViewModelProtocol {
    private let large: Bool
    init(large: Bool) { self.large = large }

    var keepsConfirmInReach: Bool { true }
    var title: String? { nil }
    var imageName: String? { "Wallet/polkaswapLogo" }
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    func viewDidLoad() {
        let assets = ConfirmAssetsItem(
            firstAssetImageModel: ConfirmAssetViewModel(imageViewModel: FitImage(), amountText: large ? "123,456.123456789" : "125", symbol: "XOR"),
            secondAssetImageModel: ConfirmAssetViewModel(imageViewModel: FitImage(PortfolioGlyphs.flowerImage(size: 28)), amountText: large ? "98,765,432.123456789" : "1,000", symbol: "PSWAP"),
            operationImageName: "Wallet/swapArrow")
        let button = SoramitsuButtonItem(
            title: SoramitsuTextItem(text: WalletUX.text("Confirm swap"),
                                     fontData: FontType.buttonM, textColor: .custom(uiColor: .white), alignment: .center),
            isEnable: true, handler: nil)
        let details = ConfirmDetailsItem(detailViewModels: FitSwapQuote().details(large: large))
        let gap = { SoramitsuTableViewSpacerItem(space: 12, color: .custom(uiColor: .clear)) }
        setupItems?([assets, gap(), details, gap(), ConfirmOptionsItem(toleranceText: "0.5%", market: .smart), button])
    }
}

/// Explore's page with fixed cards.
private final class FitExploreHome: ExploreHomeViewModelProtocol {
    let content: ExploreHomeContent
    var contentPublisher: AnyPublisher<ExploreHomeContent, Never> { Just(content).eraseToAnyPublisher() }
    init(_ content: ExploreHomeContent) { self.content = content }
    func setup() {}
    func select(token: ExploreAssetViewModel) {}
    func select(pool: ExplorePoolViewModel) {}
}

/// Explore's search with a fixed list.
private final class FitExplorePage: ExplorePageViewModelProtocol {
    @Published var snapshot = ExplorePageSnapshot()
    var snapshotPublisher: Published<ExplorePageSnapshot>.Publisher { $snapshot }
    var isNeedHeaders: Bool { false }
    init(_ items: [ExplorePageSectionItem]) {
        var snapshot = ExplorePageSnapshot()
        let section = ExplorePageSection(items: items)
        snapshot.appendSections([section])
        snapshot.appendItems(items, toSection: section)
        self.snapshot = snapshot
    }
    func setup() {}
    func didSelect(with item: ExplorePageSectionItem?) {}
    func searchTextChanged(with text: String) {}
}

/// Asset details of a holding worth more than a million, a long token name, and Taira's card with its faucet.
private final class FitAssetDetails: AssetDetailsViewModelProtocol {
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    private var keep: [AnyObject] = []
    func viewDidLoad() {
        let xor = AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil,
                            displayName: "SORA", visible: true)
        let amount = Decimal(string: "799994.8779")!
        let service = TransferableItemService(assetInfo: xor, eventCenter: FitSilentEvents(),
                                              assetsProvider: FitBalances(), referralFactory: FitNoReferrals())
        service.usdPrice = Decimal(string: "1.6")!
        let balance = TransferableItem(assetInfo: xor, fiat: WalletUX.balanceFiatText(amount: amount, price: service.usdPrice),
                                       balance: Amount(value: amount), service: service,
                                       balanceData: BalanceData(identifier: xor.assetId, balance: AmountDecimal(value: amount)))
        let price = PriceItem(icon: nil, tokenName: "100x SORA TBC Dollar", tokenSymbol: "TBCD", priceText: "$1.02",
                              deltaPriceText: SoramitsuTextItem(text: "+12.34%", fontData: FontType.textBoldS,
                                                                textColor: .statusSuccess, alignment: .left))
        let taira = NexusBalanceItem(balanceText: "799,994.8779 XOR", showsSend: true,
                                     faucet: NexusFaucetState(title: WalletUX.text("Get test XOR"), message: "", busy: false, enabled: true))
        keep = [service]
        setupItems?([price, balance, taira])
    }
}

private final class FitSilentEvents: EventCenterProtocol {
    func notify(with _: EventProtocol) {}
    func notify(with _: EventProtocol, completionOnMain: @escaping () -> Void) { DispatchQueue.main.async(execute: completionOnMain) }
    func add(observer _: EventVisitorProtocol, dispatchIn _: DispatchQueue?) {}
    func remove(observer _: EventVisitorProtocol) {}
}

private final class FitBalances: AssetProviderProtocol {
    func getBalances(with assetIds: [String]) -> [BalanceData] { [] }
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { [] }
    func add(observer _: AssetProviderObserverProtocol) {}
    func remove(observer _: AssetProviderObserverProtocol) {}
}

private final class FitNoReferrals: ReferralsOperationFactoryProtocol {
    func createReferrerBalancesOperation() -> JSONRPCListOperation<JSONScaleDecodable<SoraPassport.Balance>>? { nil }
    func createExtrinsicSetReferrerOperation(with _: String) -> BaseOperation<String> { ClosureOperation { "" } }
    func createExtrinsicReserveReferralBalanceOperation(with _: BigUInt) -> BaseOperation<String> { ClosureOperation { "" } }
    func createExtrinsicUnreserveReferralBalanceOperation(with _: BigUInt) -> BaseOperation<String> { ClosureOperation { "" } }
    func createReferrerOperation() -> JSONRPCListOperation<String?>? { nil }
}

/// "Where it lives" on a token's page: one network per row, the wallet's name under it, the amount at the side.
private final class FitHoldingsController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let card = GlassView()
        card.shape = .rounded(26)
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)
        let rows = UIStackView()
        rows.axis = .vertical
        rows.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(rows)
        let holdings: [(PortfolioNetwork, String, String, String, PortfolioTag?)] = [
            (.sora2, "Savings wallet for the family", "799,994.8779 XOR", "$1,279,991.80", .network(.main)),
            (.taira, "Audit imported phrase", "799,994.88 XOR", "", .network(.testnet)),
            (.minamoto, "Main", "0 XOR", "", .network(.comingSoon))
        ]
        for (index, holding) in holdings.enumerated() {
            let row = PortfolioDetailHoldingRow()
            row.configure(PortfolioDetailModel.Holding(id: "\(index)", network: holding.0, walletName: holding.1,
                                                       walletSlot: .slot(index), amount: holding.2, value: holding.3,
                                                       availability: PortfolioStrings.transferable + " " + holding.2,
                                                       tag: holding.4, isSelected: index == 0, accessibilityLabel: holding.1),
                          showsSeparator: index > 0)
            rows.addArrangedSubview(row)
        }
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            card.leadingAnchor.constraint(equalTo: view.litColumnGuide.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.litColumnGuide.trailingAnchor),
            rows.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 8),
            rows.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -8),
            rows.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor)
        ])
    }
}

/// The asset page's balance cards: the token amount is the large figure beside the heading, its dollar
/// value the small line under it.
@MainActor
final class AssetDetailBalanceOrderTests: XCTestCase {
    private func labels(in view: UIView) -> [UILabel] {
        ((view as? UILabel).map { [$0] } ?? []) + view.subviews.flatMap { labels(in: $0) }
    }

    private func isShown(_ view: UIView, in root: UIView) -> Bool {
        var current: UIView? = view
        while let candidate = current, candidate !== root {
            if candidate.isHidden { return false }
            current = candidate.superview
        }
        return true
    }

    private func pointSize(_ label: UILabel) -> CGFloat {
        let attributed = label.attributedText.flatMap { $0.length > 0 ? $0.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil }
        let font: UIFont = attributed ?? label.font
        return font.pointSize
    }

    func testLiquidBalanceCardShowsTheAmountOverItsDollarValue() throws {
        let xor = AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil,
                            displayName: "SORA", visible: true)
        let service = TransferableItemService(assetInfo: xor, eventCenter: FitSilentEvents(),
                                              assetsProvider: FitBalances(), referralFactory: FitNoReferrals())
        service.usdPrice = 2
        let item = TransferableItem(assetInfo: xor, fiat: "$24", balance: Amount(value: 12), service: service,
                                    balanceData: BalanceData(identifier: xor.assetId, balance: AmountDecimal(value: 12)))
        let cell = TransferableCell(style: .default, reuseIdentifier: nil)
        cell.set(item: item, context: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 320)
        cell.layoutIfNeeded()
        let shown = labels(in: cell.contentView).filter { isShown($0, in: cell.contentView) }
        let heading = try XCTUnwrap(shown.first {
            $0.text == R.string.localizable.assetDetailsLiquidBalance(preferredLanguages: .currentLocale)
        })
        let amount = try XCTUnwrap(shown.first { $0.text?.hasSuffix(" XOR") == true }, "\(shown.map(\.text))")
        let fiat = try XCTUnwrap(shown.first { $0.text == "$24" }, "\(shown.map(\.text))")
        let headingFrame = heading.convert(heading.bounds, to: cell.contentView)
        let amountFrame = amount.convert(amount.bounds, to: cell.contentView)
        let fiatFrame = fiat.convert(fiat.bounds, to: cell.contentView)
        XCTAssertEqual(amountFrame.minY, headingFrame.minY, accuracy: 0.5, "The amount beside the heading")
        XCTAssertGreaterThan(amountFrame.minX, headingFrame.maxX)
        XCTAssertLessThanOrEqual(amountFrame.maxY, fiatFrame.minY + 0.5, "The dollar value under the amount")
        XCTAssertEqual(amountFrame.maxX, fiatFrame.maxX, accuracy: 0.5)
        XCTAssertGreaterThan(pointSize(amount), pointSize(fiat))
        XCTAssertEqual(pointSize(amount), pointSize(heading), accuracy: 0.01)
    }

    func testNexusBalanceCardDrawsAnAmountAsTheHeadingsFigureAndANoteSmaller() throws {
        let cell = NexusBalanceCell(style: .default, reuseIdentifier: nil)
        let heading = try XCTUnwrap(labels(in: cell.contentView).first {
            $0.text == R.string.localizable.assetDetailsLiquidBalance(preferredLanguages: .currentLocale)
        })
        cell.set(item: NexusBalanceItem(balanceText: "12.5 XOR"), context: nil)
        cell.frame = CGRect(x: 0, y: 0, width: 390, height: 260)
        cell.layoutIfNeeded()
        XCTAssertEqual(cell.balanceLabel.text, "12.5 XOR")
        XCTAssertEqual(pointSize(cell.balanceLabel), pointSize(heading), accuracy: 0.01)
        let headingFrame = heading.convert(heading.bounds, to: cell.contentView)
        let amountFrame = cell.balanceLabel.convert(cell.balanceLabel.bounds, to: cell.contentView)
        XCTAssertGreaterThan(amountFrame.minX, headingFrame.maxX, "At the right of the heading")

        cell.set(item: NexusBalanceItem(balanceText: WalletUX.balanceUnavailableText, balanceIsAmount: false), context: nil)
        XCTAssertLessThan(pointSize(cell.balanceLabel), pointSize(heading), "A note is not drawn as a figure")
    }
}
