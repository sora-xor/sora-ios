// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import XCTest
@testable import SoraPassport

#if DEBUG

/// The Debug fixture chain under the app's real bridge service, store and signer: both directions end to
/// end, an app killed and started again at every point where something had just been sent, a refused
/// broadcast, and every reason the bridge is off. The UI tests drive the same chain through the screens;
/// these prove the chain itself (and so that what the screens show is the real code's doing).
final class HashiBridgeFixtureChainTests: XCTestCase {
    private typealias Chain = HashiBridgeFixtureChain
    private var folder: URL!
    private var controlFile: URL { folder.appendingPathComponent("control.txt") }
    private var activity = HashiBridgeActivity()
    private let account = HashiBridgeTestWorld.account

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashi-fixture-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        activity = HashiBridgeActivity()
        control("")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    private func control(_ text: String) {
        try? text.write(to: controlFile, atomically: true, encoding: .utf8)
    }

    /// The chain in the test's folder. Opening it again is what a restarted app does.
    private func openChain() -> Chain { Chain(directory: folder.appendingPathComponent("chain"), controlFile: controlFile) }

    private func service(on chain: Chain, pollInterval: TimeInterval = 0.02, samples: Bool = false) throws -> HashiBridgeService {
        try XCTUnwrap(chain.makeService(account: account, samples: samples, pollInterval: pollInterval, refusedRelease: 0.3, activity: activity))
    }

    /// Killed and started again: nothing in flight, the chain and the transfers read from their files.
    private func restart() throws -> (Chain, HashiBridgeService) {
        activity = HashiBridgeActivity()
        let chain = openChain()
        return (chain, try service(on: chain))
    }

    private func option(_ symbol: String, _ service: HashiBridgeService) async throws -> HashiBridgeTokenOption {
        let options = try await service.tokenOptions()
        return try XCTUnwrap(options.first { $0.symbol == symbol })
    }

    /// Looks at the transfer, as an open screen does, until it is in `state`.
    private func follow(_ id: UUID, on service: HashiBridgeService, until state: HashiBridgeState, looks: Int = 40,
                        file: StaticString = #filePath, line: UInt = #line) async throws -> HashiBridgeTransfer {
        var transfer = try await service.refresh(id)
        for _ in 0 ..< looks where transfer.state != state { transfer = try await service.refresh(id) }
        XCTAssertEqual(transfer.state, state, file: file, line: line)
        return transfer
    }

    private func quote(_ preview: HashiBridgeActionPreview, file: StaticString = #filePath, line: UInt = #line) throws -> HashiBridgeActionQuote {
        guard case let .quote(quote) = preview else {
            XCTFail("Expected a quote", file: file, line: line)
            throw HashiBridgeError.cancelled
        }
        return quote
    }

    private func stored(_ id: UUID, _ chain: Chain) throws -> HashiBridgeTransfer {
        try XCTUnwrap(try HashiBridgeStore(directory: chain.storeDirectory).transfer(id: id, account: account.address))
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line,
                           _ condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for " + what, file: file, line: line)
    }

    // MARK: SORA → Ethereum

