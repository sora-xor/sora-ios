// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import XCTest
@testable import SoraPassport

/// What two bridge screens, or two SORA accounts, share without knowing of each other.
///
/// Every screen has a service object and a model of its own (the bridge can be opened from the More
/// menu, from an asset and from a history row at once). They share the transfer file, the Ethereum
/// account and the app's signing gate, nothing else. So:
/// - two screens confirming the same step sign it once, and never spend more than the screen that was
///   confirmed showed (the quote carries the record's revision; the service reads the record again at
///   the signing gate);
/// - two SORA accounts of one phrase have one Ethereum account and one nonce space: neither reuses
///   nor skips a nonce the other holds, also after the app was killed and started again.
final class HashiBridgeSharedStateTests: XCTestCase {
    private typealias World = HashiBridgeTestWorld
    private var harness: HashiBridgeTestHarness!

    override func setUp() {
        super.setUp()
        harness = HashiBridgeTestHarness()
    }

    override func tearDown() {
        harness = nil
        super.tearDown()
    }

    // MARK: Fixtures

    /// A second SORA account of the same phrase (another key type): its own SORA address and transfer
    /// file, the same Ethereum account.
    private lazy var second: AccountItem = {
        let address = (try? SS58AddressFactory().address(fromAccountId: Data(repeating: 2, count: 32), type: 69)) ?? ""
        return AccountItem(address: address, cryptoType: .ed25519, networkType: 69, username: "second account",
                           publicKeyData: Data(repeating: 2, count: 32),
                           settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 1, isSelected: false)
    }()

    /// A withdrawal the bridge has approved, saved as an app that tracked it would have it.
    private func readyToClaim(_ byte: UInt8, account: AccountItem? = nil) throws -> HashiBridgeTransfer {
        let requestHash = World.hash(byte)
        let now = Date()
        let transfer = HashiBridgeTransfer(
            id: UUID(), direction: .outgoing, soraAccount: (account ?? harness.account).address, assetId: World.pswap, symbol: "PSWAP",
            assetKind: .thischain, amount: String(World.units(125)), ethAmount: String(World.units(125)),
            ethToken: World.pswapToken.checksummed, recipient: World.ethereumAccount.checksummed,
            ethereumAccount: World.ethereumAccount.checksummed,
            soraTxHash: "0x" + String(repeating: String(format: "%02x", byte), count: 32), requestHash: EthereumHex.string(requestHash),
            state: .readyToClaim, soraPrecision: 18, ethDecimals: 18, createdAt: now, updatedAt: now)
        harness.sora.approved[requestHash] = HashiBridgeApprovedRequest(
            currency: .assetId(try EthereumHex.data(World.pswap, length: 32)), amount: World.units(125), to: World.ethereumAccount,
            from: World.outsider, txHash: requestHash, networkId: 0,
            signatures: [0, 1, 0].map { .init(rValue: Data(repeating: 1, count: 32), sValue: Data(repeating: 2, count: 32), vValue: $0) })
        harness.sora.set(.approvalsReady, for: requestHash)
        return try harness.store().put(transfer)
    }

    /// One bridge screen: a service object and a model of its own.
    private func screen(_ transfer: HashiBridgeTransfer, account: AccountItem? = nil) throws -> HashiBridgeProgressModel {
        HashiBridgeProgressModel(service: try harness.makeService(account: account), transferId: transfer.id)
    }

    private func quote(_ preview: HashiBridgeActionPreview, file: StaticString = #filePath, line: UInt = #line) throws -> HashiBridgeActionQuote {
        guard case let .quote(quote) = preview else {
            XCTFail("Expected a quote", file: file, line: line)
            throw HashiBridgeError.cancelled
        }
        return quote
    }

    private func sentFields() throws -> [HashiBridgeRawTransaction.Fields] {
        try harness.ethereum.sent.map { try HashiBridgeRawTransaction.decode(try EthereumHex.data($0.raw)) }
    }

    private func withdrawalLog(_ byte: UInt8) -> [String: Any] {
        FakeHashiEthereum.log(HashiBridgeContract.bridge, topics: [HashiBridgeReceiptRule.withdrawalTopic], data: World.hash(byte))
    }

