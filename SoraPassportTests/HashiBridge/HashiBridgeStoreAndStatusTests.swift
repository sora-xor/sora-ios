// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SSFUtils
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

/// What is kept on disk across updates, what each state is called, and the
/// reads added for limits, errors and the account's own requests.
final class HashiBridgeStoreAndStatusTests: XCTestCase {
    private typealias World = HashiBridgeTestWorld
    private var directory: URL!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hashi-store-" + UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    private func transfer(_ direction: HashiBridgeDirection = .outgoing, state: HashiBridgeState, account: String = "acc") -> HashiBridgeTransfer {
        HashiBridgeTransfer(id: UUID(), direction: direction, soraAccount: account, assetId: World.pswap, symbol: "PSWAP",
                            assetKind: .thischain, amount: "125000000000000000000", ethAmount: "125000000000000000000",
                            ethToken: World.pswapToken.checksummed, recipient: World.ethereumAccount.checksummed,
                            ethereumAccount: World.ethereumAccount.checksummed, state: state,
                            createdAt: Date(timeIntervalSince1970: 1_795_996_800), updatedAt: Date(timeIntervalSince1970: 1_795_996_800))
    }

    // MARK: The file an update finds

    /// A file as this version writes it, kept here byte for byte: every later
    /// build must still read it (the app updates in place over it).
    func testFileWrittenByThisVersionIsStillRead() throws {
        let golden = #"""
        [{"alreadyReceived":false,"amount":"125000000000000000000","assetId":"0x0200050000000000000000000000000000000000000000000000000000000000","assetKind":"Thischain","createdAt":"2026-11-25T08:00:00Z","direction":"outgoing","ethAmount":"125000000000000000000","ethDecimals":18,"ethToken":"0x519C1001D550C0a1DaE7d1fC220f7d14c2A521BB","ethereumAccount":"0x9858EfFD232B4033E47d90003D41EC34EcaEda94","ethereumSends":[{"attempts":[{"gasLimit":"120000","hash":"0xc1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1c1","maxFeePerGas":"21000000000","maxPriorityFeePerGas":"1000000000","raw":"0x02f8"}],"intent":"claim","nonce":"7"}],"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","pendingApprovals":[],"recipient":"0x9858EfFD232B4033E47d90003D41EC34EcaEda94","requestHash":"0xb3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3b3","revision":4,"soraAccepted":true,"soraAccount":"acc","soraBlockHash":"0xabab","soraEraEnd":1054,"soraEraStart":990,"soraPrecision":18,"soraScanNext":995,"soraTxHash":"0x5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a","state":"claimSubmitted","symbol":"PSWAP","updatedAt":"2026-11-25T08:10:00Z"},
         {"amount":"11","assetId":"0x0200000000000000000000000000000000000000000000000000000000000000","assetKind":"Thischain","createdAt":"2026-11-25T07:00:00Z","direction":"incoming","ethAmount":"11","ethToken":"0x1D03EbBd6bE00B805702dDe42313dcF44aC1a6Eb","ethereumAccount":"0x9858EfFD232B4033E47d90003D41EC34EcaEda94","id":"7F9619FF-8B86-D011-B42D-00C04FC964FF","recipient":"acc","soraAccount":"acc","state":"waitingSora","symbol":"XOR","updatedAt":"2026-11-25T07:05:00Z"}]
        """#
        let store = try HashiBridgeStore(directory: directory)
        try Data(golden.utf8).write(to: store.fileURL(account: "acc"))
        let transfers = try store.transfers(account: "acc")
        XCTAssertEqual(transfers.count, 2)
        let claim = try XCTUnwrap(transfers.first { $0.direction == .outgoing })
        XCTAssertEqual(claim.state, .claimSubmitted)
        XCTAssertEqual(claim.revision, 4)
        XCTAssertTrue(claim.soraAccepted)
        XCTAssertEqual(claim.activeSend?.intent, .claim)
        XCTAssertEqual(claim.activeSend?.attempts.first?.raw, "0x02f8")
        XCTAssertNil(claim.activeSend?.minedBlock)
        XCTAssertEqual(claim.soraEraEnd, 1054)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: claim), .watchEthereumSend)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: claim), .claiming)
        // A record with only the first version's required fields: everything added since has a default.
        let bare = try XCTUnwrap(transfers.first { $0.direction == .incoming })
        XCTAssertEqual(bare.ethereumSends, [])
        XCTAssertEqual(bare.pendingApprovals, [])
        XCTAssertEqual(bare.revision, 0)
        XCTAssertFalse(bare.soraAccepted)
        XCTAssertFalse(bare.alreadyReceived)
        XCTAssertNil(bare.ethDecimals)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: bare), .pollIncomingRequest)
    }

    /// A record a newer build wrote (an unknown state), and a row that is no
    /// record at all, are kept as they are while the others are saved.
    func testRowsThisBuildCannotReadAreKeptNotDropped() throws {
        let store = try HashiBridgeStore(directory: directory)
        let known = try store.put(transfer(state: .readyToClaim))
        let url = store.fileURL(account: "acc")
        var rows = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any])
        let future: [String: Any] = ["id": UUID().uuidString, "soraAccount": "acc", "state": "aStateFromTheFuture", "direction": "outgoing",
                                     "requestHash": "0xf00d", "amount": "5"]
        rows.append(future)
        rows.append(42)
        try JSONSerialization.data(withJSONObject: rows).write(to: url)

        XCTAssertEqual(try store.transfers(account: "acc"), [known], "The readable transfer is still shown")
        var changed = known
        changed.error = "claimReverted"
        _ = try store.put(changed)
        _ = try store.put(transfer(state: .soraSubmitted))
        let after = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any])
        XCTAssertEqual(after.count, 4)
        XCTAssertTrue(after.contains { ($0 as? [String: Any])?["state"] as? String == "aStateFromTheFuture"
                && ($0 as? [String: Any])?["requestHash"] as? String == "0xf00d" })
        XCTAssertTrue(after.contains { ($0 as? Int) == 42 })
        XCTAssertEqual(try HashiBridgeStore(directory: directory).transfers(account: "acc").count, 2)
    }

    // MARK: Removing an account

    func testAFinishedFileGoesWithItsAccountAndNoOtherFileDoes() throws {
        let store = try HashiBridgeStore(directory: directory)
        for state in [HashiBridgeState.done, .failed] { _ = try store.put(transfer(state: state)) }
        _ = try store.put(transfer(state: .done, account: "other"))
        let aside = directory.appendingPathComponent("transfers-acc.unreadable-1.json")
        try Data("not json at all".utf8).write(to: aside)
        XCTAssertTrue(try store.removeFinished(account: "acc", othersRemain: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(account: "acc").path))
        XCTAssertEqual(try store.transfers(account: "other").count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: aside.path))
        XCTAssertFalse(try store.removeFinished(account: "acc", othersRemain: true), "Nothing is left")
    }

    func testAnUnfinishedOrUnreadableRowKeepsTheWholeFile() throws {
        let store = try HashiBridgeStore(directory: directory), url = store.fileURL(account: "acc")
        func assertKept(_ label: String) throws {
            let before = try Data(contentsOf: url)
            for othersRemain in [false, true] {
                XCTAssertNotEqual(try? store.removeFinished(account: "acc", othersRemain: othersRemain), true, label)
                XCTAssertEqual(try Data(contentsOf: url), before, label)
            }
        }
        for state in HashiBridgeState.allCases where state != .done && state != .failed {
            try? FileManager.default.removeItem(at: url)
            _ = try store.put(transfer(state: .done)); _ = try store.put(transfer(state: state))
            try assertKept(state.rawValue)
        }
        try? FileManager.default.removeItem(at: url)
        _ = try store.put(transfer(state: .done))
        let finished = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [Any])
        for row in [["soraAccount": "acc", "state": "aStateFromTheFuture"], 42] as [Any] {
            try JSONSerialization.data(withJSONObject: finished + [row]).write(to: url)
            XCTAssertThrowsError(try store.removeFinished(account: "acc", othersRemain: false))
            try assertKept("\(row)")
        }
        try Data("not json at all".utf8).write(to: url)
        XCTAssertThrowsError(try store.removeFinished(account: "acc", othersRemain: false))
        try assertKept("no list")
    }

    /// Another account of the same phrase chooses its Ethereum nonce from this file while a send can still be unknown.
    func testARecentFinishedRowKeepsTheFileOnlyWhileOtherAccountsRemain() throws {
        let store = try HashiBridgeStore(directory: directory)
        let row = try store.put(transfer(state: .done)), hold = HashiBridgeStore.setAsideHold
        for age in [-60, 0, hold - 1] {
            XCTAssertFalse(try store.removeFinished(account: "acc", othersRemain: true, now: row.updatedAt.addingTimeInterval(age)))
        }
        XCTAssertEqual(try store.transfers(account: "acc"), [row])
        XCTAssertTrue(try store.removeFinished(account: "acc", othersRemain: true, now: row.updatedAt.addingTimeInterval(hold)))
        let last = try store.put(transfer(state: .done))
        XCTAssertTrue(try store.removeFinished(account: "acc", othersRemain: false, now: last.updatedAt))
    }

    func testFileThatIsNotAListIsSetAsideNeverDeleted() throws {
        let store = try HashiBridgeStore(directory: directory)
        let url = store.fileURL(account: "acc")
        try Data("not json at all".utf8).write(to: url)
        XCTAssertEqual(try store.transfers(account: "acc"), [])
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let aside = try XCTUnwrap(names.first { $0.contains("unreadable") })
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(aside), encoding: .utf8), "not json at all")
        // New transfers can be saved again.
        XCTAssertNoThrow(try store.put(transfer(state: .soraSubmitted)))
        XCTAssertEqual(try store.transfers(account: "acc").count, 1)
    }

    func testOneRecordPerHashAndNoOverwritingFromAnOldCopy() throws {
        let store = try HashiBridgeStore(directory: directory)
        var first = transfer(state: .soraSubmitted)
        first.soraTxHash = "0x" + String(repeating: "5a", count: 32)
        first = try store.put(first)

        // The same SORA extrinsic, bridge request or Ethereum transaction never gets a second record.
        var sameExtrinsic = transfer(state: .soraSubmitted)
        sameExtrinsic.soraTxHash = "0x" + String(repeating: "5A", count: 32)
        XCTAssertThrowsError(try store.put(sameExtrinsic)) { XCTAssertEqual($0 as? HashiBridgeStore.StoreError, .duplicate(first.id.uuidString)) }
        first.requestHash = "0xb3"
        first.state = .claimSubmitted
        first.ethereumSends = [HashiBridgeEthereumSend(intent: .claim, nonce: "7", attempts: [
            .init(hash: "0xc1", raw: "0x02", maxFeePerGas: "1", maxPriorityFeePerGas: "1", gasLimit: "1")
        ])]
        first = try store.put(first)
        var sameRequest = transfer(state: .readyToClaim)
        sameRequest.requestHash = "0xB3"
        XCTAssertThrowsError(try store.put(sameRequest))
        var sameEthereum = transfer(.incoming, state: .depositSubmitted)
        sameEthereum.ethereumSends = first.ethereumSends
        XCTAssertThrowsError(try store.put(sameEthereum))
        // The same request hash in the other direction is another thing (an incoming request has its own hash space).
        var incoming = transfer(.incoming, state: .waitingSora)
        incoming.requestHash = "0xb3"
        XCTAssertNoThrow(try store.put(incoming))

        // Two readers of the same record: the second to save is refused instead of undoing the first.
        let copyA = try XCTUnwrap(try store.transfer(id: first.id, account: "acc"))
        var copyB = copyA
        var saved = copyA
        saved.error = "replaced"
        saved = try store.put(saved)
        XCTAssertEqual(saved.revision, copyA.revision + 1)
        copyB.state = .done
        XCTAssertThrowsError(try store.put(copyB)) { XCTAssertEqual($0 as? HashiBridgeStore.StoreError, .stale) }
        XCTAssertEqual(try store.transfer(id: first.id, account: "acc"), saved)

        // Accounts do not see each other's transfers.
        XCTAssertEqual(try store.transfers(account: "other"), [])
        _ = try store.put(transfer(state: .done, account: "other"))
        XCTAssertEqual(try store.transfers(account: "other").count, 1)
        XCTAssertEqual(try store.transfers(account: "acc").count, 2)
    }

    func testOldFinishedTransfersGoFirstUnfinishedNeverGo() throws {
        let store = try HashiBridgeStore(directory: directory)
        let unfinished = try store.put(transfer(state: .readyToClaim))
        for _ in 0 ..< HashiBridgeStore.maximumKept + 5 { _ = try store.put(transfer(state: .done)) }
        let kept = try store.transfers(account: "acc")
        XCTAssertEqual(kept.count, HashiBridgeStore.maximumKept)
        XCTAssertTrue(kept.contains { $0.id == unfinished.id })
    }

    // Seed the file directly to control its order and exercise histories already above the soft limit.
    private func seededStore(_ records: [HashiBridgeTransfer], opaque: [Any] = []) throws -> HashiBridgeStore {
        let store = try HashiBridgeStore(directory: directory)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(records)) as? [Any])
        try JSONSerialization.data(withJSONObject: rows + opaque).write(to: store.fileURL(account: "acc"))
        return store
    }

    private func assertRefused(_ item: HashiBridgeTransfer, in store: HashiBridgeStore,
                               error: HashiBridgeStore.StoreError) throws {
        let url = store.fileURL(account: item.soraAccount)
        let original = try Data(contentsOf: url)
        XCTAssertThrowsError(try store.put(item)) { XCTAssertEqual($0 as? HashiBridgeStore.StoreError, error) }
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testFinishingLastRowAboveLimitKeepsSignedPendingAndOpaqueRowsAndRejectsStaleRetry() throws {
        var signed = transfer(state: .claimSubmitted)
        signed.ethereumSends = [.init(intent: .claim, nonce: "7", attempts: [
            .init(hash: "0xc1", raw: "0x02f8", maxFeePerGas: "2", maxPriorityFeePerGas: "1", gasLimit: "120000")
        ])]
        let pending = (1 ..< HashiBridgeStore.maximumKept).map { _ in transfer(state: .soraSubmitted) }
        let last = transfer(.incoming, state: .waitingSora)
        let future = ["state": "future", "requestHash": "0xf00d"]
        let store = try seededStore(pending + [signed, last], opaque: [future, 42])
        var finished = last
        finished.state = .done
        finished.updatedAt.addTimeInterval(10.25)
        let saved = try store.put(finished)
        XCTAssertEqual(saved.revision, last.revision + 1)
        XCTAssertEqual(saved.state, .done)
        XCTAssertEqual(saved.updatedAt, last.updatedAt.addingTimeInterval(10))

        let reopened = try HashiBridgeStore(directory: directory)
        let kept = try reopened.transfers(account: "acc")
        XCTAssertEqual(kept.count, HashiBridgeStore.maximumKept + 1)
        XCTAssertEqual(kept.filter { $0.id == last.id }, [saved])
        XCTAssertTrue(kept.contains(signed))
        XCTAssertTrue(Set(pending.map(\.id)).isSubset(of: Set(kept.map(\.id))))
        let data = try Data(contentsOf: reopened.fileURL(account: "acc"))
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [Any])
        XCTAssertEqual(rows.count, kept.count + 2)
        XCTAssertTrue(rows.contains { $0 as? [String: String] == future })
        XCTAssertTrue(rows.contains { $0 as? Int == 42 })
        try assertRefused(last, in: reopened, error: .stale)
    }

    func testTrimmingSkipsSavedLastRowAndRemovesEarlierFinishedRows() throws {
        let pending = (1 ..< HashiBridgeStore.maximumKept).map { _ in transfer(state: .readyToClaim) }
        var last = transfer(state: .soraSubmitted)
        let store = try seededStore(pending + [transfer(state: .done), transfer(state: .failed), last])
        last.state = .failed
        let saved = try store.put(last)
        let kept = try store.everyTransfer(account: "acc")
        XCTAssertEqual(kept.count, HashiBridgeStore.maximumKept)
        XCTAssertEqual(kept.filter { $0.state.isTerminal }, [saved])
        XCTAssertEqual(Set(kept.map(\.id)), Set((pending + [last]).map(\.id)))
    }

    func testFinishedInsertionAboveLimitKeepsTheNewRecordAndEveryPendingRow() throws {
        let pending = (0 ..< HashiBridgeStore.maximumKept).map { _ in transfer(state: .waitingApprovals) }
        let store = try seededStore(pending + [transfer(state: .done)])
        let inserted = transfer(state: .done)
        XCTAssertEqual(try store.put(inserted), inserted)
        let kept = try store.everyTransfer(account: "acc")
        XCTAssertEqual(kept.count, HashiBridgeStore.maximumKept + 1)
        XCTAssertEqual(kept.filter { $0.state.isTerminal }, [inserted])
        XCTAssertEqual(Set(kept.map(\.id)), Set((pending + [inserted]).map(\.id)))
    }

    func testDuplicateTargetUUIDIsUnreadableAndLeavesFileIntact() throws {
        let target = transfer(state: .readyToClaim)
        var duplicate = target
        duplicate.state = .done
        let store = try seededStore([target, transfer(state: .soraSubmitted), duplicate])
        try assertRefused(target, in: store, error: .unreadable(store.fileURL(account: "acc").lastPathComponent))
    }

    func testMatchingMaximumRevisionIsUnreadableAndLeavesFileIntact() throws {
        var target = transfer(state: .readyToClaim)
        target.revision = Int.max
        let store = try seededStore([target])
        XCTAssertEqual(try store.transfer(id: target.id, account: "acc"), target)
        try assertRefused(target, in: store, error: .unreadable(store.fileURL(account: "acc").lastPathComponent))
    }

    // MARK: Status in one line

    /// Review e #5: a transfer the app signed but did not send that a node included anyway is an ordinary transfer
    /// from its block on: what kept the app from sending it ("the cost went up") is no longer shown.
    func testAnUnsentTransferThatEntersABlockKeepsNoReasonNotToHaveBeenSent() throws {
        for code in ["code:costChanged", "code:dryRunFailed:BadOrigin", "code:unknown"] {
            var withheld = transfer(state: .soraSubmitted)
            withheld.soraTxHash = "0x" + String(repeating: "5a", count: 32)
            withheld.error = code
            XCTAssertTrue(withheld.isWithheld, code)
            let included = try HashiBridgeStateMachine.apply(.soraIncluded(blockHash: "0x01", requestHash: "0x02"), to: withheld)
            XCTAssertEqual(included.state, .soraIncluded)
            XCTAssertNil(included.error, code)
            XCTAssertFalse(included.isWithheld)
            XCTAssertNil(HashiBridgeL10n.reason(of: included), code)
            XCTAssertEqual(HashiBridgeStatusKind.kind(for: included), .waitingSigners)
        }
    }

    // MARK: The screens (found on the real screens, 2026-11-27)

    func testEmptyRegistryCanRecoverOnTheSameBridgeScreen() async throws {
        let harness = HashiBridgeTestHarness()
        let service = try harness.makeService()
        harness.sora.assets = []
        let empty = try await service.tokenOptions()
        XCTAssertTrue(empty.isEmpty)
        harness.sora.assets = World.assets
        let options = try await service.tokenOptions()
        XCTAssertEqual(options.map(\.assetId), World.assets.map(\.assetId))
        XCTAssertEqual(harness.sora.calls.filter { $0 == "registeredAssets" }.count, 2)
    }

    @MainActor
    func testPickerAppliesSearchEnteredBeforeTokensArriveAndDistinguishesNoMatches() throws {
        var retries = 0
        let picker = HashiBridgeTokenPickerViewController(list: .loading, onRetry: { retries += 1 }) { _ in
            XCTFail("Loading and filtering should not select a token")
        }
        picker.loadViewIfNeeded()
        let table = try XCTUnwrap(picker.tableView)
        let search = try XCTUnwrap(picker.navigationItem.searchController)
        let retry = try XCTUnwrap(find("hashi.tokens.retry", in: table) as? UIButton)
        let message = try XCTUnwrap(find("hashi.tokens.loading", in: table) as? UILabel)
        XCTAssertFalse(try XCTUnwrap(table.backgroundView).isHidden)
        XCTAssertTrue(retry.isHidden)
        search.searchBar.text = "  sWaP "
        picker.list = .loaded([])
        XCTAssertEqual(message.text, WalletUX.text("No tokens available"))
        XCTAssertFalse(retry.isHidden)
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)

        picker.list = .loaded([World.option(World.xor), World.option(World.pswap)])
        XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
        XCTAssertEqual(picker.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0)).accessibilityIdentifier, "hashi.token.PSWAP")
        XCTAssertTrue(try XCTUnwrap(table.backgroundView).isHidden)
        search.searchBar.text = "unknown"
        picker.updateSearchResults(for: search)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 0)
        XCTAssertFalse(try XCTUnwrap(table.backgroundView).isHidden)
        XCTAssertTrue(retry.isHidden)
        XCTAssertEqual(message.text, R.string.localizable.searchEmptyState(preferredLanguages: .currentLocale))
        search.searchBar.text = ""
        picker.updateSearchResults(for: search)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 2)
    }

    /// Every row carries its token's logo: the list once showed only symbols and names. A token without
    /// artwork gets the lettered coin, and a row used again never shows the last token's logo.
    @MainActor
    func testPickerRowsShowTheirOwnTokensLogo() async throws {
        let bundled = try Data(contentsOf: XCTUnwrap(R.file.whitelistJson()))
        let list = try XCTUnwrap(AssetWhitelist.decode(bundled, source: .bundled))
        func option(_ id: String, icon: String?) -> HashiBridgeTokenOption {
            let plain = World.option(id)
            return HashiBridgeTokenOption(asset: plain.asset, symbol: plain.symbol, name: plain.name, icon: icon)
        }
        let xorIcon = try XCTUnwrap(list.entry(for: World.xor)?.icon)
        let pswapIcon = try XCTUnwrap(list.entry(for: World.pswap)?.icon)
        let xor = option(World.xor, icon: xorIcon), pswap = option(World.pswap, icon: pswapIcon)
        let picker = HashiBridgeTokenPickerViewController(list: .loaded([xor, pswap, option(World.usdt, icon: nil)]),
                                                          onRetry: {}, onSelect: { _ in })
        picker.loadViewIfNeeded()
        let table = try XCTUnwrap(picker.tableView)
        func row(_ index: Int) throws -> HashiBridgeTokenCell {
            try XCTUnwrap(picker.tableView(table, cellForRowAt: IndexPath(row: index, section: 0)) as? HashiBridgeTokenCell)
        }
        func logo(_ cell: HashiBridgeTokenCell) throws -> PortfolioTokenIconView {
            try XCTUnwrap(views(PortfolioTokenIconView.self, in: cell.contentView).first)
        }
        func image(_ cell: HashiBridgeTokenCell) throws -> UIImage? {
            try views(UIImageView.self, in: logo(cell)).first { !$0.isHidden }?.image
        }
        func waitForLogo(_ cell: HashiBridgeTokenCell) async throws {
            let deadline = Date().addingTimeInterval(20)
            while try logo(cell).alpha == 0, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
            XCTAssertEqual(try logo(cell).alpha, 1, cell.accessibilityIdentifier ?? "")
        }

        let first = try row(0), second = try row(1), third = try row(2)
        XCTAssertEqual(try logo(first).alpha, 0, "The logo's place stays empty until it is drawn")
        // The first row now shows PSWAP: XOR's logo, asked for above, arrives too late for it.
        first.show(pswap, logoDrawn: false)
        try await waitForLogo(second)
        try await waitForLogo(third)
        XCTAssertEqual(try logo(first).alpha, 0)

        let size = HashiBridgeTokenCell.logoSize
        XCTAssertEqual(try image(second)?.pngData(), try XCTUnwrap(PortfolioIconCache.image(for: pswapIcon, size: size)).pngData())
        XCTAssertNil(try image(third))
        XCTAssertEqual(try views(UILabel.self, in: logo(third)).first { !$0.isHidden }?.text, "USDT")
        // Drawn once, a logo is there at once.
        let again = try row(0)
        XCTAssertEqual(try logo(again).alpha, 1)
        XCTAssertEqual(try image(again)?.pngData(), try XCTUnwrap(PortfolioIconCache.image(for: xorIcon, size: size)).pngData())
        XCTAssertEqual(again.accessibilityLabel, "XOR, XOR")
    }

    @MainActor
    private func views<View: UIView>(_ type: View.Type, in view: UIView) -> [View] {
        view.subviews.flatMap { subview in ((subview as? View).map { [$0] } ?? []) + views(type, in: subview) }
    }

    @MainActor
    func testDefaultTokenLoadsBeforeStatusButCannotStartATransfer() async throws {
        let harness = HashiBridgeTestHarness()
        let status = TestGate()
        harness.sora.beforeVerifyContracts = { await status.passed() }
        defer { status.open() }
        let screen = HashiBridgeViewController(service: try harness.makeService(), initialAssetId: World.usdt)
        screen.loadViewIfNeeded()
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        defer {
            screen.beginAppearanceTransition(false, animated: false)
            screen.endAppearanceTransition()
        }
        let token = try XCTUnwrap(find("hashi.token", in: screen.view) as? UIButton)
        let amount = try XCTUnwrap(find("hashi.amount", in: screen.view) as? UITextField)
        let next = try XCTUnwrap(find("hashi.continue", in: screen.view) as? UIButton)
        let deadline = Date().addingTimeInterval(10)
        while token.currentTitle != "USDT", Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(token.currentTitle, "USDT")
        amount.text = "10"
        amount.sendActions(for: .editingChanged)
        XCTAssertFalse(next.isEnabled)
        status.open()
        let quoted = Date().addingTimeInterval(10)
        while !next.isEnabled, Date() < quoted { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(next.isEnabled, "The amount typed during the status read should now be quoted")
        XCTAssertEqual(harness.submitter.prepared, 0)
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
    }

    @MainActor
    private func find(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for subview in view.subviews {
            if let match = find(identifier, in: subview) { return match }
        }
        return nil
    }

    /// The history is built again only when a row changes: rebuilding it on every look at the chain moved
    /// VoiceOver off the row it read, and a tap could land on a row being replaced.
    @MainActor
    func testTheHistoryIsBuiltAgainOnlyWhenARowChanges() throws {
        let harness = HashiBridgeTestHarness()
        let store = try harness.store()
        let waiting = try store.put(transfer(state: .waitingApprovals, account: harness.account.address))
        _ = try store.put(transfer(.incoming, state: .done, account: harness.account.address))
        let screen = HashiBridgeViewController(service: try harness.makeService())
        screen.loadViewIfNeeded()
        func rows() -> [UIView] {
            var found: [UIView] = []
            func walk(_ view: UIView) {
                if view.accessibilityIdentifier?.hasPrefix("hashi.history.") == true { found.append(view) }
                view.subviews.forEach(walk)
            }
            walk(screen.view)
            return found
        }
        XCTAssertTrue(screen.renderHistory())
        let first = rows()
        XCTAssertEqual(first.count, 2)
        XCTAssertFalse(screen.renderHistory(), "Nothing changed: the rows stay")
        XCTAssertFalse(screen.renderHistory())
        XCTAssertTrue(zip(first, rows()).allSatisfy { $0 === $1 }, "The very same rows (VoiceOver keeps its place)")

        var ready = waiting
        ready.state = .readyToClaim
        _ = try store.put(ready)
        XCTAssertTrue(screen.renderHistory(), "A status changed: the rows are built again")
        let second = rows()
        XCTAssertEqual(second.count, 2)
        XCTAssertTrue(second.contains { $0.accessibilityLabel?.contains(HashiBridgeL10n.status(.readyToClaim)) == true })
        XCTAssertFalse(screen.renderHistory())
    }

    /// A Max response can arrive after another edit on the same token and direction.
    @MainActor
    func testMaxLeavesANewerTypedAmountAlone() async throws {
        let harness = HashiBridgeTestHarness()
        let screen = HashiBridgeViewController(service: try harness.makeService(), initialAssetId: World.pswap)
        screen.loadViewIfNeeded()
        screen.beginAppearanceTransition(true, animated: false)
        screen.endAppearanceTransition()
        defer {
            screen.beginAppearanceTransition(false, animated: false)
            screen.endAppearanceTransition()
        }
        let button = try XCTUnwrap(find("hashi.max", in: screen.view) as? UIButton)
        let field = try XCTUnwrap(find("hashi.amount", in: screen.view) as? UITextField)
        let deadline = Date().addingTimeInterval(10)
        repeat {
            button.sendActions(for: .touchUpInside)
            await screen.maxTask?.value
            if !(field.text ?? "").isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        } while Date() < deadline
        XCTAssertEqual(HashiBridgeAmountRule.parse(field.text ?? "", decimals: 18), World.units(1000))

        button.sendActions(for: .touchUpInside)
        let pending = try XCTUnwrap(screen.maxTask)
        field.text = "13"
        field.sendActions(for: .editingChanged)
        await pending.value
        XCTAssertEqual(field.text, "13")
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
        XCTAssertEqual(harness.submitter.prepared, 0)
    }

    /// The round button between the two cards switches both ways, each time saying the direction the form has now,
    /// and the cards' titles follow it.
    @MainActor
    func testTheDirectionSwitchesBothWaysAndShowsWhereItIs() throws {
        let harness = HashiBridgeTestHarness()
        let screen = HashiBridgeViewController(service: try harness.makeService())
        screen.loadViewIfNeeded()
        func find(_ test: (UIView) -> Bool) -> [UIView] {
            var found: [UIView] = []
            func walk(_ view: UIView) {
                if test(view) { found.append(view) }
                view.subviews.forEach(walk)
            }
            walk(screen.view)
            return found
        }
        func titles() -> [String] {
            let sides = ["SORA", "Ethereum"].flatMap { [HashiBridgeL10n.from($0), HashiBridgeL10n.to($0)] }
            return find { ($0 as? UILabel)?.text.map(sides.contains) ?? false }.compactMap { ($0 as? UILabel)?.text }
        }
        let button = try XCTUnwrap(find { $0.accessibilityIdentifier == "hashi.direction" }.first as? UIButton)
        let recipient = try XCTUnwrap(find { $0.accessibilityIdentifier == "hashi.recipient" }.first)
        XCTAssertEqual(button.accessibilityLabel, HashiBridgeL10n.toEthereum)
        XCTAssertEqual(titles(), [HashiBridgeL10n.from("SORA"), HashiBridgeL10n.to("Ethereum")])
        XCTAssertFalse(recipient.isHidden)

        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(button.accessibilityLabel, HashiBridgeL10n.toSora, "The control says Ethereum → SORA")
        XCTAssertEqual(titles(), [HashiBridgeL10n.from("Ethereum"), HashiBridgeL10n.to("SORA")])
        XCTAssertTrue(recipient.isHidden, "The Ethereum → SORA form (no Ethereum recipient)")

        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(button.accessibilityLabel, HashiBridgeL10n.toEthereum, "Back to SORA → Ethereum")
        XCTAssertEqual(titles(), [HashiBridgeL10n.from("SORA"), HashiBridgeL10n.to("Ethereum")])
        XCTAssertFalse(recipient.isHidden, "The SORA → Ethereum form is back")
    }

    /// A reason in small red type on the page reads at well over 4.5:1 (the audit found the text red only
    /// nearly passing over the page).
    func testAReasonOnThePageIsReadable() {
        XCTAssertGreaterThanOrEqual(WalletUX.contrast(HashiBridgeUI.reasonText, WalletUX.page), 6)
        XCTAssertGreaterThan(WalletUX.contrast(HashiBridgeUI.reasonText, WalletUX.page), WalletUX.contrast(Lit.lacquerText, WalletUX.page))
    }

    /// The bridge's pages end at the keyboard, so Continue scrolls into view above the decimal pad (which has no
    /// key that closes it); with no keyboard up they still reach the bottom edge.
    @MainActor
    func testTheBridgePageEndsWhereTheKeyboardBegins() throws {
        let controller = UIViewController()
        let scroll = HashiBridgeUI.page(in: controller, content: HashiBridgeUI.stack([]))
        let bottoms = controller.view.constraints.filter {
            ($0.firstItem as? UIScrollView) === scroll && $0.firstAttribute == .bottom
        }
        let keyboard = try XCTUnwrap(bottoms.first { $0.secondItem === controller.view.keyboardLayoutGuide })
        XCTAssertEqual(keyboard.secondAttribute, .top)
        XCTAssertEqual(keyboard.relation, .lessThanOrEqual, "The keyboard may only shorten the page")
        XCTAssertEqual(keyboard.priority, .required)
        let fill = try XCTUnwrap(bottoms.first { $0.secondItem === controller.view })
        XCTAssertEqual(fill.secondAttribute, .bottom)
        XCTAssertEqual(fill.priority, .required - 1)
        if #available(iOS 17.0, *) { XCTAssertFalse(controller.view.keyboardLayoutGuide.usesBottomSafeArea) }
    }

    /// iOS 27 sometimes leaves a page's keyboard guide without a position after the token sheet closes. The form
    /// then had no height: an empty page with only its title. Here the guide loses its position on purpose.
    @MainActor
    func testTheBridgePageStaysWhenTheKeyboardGuideHasNoPosition() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func height(_ add: (UIViewController) -> UIScrollView) -> (before: CGFloat, after: CGFloat, page: CGFloat, removed: Int) {
            let window = UIWindow(windowScene: scene), controller = UIViewController()
            window.rootViewController = UINavigationController(rootViewController: controller)
            window.isHidden = false
            defer { window.isHidden = true }
            let scroll = add(controller), guide = controller.view.keyboardLayoutGuide
            window.layoutIfNeeded()
            let before = scroll.frame.height
            var removed = 0, next: UIView? = controller.view
            while let view = next {
                let own = view.constraints.filter {
                    ($0.firstItem === guide || $0.secondItem === guide) && $0.firstItem !== scroll && $0.secondItem !== scroll
                }
                NSLayoutConstraint.deactivate(own); removed += own.count
                next = view.superview
            }
            controller.view.setNeedsLayout()
            window.layoutIfNeeded()
            return (before, scroll.frame.height, controller.view.bounds.height - controller.view.safeAreaInsets.top, removed)
        }
        // The old layout, to show that this really is the fault.
        let old = height { controller in
            let scroll = UIScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            controller.view.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: controller.view.keyboardLayoutGuide.topAnchor)
            ])
            if #available(iOS 17.0, *) { controller.view.keyboardLayoutGuide.usesBottomSafeArea = false }
            return scroll
        }
        let new = height { HashiBridgeUI.page(in: $0, content: HashiBridgeUI.stack([])) }
        print("GUIDE old=\(old) new=\(new)")
        XCTAssertGreaterThan(old.removed, 0, "The guide's own constraints were found")
        XCTAssertLessThan(old.after, 1, "The old layout collapses")
        XCTAssertEqual(new.before, new.page, accuracy: 1)
        XCTAssertEqual(new.after, new.page, accuracy: 1, "The page still fills the screen")
    }

    /// The recipient is shown whole: the address wraps instead of being cut off, grows with Dynamic Type, and
    /// stays one line of text (Return ends the entry, a pasted address loses its line breaks).
    @MainActor
    func testTheRecipientFieldShowsTheWholeAddress() throws {
        let field = HashiBridgeAddressField()
        var changes = 0
        field.onChange = { changes += 1 }
        XCTAssertTrue(field.adjustsFontForContentSizeCategory)
        XCTAssertFalse(field.isScrollEnabled, "It grows with its text instead of scrolling it out of sight")
        let address = World.ethereumAccount.checksummed
        field.text = address
        XCTAssertEqual(changes, 0, "Text set in code is not an edit")
        let line = try XCTUnwrap(field.font).lineHeight
        let narrow = field.sizeThatFits(CGSize(width: 160, height: CGFloat.greatestFiniteMagnitude))
        XCTAssertGreaterThan(narrow.height, line * 1.5, "A narrow field wraps the address onto more lines")
        XCTAssertFalse(field.textView(field, shouldChangeTextIn: NSRange(location: 42, length: 0), replacementText: "\n"))
        XCTAssertEqual(field.text, address, "Return adds no line")
        field.text = ""
        XCTAssertFalse(field.textView(field, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "0x9858Ef\nFD23"))
        XCTAssertEqual(field.text, "0x9858EfFD23")
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(field.textView(field, shouldChangeTextIn: NSRange(location: 12, length: 0), replacementText: "2B"))
    }

    /// VoiceOver reads where each step stands in the app's language (it read the code's English words "current",
    /// "pending" in every language before).
    func testEachStepIsReadInTheAppsLanguage() {
        let now = HashiBridgeL10n.status(.waitingSigners)
        XCTAssertEqual(HashiBridgeProgressViewController.spokenStatus(.done, now: now), HashiBridgeL10n.done)
        XCTAssertEqual(HashiBridgeProgressViewController.spokenStatus(.current, now: now), now)
        XCTAssertEqual(HashiBridgeProgressViewController.spokenStatus(.pending, now: now), HashiBridgeL10n.notYet)
        XCTAssertEqual(HashiBridgeProgressViewController.spokenStatus(.failed, now: now), HashiBridgeL10n.failed)
        for status in [HashiBridgeStep.Status.done, .current, .pending, .failed] {
            XCTAssertNotEqual(HashiBridgeProgressViewController.spokenStatus(status, now: now), "\(status)")
        }
        XCTAssertEqual(WalletUX.text("Not yet", language: "ja"), "まだです")
        XCTAssertEqual(WalletUX.text("Done", language: "ja"), "完了")
        XCTAssertEqual(WalletUX.text("Failed", language: "ja"), "失敗")
    }

    func testEveryStateHasItsOwnStatus() {
        func kind(_ direction: HashiBridgeDirection, _ state: HashiBridgeState, _ change: (inout HashiBridgeTransfer) -> Void = { _ in }) -> HashiBridgeStatusKind {
            var item = transfer(direction, state: state)
            change(&item)
            return HashiBridgeStatusKind.kind(for: item)
        }
        let claim = HashiBridgeEthereumSend(intent: .claim, nonce: "1", attempts: [
            .init(hash: "0x01", raw: "0x02", maxFeePerGas: "1", maxPriorityFeePerGas: "1", gasLimit: "1")
        ])
        XCTAssertEqual(kind(.outgoing, .soraSubmitted), .submitted)
        XCTAssertEqual(kind(.outgoing, .soraSubmitted) { $0.soraAccepted = true }, .waitingConfirmations)
        XCTAssertEqual(kind(.outgoing, .soraSubmitted) { $0.error = "code:costChanged" }, .notSentWatched)
        XCTAssertEqual(kind(.outgoing, .soraSubmitted) { $0.error = "code:dryRunFailed:BadOrigin" }, .notSentWatched)
        XCTAssertEqual(kind(.outgoing, .soraIncluded), .waitingSigners)
        XCTAssertEqual(kind(.outgoing, .waitingApprovals), .waitingSigners)
        XCTAssertEqual(kind(.outgoing, .waitingApprovals) { $0.bridgeStatus = "Frozen" }, .pausedByBridge)
        XCTAssertEqual(kind(.outgoing, .waitingApprovals) { $0.bridgeStatus = "Broken" }, .needsOperators)
        XCTAssertEqual(kind(.outgoing, .readyToClaim), .readyToClaim)
        XCTAssertEqual(kind(.outgoing, .claimSubmitted) { $0.ethereumSends = [claim] }, .claiming)
        XCTAssertEqual(kind(.outgoing, .done), .claimed)
        XCTAssertEqual(kind(.outgoing, .done) { $0.alreadyReceived = true }, .alreadyClaimed)
        XCTAssertEqual(kind(.outgoing, .failed), .failed)
        XCTAssertEqual(kind(.outgoing, .failed) { $0.bridgeStatus = "Broken" }, .failed, "A finished transfer shows how it ended")
        XCTAssertEqual(kind(.incoming, .approveSubmitted) { $0.ethereumSends = [claim] }, .approving)
        XCTAssertEqual(kind(.incoming, .approveSubmitted), .waitingForOwner)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer(.incoming, state: .approveSubmitted), isRunning: true), .approving)
        XCTAssertEqual(kind(.incoming, .depositSubmitted), .submitted)
        XCTAssertEqual(kind(.incoming, .depositConfirmed), .waitingConfirmations)
        XCTAssertEqual(kind(.incoming, .waitingSora), .waitingSigners)
        XCTAssertEqual(kind(.incoming, .waitingSora) { $0.bridgeStatus = "Frozen" }, .pausedByBridge)
        XCTAssertEqual(kind(.incoming, .done), .receivedOnSora)
        XCTAssertEqual(kind(.incoming, .failed), .failed)
        // Each status has its own words.
        let texts = HashiBridgeStatusKind.allCases.map(HashiBridgeL10n.status)
        XCTAssertEqual(Set(texts).count, HashiBridgeStatusKind.allCases.count)
        XCTAssertFalse(texts.contains(""))
        let reasons = HashiBridgeAvailability.Reason.allCases.map { HashiBridgeL10n.reason($0) }
        XCTAssertEqual(Set(reasons).count, HashiBridgeAvailability.Reason.allCases.count - 1, "The two recovery causes read the same")
    }

    func testStepsShowConfirmationsAndTheBridgesOwnErrors() {
        var waiting = transfer(.incoming, state: .depositConfirmed)
        waiting.ethereumSends = [HashiBridgeEthereumSend(intent: .deposit, nonce: "1", attempts: [
            .init(hash: "0x0d", raw: "0x02", maxFeePerGas: "1", maxPriorityFeePerGas: "1", gasLimit: "1")
        ], outcome: .succeeded, minedHash: "0x0d", minedBlock: "24000000")]
        waiting.ethereumConfirmations = 12
        var steps = HashiBridgeProgressViewController.steps(for: waiting)
        XCTAssertEqual(steps.map(\.status), [.done, .current, .pending])
        XCTAssertEqual(steps[1].detail, HashiBridgeL10n.confirmations(12, of: 30))
        XCTAssertTrue(steps[1].detail?.contains("12") == true && steps[1].detail?.contains("30") == true)

        var broken = transfer(state: .waitingApprovals)
        broken.requestHash = "0x01"
        broken.bridgeStatus = "Broken"
        broken.bridgeErrors = "FailedToSendSignedTransaction, PublicApprovalsRequireSettlement"
        steps = HashiBridgeProgressViewController.steps(for: broken)
        XCTAssertEqual(steps[1].status, .current)
        XCTAssertTrue(steps[1].detail?.contains("PublicApprovalsRequireSettlement") == true)

        var failed = transfer(state: .failed)
        failed.requestHash = "0x01"
        failed.error = "bridgeFailed"
        failed.bridgeErrors = "NotEnoughLockedLiquidity"
        XCTAssertTrue(HashiBridgeL10n.reason(of: failed)?.hasSuffix("(NotEnoughLockedLiquidity)") == true)
        XCTAssertEqual(HashiBridgeProgressViewController.steps(for: failed).map(\.status), [.done, .failed, .pending, .pending])
        failed.error = "code:ethereumRefused:Invalid signatures"
        XCTAssertTrue(HashiBridgeL10n.reason(of: failed)?.contains("Invalid signatures") == true)
        failed.error = "code:insufficientEthForGas"
        XCTAssertEqual(HashiBridgeL10n.reason(of: failed), HashiBridgeL10n.message(for: HashiBridgeError.insufficientEthForGas))
        failed.error = nil
        XCTAssertNil(HashiBridgeL10n.reason(of: failed))
        // Every error has words of its own that are not the fallback.
        let fallback = HashiBridgeL10n.message(for: HashiBridgeError.cancelled)
        for error in [HashiBridgeError.insufficientXorForFee, .transferLimitReached, .wrongEthereumChain, .ethereumUnavailable,
                      .allowanceChanged, .duplicateTransfer, .paused, .nonceInUse, .recipientIsContract] {
            XCTAssertNotEqual(HashiBridgeL10n.message(for: error), fallback, "\(error)")
        }
        XCTAssertEqual(HashiBridgeL10n.message(for: EthereumRPCError.wrongChain), HashiBridgeL10n.wrongNetwork)
        XCTAssertEqual(HashiBridgeL10n.message(for: EthereumCodingError.badChecksum), HashiBridgeL10n.message(for: HashiBridgeError.invalidRecipient))
    }

    // MARK: Reads

    func testRequestStatusCarriesTheChainsErrors() throws {
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeState("0x00"), HashiBridgeRequestState(status: .pending))
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeState("0x04"), HashiBridgeRequestState(status: .done))
        XCTAssertNil(try HashiBridgeRequestStatus.decodeState(nil))
        // Failed(Module { index: 31, error: [76, 0, 0, 0] }) = ethBridge.NonZeroDust.
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeState("0x03031f4c000000"), HashiBridgeRequestState(status: .failed, errors: ["NonZeroDust"]))
        // Broken(BadOrigin, Module { index: 99, error: [4, …] }) with the metadata's name for the second.
        let broken = try HashiBridgeRequestStatus.decodeState("0x0502036304000000", moduleError: { $0 == 99 && $1 == 4 ? "TransferLimitReached" : nil })
        XCTAssertEqual(broken, HashiBridgeRequestState(status: .broken, errors: ["BadOrigin", "TransferLimitReached"]))
        // Token(…) carries one more byte; an unknown pallet is named by its index.
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeState("0x0507010363050000ff")?.errors, ["Token", "Module 99 error 5"])
        // An error this build cannot read does not hide the status.
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeState("0x03ff"), HashiBridgeRequestState(status: .failed))
        XCTAssertEqual(try HashiBridgeRequestStatus.decodeStorage("0x0502036304000000"), .broken)
        XCTAssertThrowsError(try HashiBridgeRequestStatus.decodeState("0x0001"), "Pending carries nothing")
        XCTAssertThrowsError(try HashiBridgeRequestStatus.decodeState("0x06"))
        XCTAssertThrowsError(try HashiBridgeRequestStatus.decodeState("0x"))
    }

    /// The live metadata of runtime 142 names the pallets' errors by index.
    func testModuleErrorsAreNamedFromTheMetadata() throws {
        let tables = HashiBridgeSoraRPC.moduleTables(try HashiBridgeFixture.spec142Factory().metadata)
        XCTAssertEqual(tables.names[31], "EthBridge")
        let ethBridge = try XCTUnwrap(tables.errors[31])
        for (index, name) in HashiBridgeEventParser.palletErrors {
            XCTAssertTrue(ethBridge.indices.contains(index))
            XCTAssertEqual(ethBridge.indices.contains(index) ? ethBridge[index] : nil, name, "The pinned table agrees with the metadata")
        }
        let proxyIndex = try XCTUnwrap(tables.names.first { $0.value == "BridgeProxy" }?.key)
        let proxy = try XCTUnwrap(tables.errors[proxyIndex])
        XCTAssertEqual(proxy.firstIndex(of: "NotEnoughLockedLiquidity"), 2)
        XCTAssertEqual(proxy.firstIndex(of: "TransferLimitReached"), 4)
        // A dry run refused by the cap, as the node would encode it, reaches the owner as the cap.
        let hex = "0x000103" + String(format: "%02x", proxyIndex) + "04000000"
        let outcome = try HashiBridgeDryRun.decode(hex, moduleName: { tables.names[$0] }, moduleError: { pallet, error in
            tables.errors[pallet].flatMap { $0.indices.contains(error) ? $0[error] : nil }
        })
        XCTAssertEqual(outcome, .dispatchError("TransferLimitReached"))
        XCTAssertEqual(HashiBridgeDryRun.error(for: outcome), .transferLimitReached)
    }

    func testTransferLimitAndItsKeys() throws {
        // 50,000 × 10^18 as u128 LE, then 600 as u32 LE.
        let limit = try EthereumHex.data("0x0000407ba5f06381960a000000000000" + "58020000")
        let consumed = try EthereumHex.data("0x0000a0dec5adc9353600000000000000")
        let decoded = try HashiBridgeTransferLimit.decode(limit: limit, consumed: consumed)
        XCTAssertEqual(decoded.maximum, World.units(50_000))
        XCTAssertEqual(decoded.periodBlocks, 600)
        XCTAssertEqual(decoded.consumed, World.units(1000))
        XCTAssertFalse(decoded.isExhausted)
        XCTAssertTrue(HashiBridgeTransferLimit(maximum: 10, periodBlocks: 600, consumed: 10).isExhausted)
        // Absent values are the pallet's defaults.
        let defaults = try HashiBridgeTransferLimit.decode(limit: nil, consumed: nil)
        XCTAssertEqual(defaults, HashiBridgeTransferLimit(maximum: World.units(50_000), periodBlocks: 600, consumed: 0))
        XCTAssertThrowsError(try HashiBridgeTransferLimit.decode(limit: Data([1, 2, 3]), consumed: nil))
        // twox128("BridgeProxy") ‖ twox128("LimitedAssets") ‖ blake2_128(assetId) ‖ assetId.
        let assetId = try EthereumHex.data(World.xor, length: 32)
        let key = try HashiBridgeContract.limitedAssetKey(assetId: assetId)
        XCTAssertEqual(key.count, 16 + 16 + 16 + 32)
        XCTAssertEqual(key.suffix(32), assetId)
        XCTAssertEqual(key.prefix(16), try HashiBridgeContract.lockedAssetsKey(assetId: assetId).prefix(16), "The same pallet as lockedAssets")
        XCTAssertEqual(HashiBridgeContract.transferLimitKey.prefix(16), key.prefix(16))
        XCTAssertNotEqual(HashiBridgeContract.transferLimitKey, HashiBridgeContract.consumedTransferLimitKey)
    }

    func testAccountRequestsAndOutgoingTransfersAreParsed() throws {
        let listed: [[Any]] = [
            [0, "0x" + String(repeating: "01", count: 32)], [1, "0x" + String(repeating: "02", count: 32)],
            [0, "0x" + String(repeating: "03", count: 32)]
        ]
        let hashes = try HashiBridgeParser.accountRequests(try HashiBridgeFixture.json(["Ok": listed] as [String: Any]))
        XCTAssertEqual(hashes, [World.hash(1), World.hash(3)], "Network 0 only, oldest first")
        XCTAssertThrowsError(try HashiBridgeParser.accountRequests(try HashiBridgeFixture.json(["Err": "x"] as [String: Any])))
        XCTAssertThrowsError(try HashiBridgeParser.accountRequests(try HashiBridgeFixture.json(["Ok": [["0x01"]]] as [String: Any])))

        // The real mainnet row of sora.json (request 0xb30918ae…).
        let sora = try HashiBridgeFixture.object("sora")
        let rpc = try XCTUnwrap(sora["rpc"] as? [String: Any])
        let response = try XCTUnwrap((rpc["getRequests"] as? [String: Any])?["response"])
        let requests = try HashiBridgeParser.outgoingTransfers(try HashiBridgeFixture.json(response))
        XCTAssertEqual(requests.count, 1)
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(EthereumHex.string(request.hash), "0xb30918ae8c36f2e0bcbb7209e8442f0145f8b9e9bb829d2c6cba8dfdc9572761")
        XCTAssertEqual(request.from, World.soraAddress)
        XCTAssertEqual(request.to, World.outsider)
        XCTAssertEqual(request.assetId, World.pswap)
        XCTAssertEqual(request.amount, BigUInt("2724999999999999994633471"))
        XCTAssertEqual(request.blockNumber, 28_490_707)
        XCTAssertEqual(request.extrinsicIndex, 1)
        XCTAssertEqual(request.status, .approvalsReady)
        // Rows that are not outgoing transfers are skipped, not errors.
        let incomingRow: [Any] = [["Incoming": [["Transfer": ["from": "0x00"]], "0x01"] as [Any]], "Done"]
        let otherRow: [Any] = [["Outgoing": [["AddAsset": ["asset_id": "0x00"]], "0x" + String(repeating: "04", count: 32)] as [Any]], "Pending"]
        let mixed = try HashiBridgeParser.outgoingTransfers(try HashiBridgeFixture.json(["Ok": [incomingRow, otherRow]] as [String: Any]))
        XCTAssertEqual(mixed, [])
    }

    // MARK: Answers that must not be trusted (review 2026-11-26)

    /// An approved request without its network, a signer report that is not an object,
    /// and amounts beyond the pallet's u128 are refused, never guessed.
    func testMalformedAnswersAreRefusedNotGuessed() throws {
        let recipient = World.ethereumAccount.lowercased
        func approved(network: Any?) throws -> JSON {
            var transfer: [String: Any] = ["currency_id": ["AssetId": "0x" + String(repeating: "02", count: 32)], "amount": "0x10",
                                           "to": recipient, "from": recipient, "tx_hash": "0x" + String(repeating: "ab", count: 32)]
            if let network { transfer["network_id"] = network }
            let approvals = [["r": Array(repeating: 1, count: 32), "s": Array(repeating: 2, count: 32), "v": 0] as [String: Any]]
            return try HashiBridgeFixture.json(["Ok": [[["Transfer": transfer], approvals] as [Any]]])
        }
        XCTAssertThrowsError(try HashiBridgeParser.approvedRequests(try approved(network: nil))) { error in
            XCTAssertEqual(error as? HashiBridgeError, .malformedResponse("network_id"))
        }
        XCTAssertEqual(try HashiBridgeParser.approvedRequests(try approved(network: 0)).first?.networkId, 0)
        XCTAssertEqual(try HashiBridgeParser.approvedRequests(try approved(network: "0x" + String(repeating: "00", count: 32))).first?.networkId, 0)
        XCTAssertEqual(try HashiBridgeParser.approvedRequests(try approved(network: 1)).first?.networkId, 1)

        // The remote config: only an object is a report (null or a string used to raise an exception).
        for value in ["null", "\"up\"", "3", "[]"] {
            let config = Data(("{\"hashi_bridge_status\": " + value + "}").utf8)
            XCTAssertNil(try HashiBridgeSignerReportRule.parse(configJSON: config), value)
        }
        let good = Data(#"{"hashi_bridge_status": {"reportedAt": "2026-11-26T00:00:00Z", "activeSigners": 3, "registeredPeers": 3, "requiredSignatures": 3}}"#.utf8)
        XCTAssertEqual(try HashiBridgeSignerReportRule.parse(configJSON: good)?.activeSigners, 3)

        // u128: the pallet's balances cannot hold more.
        let max = HashiBridgeAmountRule.u128Max
        XCTAssertNoThrow(try HashiBridgeAmountRule.validateOutgoing(max, kind: .thischain, soraPrecision: 18, ethDecimals: 18))
        XCTAssertThrowsError(try HashiBridgeAmountRule.validateOutgoing(max + 1, kind: .thischain, soraPrecision: 18, ethDecimals: 18))
        XCTAssertEqual(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: max, kind: .thischain, soraPrecision: 18,
                                                                    ethDecimals: 18, factor: 1), max)
        XCTAssertThrowsError(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: max + 1, kind: .thischain, soraPrecision: 18,
                                                                          ethDecimals: 18, factor: 1))
        // USDT: 6 Ethereum decimals become 18 on SORA; a deposit that would pass 2^128 there is refused.
        let usdtTooBig = (max / BigUInt(10).power(12)) + 1
        XCTAssertThrowsError(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: usdtTooBig, kind: .sidechain, soraPrecision: 18,
                                                                          ethDecimals: 6, factor: 1))
    }

    /// What is signed after the PIN never costs more per gas than what the owner saw.
    func testFeesAreCappedAtWhatWasShown() {
        let shown = BigUInt(30) * World.gwei
        let now = HashiBridgeGasRule.fees(baseFee: 40 * World.gwei, suggestedPriority: 2 * World.gwei)
        let capped = HashiBridgeGasRule.capped(now, at: shown)
        XCTAssertEqual(capped.maxFeePerGas, shown)
        XCTAssertEqual(capped.maxPriorityFeePerGas, 2 * World.gwei)
        XCTAssertEqual(HashiBridgeGasRule.capped(now, at: nil), now)
        let cheaper = HashiBridgeGasRule.fees(baseFee: 5 * World.gwei, suggestedPriority: World.gwei)
        XCTAssertEqual(HashiBridgeGasRule.capped(cheaper, at: shown), cheaper, "Lower fees are kept as they are")
        let tiny = HashiBridgeGasRule.capped(HashiBridgeGasRule.Fees(maxPriorityFeePerGas: 3 * World.gwei, maxFeePerGas: 50 * World.gwei),
                                             at: World.gwei)
        XCTAssertEqual(tiny.maxPriorityFeePerGas, World.gwei, "The priority fee stays within the cap")
    }

    /// Ethereum signings run one at a time, in order, even when started together.
    func testSigningGateRunsOneAtATime() async throws {
        let gate = HashiBridgeSigningGate()
        let log = SigningLog()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0 ..< 6 {
                group.addTask {
                    try await gate.run {
                        log.enter(index)
                        try await Task.sleep(nanoseconds: 20_000_000)
                        log.leave(index)
                    }
                }
            }
            try await group.waitForAll()
        }
        XCTAssertEqual(log.maximumInside, 1)
        XCTAssertEqual(log.finished.count, 6)
        // A failing body releases the gate.
        await XCTAssertThrowsErrorAsync { try await gate.run { throw HashiBridgeError.cancelled } }
        let after = try await gate.run { 42 }
        XCTAssertEqual(after, 42)
    }

    private final class SigningLog: @unchecked Sendable {
        private let lock = NSLock()
        private var inside = 0
        private(set) var maximumInside = 0
        private(set) var finished: [Int] = []
        func enter(_ index: Int) { lock.withLock { inside += 1; maximumInside = Swift.max(maximumInside, inside) } }
        func leave(_ index: Int) { lock.withLock { inside -= 1; finished.append(index) } }
    }
}

private func XCTAssertThrowsErrorAsync(_ body: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
    do {
        try await body()
        XCTFail("Expected an error", file: file, line: line)
    } catch {}
}