    func testSoraToEthereumThroughARestartAfterTheExtrinsicAndMidClaim() async throws {
        control("hold=inclusion")
        var chain = openChain()
        var service = try service(on: chain)
        let overview = await service.overview()
        XCTAssertTrue(overview.allowsNewTransfers)
        XCTAssertEqual(overview.ethereumAccount, Chain.ethereumAccount)

        let xor = try await option("XOR", service)
        let balanceBefore = try await service.soraBalance(xor)
        let amount = Chain.units(12, thousandths: 500)
        let outgoing = try await service.quoteOutgoing(option: xor, amount: amount, recipient: Chain.ethereumAccount)
        XCTAssertEqual(outgoing.soraFee, BigUInt(7) * BigUInt(10).power(14))
        let started = try await service.authorizedStartOutgoing(outgoing)
        XCTAssertEqual(started.state, .soraSubmitted)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: started), .waitingConfirmations)
        XCTAssertEqual(chain.counters.soraSubmissions, 1)
        for _ in 0 ..< 3 { _ = try await service.refresh(started.id) }
        XCTAssertEqual(try stored(started.id, chain).state, .soraSubmitted, "Not in a block while the chain holds it back")

        // Killed right after the SORA extrinsic.
        (chain, service) = try restart()
        XCTAssertEqual(service.transfers().map(\.id), [started.id], "The transfer is back")
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: service.transfers()[0]), .findSoraInclusion)
        control("hold=signers")
        var transfer = try await follow(started.id, on: service, until: .waitingApprovals)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingSigners)
        for _ in 0 ..< 3 { transfer = try await service.refresh(started.id) }
        XCTAssertEqual(transfer.state, .waitingApprovals)
        control("")
        transfer = try await follow(started.id, on: service, until: .readyToClaim)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .claim, "The claim is offered")
        XCTAssertEqual(chain.counters.soraSubmissions, 1, "The extrinsic was handed to the node once")
        let balanceAfter = try await service.soraBalance(xor)
        XCTAssertEqual(balanceAfter, balanceBefore - amount - outgoing.soraFee)

        // The claim: its cost before the PIN, then the signed transaction; killed before it is mined.
        control("hold=mining")
        let cost = try quote(try await service.preview(.claim, of: started.id))
        XCTAssertEqual(cost.gasLimit, 180_000)
        XCTAssertEqual(cost.maxFeePerGas, 18_000_000_000)
        transfer = try await service.authorized(cost)
        XCTAssertEqual(transfer.state, .claimSubmitted)
        XCTAssertEqual(chain.transactions.count, 1)
        let claimHash = try XCTUnwrap(transfer.activeSend?.hashes.first)

        (chain, service) = try restart()
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: try stored(started.id, chain)), .watchEthereumSend)
        for _ in 0 ..< 3 { transfer = try await service.refresh(started.id) }
        XCTAssertEqual(transfer.state, .claimSubmitted)
        XCTAssertEqual(chain.transactions.map(\.hash), [claimHash], "The identical bytes again at most: no second transaction")
        control("")
        let tokenBefore = try await service.ethereumBalance(outgoing.token)
        transfer = try await follow(started.id, on: service, until: .done)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .claimed)
        XCTAssertEqual(transfer.ethTxHash, claimHash)
        XCTAssertEqual(chain.transactions.count, 1)
        XCTAssertEqual(chain.transactions.first?.nonce, 4)
        let tokenAfter = try await service.ethereumBalance(outgoing.token)
        XCTAssertEqual(tokenAfter, (tokenBefore ?? 0) + amount)
    }

    /// A payout that was already made on Ethereum (by anyone) is found, not paid for again.
    func testAPayoutAlreadyMadeIsShownAsAlreadyClaimed() async throws {
        let chain = openChain()
        let service = try service(on: chain)
        let pswap = try await option("PSWAP", service)
        let started = try await service.authorizedStartOutgoing(
            try await service.quoteOutgoing(option: pswap, amount: Chain.units(3), recipient: Chain.ethereumAccount))
        control("used=1")
        let transfer = try await follow(started.id, on: service, until: .done)
        XCTAssertTrue(transfer.alreadyReceived)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .alreadyClaimed)
        XCTAssertTrue(chain.transactions.isEmpty, "Nothing was signed for it")
    }

    // MARK: Ethereum → SORA

    func testEthereumToSoraResetsTheAllowanceApprovesDepositsAndIsCredited() async throws {
        let chain = openChain()
        let service = try service(on: chain)
        let usdt = try await option("USDT", service)
        let soraBefore = try await service.soraBalance(usdt)
        let amount = Chain.units(10, 6)
        let incoming = try await service.quoteIncoming(option: usdt, ethAmount: amount)
        XCTAssertEqual(incoming.approvals, [0, amount], "USDT's old allowance is set to zero first")
        XCTAssertEqual(incoming.soraAmount, Chain.units(10))
        let started = try await service.authorizedStartIncoming(incoming)
        try await waitUntil("the deposit") { try stored(started.id, chain).state != .approveSubmitted }
        try await waitUntil("the sequence to end") { !service.isRunning(started.id) }
        XCTAssertEqual(chain.transactions.map(\.nonce), [4, 5, 6], "approve(0), approve, deposit: one each")
        XCTAssertEqual(try stored(started.id, chain).ethereumSends.map(\.intent), [.approveZero, .approve, .deposit])
        let spent = try chain.transactions.map { try HashiBridgeRawTransaction.decode(try EthereumHex.data($0.raw)) }
        XCTAssertLessThanOrEqual(spent.map(\.gasLimit).reduce(0, +), incoming.gasLimit, "Never more gas than the one sheet showed")
        XCTAssertTrue(spent.allSatisfy { $0.maxFeePerGas <= incoming.maxFeePerGas })

        var transfer = try await follow(started.id, on: service, until: .depositConfirmed)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingConfirmations)
        var counts: [Int] = []
        for _ in 0 ..< 12 where transfer.state == .depositConfirmed {
            transfer = try await service.refresh(started.id)
            if let count = transfer.ethereumConfirmations, counts.last != count { counts.append(count) }
        }
        XCTAssertEqual(counts.last, HashiBridgeContract.depositConfirmations, "\(counts)")
        XCTAssertGreaterThan(counts.count, 1, "The confirmations are seen growing: \(counts)")
        transfer = try await follow(started.id, on: service, until: .done)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .receivedOnSora)
        let soraAfter = try await service.soraBalance(usdt)
        XCTAssertEqual(soraAfter, soraBefore + Chain.units(10))
        XCTAssertEqual(chain.transactions.count, 3)
    }

    /// Killed right after the approval was broadcast: the relaunched app watches it, then waits for its
    /// owner; one confirmation makes exactly one deposit.
    func testEthereumToSoraThroughARestartAfterTheBroadcast() async throws {
        control("hold=mining")
        var chain = openChain()
        // The first session's own loop sleeps for an hour: for the test it is dead.
        var service = try service(on: chain, pollInterval: 3600)
        let dai = try await option("DAI", service)
        let amount = Chain.units(25)
        let started = try await service.authorizedStartIncoming(try await service.quoteIncoming(option: dai, ethAmount: amount))
        try await waitUntil("the approval") { chain.transactions.count == 1 }
        let approval = try XCTUnwrap(chain.transactions.first)

        (chain, service) = try restart()
        var transfer = try XCTUnwrap(service.transfers().first)
        XCTAssertEqual(transfer.id, started.id)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: transfer), .watchEthereumSend)
        XCTAssertFalse(service.isRunning(started.id))
        control("")
        for _ in 0 ..< 4 { transfer = try await service.refresh(started.id) }
        XCTAssertEqual(transfer.state, .approveSubmitted)
        XCTAssertNil(transfer.activeSend, "The approval is mined")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingForOwner, "The deposit is never signed on a restart")
        XCTAssertEqual(chain.transactions.map(\.hash), [approval.hash])

        let cost = try quote(try await service.preview(.continueIncoming, of: started.id))
        _ = try await service.authorized(cost)
        try await waitUntil("the deposit") { chain.transactions.count == 2 }
        try await waitUntil("the sequence to end") { !service.isRunning(started.id) }
        transfer = try await follow(started.id, on: service, until: .done)
        XCTAssertEqual(chain.transactions.count, 2, "One approval and one deposit, each signed once")
        XCTAssertEqual(chain.transactions.map(\.nonce), [4, 5])
        XCTAssertEqual(chain.counters.ethereumRefusals, 0)
    }

    // MARK: Refused and paused

    func testARefusedBroadcastIsWatchedThenLetGoAndTheClaimGoesOutOnce() async throws {
        // Its bytes may go out again every 0.2 s here (a minute in the app): each offer must be refused.
        activity = HashiBridgeActivity(rebroadcastInterval: 0.2)
        control("hold=signers")
        let chain = openChain()
        let service = try service(on: chain)
        let pswap = try await option("PSWAP", service)
        let started = try await service.authorizedStartOutgoing(
            try await service.quoteOutgoing(option: pswap, amount: Chain.units(40), recipient: Chain.ethereumAccount))
        control("")
        var transfer = try await follow(started.id, on: service, until: .readyToClaim)

        control("refuse=1")
        let cost = try quote(try await service.preview(.claim, of: started.id))
        await assertHashiThrows(.claimWouldRevert("max fee per gas less than block base fee")) { try await service.authorized(cost) }
        transfer = try stored(started.id, chain)
        XCTAssertEqual(transfer.state, .claimSubmitted, "A refusal is no proof that no node took it: the claim is watched")
        XCTAssertNotNil(transfer.activeSend?.refusedAt)
        XCTAssertEqual(HashiBridgeL10n.reason(of: transfer), HashiBridgeL10n.refusedWatched, "Watched: nothing is final yet")
        XCTAssertTrue(chain.transactions.isEmpty)
        XCTAssertEqual(chain.counters.ethereumRefusals, 1)

        // Offered again and refused, its nonce free with no receipt: it is let go and the claim is offered again.
        try await Task.sleep(nanoseconds: 400_000_000)
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .readyToClaim)
        XCTAssertTrue(transfer.ethereumSends.isEmpty)
        XCTAssertEqual(chain.counters.ethereumRefusals, 2, "The first broadcast and the offer that proved it")
        XCTAssertEqual(HashiBridgeL10n.reason(of: transfer), HashiBridgeL10n.transferMessage("notSent"), "Let go: nothing left the wallet")
        control("")
        transfer = try await service.authorized(try quote(try await service.preview(.claim, of: started.id)))
        XCTAssertEqual(transfer.activeSend?.nonce, "4", "The refused transaction's nonce is used, not skipped")
        transfer = try await follow(started.id, on: service, until: .done)
        XCTAssertEqual(chain.transactions.count, 1)
    }

    func testEveryReasonTheBridgeIsOffAndClaimsStayOpen() async throws {
        // A withdrawal that is ready to claim before anything is switched off.
        control("")
        let chain = openChain()
        var service = try service(on: chain)
        let pswap = try await option("PSWAP", service)
        let started = try await service.authorizedStartOutgoing(
            try await service.quoteOutgoing(option: pswap, amount: Chain.units(2), recipient: Chain.ethereumAccount))
        _ = try await follow(started.id, on: service, until: .readyToClaim)

        let paused: [(String, HashiBridgeAvailability.Reason)] = [
            ("bridge=noReport", .signersUnverified), ("bridge=staleReport", .signersUnverified), ("bridge=signersDown", .signersDown),
            ("bridge=guardian", .guardianHalt), ("bridge=stalled", .stalledRequest), ("bridge=recovering", .recoveryIncomplete),
            ("bridge=inactive", .bridgeNotInitialized)
        ]
        for (word, reason) in paused {
            control(word)
            service = try self.service(on: chain)
            let overview = await service.overview()
            XCTAssertEqual(overview.status, .paused([reason]), word)
            XCTAssertFalse(overview.allowsNewTransfers, word)
            let quote = try await service.quoteOutgoing(option: pswap, amount: Chain.units(1), recipient: Chain.ethereumAccount)
            await assertHashiThrows(.paused) { try await service.authorizedStartOutgoing(quote) }
            // A claim needs no signers: its cost can still be read (and it can be made, below).
            _ = try self.quote(try await service.preview(.claim, of: started.id))
        }
        XCTAssertEqual(chain.counters.soraSubmissions, 1, "Nothing new was sent while paused")

        control("bridge=unavailable")
        var overview = await try self.service(on: chain).overview()
        XCTAssertEqual(overview.status, .unavailable)
        control("eth=wrongChain")
        overview = await try self.service(on: chain).overview()
        XCTAssertEqual(overview.ethereum, .wrongChain)
        XCTAssertFalse(overview.allowsNewTransfers)
        control("eth=down")
        overview = await try self.service(on: chain).overview()
        XCTAssertEqual(overview.ethereum, .unreachable)
        XCTAssertFalse(overview.allowsNewTransfers)
        control("wallet=noPhrase")
        overview = await try self.service(on: chain).overview()
        XCTAssertFalse(overview.hasPhrase)
        XCTAssertNil(overview.ethereumAccount)

        // A token's limit is reached; SORA's locked liquidity is short.
        control("limit=reached")
        service = try self.service(on: chain)
        let xor = try await option("XOR", service), dai = try await option("DAI", service)
        await assertHashiThrows(.transferLimitReached) {
            try await service.quoteOutgoing(option: xor, amount: Chain.units(1), recipient: Chain.ethereumAccount)
        }
        _ = try await service.quoteOutgoing(option: pswap, amount: Chain.units(1), recipient: Chain.ethereumAccount)
        control("liquidity=short")
        service = try self.service(on: chain)
        await assertHashiThrows(.notEnoughLockedLiquidity) {
            try await service.quoteOutgoing(option: dai, amount: Chain.units(1), recipient: Chain.ethereumAccount)
        }

        // Paused for new transfers, the approved withdrawal is still claimed.
        control("bridge=noReport")
        service = try self.service(on: chain)
        let claimed = try await service.authorized(try quote(try await service.preview(.claim, of: started.id)))
        XCTAssertEqual(claimed.state, .claimSubmitted)
        let done = try await follow(started.id, on: service, until: .done)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: done), .claimed)
    }

    // MARK: Samples

    /// The sample transfers (one in every state) stay as they are under the real service's watching, so
    /// each state can be looked at; the one already paid on Ethereum is found to be so.
    func testTheSamplesHoldTheirStatesUnderTheRealService() async throws {
        let chain = openChain()
        let service = try service(on: chain, samples: true)
        let before = service.transfers()
        XCTAssertEqual(before.count, 25)
        XCTAssertEqual(Set(before.map { HashiBridgeStatusKind.kind(for: $0) }).count, HashiBridgeStatusKind.allCases.count,
                       "Every status (already claimed is among the finished ones, and one more is found by looking)")
        for _ in 0 ..< 3 {
            for transfer in before { _ = try await service.refresh(transfer.id) }
        }
        let after = service.transfers()
        for transfer in before {
            let now = try XCTUnwrap(after.first { $0.id == transfer.id })
            if transfer.id == Chain.sampleId(15) {
                XCTAssertEqual(HashiBridgeStatusKind.kind(for: now), .alreadyClaimed, "Paid outside the app: found by looking")
            } else {
                XCTAssertEqual(now.state, transfer.state, "sample \(transfer.id)")
                XCTAssertEqual(HashiBridgeStatusKind.kind(for: now), HashiBridgeStatusKind.kind(for: transfer), "sample \(transfer.id)")
                XCTAssertEqual(now.ethereumConfirmations, transfer.ethereumConfirmations)
            }
        }
        // The owner's step on a sample shows its cost: the claim, the speed-up, the deposit.
        let claimPreview = try await service.preview(.claim, of: Chain.sampleId(6))
        XCTAssertEqual(try quote(claimPreview).action, .claim)
        let speedUpPreview = try await service.preview(.speedUp, of: Chain.sampleId(8))
        XCTAssertEqual(try quote(speedUpPreview).action, .speedUp)
        let continuePreview = try await service.preview(.continueIncoming, of: Chain.sampleId(17))
        XCTAssertEqual(try quote(continuePreview).action, .continueIncoming)
        XCTAssertTrue(chain.transactions.isEmpty, "Looking signs nothing")
        // Seeding happens once.
        XCTAssertEqual(try self.service(on: chain, samples: true).transfers().count, 25)
    }
}

#endif