    // MARK: Two screens, one transfer

    /// The claim is open on two screens. Both show its cost, both are confirmed at the same moment:
    /// one claim is signed, at no more than was shown, and neither screen shows an error.
    func testAClaimConfirmedOnTwoScreensAtOnceIsSignedOnce() async throws {
        for round in 0 ..< 4 {
            let transfer = try readyToClaim(0xA0 + UInt8(round))
            let first = try screen(transfer), other = try screen(transfer)
            let shown = try quote(try await first.preview(.claim))
            let otherPreview = try await other.preview(.claim)
            XCTAssertEqual(try quote(otherPreview), shown)
            let before = harness.ethereum.sent.count
            // Fees rise after both sheets were shown: neither confirmation may pay the new price.
            harness.ethereum.baseFee = 40 * World.gwei

            async let one = first.confirm()
            async let two = other.confirm()
            let results = try await [one, two]

            XCTAssertEqual(results.map { $0?.state }, [.claimSubmitted, .claimSubmitted], "Both screens end on the claim that was sent")
            XCTAssertEqual(harness.ethereum.sent.count, before + 1, "One signature, one broadcast")
            let saved = try harness.stored(transfer.id)
            XCTAssertEqual(saved.ethereumSends.count, 1)
            XCTAssertEqual(saved.activeSend?.attempts.count, 1)
            let fields = try XCTUnwrap(try sentFields().last)
            XCTAssertLessThanOrEqual(fields.gasLimit * fields.maxFeePerGas, shown.maximumGasCost, "Never more than the sheet showed")
            XCTAssertEqual(fields.maxFeePerGas, shown.maxFeePerGas)
            harness.ethereum.baseFee = 10 * World.gwei
            // Mined: the next round starts from a settled nonce.
            harness.ethereum.usedHashes.insert(World.hash(0xA0 + UInt8(round)))
            harness.ethereum.setReceipt(harness.ethereum.sent[before].hash, succeeded: true, logs: [withdrawalLog(0xA0 + UInt8(round))])
            harness.ethereum.confirmLatestNonce(fields.nonce + 1)
            let done = try await first.service.refresh(transfer.id)
            XCTAssertEqual(done.state, .done)
        }
    }

    /// The same sheet confirmed twice on one screen (a double tap after the PIN): the second takes nothing.
    func testASecondConfirmationOfTheSameSheetDoesNothing() async throws {
        let transfer = try readyToClaim(0xA8)
        let model = try screen(transfer)
        _ = try quote(try await model.preview(.claim))
        let first = try await model.confirm()
        XCTAssertEqual(first?.state, .claimSubmitted)
        let again = try await model.confirm()
        XCTAssertNil(again, "The sheet's quote is taken by its one confirmation")
        XCTAssertEqual(harness.ethereum.sent.count, 1)
    }

    /// A speed-up is open on two screens, each showing the same higher fee. Confirmed on both at once it
    /// is signed once: together the two screens never pay more than either of them showed.
    func testASpeedUpConfirmedOnTwoScreensAtOnceIsSignedOnce() async throws {
        let transfer = try readyToClaim(0xA9)
        let first = try screen(transfer), other = try screen(transfer)
        _ = try await first.service.authorizedClaim(transfer.id)
        XCTAssertEqual(harness.ethereum.sent.count, 1)

        let shown = try quote(try await first.preview(.speedUp))
        let otherPreview = try await other.preview(.speedUp)
        XCTAssertEqual(try quote(otherPreview), shown)
        XCTAssertEqual(shown.maxFeePerGas, 21 * World.gwei * 1125 / 1000)
        // Fees have doubled meanwhile: a speed-up computed now would cost more than either sheet shows.
        harness.ethereum.baseFee = 40 * World.gwei

        async let one = first.confirm()
        async let two = other.confirm()
        let results = try await [one, two]

        XCTAssertEqual(results.map { $0?.activeSend?.attempts.count }, [2, 2], "Both screens end on the one speed-up")
        XCTAssertEqual(harness.ethereum.sent.count, 2, "The claim and one speed-up: no third transaction")
        let fields = try sentFields()
        XCTAssertEqual(fields[1].nonce, fields[0].nonce)
        XCTAssertEqual(fields[1].maxFeePerGas, shown.maxFeePerGas)
        XCTAssertEqual(fields[1].gasLimit, shown.gasLimit)
        XCTAssertEqual(try harness.stored(transfer.id).activeSend?.attempts.count, 2)
    }

    /// A speed-up sheet is left open on one screen while another screen speeds the claim up, twice. The
    /// sheet left open is then confirmed: its step is long done at a higher fee, so nothing is signed for it.
    func testASheetLeftOpenSignsNothingAfterAnotherScreenSpedUp() async throws {
        let transfer = try readyToClaim(0xAA)
        let left = try screen(transfer), busy = try screen(transfer)
        _ = try await busy.service.authorizedClaim(transfer.id)
        let old = try quote(try await left.preview(.speedUp))

        _ = try quote(try await busy.preview(.speedUp))
        _ = try await busy.confirm()
        let second = try quote(try await busy.preview(.speedUp))
        XCTAssertGreaterThan(second.maxFeePerGas, old.maxFeePerGas)
        _ = try await busy.confirm()
        XCTAssertEqual(harness.ethereum.sent.count, 3)

        let result = try await left.confirm()
        XCTAssertEqual(result?.activeSend?.attempts.count, 3, "The screen shows the transfer as it is")
        XCTAssertEqual(harness.ethereum.sent.count, 3, "Nothing signed for the sheet that was left open")
        // Each transaction cost at most what the sheet it was confirmed on showed.
        let fields = try sentFields()
        XCTAssertEqual(fields[1].maxFeePerGas, old.maxFeePerGas)
        XCTAssertEqual(fields[2].maxFeePerGas, second.maxFeePerGas)
    }

    /// The claim's cost is on a sheet when the transfer's record changes for another reason (the bridge
    /// freezes the request, seen by the other screen's poll). The sheet's cost may no longer hold: the
    /// confirmation signs nothing and asks to look again.
    func testAConfirmationAfterTheRecordChangedAsksAgain() async throws {
        let transfer = try readyToClaim(0xAB)
        let sheet = try screen(transfer), watcher = try screen(transfer)
        let shown = try quote(try await sheet.preview(.claim))

        harness.sora.set(.frozen, for: World.hash(0xAB))
        let frozen = try await watcher.service.refresh(transfer.id)
        XCTAssertEqual(frozen.bridgeStatus, "Frozen")
        XCTAssertGreaterThan(frozen.revision, shown.revision)

        await assertHashiThrows(.costChanged) { try await sheet.confirm() }
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Nothing was signed")
        XCTAssertEqual(try harness.stored(transfer.id).state, .readyToClaim)

        // While it is frozen there is nothing to confirm (review 2026-11-27, I-M). The bridge lifts the freeze.
        await assertHashiThrows(.requestOnHold(broken: false)) { _ = try await sheet.preview(.claim) }
        harness.sora.set(.approvalsReady, for: World.hash(0xAB))
        let lifted = try await watcher.service.refresh(transfer.id)
        XCTAssertNil(lifted.bridgeStatus)
        XCTAssertGreaterThan(lifted.revision, frozen.revision)

        // Looked at again and confirmed again: it goes out at the cost now shown.
        let again = try quote(try await sheet.preview(.claim))
        XCTAssertEqual(again.revision, lifted.revision)
        let claimed = try await sheet.confirm()
        XCTAssertEqual(claimed?.state, .claimSubmitted)
        XCTAssertEqual(harness.ethereum.sent.count, 1)
    }

    /// A quote for one step never signs another: a claim's quote handed back as a speed-up of the same
    /// transfer, or with more gas than was read, is refused by the record's revision or by the cost.
    func testOnlyTheQuotedStepAtTheQuotedCostIsSigned() async throws {
        let transfer = try readyToClaim(0xAC)
        let service = try harness.makeService()
        let shown = try quote(try await service.preview(.claim, of: transfer.id))
        // The estimate grows past what the sheet showed before the PIN is entered.
        harness.ethereum.estimate = shown.gasLimit + 1
        await assertHashiThrows(.costChanged) { try await service.authorized(shown) }
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
        harness.ethereum.estimate = 100_000

        let forged = HashiBridgeActionQuote(action: .speedUp, gasLimit: shown.gasLimit, maxFeePerGas: shown.maxFeePerGas, value: 0,
                                            ethBalance: shown.ethBalance, transferId: transfer.id, revision: shown.revision)
        await assertHashiThrows(.nonceInUse) { try await service.authorized(forged) }
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "A step that is not pending cannot be sped up")
    }

    /// An incoming transfer waits for its owner on two screens (the app was restarted after the approval).
    /// Continue is confirmed on both at once: one sequence runs, one deposit is signed, and every screen
    /// sees that it is running.
    func testContinueConfirmedOnTwoScreensAtOnceMakesOneDeposit() async throws {
        let amount = World.units(50)
        let dead = try harness.makeService(pollInterval: 3600)
        let started = try await dead.authorizedStartIncoming(
            try await dead.quoteIncoming(option: World.option(World.dai), ethAmount: amount))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }
        let approval = harness.ethereum.sent[0]
        harness.restart()
        harness.ethereum.setAllowance(amount, for: World.daiToken)
        harness.ethereum.setReceipt(approval.hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)

        let first = try screen(started), other = try screen(started)
        let waiting = try await first.service.refresh(started.id)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: waiting, isRunning: first.service.isRunning(started.id)), .continueIncoming)
        let shown = try quote(try await first.preview(.continueIncoming))
        let otherPreview = try await other.preview(.continueIncoming)
        XCTAssertEqual(try quote(otherPreview), shown)

        async let one = first.confirm()
        async let two = other.confirm()
        _ = try await [one, two]
        try await harness.waitUntil("the deposit") { harness.ethereum.sent.count >= 2 }
        try await harness.waitUntil("the sequence to end") { !first.service.isRunning(started.id) && !other.service.isRunning(started.id) }

        let deposits = harness.ethereum.sent.filter { $0.hash != approval.hash }
        XCTAssertEqual(deposits.count, 1, "One deposit, signed once")
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(deposits[0].raw))
        XCTAssertLessThanOrEqual(fields.gasLimit, shown.gasLimit)
        XCTAssertLessThanOrEqual(fields.maxFeePerGas, shown.maxFeePerGas)
        XCTAssertEqual(try harness.stored(started.id).state, .depositSubmitted)
        XCTAssertEqual(try harness.stored(started.id).ethereumSends.map(\.intent), [.approve, .deposit])
    }

    /// "Running" is a fact about the app, not about the screen that started the sequence: another screen
    /// shows it as running and offers no step of its own under it.
    func testARunningSequenceIsSeenByEveryScreen() async throws {
        harness.ethereum.setAllowance(0, for: World.daiToken)
        let starter = try harness.makeService()
        let started = try await starter.authorizedStartIncoming(
            try await starter.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(10)))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }

        let other = try harness.makeService()
        XCTAssertTrue(other.isRunning(started.id))
        let pending = try harness.stored(started.id)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: pending, isRunning: other.isRunning(started.id)), .approving)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: pending, isRunning: other.isRunning(started.id),
                                                                now: Date(timeIntervalSinceNow: 3600)), .none)
        await assertHashiThrows(.nonceInUse) { try await other.preview(.speedUp, of: started.id) }
        await assertHashiThrows(.nonceInUse) { try await other.preview(.continueIncoming, of: started.id) }
        XCTAssertEqual(harness.ethereum.sent.count, 1)

        // The approval reverts: the sequence ends for every screen.
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: false)
        try await harness.waitUntil("the sequence to end") { !other.isRunning(started.id) }
        XCTAssertFalse(starter.isRunning(started.id))
    }

    /// Two screens start a SORA → Ethereum transfer of the same account at the same moment: the two
    /// would share the account's SORA nonce, so one is prepared and the other is refused before signing.
    func testTwoScreensNeverPrepareTwoSoraTransfersAtOnce() async throws {
        let first = try harness.makeService(), other = try harness.makeService()
        let quote = try await first.quoteOutgoing(option: World.option(World.pswap), amount: World.units(5), recipient: World.ethereumAccount)
        let gate = DispatchSemaphore(value: 0)
        let entered = expectation(description: "the first transfer is at the node")
        harness.submitter.onSubmit = {
            entered.fulfill()
            gate.wait()
        }
        async let one = first.authorizedStartOutgoing(quote)
        await fulfillment(of: [entered], timeout: 20)
        await assertHashiThrows(.nonceInUse) { try await other.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 1, "The second was never signed")
        harness.submitter.onSubmit = nil
        gate.signal()
        let transfer = try await one
        XCTAssertEqual(transfer.state, .soraSubmitted)
    }

    // MARK: Two SORA accounts, one Ethereum account

    /// Two SORA accounts of one phrase sign at the same moment. Each has its own transfer file; the
    /// Ethereum nonces are one sequence: no nonce is used twice, none is skipped, also when an endpoint
    /// lags and after the app was killed and started again.
    func testTwoAccountsOfOnePhraseNeverShareANonce() async throws {
        let mine = try readyToClaim(0xB0)
        let theirs = try readyToClaim(0xB1, account: second)
        XCTAssertNotEqual(try harness.store().fileURL(account: second.address), try harness.store().fileURL(account: harness.account.address))
        let firstAccount = try harness.makeService(), secondAccount = try harness.makeService(account: second)
        let overview = await secondAccount.overview()
        XCTAssertEqual(overview.ethereumAccount, World.ethereumAccount, "The same phrase gives the same Ethereum account")

        async let one = firstAccount.authorizedClaim(mine.id)
        async let two = secondAccount.authorizedClaim(theirs.id)
        _ = try await [one, two]
        XCTAssertEqual(try sentFields().map(\.nonce).sorted(), [7, 8], "One nonce each, in sequence")

        // A lagging endpoint still counts 7 as the next nonce. The first account's next claim must see
        // the second account's pending transaction as well as its own.
        harness.ethereum.pendingNonce = 7
        let third = try readyToClaim(0xB2)
        _ = try await firstAccount.authorizedClaim(third.id)
        XCTAssertEqual(try sentFields().last?.nonce, 9)

        // Killed and started again, the second account selected: both files are read from disk.
        harness.restart()
        harness.ethereum.pendingNonce = 7
        let fourth = try readyToClaim(0xB3, account: second)
        _ = try await harness.makeService(account: second).authorizedClaim(fourth.id)
        XCTAssertEqual(try sentFields().last?.nonce, 10)
        XCTAssertEqual(Set(try sentFields().map(\.nonce)).count, 4, "Four transactions, four nonces")
    }

    /// A node refuses the second account's claim. The refused transaction is watched for a while (a
    /// refusal is no proof that no node took it), and while it is, the first account does not take its
    /// nonce. The app is killed and started again in between: what is on disk still says so.
    func testARefusedSendOfOneAccountHoldsItsNonceForTheOtherAcrossARestart() async throws {
        let theirs = try readyToClaim(0xB4, account: second)
        let secondAccount = try harness.makeService(account: second)
        harness.ethereum.sendRejection = "max fee per gas less than block base fee"
        await assertHashiThrows(.claimWouldRevert("max fee per gas less than block base fee")) {
            try await secondAccount.authorizedClaim(theirs.id)
        }
        harness.ethereum.sendRejection = nil
        let refused = try XCTUnwrap(try harness.store().transfer(id: theirs.id, account: second.address))
        XCTAssertEqual(refused.state, .claimSubmitted)
        XCTAssertEqual(refused.activeSend?.nonce, "7")
        XCTAssertNotNil(refused.activeSend?.refusedAt)
        XCTAssertTrue(harness.ethereum.sent.isEmpty)

        // Killed and started again; now the first account is the selected one.
        harness.restart()
        let firstAccount = try harness.makeService()
        XCTAssertTrue(firstAccount.transfers().isEmpty, "The first account's own history holds nothing")
        let mine = try readyToClaim(0xB5)
        _ = try await firstAccount.authorizedClaim(mine.id)
        XCTAssertEqual(try sentFields().filter { $0.nonce == 7 }.count, 1,
                       "Nonce 7 belongs to the refused claim: the watch sent its identical bytes again, nothing else took it")
        XCTAssertEqual(harness.ethereum.sent.first?.raw, refused.activeSend?.attempts.first?.raw)
        XCTAssertEqual(try harness.stored(mine.id).activeSend?.nonce, "8", "The first account did not take the held nonce")

        // Both are mined, each at its own nonce.
        harness.ethereum.usedHashes = [World.hash(0xB4), World.hash(0xB5)]
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: true, logs: [withdrawalLog(0xB4)])
        harness.ethereum.setReceipt(try XCTUnwrap(try harness.stored(mine.id).activeSend?.hashes.first), succeeded: true,
                                    logs: [withdrawalLog(0xB5)])
        harness.ethereum.confirmLatestNonce(9)
        let mineDone = try await firstAccount.refresh(mine.id)
        XCTAssertEqual(mineDone.state, .done)
        let theirsDone = try await harness.makeService(account: second).refresh(theirs.id)
        XCTAssertEqual(theirsDone.state, .done)
    }

    /// The refused transaction of the other account was never taken by any node: once it has been
    /// watched long enough it is let go, by whichever account signs next, and its nonce is used again
    /// rather than skipped (a skipped nonce would block every later transaction).
    func testANonceLetGoByOneAccountIsTheNextOneUsedByTheOther() async throws {
        let theirs = try readyToClaim(0xB7, account: second)
        let secondAccount = try harness.makeService(account: second)
        harness.ethereum.sendRejection = "max fee per gas less than block base fee"
        await assertHashiThrows(.claimWouldRevert("max fee per gas less than block base fee")) {
            try await secondAccount.authorizedClaim(theirs.id)
        }
        let refusedRaw = try XCTUnwrap(try harness.store().transfer(id: theirs.id, account: second.address)?.activeSend?.attempts.first?.raw)
        // The node keeps refusing exactly these bytes, so the watch's rebroadcast changes nothing.
        harness.ethereum.onSend = { [harness] raw in
            harness?.ethereum.sendRejection = raw == refusedRaw ? "max fee per gas less than block base fee" : nil
        }
        let firstAccount = try harness.makeService()
        let early = try readyToClaim(0xB8)
        _ = try await firstAccount.authorizedClaim(early.id)
        XCTAssertEqual(try harness.stored(early.id).activeSend?.nonce, "8", "Held while it is watched")

        // Past the release time the refused claim's nonce is still free and it has no receipt.
        var aged = try XCTUnwrap(try harness.store().transfer(id: theirs.id, account: second.address))
        aged.ethereumSends[aged.ethereumSends.count - 1].refusedAt = Date(timeIntervalSinceNow: -(HashiBridgeContract.refusedReleaseSeconds + 20))
        _ = try harness.store().put(aged)
        harness.restart()
        let relaunched = try harness.makeService()
        let late = try readyToClaim(0xB9)
        // The node cannot count nonce 8 as pending while 7 is missing: it answers 7.
        harness.ethereum.pendingNonce = 7
        _ = try await relaunched.authorizedClaim(late.id)
        XCTAssertEqual(try harness.stored(late.id).activeSend?.nonce, "7", "The freed nonce is filled, not skipped")
        let released = try XCTUnwrap(try harness.store().transfer(id: theirs.id, account: second.address))
        XCTAssertEqual(released.state, .readyToClaim, "The other account's claim is offered again")
        XCTAssertTrue(released.ethereumSends.isEmpty)
        XCTAssertEqual(try sentFields().map(\.nonce), [8, 7])
    }

    /// The store hands out every transfer of an Ethereum account, whichever SORA account's file holds it,
    /// and nothing of another Ethereum account.
    func testTheStoreFindsAnEthereumAccountsTransfersInEveryFile() throws {
        let mine = try readyToClaim(0xBA)
        let theirs = try readyToClaim(0xBB, account: second)
        let now = Date()
        let foreign = HashiBridgeTransfer(
            id: UUID(), direction: .outgoing, soraAccount: second.address, assetId: World.pswap, symbol: "PSWAP", assetKind: .thischain,
            amount: "1", ethAmount: "1", ethToken: World.pswapToken.checksummed, recipient: World.outsider.checksummed,
            ethereumAccount: World.outsider.checksummed, requestHash: EthereumHex.string(World.hash(0xBD)), state: .readyToClaim,
            createdAt: now, updatedAt: now)
        _ = try harness.store().put(foreign)
        // A file set aside as unreadable and a file that is not a list are passed over.
        try Data("not json".utf8).write(to: harness.directory.appendingPathComponent("transfers-x.unreadable-1.json"))
        try Data("{}".utf8).write(to: harness.directory.appendingPathComponent("transfers-other.json"))

        let found = try harness.store().transfers(ethereumAccount: World.ethereumAccount.checksummed)
        XCTAssertEqual(Set(found.map(\.id)), [mine.id, theirs.id])
        XCTAssertEqual(try harness.store().transfers(ethereumAccount: World.ethereumAccount.lowercased).count, 2, "Any spelling of the address")
        XCTAssertEqual(try harness.store().transfers(ethereumAccount: World.outsider.checksummed).map(\.id), [foreign.id])
    }

    /// Codex review c: fees fall after both screens showed the speed-up. The first confirmation signs it below
    /// what was shown; the second sees its very step done (one more attempt than it read), not a cost change.
    func testASpeedUpDoneCheaperOnOneScreenIsDoneOnTheOther() async throws {
        let transfer = try readyToClaim(0xAE)
        let first = try screen(transfer), other = try screen(transfer)
        _ = try await first.service.authorizedClaim(transfer.id)
        // Fees are high while both sheets are read, low when they are confirmed.
        harness.ethereum.baseFee = 40 * World.gwei
        let shown = try quote(try await first.preview(.speedUp))
        let otherPreview = try await other.preview(.speedUp)
        XCTAssertEqual(try quote(otherPreview), shown)
        XCTAssertEqual(shown.attemptCount, 1)
        harness.ethereum.baseFee = 5 * World.gwei
        let done = try await first.confirm()
        XCTAssertEqual(done?.activeSend?.attempts.count, 2)
        let second = try await other.confirm()
        XCTAssertEqual(second?.activeSend?.attempts.count, 2, "Shown as done, no error")
        XCTAssertEqual(harness.ethereum.sent.count, 2, "The claim and one speed-up")
        XCTAssertLessThan(try sentFields()[1].maxFeePerGas, shown.maxFeePerGas, "Signed below what was shown")
    }

    /// Codex review c: a record of this Ethereum account that this build cannot read (a newer build's, or damaged)
    /// may hold a nonce: the nonce choice stops rather than choose without it. Another account's is passed over.
    func testANonceIsNeverChosenPastARecordThatCannotBeRead() async throws {
        let theirs = try readyToClaim(0xBE, account: second)
        let url = try harness.store().fileURL(account: second.address)
        var rows = try XCTUnwrap(try JSONSerialization.jsonObject(with: try Data(contentsOf: url)) as? [[String: Any]])
        // Another Ethereum account's unreadable record is passed over.
        rows.append(["id": UUID().uuidString, "ethereumAccount": World.outsider.checksummed, "state": "fromANewerBuild"])
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
        XCTAssertEqual(try harness.store().transfers(ethereumAccount: World.ethereumAccount.checksummed).map(\.id), [theirs.id])
        // One of this account's stops the choice.
        rows.append(["id": UUID().uuidString, "ethereumAccount": World.ethereumAccount.checksummed, "state": "fromANewerBuild",
                     "ethereumSends": [["nonce": "7"]]])
        try JSONSerialization.data(withJSONObject: rows).write(to: url)
        XCTAssertThrowsError(try harness.store().transfers(ethereumAccount: World.ethereumAccount.checksummed))
        let mine = try readyToClaim(0xBF)
        await assertHashiThrows(.statusUnavailable) { try await harness.makeService().authorizedClaim(mine.id) }
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Nothing signed blind")
    }
}
