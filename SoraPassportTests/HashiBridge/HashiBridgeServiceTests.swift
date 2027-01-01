// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import SoraKeystore
import SSFCrypto
import SSFUtils
import XCTest
@testable import SoraPassport

/// The bridge service end to end over fakes: what it refuses before anything
/// is signed, what it saves before anything is sent, and what a killed and
/// relaunched app finds and does (it watches; it never signs on its own).
final class HashiBridgeServiceTests: XCTestCase {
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

    private var requestHash = World.hash(0xB3)
    private var extra: UInt8 = 0

    /// The next transfer of a test gets its own SORA hash and its own bridge request.
    private func anotherTransfer() {
        extra += 1
        harness.submitter.hash = "0x" + String(repeating: String(format: "%02x", 0x60 + extra), count: 32)
        requestHash = World.hash(0xC0 + extra)
        harness.sora.inclusions = [:]
    }

    // MARK: Overview and network checks

    func testOverviewNamesWhyTransfersAreOff() async throws {
        var overview = try await harness.makeService().overview()
        XCTAssertEqual(overview.status, .open)
        XCTAssertEqual(overview.ethereum, .ready)
        XCTAssertEqual(overview.ethereumAccount, World.ethereumAccount)
        XCTAssertEqual(overview.ethBalance, World.units(1))
        XCTAssertTrue(overview.allowsNewTransfers)

        harness.sora.signersReported = false
        overview = try await harness.makeService().overview()
        XCTAssertEqual(overview.status, .paused([.signersUnverified]))
        XCTAssertFalse(overview.allowsNewTransfers)

        harness.sora.signersReported = true
        harness.sora.activeSigners = 1
        overview = try await harness.makeService().overview()
        XCTAssertEqual(overview.status, .paused([.signersDown]))

        harness.sora.activeSigners = 3
        harness.sora.contractsMatch = false
        overview = try await harness.makeService().overview()
        XCTAssertEqual(overview.status, .unavailable)
        XCTAssertFalse(overview.contractsVerified)
        harness.sora.contractsMatch = true

        // Any endpoint on another chain is refused: nothing is read from it or sent to it.
        let balanceReads = harness.ethereum.count(of: "eth_getBalance")
        harness.ethereum.chainId = "0x5"
        overview = try await harness.makeService().overview()
        XCTAssertEqual(overview.ethereum, .wrongChain)
        XCTAssertNil(overview.ethBalance)
        XCTAssertFalse(overview.allowsNewTransfers)
        XCTAssertEqual(harness.ethereum.count(of: "eth_getBalance"), balanceReads, "Nothing is read from the wrong chain")
        harness.ethereum.chainId = "0x1"

        harness.ethereum.down = true
        overview = try await harness.makeService().overview()
        XCTAssertEqual(overview.ethereum, .unreachable)
        XCTAssertFalse(overview.allowsNewTransfers)
        harness.ethereum.down = false

        harness.hasPhrase = false
        overview = try await harness.makeService().overview()
        XCTAssertFalse(overview.hasPhrase)
        XCTAssertNil(overview.ethereumAccount)
        XCTAssertFalse(overview.allowsNewTransfers)
    }

    func testEthereumErrorsBecomeTheBridgeErrorTheOwnerReads() {
        XCTAssertEqual(HashiBridgeError.from(EthereumRPCError.wrongChain), .wrongEthereumChain)
        XCTAssertEqual(HashiBridgeError.from(EthereumRPCError.unavailable), .ethereumUnavailable)
        XCTAssertEqual(HashiBridgeError.from(EthereumRPCError.invalidResponse), .ethereumUnavailable)
        XCTAssertEqual(HashiBridgeError.from(EthereumRPCError.reverted(reason: "txHash already used")), .claimWouldRevert("txHash already used"))
        XCTAssertEqual(HashiBridgeError.from(EthereumRPCError.rejected(code: -32000, message: "insufficient funds")),
                       .claimWouldRevert("insufficient funds"))
        XCTAssertEqual(HashiBridgeError.from(HashiBridgeStore.StoreError.stale), .nonceInUse)
        XCTAssertEqual(HashiBridgeError.from(HashiBridgeStore.StoreError.duplicate("x")), .duplicateTransfer)
        XCTAssertNil(HashiBridgeError.from(URLError(.timedOut)))
        XCTAssertEqual(HashiBridgeError.recordCode(for: EthereumRPCError.wrongChain), "wrongEthereumChain")
        XCTAssertEqual(HashiBridgeError.recordCode(for: HashiBridgeError.claimWouldRevert("x")), "ethereumRefused:x")
        XCTAssertEqual(HashiBridgeError.recordCode(for: URLError(.timedOut)), "unknown")
    }

    // MARK: Outgoing validation

    func testOutgoingQuoteChecksFeesBalancesAndLimits() async throws {
        let service = try harness.makeService()
        let recipient = World.ethereumAccount

        let quote = try await service.quoteOutgoing(option: World.option(World.pswap), amount: World.units(125), recipient: recipient)
        XCTAssertEqual(quote.soraFee, harness.submitter.fee)
        XCTAssertEqual(quote.ethAmount, World.units(125))
        XCTAssertEqual(quote.token.token, World.pswapToken)
        XCTAssertEqual(quote.claimGasLimit, HashiBridgeContract.FallbackGas.receiveBySidechainAssetId)
        XCTAssertEqual(quote.maxFeePerGas, 21 * World.gwei)
        XCTAssertEqual(quote.claimCost, 21 * World.gwei * 184_000)
        XCTAssertFalse(quote.lowEthForClaim)

        // XOR pays its own fee on top of the amount.
        await assertHashiThrows(.insufficientBalance) {
            try await service.quoteOutgoing(option: World.option(World.xor), amount: World.units(101), recipient: recipient)
        }
        await assertHashiThrows(.insufficientXorForFee) {
            try await service.quoteOutgoing(option: World.option(World.xor), amount: World.units(100), recipient: recipient)
        }
        _ = try await service.quoteOutgoing(option: World.option(World.xor), amount: World.units(99), recipient: recipient)
        // Any other token still needs XOR for the SORA fee.
        harness.sora.balances[World.xor] = BigUInt(10).power(17)
        await assertHashiThrows(.insufficientXorForFee) {
            try await service.quoteOutgoing(option: World.option(World.pswap), amount: World.units(1), recipient: recipient)
        }
        harness.sora.balances[World.xor] = World.units(100)

        await assertHashiThrows(.invalidRecipient) {
            try await service.quoteOutgoing(option: World.option(World.pswap), amount: World.units(1), recipient: .zero)
        }
        await assertHashiThrows(.invalidAmount) {
            try await service.quoteOutgoing(option: World.option(World.pswap), amount: 0, recipient: recipient)
        }
        // USDT has 6 decimals on Ethereum: a seventh digit is refused, never cut.
        await assertHashiThrows(.amountHasExcessDigits) {
            try await service.quoteOutgoing(option: World.option(World.usdt), amount: World.units(1) + BigUInt(10).power(11), recipient: recipient)
        }
        let usdt = try await service.quoteOutgoing(option: World.option(World.usdt), amount: World.units(1) + BigUInt(10).power(12), recipient: recipient)
        XCTAssertEqual(usdt.ethAmount, 1_000_001)

        // A limited asset whose cap is used up.
        harness.sora.limits[World.dai] = HashiBridgeTransferLimit(maximum: World.units(50_000), periodBlocks: 600, consumed: World.units(50_000))
        await assertHashiThrows(.transferLimitReached) {
            try await service.quoteOutgoing(option: World.option(World.dai), amount: World.units(1), recipient: recipient)
        }
        harness.sora.limits[World.dai] = HashiBridgeTransferLimit(maximum: World.units(50_000), periodBlocks: 600, consumed: World.units(49_999))
        _ = try await service.quoteOutgoing(option: World.option(World.dai), amount: World.units(1), recipient: recipient)

        // Sidechain tokens come out of SORA's locked liquidity and the Bridge's own balance.
        await assertHashiThrows(.notEnoughLockedLiquidity) {
            try await service.quoteOutgoing(option: World.option(World.dai), amount: World.units(401), recipient: recipient)
        }
        harness.ethereum.tokenBalances[FakeHashiEthereum.tokenKey(World.daiToken, HashiBridgeContract.bridge)] = World.units(10)
        await assertHashiThrows(.bridgeLacksTokens) {
            try await service.quoteOutgoing(option: World.option(World.dai), amount: World.units(11), recipient: recipient)
        }

        // ETH is paid with transfer(): only to an account without code.
        harness.ethereum.contracts = [World.outsider]
        await assertHashiThrows(.recipientIsContract) {
            try await service.quoteOutgoing(option: World.option(World.eth), amount: World.units(1), recipient: World.outsider)
        }
        _ = try await service.quoteOutgoing(option: World.option(World.eth), amount: World.units(1), recipient: recipient)

        // Not in the bridge's registry, or registered without a token on Ethereum.
        await assertHashiThrows(.notRegistered) {
            try await service.quoteOutgoing(option: World.option(World.unlisted), amount: 1, recipient: recipient)
        }
        harness.ethereum.sidechainTokens[World.xor] = nil
        await assertHashiThrows(.notBridgeable) {
            try await harness.makeService().quoteOutgoing(option: World.option(World.xor), amount: 1, recipient: recipient)
        }
        XCTAssertEqual(harness.submitter.prepared, 0, "A quote signs nothing")
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
    }

    func testMaximumIncomingUsesWholeDenominationsAndCurrentFactor() async throws {
        listTbcd()
        let service = try harness.makeService()
        let option = World.option(Self.tbcd)
        let key = FakeHashiEthereum.tokenKey(Self.tbcdToken, World.ethereumAccount)
        harness.sora.denominatorValue = 100
        harness.ethereum.tokenBalances[key] = 201
        let maximum = try await service.maximumAmount(option: option, outgoing: false)
        XCTAssertEqual(maximum, 200)
        await assertHashiThrows(.amountNotRepresentable) {
            try await service.quoteIncoming(option: option, ethAmount: 201)
        }
        harness.ethereum.tokenBalances[key] = 99
        let tooSmall = try await service.maximumAmount(option: option, outgoing: false)
        XCTAssertEqual(tooSmall, 0)
        harness.sora.denominatorValue = 7
        let changed = try await service.maximumAmount(option: option, outgoing: false)
        XCTAssertEqual(changed, 98)
    }

    func testMaximumIncomingFitsConvertedCredit() async throws {
        let service = try harness.makeService()
        let key = FakeHashiEthereum.tokenKey(World.usdtToken, World.ethereumAccount)
        let limit = HashiBridgeAmountRule.u128Max / BigUInt(10).power(12)
        harness.ethereum.tokenBalances[key] = limit + 1
        let maximum = try await service.maximumAmount(option: World.option(World.usdt), outgoing: false)
        XCTAssertEqual(maximum, limit)
    }

    func testCachedTokenCannotOverrideOptionPrecision() async throws {
        let service = try harness.makeService()
        _ = try await service.resolve(World.option(World.usdt))
        let stale = HashiBridgeTokenOption(
            asset: .init(assetId: World.usdt, kind: .sidechain, soraPrecision: 6,
                         registryToken: World.usdtToken, registryDecimals: 6),
            symbol: "USDT", name: "USDT", icon: nil)
        await assertHashiThrows(.notRegistered) {
            try await service.maximumAmount(option: stale, outgoing: true)
        }
    }

    func testCannotResolveAmbiguousRegistryOrInconsistentOwnedPrecision() async throws {
        harness.sora.assets.append(World.option(World.usdt).asset)
        let service = try harness.makeService()
        await assertHashiThrows(.notRegistered) { try await service.resolve(World.option(World.usdt)) }
        harness.ethereum.decimals[World.pswapToken] = 6
        await assertHashiThrows(.notBridgeable) { try await service.resolve(World.option(World.pswap)) }
    }

    func testOutgoingRegistrationChangesBeforeSigning() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)
        harness.ethereum.sidechainTokens[World.pswap] = World.outsider
        await assertHashiThrows(.tokenNotAccepted) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 0)
        XCTAssertTrue(service.transfers().isEmpty)
    }

    func testOutgoingRegistryDecimalsChangeBeforeSigning() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service, asset: World.usdt)
        harness.sora.assets = World.assets.map {
            $0.assetId == World.usdt ? HashiBridgeRegisteredAsset(assetId: World.usdt, kind: .sidechain, soraPrecision: 18,
                                                                  registryToken: World.usdtToken, registryDecimals: 7) : $0
        }
        await assertHashiThrows(.tokenNotAccepted) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 0)
        XCTAssertTrue(service.transfers().isEmpty)
    }

    func testMaximumAndQuoteRespectEthereumPayoutWidth() async throws {
        let asset = HashiBridgeRegisteredAsset(assetId: World.dai, kind: .sidechain, soraPrecision: 0,
                                               registryToken: World.daiToken, registryDecimals: 77)
        let option = HashiBridgeTokenOption(asset: asset, symbol: "DAI", name: "DAI", icon: nil)
        harness.sora.assets = [asset]
        let service = try harness.makeService()
        let maximum = try await service.maximumAmount(option: option, outgoing: true)
        XCTAssertEqual(maximum, 1)
        await assertHashiThrows(.amountNotRepresentable) {
            try await service.quoteOutgoing(option: option, amount: 2, recipient: World.outsider)
        }
        XCTAssertEqual(harness.submitter.prepared, 0)
    }

    func testMaximumLeavesTheFeeBehind() async throws {
        let service = try harness.makeService()
        let xor = try await service.maximumAmount(option: World.option(World.xor), outgoing: true)
        XCTAssertEqual(xor, World.units(100) - harness.submitter.fee)
        let pswap = try await service.maximumAmount(option: World.option(World.pswap), outgoing: true)
        XCTAssertEqual(pswap, World.units(1000))
        // USDT: nothing below the sixth decimal can leave.
        harness.sora.balances[World.usdt] = World.units(500) + 123
        let usdt = try await service.maximumAmount(option: World.option(World.usdt), outgoing: true)
        XCTAssertEqual(usdt, World.units(500))
        let ether = try await service.maximumAmount(option: World.option(World.eth), outgoing: false)
        // The node's estimate of the deposit and one block's fee rise are left (review 2026-11-27, A-q).
        XCTAssertEqual(ether, World.units(1) - HashiBridgeGasRule.gasLimit(estimate: harness.ethereum.estimate)
                       * HashiBridgeService.withHeadroom(21 * World.gwei))
        let dai = try await service.maximumAmount(option: World.option(World.dai), outgoing: false)
        XCTAssertEqual(dai, World.units(80))
    }

    // MARK: Outgoing: start, track, recover

    private func outgoingQuote(_ service: HashiBridgeService, asset: String = World.pswap, amount: BigUInt? = nil,
                               recipient: EthereumAddress = World.ethereumAccount) async throws -> HashiBridgeOutgoingQuote {
        try await service.quoteOutgoing(option: World.option(asset), amount: amount ?? World.units(125), recipient: recipient)
    }

    func testNothingIsSignedWhilePausedOrRefused() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)

        harness.sora.signersReported = false
        await assertHashiThrows(.paused) { try await service.authorizedStartOutgoing(quote) }
        harness.sora.signersReported = true
        harness.sora.contractsMatch = false
        await assertHashiThrows(.contractMismatch) { try await service.authorizedStartOutgoing(quote) }
        harness.sora.contractsMatch = true
        harness.sora.readsFail = true
        await assertHashiThrows(.statusUnavailable) { try await service.authorizedStartOutgoing(quote) }
        harness.sora.readsFail = false
        XCTAssertEqual(harness.submitter.prepared, 0, "Nothing was signed")

        // A transfer that could not be found again is not sent (nor kept: it could not be followed).
        let era = harness.submitter.era
        harness.submitter.era = nil
        await assertHashiThrows(.statusUnavailable) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertTrue(service.transfers().isEmpty)
        harness.submitter.era = era
        // The dry run of the signed bytes refuses: nothing is broadcast. The node has seen the signed bytes, so
        // they are tracked by their hash until their era ends (review e #4).
        harness.submitter.dryRunRefusal = .transferLimitReached
        await assertHashiThrows(.transferLimitReached) { try await service.authorizedStartOutgoing(quote) }
        harness.submitter.dryRunRefusal = nil
        XCTAssertEqual(harness.submitter.submitted, 0)
        XCTAssertEqual(service.transfers().map(\.isWithheld), [true])
        XCTAssertEqual(service.transfers().first?.error, "code:transferLimitReached")
    }

    func testOutgoingIsSavedBeforeItIsSentAndNeverSentTwice() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)
        var savedBeforeSending = false
        harness.submitter.onSubmit = { [harness] in
            let saved = (try? harness?.store().transfers(account: World.soraAddress)) ?? []
            savedBeforeSending = saved.first?.soraTxHash == harness?.submitter.hash && saved.first?.state == .soraSubmitted
        }
        let transfer = try await service.authorizedStartOutgoing(quote)
        XCTAssertTrue(savedBeforeSending, "The record with its hash and era is on disk before the node sees the transfer")
        XCTAssertEqual(transfer.state, .soraSubmitted)
        XCTAssertTrue(transfer.soraAccepted)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingConfirmations)
        XCTAssertEqual(transfer.soraEraStart, 990)
        XCTAssertEqual(transfer.soraEraEnd, 1054)
        XCTAssertEqual(transfer.recipient, World.ethereumAccount.checksummed)
        XCTAssertEqual(transfer.ethDecimals, 18)
        XCTAssertEqual(try harness.stored(transfer.id), transfer)

        // The same signed transfer again (same hash): refused before the node is asked.
        await assertHashiThrows(.duplicateTransfer) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.submitted, 1)
        XCTAssertEqual(service.transfers().count, 1)

        // The answer was lost: it stays "Submitted" and is looked for by its hash.
        harness.submitter.hash = "0x" + String(repeating: "7c", count: 32)
        harness.submitter.submission = .unknown(hash: harness.submitter.hash)
        let unknown = try await service.authorizedStartOutgoing(quote)
        XCTAssertEqual(unknown.state, .soraSubmitted)
        XCTAssertFalse(unknown.soraAccepted)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: unknown), .submitted)

        // The app did not hand it over. The node saw its signed bytes for the fee and the dry run all the same, so
        // it is not "failed, try again": it is watched until its era ends, and nothing else starts meanwhile
        // (review 2026-11-27, Fable I-9).
        harness.submitter.hash = "0x" + String(repeating: "6b", count: 32)
        harness.submitter.submission = .notSent(reason: "offline")
        let unsent = try await service.authorizedStartOutgoing(quote)
        XCTAssertEqual(unsent.state, .soraSubmitted)
        XCTAssertTrue(unsent.isWithheld)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: unsent), .notSentWatched)
        XCTAssertEqual(harness.submitter.submitted, 3)
        harness.submitter.hash = "0x" + String(repeating: "8d", count: 32)
        await assertHashiThrows(.withheldTransferPending) { try await service.authorizedStartOutgoing(quote) }
    }

    /// The registered request of the harness's outgoing transfer, in block 995.
    private func includeOnSora(_ transfer: HashiBridgeTransfer, succeeded: Bool = true) throws {
        let block = String(repeating: "ab", count: 32)
        harness.sora.inclusions[try XCTUnwrap(transfer.soraTxHash)] = HashiBridgeInclusion(blockNumber: 995, blockHash: block, extrinsicIndex: 2)
        if succeeded {
            harness.sora.events[block] = [
                HashiBridgeEventRecord(extrinsicIndex: 2, section: "EthBridge", method: "RequestRegistered",
                                       data: .arrayValue([.stringValue(EthereumHex.string(requestHash))])),
                HashiBridgeEventRecord(extrinsicIndex: 2, section: "System", method: "ExtrinsicSuccess", data: .arrayValue([]))
            ]
        } else {
            harness.sora.events[block] = [HashiBridgeEventRecord(
                extrinsicIndex: 2, section: "System", method: "ExtrinsicFailed",
                data: try HashiBridgeFixture.json([["Module": ["index": "31", "error": ["76", "0", "0", "0"]]], ["weight": "1"]]))]
        }
    }

    private func approve(_ transfer: HashiBridgeTransfer, to recipient: EthereumAddress? = nil, amount: BigUInt? = nil) throws {
        harness.sora.approved[requestHash] = HashiBridgeApprovedRequest(
            currency: transfer.assetId == World.val ? .tokenAddress(World.valToken) : .assetId(try EthereumHex.data(transfer.assetId, length: 32)),
            amount: amount ?? BigUInt(transfer.ethAmount) ?? 0, to: recipient ?? World.ethereumAccount,
            from: EthereumAddress(pinned: "0x1ee82c15820c4a6b8ad9751b32d3b0c950d02d00"), txHash: requestHash, networkId: 0,
            signatures: [0, 1, 0].map { .init(rValue: Data(repeating: 1, count: 32), sValue: Data(repeating: 2, count: 32), vValue: $0) })
        harness.sora.set(.approvalsReady, for: requestHash)
    }

    /// Killed right after the SORA extrinsic: the relaunched app shows the
    /// transfer, finds it in its finalized block, follows the signers and
    /// offers the claim. It signs nothing on the way.
    func testKilledAfterTheSoraExtrinsicTheTransferComesBackAndOffersTheClaim() async throws {
        let first = try harness.makeService()
        let started = try await first.authorizedStartOutgoing(try await outgoingQuote(first))

        let relaunched = try harness.makeService()
        XCTAssertEqual(relaunched.transfers().map(\.id), [started.id])
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: relaunched.transfers()[0]), .findSoraInclusion)

        // Not in a finalized block yet: still waiting, and the scan remembers where it got to.
        harness.sora.finalized = 993
        var transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.state, .soraSubmitted)
        XCTAssertEqual(transfer.soraScanNext, 994)

        try includeOnSora(transfer)
        harness.sora.finalized = 1002
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.state, .soraIncluded)
        XCTAssertEqual(transfer.requestHash, EthereumHex.string(requestHash))
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingSigners)

        harness.sora.set(.pending, for: requestHash)
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.state, .waitingApprovals)
        let unchanged = try await relaunched.refresh(started.id)
        XCTAssertEqual(unchanged, transfer, "A poll that finds nothing new writes nothing")

        harness.sora.set(.frozen, for: requestHash)
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .pausedByBridge)
        harness.sora.set(.broken, errors: ["FailedToSendSignedTransaction", "PublicApprovalsRequireSettlement"], for: requestHash)
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .needsOperators)
        XCTAssertEqual(transfer.bridgeErrors, "FailedToSendSignedTransaction, PublicApprovalsRequireSettlement")
        XCTAssertEqual(transfer.state, .waitingApprovals, "Broken is not final and offers nothing that re-sends")
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .none)

        try approve(transfer)
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.state, .readyToClaim)
        XCTAssertNil(transfer.bridgeErrors)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .readyToClaim)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .claim)

        let guidance = HashiBridgeProgressViewController.guidanceText(for: transfer, kind: .readyToClaim, action: .claim)
        XCTAssertEqual(guidance, WalletUX.text("Review the Ethereum fee and confirm the claim to receive your tokens."))
        XCTAssertNotEqual(guidance, HashiBridgeProgressViewController.guidanceText(for: transfer, kind: .pausedByBridge, action: .none))
        var failed = transfer
        for reason in ["replaced", "notIncluded", "depositReverted", "notSent"] {
            failed.error = reason
            XCTAssertNil(HashiBridgeProgressViewController.guidanceText(for: failed, kind: .failed, action: .none), reason)
        }
        failed.error = "bridgeFailed"
        XCTAssertNotNil(HashiBridgeProgressViewController.guidanceText(for: failed, kind: .failed, action: .none))

        // A third launch still offers the claim, and still has signed nothing.
        let again = try harness.makeService()
        let waiting = try await again.refresh(started.id)
        XCTAssertEqual(waiting.state, .readyToClaim)
        XCTAssertEqual(harness.submitter.submitted, 1, "The SORA transfer went out once")
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Watching never signs or sends")
        XCTAssertEqual(harness.ethereum.count(of: "eth_sendRawTransaction"), 0)
    }

    func testTransferThatNeverEnteredABlockOrWasRefused() async throws {
        let service = try harness.makeService()
        let lost = try await service.authorizedStartOutgoing(try await outgoingQuote(service))
        harness.sora.finalized = 1053
        var transfer = try await service.refresh(lost.id)
        XCTAssertEqual(transfer.state, .soraSubmitted, "Its era is not over: it may still enter a block")
        harness.sora.finalized = 1054
        transfer = try await service.refresh(lost.id)
        XCTAssertEqual(transfer.state, .failed)
        XCTAssertEqual(transfer.error, "notIncluded")

        anotherTransfer()
        harness.sora.finalized = 1000
        let refused = try await service.authorizedStartOutgoing(try await outgoingQuote(service))
        try includeOnSora(refused, succeeded: false)
        transfer = try await service.refresh(refused.id)
        XCTAssertEqual(transfer.state, .failed)
        XCTAssertEqual(transfer.error, "NonZeroDust", "The chain's own reason")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .failed)
    }

    /// The app was away so long that the node no longer keeps the block's
    /// events: the bridge's own list of the account's requests names the request.
    func testRequestIsFoundWithoutTheBlocksEvents() async throws {
        let service = try harness.makeService()
        let started = try await service.authorizedStartOutgoing(try await outgoingQuote(service))
        try includeOnSora(started)
        harness.sora.eventsFail = true
        let other = World.hash(0x11)
        func request(_ hash: Data, block: Int, index: Int, amount: BigUInt) -> HashiBridgeOutgoingRequest {
            HashiBridgeOutgoingRequest(hash: hash, from: World.soraAddress, to: World.ethereumAccount, assetId: World.pswap,
                                       amount: amount, blockNumber: block, extrinsicIndex: index, status: .pending)
        }
        // Another request of the same account, even with the same amount, is not this transfer.
        harness.sora.accountRequestHashes = [other]
        harness.sora.outgoing = [request(other, block: 700, index: 2, amount: World.units(125))]
        var transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .soraSubmitted, "No request at that block yet and the era is not over: keep looking")

        harness.sora.accountRequestHashes = [other, requestHash]
        harness.sora.outgoing.append(request(requestHash, block: 995, index: 2, amount: World.units(124)))
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .soraSubmitted, "Same block and index but another amount is not bound to this transfer")

        harness.sora.outgoing[1] = request(requestHash, block: 995, index: 2, amount: World.units(125))
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .soraIncluded)
        XCTAssertEqual(transfer.requestHash, EthereumHex.string(requestHash))

        // Included, its era over, and nothing registered that matches: no proof either way, so it is
        // never called failed on that alone (a successful withdrawal would lose its claim).
        harness.submitter.hash = "0x" + String(repeating: "6b", count: 32)
        harness.sora.inclusions = [:]
        let refused = try await service.authorizedStartOutgoing(try await outgoingQuote(service, amount: World.units(3)))
        let block = String(repeating: "cd", count: 32)
        harness.sora.inclusions[try XCTUnwrap(refused.soraTxHash)] = HashiBridgeInclusion(blockNumber: 996, blockHash: block, extrinsicIndex: 1)
        transfer = try await service.refresh(refused.id)
        XCTAssertEqual(transfer.state, .soraSubmitted)
        harness.sora.finalized = 1054
        transfer = try await service.refresh(refused.id)
        XCTAssertEqual(transfer.state, .soraSubmitted)
        XCTAssertNil(transfer.error)
        // The block's own events settle it once they can be read.
        harness.sora.eventsFail = false
        harness.sora.events[block] = [
            HashiBridgeEventRecord(extrinsicIndex: 1, section: "System", method: "ExtrinsicFailed", data: .arrayValue([]))
        ]
        transfer = try await service.refresh(refused.id)
        XCTAssertEqual(transfer.state, .failed)
        XCTAssertEqual(transfer.error, "DispatchError")
    }

    // MARK: Claim

    /// A transfer of the harness that is ready to claim.
    private func readyToClaim(_ service: HashiBridgeService, asset: String = World.pswap) async throws -> HashiBridgeTransfer {
        let started = try await service.authorizedStartOutgoing(try await outgoingQuote(service, asset: asset))
        try includeOnSora(started)
        _ = try await service.refresh(started.id)
        try approve(started)
        let transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .readyToClaim)
        return transfer
    }

    private func withdrawalLog() -> [String: Any] {
        FakeHashiEthereum.log(HashiBridgeContract.bridge, topics: [HashiBridgeReceiptRule.withdrawalTopic], data: requestHash)
    }

    func testClaimShowsItsGasCostThenSendsExactlyTheApprovedRequest() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)

        // The cost is known before the PIN: estimate × 1.2 at 2 × base fee + tip.
        guard case let .quote(quote) = try await service.preview(.claim, of: transfer.id) else { return XCTFail("Expected a quote") }
        XCTAssertEqual(quote.action, .claim)
        XCTAssertEqual(quote.gasLimit, 120_000)
        XCTAssertEqual(quote.maxFeePerGas, 21 * World.gwei)
        XCTAssertEqual(quote.maximumGasCost, 120_000 * 21 * World.gwei)
        XCTAssertEqual(quote.ethBalance, World.units(1))
        XCTAssertTrue(quote.canPay)
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "A preview signs nothing")
        XCTAssertEqual(harness.ethereum.count(of: "eth_estimateGas"), 1)

        // Fees rise between the sheet and the PIN: what is signed stays within what was shown (21 gwei).
        harness.ethereum.baseFee = 30 * World.gwei
        var savedBeforeBroadcast = false
        harness.ethereum.onSend = { [harness] raw in
            let saved = try? harness?.stored(transfer.id)
            savedBeforeBroadcast = saved?.state == .claimSubmitted && saved?.activeSend?.attempts.last?.raw == raw
        }
        let claimed = try await service.authorized(quote)
        XCTAssertTrue(savedBeforeBroadcast, "The signed bytes, nonce and hash are on disk before the broadcast")
        XCTAssertEqual(claimed.state, .claimSubmitted)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: claimed), .claiming)
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        let sent = try XCTUnwrap(harness.ethereum.sent.first)
        XCTAssertEqual(claimed.activeSend?.hashes, [sent.hash], "The hash is computed locally and matches the node's")
        XCTAssertEqual(claimed.activeSend?.nonce, "7")

        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(sent.raw))
        XCTAssertEqual(fields.chainId, 1)
        XCTAssertEqual(fields.nonce, 7)
        XCTAssertEqual(fields.to, HashiBridgeContract.bridge)
        XCTAssertEqual(fields.value, 0)
        XCTAssertEqual(fields.gasLimit, 120_000)
        XCTAssertEqual(fields.maxPriorityFeePerGas, World.gwei)
        XCTAssertEqual(fields.maxFeePerGas, 21 * World.gwei)
        let approved = try XCTUnwrap(harness.sora.approved[requestHash])
        let plan = try HashiBridgeClaimRule.plan(for: approved, expecting: .init(
            requestHash: requestHash, assetId: try EthereumHex.data(World.pswap, length: 32), registeredToken: nil,
            ethereumAmount: World.units(125), recipient: World.ethereumAccount))
        XCTAssertEqual(fields.data, plan.calldata)
        XCTAssertEqual(plan.method, .receiveBySidechainAssetId)
        // v as the contract's ecrecover takes it: 27 / 28, never the raw 0 / 1.
        XCTAssertEqual(approved.signatures.map(\.contractV), [27, 28, 27])
        XCTAssertNotEqual(fields.to, HashiBridgeContract.legacyXorMaster)

        // While it is pending nothing can be signed for this step again.
        await assertHashiThrows(.nonceInUse) { try await service.authorizedClaim(transfer.id) }
        await assertHashiThrows(.nonceInUse) { try await service.preview(.claim, of: transfer.id) }
        XCTAssertEqual(harness.ethereum.sent.count, 1)

        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.setReceipt(sent.hash, succeeded: true, logs: [withdrawalLog()])
        let done = try await service.refresh(transfer.id)
        XCTAssertEqual(done.state, .done)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: done), .claimed)
        XCTAssertEqual(done.ethTxHash, sent.hash)
        XCTAssertEqual(done.ethereumSends.last?.minedBlock, "24000000")
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: done, isRunning: false), .none)
    }

    func testClaimIsRefusedBeforeSigningWhenItCannotBeRight() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)

        // Already paid on Ethereum (by anyone): finished, nothing sent.
        harness.ethereum.usedHashes = [requestHash]
        guard case let .alreadyReceived(received) = try await service.preview(.claim, of: transfer.id) else {
            return XCTFail("Expected already received")
        }
        XCTAssertEqual(received.state, .done)
        XCTAssertTrue(received.alreadyReceived)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: received), .alreadyClaimed)
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
        harness.ethereum.usedHashes = []

        anotherTransfer()
        let second = try await readyToClaim(try harness.makeService())

        // The approved request names another recipient or amount: stop, send nothing.
        try approve(second, to: World.outsider)
        await assertHashiThrows(.recipientMismatch) { try await service.authorizedClaim(second.id) }
        try approve(second, amount: World.units(124))
        await assertHashiThrows(.amountMismatch(expected: String(World.units(125)), approved: String(World.units(124)))) {
            try await service.preview(.claim, of: second.id)
        }
        try approve(second)

        // The contract would revert.
        harness.ethereum.estimateRevert = "Invalid signatures"
        await assertHashiThrows(.claimWouldRevert("Invalid signatures")) { try await service.authorizedClaim(second.id) }
        await assertHashiThrows(.claimWouldRevert("Invalid signatures")) { try await service.preview(.claim, of: second.id) }
        harness.ethereum.estimateRevert = nil

        // Not enough ETH for the gas: the preview says so and the service refuses to sign.
        harness.ethereum.balances[World.ethereumAccount] = BigUInt(10).power(12)
        guard case let .quote(poor) = try await service.preview(.claim, of: second.id) else { return XCTFail("Expected a quote") }
        XCTAssertFalse(poor.canPay)
        await assertHashiThrows(.insufficientEthForGas) { try await service.authorizedClaim(second.id) }
        harness.ethereum.balances[World.ethereumAccount] = World.units(1)

        // The SORA chain names other contracts than the pinned ones.
        harness.sora.contractsMatch = false
        await assertHashiThrows(.contractMismatch) { try await service.authorizedClaim(second.id) }
        harness.sora.contractsMatch = true

        // The wallet's Ethereum account is not the one the transfer was made with.
        var foreign = try harness.stored(second.id)
        foreign = HashiBridgeTransfer(
            id: UUID(), direction: .outgoing, soraAccount: foreign.soraAccount, assetId: foreign.assetId, symbol: foreign.symbol,
            assetKind: foreign.assetKind, amount: foreign.amount, ethAmount: foreign.ethAmount, ethToken: foreign.ethToken,
            recipient: foreign.recipient, ethereumAccount: World.outsider.checksummed, requestHash: EthereumHex.string(World.hash(0xB9)),
            state: .readyToClaim, createdAt: Date(), updatedAt: Date())
        _ = try harness.store().put(foreign)
        harness.sora.approved[World.hash(0xB9)] = HashiBridgeApprovedRequest(
            currency: .assetId(try EthereumHex.data(World.pswap, length: 32)), amount: World.units(125), to: World.ethereumAccount,
            from: World.outsider, txHash: World.hash(0xB9), networkId: 0,
            signatures: [.init(rValue: Data(repeating: 1, count: 32), sValue: Data(repeating: 2, count: 32), vValue: 0)])
        await assertHashiThrows(.noEthereumAccount) { try await service.authorizedClaim(foreign.id) }

        XCTAssertTrue(harness.ethereum.sent.isEmpty, "None of the refusals signed or sent anything")
        XCTAssertEqual(harness.ethereum.count(of: "eth_sendRawTransaction"), 0)

        // Claims stay open while new transfers are paused.
        harness.sora.signersReported = false
        let claimed = try await service.authorizedClaim(second.id)
        XCTAssertEqual(claimed.state, .claimSubmitted)
        XCTAssertEqual(harness.ethereum.sent.count, 1)
    }

    func testTwoTapsOnClaimBroadcastOnce() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        guard case let .quote(quote) = try await service.preview(.claim, of: transfer.id) else { return XCTFail("Expected a quote") }
        async let first = service.authorized(quote)
        async let second = service.authorized(quote)
        let results = try await [first, second]
        XCTAssertEqual(results.map(\.state), [.claimSubmitted, .claimSubmitted], "The second tap finds the claim sent and signs nothing")
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        XCTAssertEqual(try harness.stored(transfer.id).ethereumSends.count, 1)
        XCTAssertEqual(try harness.stored(transfer.id).activeSend?.attempts.count, 1)
    }

    /// Killed mid-claim: the relaunched app has the signed bytes, sends the
    /// identical bytes again and finishes on the receipt. No new signature.
    /// Two transfers never sign at the same nonce, even when an endpoint has not seen the first yet.
    func testTwoTransfersNeverShareANonce() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        harness.ethereum.setAllowance(0, for: World.daiToken)
        let incoming = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(10)))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }
        let approval = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[0].raw))
        XCTAssertEqual(approval.nonce, 7)
        // An endpoint that has not seen the approval yet still counts 7 as the next nonce.
        harness.ethereum.pendingNonce = 7
        _ = try await service.authorizedClaim(transfer.id)
        XCTAssertEqual(harness.ethereum.sent.count, 2)
        let claim = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[1].raw))
        XCTAssertEqual(claim.nonce, 8, "The claim does not take the pending approval's nonce")
        // End the approval so its sequence stops.
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: false)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(incoming.id) }
    }

    /// A withdrawal waiting for its claim still follows SORA: frozen, approved again, then failed.
    func testReadyToClaimFollowsTheBridgesStatus() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        harness.sora.set(.frozen, for: requestHash)
        var next = try await service.refresh(transfer.id)
        XCTAssertEqual(next.state, .readyToClaim)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: next), .pausedByBridge)
        harness.sora.set(.approvalsReady, for: requestHash)
        next = try await service.refresh(transfer.id)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: next), .readyToClaim)
        harness.sora.set(.failed, errors: ["Other"], for: requestHash)
        next = try await service.refresh(transfer.id)
        XCTAssertEqual(next.state, .failed)
        XCTAssertEqual(next.bridgeErrors, "Other")
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Watching signs nothing")
    }

    /// A nonce our own transaction just used is never taken again, even when an endpoint is a block behind.
    func testAMinedNonceIsNotReusedWhenAnEndpointLags() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        _ = try await service.authorizedClaim(transfer.id)
        let claimHash = try XCTUnwrap(harness.ethereum.sent.first?.hash)
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.setReceipt(claimHash, succeeded: true, logs: [withdrawalLog()])
        let claimed = try await service.refresh(transfer.id)
        XCTAssertEqual(claimed.state, .done)
        // A lagging endpoint still counts 7 (the claim's nonce) as the next one.
        harness.ethereum.pendingNonce = 7
        harness.ethereum.setAllowance(0, for: World.daiToken)
        let incoming = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(10)))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 2 }
        let approval = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[1].raw))
        XCTAssertEqual(approval.nonce, 8)
        harness.ethereum.setReceipt(harness.ethereum.sent[1].hash, succeeded: false)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(incoming.id) }
    }

    /// A step that now needs more gas than the owner saw is not signed: it waits for a new confirmation.
    func testMoreGasThanShownIsAskedAgain() async throws {
        let service = try harness.makeService()
        let amount = World.units(10)
        harness.ethereum.setAllowance(0, for: World.daiToken)
        let quote = try await service.quoteIncoming(option: World.option(World.dai), ethAmount: amount)
        let started = try await service.authorizedStartIncoming(quote)
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }
        // The deposit's estimate grows past what is left of the gas shown (the deposit's upper bound).
        harness.ethereum.estimate = HashiBridgeService.depositGasBound(isEther: false) + 1
        harness.ethereum.setAllowance(amount, for: World.daiToken)
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        var transfer = try harness.stored(started.id)
        XCTAssertEqual(harness.ethereum.sent.count, 1, "No deposit beyond the gas shown")
        XCTAssertEqual(transfer.state, .approveSubmitted)
        XCTAssertEqual(transfer.error, "code:costChanged")
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .continueIncoming)
        // Shown again (now estimated), confirmed again: the deposit goes out within the new figure.
        guard case let .quote(again) = try await service.preview(.continueIncoming, of: started.id) else { return XCTFail("Expected a quote") }
        XCTAssertEqual(again.gasLimit, HashiBridgeGasRule.gasLimit(estimate: harness.ethereum.estimate))
        _ = try await service.authorized(again)
        try await harness.waitUntil("the deposit") { harness.ethereum.sent.count == 2 }
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        let deposit = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[1].raw))
        XCTAssertEqual(deposit.gasLimit, again.gasLimit)
        transfer = try harness.stored(started.id)
        XCTAssertEqual(transfer.state, .depositSubmitted)
    }

    func testKilledMidClaimTheSameBytesAreSentAgain() async throws {
        let first = try harness.makeService()
        let transfer = try await readyToClaim(first)
        harness.ethereum.sendFailsInTransit = true
        let pending = try await first.authorizedClaim(transfer.id)
        XCTAssertEqual(pending.state, .claimSubmitted, "The outcome of the broadcast is unknown: the claim is watched, not repeated")
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
        let signed = try XCTUnwrap(pending.activeSend?.attempts.first)
        harness.ethereum.sendFailsInTransit = false

        harness.restart()
        let relaunched = try harness.makeService()
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: relaunched.transfers()[0]), .watchEthereumSend)
        var watched = try await relaunched.refresh(transfer.id)
        XCTAssertEqual(watched.state, .claimSubmitted)
        XCTAssertEqual(harness.ethereum.sent.map(\.raw), [signed.raw], "The identical signed bytes, not a new transaction")
        XCTAssertEqual(harness.ethereum.sent.map(\.hash), [signed.hash])
        watched = try await relaunched.refresh(transfer.id)
        XCTAssertEqual(harness.ethereum.sent.count, 1, "Not rebroadcast on every look")
        await assertHashiThrows(.nonceInUse) { try await relaunched.authorizedClaim(transfer.id) }

        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.setReceipt(signed.hash, succeeded: true, logs: [withdrawalLog()])
        let done = try await relaunched.refresh(transfer.id)
        XCTAssertEqual(done.state, .done)
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        XCTAssertEqual(done.ethereumSends.count, 1)
    }

    func testClaimThatRevertedWasReplacedOrShowsNoWithdrawal() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        var claim = try await service.authorizedClaim(transfer.id)
        let firstHash = try XCTUnwrap(claim.activeSend?.attempts.first?.hash)

        // Mined with status 0: the nonce is spent by our own failed transaction; the claim may be signed again.
        harness.ethereum.setReceipt(firstHash, succeeded: false)
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .readyToClaim)
        XCTAssertEqual(claim.error, "claimReverted")
        XCTAssertEqual(claim.ethereumSends.last?.outcome, .reverted)
        harness.ethereum.confirmLatestNonce(8)

        claim = try await service.authorizedClaim(transfer.id)
        XCTAssertEqual(claim.activeSend?.nonce, "8")
        let secondHash = try XCTUnwrap(claim.activeSend?.attempts.first?.hash)
        // The nonce was consumed by a transaction that is none of ours. At first sight that may be a
        // lagging endpoint: "replaced" needs the nonce used with no receipt of ours for 12 blocks.
        harness.ethereum.confirmLatestNonce(9)
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .claimSubmitted)
        XCTAssertEqual(claim.activeSend?.nonceTakenAt, String(harness.ethereum.head))
        harness.ethereum.head += 11
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .claimSubmitted)
        harness.ethereum.head += 1
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .readyToClaim)
        XCTAssertEqual(claim.error, "replaced")
        XCTAssertEqual(claim.ethereumSends.last?.outcome, .replaced)
        XCTAssertNotEqual(secondHash, firstHash)

        // Status 1 without the Bridge's Withdrawal log is not a payout.
        harness.ethereum.pendingNonce = 9
        claim = try await service.authorizedClaim(transfer.id)
        let thirdHash = try XCTUnwrap(claim.activeSend?.attempts.first?.hash)
        harness.ethereum.setReceipt(thirdHash, succeeded: true, logs: [])
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .readyToClaim)
        XCTAssertEqual(claim.error, "receiptMismatch")

        // Paid in the end by someone else's transaction: the next look finishes it without sending.
        let before = harness.ethereum.sent.count
        harness.ethereum.usedHashes = [requestHash]
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .done)
        XCTAssertTrue(claim.alreadyReceived)
        XCTAssertEqual(harness.ethereum.sent.count, before)
        XCTAssertEqual(claim.ethereumSends.count, 3)
    }

    func testNodeRefusingTheClaimLeavesItClaimable() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        harness.ethereum.sendRejection = "insufficient funds for gas * price + value"
        await assertHashiThrows(.claimWouldRevert("insufficient funds for gas * price + value")) {
            try await service.authorizedClaim(transfer.id)
        }
        // A refusal is no proof that no node took the bytes: the send is kept and watched.
        var after = try harness.stored(transfer.id)
        XCTAssertEqual(after.state, .claimSubmitted)
        XCTAssertNotNil(after.activeSend?.refusedAt)
        XCTAssertTrue(after.error?.hasPrefix("notSent") == true)
        await assertHashiThrows(.nonceInUse) { try await service.authorizedClaim(transfer.id) }
        after = try await service.refresh(transfer.id)
        XCTAssertEqual(after.state, .claimSubmitted, "Not let go at once")
        // Three minutes on (a relaunch, so its bytes may be offered again at once), offered and refused again,
        // its nonce free with no receipt: no node took it; the claim is offered again.
        var aged = try harness.stored(transfer.id)
        aged.ethereumSends[aged.ethereumSends.count - 1].refusedAt = Date(timeIntervalSinceNow: -(HashiBridgeContract.refusedReleaseSeconds + 20))
        _ = try harness.store().put(aged)
        harness.restart()
        let relaunched = try harness.makeService()
        after = try await relaunched.refresh(transfer.id)
        harness.ethereum.sendRejection = nil
        XCTAssertEqual(after.state, .readyToClaim)
        XCTAssertTrue(after.ethereumSends.isEmpty, "A transaction no node took is not kept as pending")
        XCTAssertTrue(after.error?.hasPrefix("notSent") == true)

        // "nonce too low": the nonce is taken, perhaps by this very claim already mined. The send is
        // kept and watched, never forgotten (a forgotten deposit would never be followed to SORA).
        harness.ethereum.sendRejection = "nonce too low: next nonce 8, tx nonce 7"
        let watched = try await relaunched.authorizedClaim(transfer.id)
        XCTAssertEqual(watched.state, .claimSubmitted)
        XCTAssertEqual(try harness.stored(transfer.id).ethereumSends.count, 1)
        XCTAssertEqual(try harness.stored(transfer.id).activeSend?.attempts.count, 1)
    }

    func testSpeedUpKeepsTheNonceAndRaisesBothFees() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        _ = try await service.authorizedClaim(transfer.id)

        guard case let .quote(quote) = try await service.preview(.speedUp, of: transfer.id) else { return XCTFail("Expected a quote") }
        XCTAssertEqual(quote.maxFeePerGas, 21 * World.gwei * 1125 / 1000)
        XCTAssertEqual(quote.gasLimit, 120_000)
        XCTAssertEqual(harness.ethereum.sent.count, 1)

        let faster = try await service.authorized(quote)
        XCTAssertEqual(faster.activeSend?.attempts.count, 2)
        XCTAssertEqual(harness.ethereum.sent.count, 2)
        let first = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[0].raw))
        let second = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[1].raw))
        XCTAssertEqual(second.nonce, first.nonce, "Same nonce: it replaces, it cannot pay twice")
        XCTAssertEqual(second.data, first.data)
        XCTAssertEqual(second.to, first.to)
        XCTAssertEqual(second.gasLimit, first.gasLimit)
        XCTAssertEqual(second.maxPriorityFeePerGas, World.gwei * 1125 / 1000)
        XCTAssertEqual(second.maxFeePerGas, 21 * World.gwei * 1125 / 1000)

        // Either attempt's receipt finishes the transfer.
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: true, logs: [withdrawalLog()])
        let done = try await service.refresh(transfer.id)
        XCTAssertEqual(done.state, .done)
        XCTAssertEqual(done.ethTxHash, harness.ethereum.sent[0].hash)

        // A claim paid meanwhile is not sped up.
        anotherTransfer()
        harness.ethereum.usedHashes = []
        let other = try await readyToClaim(try harness.makeService())
        _ = try await service.authorizedClaim(other.id)
        let sentBefore = harness.ethereum.sent.count
        harness.ethereum.usedHashes = [requestHash]
        _ = try await service.authorizedSpeedUp(other.id)
        XCTAssertEqual(harness.ethereum.sent.count, sentBefore)
    }

    // MARK: Incoming

    private func depositLog(amount: BigUInt, token: EthereumAddress) throws -> [String: Any] {
        let destination = try SS58AddressFactoryForTests.accountId(World.soraAddress)
        let data = destination + (try EthereumABI.word(amount)) + Data(repeating: 0, count: 12) + token.data + Data(repeating: 0, count: 32)
        return FakeHashiEthereum.log(HashiBridgeContract.bridge, topics: [HashiBridgeReceiptRule.depositTopic], data: data)
    }

    func testIncomingQuoteChecksBalancesAllowanceAndTheBridge() async throws {
        let service = try harness.makeService()
        let dai = World.option(World.dai)

        var quote = try await service.quoteIncoming(option: dai, ethAmount: World.units(50))
        XCTAssertEqual(quote.approvals, [World.units(50)], "Exact amount, never unlimited")
        XCTAssertEqual(quote.soraAmount, World.units(50))
        // The approval is estimated now; the deposit, which cannot be before the approval is mined,
        // is shown at an upper bound (twice the web's fallback) that the later estimate must fit.
        XCTAssertEqual(quote.gasLimit, HashiBridgeGasRule.gasLimit(estimate: harness.ethereum.estimate)
                       + HashiBridgeService.depositGasBound(isEther: false))
        XCTAssertEqual(HashiBridgeService.depositGasBound(isEther: false), HashiBridgeGasRule.gasLimit(estimate: 106_000))
        XCTAssertEqual(quote.maxFeePerGas, 21 * World.gwei)

        // A non-zero allowance that is too small is reset to zero first (USDT rule).
        harness.ethereum.setAllowance(5, for: World.daiToken)
        quote = try await service.quoteIncoming(option: dai, ethAmount: World.units(50))
        XCTAssertEqual(quote.approvals, [0, World.units(50)])
        // Enough allowance: no approval, and the deposit itself is estimated before the PIN.
        harness.ethereum.setAllowance(World.units(50), for: World.daiToken)
        quote = try await service.quoteIncoming(option: dai, ethAmount: World.units(50))
        XCTAssertEqual(quote.approvals, [])
        XCTAssertEqual(quote.gasLimit, 120_000)
        harness.ethereum.estimateRevert = "ERC20: transfer amount exceeds balance"
        await assertHashiThrows(.claimWouldRevert("ERC20: transfer amount exceeds balance")) {
            try await service.quoteIncoming(option: dai, ethAmount: World.units(50))
        }
        harness.ethereum.estimateRevert = nil
        harness.ethereum.setAllowance(0, for: World.daiToken)

        await assertHashiThrows(.invalidAmount) { try await service.quoteIncoming(option: dai, ethAmount: 0) }
        await assertHashiThrows(.insufficientBalance) { try await service.quoteIncoming(option: dai, ethAmount: World.units(81)) }
        harness.ethereum.accepted = []
        await assertHashiThrows(.tokenNotAccepted) { try await service.quoteIncoming(option: dai, ethAmount: World.units(1)) }
        harness.ethereum.accepted = [World.daiToken, World.usdtToken]

        // Owned assets unlock on SORA: the locked liquidity must cover the credit.
        harness.sora.lockedLiquidity[World.xor] = World.units(5)
        await assertHashiThrows(.notEnoughLockedLiquidity) {
            try await service.quoteIncoming(option: World.option(World.xor), ethAmount: World.units(6))
        }
        _ = try await service.quoteIncoming(option: World.option(World.xor), ethAmount: World.units(5))

        // ETH: the amount and the gas come out of the same balance.
        await assertHashiThrows(.insufficientEthForGas) {
            try await service.quoteIncoming(option: World.option(World.eth), ethAmount: World.units(1))
        }
        let ether = try await service.quoteIncoming(option: World.option(World.eth), ethAmount: World.units(1) / 2)
        XCTAssertEqual(ether.approvals, [])
        // A token deposit needs ETH for gas too.
        harness.ethereum.balances[World.ethereumAccount] = BigUInt(10).power(12)
        await assertHashiThrows(.insufficientEthForGas) { try await service.quoteIncoming(option: dai, ethAmount: World.units(1)) }
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
    }

    /// Approve, wait for it, read the allowance again, deposit, wait for the
    /// bridge's confirmations, then for the SORA request of the transfer itself.
    func testIncomingFromApprovalToReceivedOnSora() async throws {
        let service = try harness.makeService()
        let amount = World.units(50)
        let quote = try await service.quoteIncoming(option: World.option(World.dai), ethAmount: amount)
        let started = try await service.authorizedStartIncoming(quote)
        XCTAssertEqual(started.state, .approveSubmitted)
        XCTAssertEqual(started.pendingApprovals, [String(amount)])

        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }
        XCTAssertTrue(service.isRunning(started.id))
        let approval = harness.ethereum.sent[0]
        var fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(approval.raw))
        XCTAssertEqual(fields.to, World.daiToken)
        XCTAssertEqual(fields.data, try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: amount))
        XCTAssertEqual(fields.nonce, 7)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: try harness.stored(started.id), isRunning: true), .approving)

        // Nothing is deposited until the approval is mined and the allowance is really there.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        harness.ethereum.setAllowance(amount, for: World.daiToken)
        harness.ethereum.setReceipt(approval.hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)
        try await harness.waitUntil("the deposit") { harness.ethereum.sent.count == 2 }
        let deposit = harness.ethereum.sent[1]
        fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(deposit.raw))
        XCTAssertEqual(fields.to, HashiBridgeContract.bridge)
        XCTAssertEqual(fields.nonce, 8)
        XCTAssertEqual(fields.value, 0)
        XCTAssertEqual(fields.data, try HashiBridgeABI.sendERC20Call(
            soraAccountId: try SS58AddressFactoryForTests.accountId(World.soraAddress), amount: amount, token: World.daiToken))
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        var transfer = try harness.stored(started.id)
        XCTAssertEqual(transfer.state, .depositSubmitted)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .submitted)
        XCTAssertEqual(transfer.ethereumSends.map(\.intent), [.approve, .deposit])

        // Mined, but without the Bridge's Deposit log for exactly this deposit it is not one.
        harness.ethereum.setReceipt(deposit.hash, succeeded: true, logs: [try depositLog(amount: amount, token: World.daiToken)])
        harness.ethereum.head = 24_000_011
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .depositConfirmed)
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .depositConfirmed, "Not imported yet: the peers read 30 blocks behind")
        XCTAssertEqual(transfer.ethereumConfirmations, 12)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingConfirmations)
        harness.ethereum.head = 24_000_500
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.ethereumConfirmations, 30)

        // Imported: the request of the transfer itself decides, not the load request.
        let incoming = World.hash(0xE1)
        harness.sora.setIncoming(incoming, for: try EthereumHex.data(deposit.hash, length: 32))
        harness.sora.set(.pending, for: incoming)
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .waitingSora)
        XCTAssertEqual(transfer.requestHash, EthereumHex.string(incoming))
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingSigners)
        harness.sora.set(.done, for: incoming)
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .done)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .receivedOnSora)
        XCTAssertEqual(harness.ethereum.sent.count, 2, "One approval and one deposit")
    }

    /// Killed after the approval was broadcast: the relaunched app watches it,
    /// then waits for its owner; one more confirmation makes exactly one deposit.
    func testKilledAfterTheApprovalTheDepositWaitsForItsOwnerAndIsMadeOnce() async throws {
        // The first session's own loop sleeps for an hour: for the test it is dead.
        let first = try harness.makeService(pollInterval: 3600)
        let amount = World.units(50)
        let started = try await first.authorizedStartIncoming(
            try await first.quoteIncoming(option: World.option(World.dai), ethAmount: amount))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }
        let approval = harness.ethereum.sent[0]

        harness.restart()
        let relaunched = try harness.makeService()
        var transfer = try XCTUnwrap(relaunched.transfers().first)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: transfer), .watchEthereumSend)
        XCTAssertFalse(relaunched.isRunning(started.id))
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .none)

        harness.ethereum.setAllowance(amount, for: World.daiToken)
        harness.ethereum.setReceipt(approval.hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.state, .approveSubmitted)
        XCTAssertNil(transfer.activeSend)
        XCTAssertEqual(transfer.pendingApprovals, [])
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: transfer), .waitForOwner, "The deposit is never signed on a restart")
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .continueIncoming)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: transfer), .waitingForOwner)
        _ = try await relaunched.refresh(started.id)
        XCTAssertEqual(harness.ethereum.sent.filter { $0.hash != approval.hash }.count, 0)

        guard case let .quote(quote) = try await relaunched.preview(.continueIncoming, of: started.id) else { return XCTFail("Expected a quote") }
        XCTAssertEqual(quote.gasLimit, HashiBridgeGasRule.gasLimit(estimate: harness.ethereum.estimate),
                       "Only the deposit is left to pay for, and it is estimated now")
        XCTAssertEqual(quote.value, 0)

        // While new transfers are paused the deposit does not go out.
        harness.sora.signersReported = false
        await assertHashiThrows(.paused) { try await relaunched.authorizedContinueIncoming(started.id) }
        harness.sora.signersReported = true

        _ = try await relaunched.authorized(quote)
        // The same sheet confirmed again while the sequence runs: nothing more is started.
        _ = try await relaunched.authorized(quote)
        await assertHashiThrows(.nonceInUse) { try await relaunched.preview(.continueIncoming, of: started.id) }
        try await harness.waitUntil("the deposit") { harness.ethereum.sent.contains { $0.hash != approval.hash } }
        try await harness.waitUntil("the sequence to end") { !relaunched.isRunning(started.id) }
        let deposits = harness.ethereum.sent.filter { $0.hash != approval.hash }
        XCTAssertEqual(Set(deposits.map(\.raw)).count, 1, "Exactly one deposit transaction")
        XCTAssertEqual(try harness.stored(started.id).state, .depositSubmitted)
        await assertHashiThrows(.nonceInUse) { try await relaunched.authorizedContinueIncoming(started.id) }
    }

    /// Each approval is mined, and the node still gives the allowance before it for a moment: the run waits for it
    /// and goes on to the deposit, without another confirmation by its owner.
    func testAnAllowanceThatShowsUpLateDoesNotStopTheDeposit() async throws {
        let service = try harness.makeService()
        let amount = World.units(40, 6)
        harness.ethereum.setAllowance(5, for: World.usdtToken)
        let quote = try await service.quoteIncoming(option: World.option(World.usdt), ethAmount: amount)
        XCTAssertEqual(quote.approvals, [0, amount])
        let started = try await service.authorizedStartIncoming(quote)
        try await harness.waitUntil("approve(0)") { harness.ethereum.sent.count == 1 }
        harness.ethereum.setAllowance(0, for: World.usdtToken, after: [5, 5])
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)
        try await harness.waitUntil("approve(amount)") { harness.ethereum.sent.count == 2 }
        harness.ethereum.setAllowance(amount, for: World.usdtToken, after: [0, 0])
        harness.ethereum.setReceipt(harness.ethereum.sent[1].hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(9)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        let transfer = try harness.stored(started.id)
        XCTAssertNil(transfer.error)
        XCTAssertEqual(transfer.state, .depositSubmitted)
        XCTAssertEqual(transfer.ethereumSends.map(\.intent), [.approveZero, .approve, .deposit])
    }

    /// An allowance that never comes is waited for only for a few reads, and nothing is deposited on it.
    func testAnAllowanceThatNeverShowsUpEndsTheRunWithoutADeposit() async throws {
        let service = try harness.makeService()
        let amount = World.units(50)
        let started = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: amount))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        let transfer = try harness.stored(started.id)
        XCTAssertEqual(transfer.error, "code:allowanceChanged")
        XCTAssertEqual(transfer.state, .approveSubmitted)
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .continueIncoming)
    }

    func testTooSmallAllowanceIsResetThenApprovedAndAFailedStepIsWrittenDown() async throws {
        let service = try harness.makeService()
        let amount = World.units(40, 6)
        harness.ethereum.setAllowance(5, for: World.usdtToken)
        let quote = try await service.quoteIncoming(option: World.option(World.usdt), ethAmount: amount)
        XCTAssertEqual(quote.approvals, [0, amount])
        XCTAssertEqual(quote.soraAmount, World.units(40))
        let started = try await service.authorizedStartIncoming(quote)

        try await harness.waitUntil("approve(0)") { harness.ethereum.sent.count == 1 }
        var fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[0].raw))
        XCTAssertEqual(fields.data, try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: 0))
        harness.ethereum.setAllowance(0, for: World.usdtToken)
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)

        try await harness.waitUntil("approve(amount)") { harness.ethereum.sent.count == 2 }
        fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[1].raw))
        XCTAssertEqual(fields.data, try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: amount))
        XCTAssertEqual(fields.to, World.usdtToken)

        // The approval is mined but the deposit would revert: nothing is deposited and the reason is kept.
        harness.ethereum.setAllowance(amount, for: World.usdtToken)
        harness.ethereum.estimateRevert = "SafeERC20: low-level call failed"
        harness.ethereum.setReceipt(harness.ethereum.sent[1].hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(9)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        var transfer = try harness.stored(started.id)
        XCTAssertEqual(transfer.state, .approveSubmitted)
        XCTAssertEqual(transfer.error, "code:ethereumRefused:SafeERC20: low-level call failed")
        XCTAssertEqual(harness.ethereum.sent.count, 2)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .continueIncoming)

        // A reverted approval ends the transfer: nothing was deposited.
        harness.ethereum.estimateRevert = nil
        harness.ethereum.setAllowance(0, for: World.daiToken)
        let other = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(10)))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 3 }
        harness.ethereum.setReceipt(harness.ethereum.sent[2].hash, succeeded: false)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(other.id) }
        transfer = try harness.stored(other.id)
        XCTAssertEqual(transfer.state, .failed)
        XCTAssertEqual(transfer.error, "approveReverted")
    }

    func testDepositDroppedByAReorganizationIsSentAgainAndCountsZero() async throws {
        let service = try harness.makeService()
        let amount = World.units(1) / 4
        let started = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.eth), ethAmount: amount))
        try await harness.waitUntil("the deposit") { harness.ethereum.sent.count == 1 }
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        let deposit = harness.ethereum.sent[0]
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(deposit.raw))
        XCTAssertEqual(fields.value, amount)
        XCTAssertEqual(fields.data, try HashiBridgeABI.sendEthCall(soraAccountId: try SS58AddressFactoryForTests.accountId(World.soraAddress)))
        harness.ethereum.setReceipt(deposit.hash, succeeded: true, logs: [try depositLog(amount: amount, token: .zero)])
        var transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .depositConfirmed)
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.ethereumConfirmations, 12)

        // The block with the deposit is gone from the chain.
        harness.ethereum.dropReceipt(deposit.hash)
        harness.restart()
        let relaunched = try harness.makeService()
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.ethereumConfirmations, 0)
        XCTAssertEqual(transfer.state, .depositConfirmed)
        XCTAssertEqual(harness.ethereum.sent.map(\.raw), [deposit.raw, deposit.raw], "The identical deposit bytes again; never a second deposit")

        // Ethereum does not answer: the count shown stays.
        harness.ethereum.setReceipt(deposit.hash, succeeded: true, block: 24_000_005, logs: [try depositLog(amount: amount, token: .zero)])
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.ethereumConfirmations, 7)
        harness.ethereum.down = true
        transfer = try await relaunched.refresh(started.id)
        XCTAssertEqual(transfer.ethereumConfirmations, 7)
    }

    // MARK: What is kept on disk

    func testSavedTransfersHoldNoSecrets() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        _ = try await service.authorizedClaim(transfer.id)
        _ = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(5)))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 2 }

        let file = try harness.store().fileURL(account: World.soraAddress)
        let text = try String(contentsOf: file, encoding: .utf8).lowercased()
        var key = try EthereumKeyDerivation.derive(mnemonic: World.phrase)
        defer { key.wipe() }
        XCTAssertFalse(text.contains(EthereumHex.string(key.privateKey, prefix: false)), "No private key")
        var seed = try EthereumKeyDerivation.seed(mnemonic: World.phrase)
        defer { seed.resetBytes(in: 0 ..< seed.count) }
        XCTAssertFalse(text.contains(EthereumHex.string(seed, prefix: false)), "No seed")
        for word in ["abandon", "about", "mnemonic", "phrase", "private", "secret", "seed", "pin"] {
            XCTAssertFalse(text.contains("\"" + word), "No field or value starting with \(word)")
        }
        // Only the fields of the public record.
        let rows = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        let allowed: Set<String> = [
            "id", "direction", "soraAccount", "assetId", "symbol", "assetKind", "amount", "ethAmount", "ethToken", "recipient",
            "ethereumAccount", "soraTxHash", "soraBlockHash", "requestHash", "ethereumSends", "state", "error", "bridgeStatus",
            "bridgeErrors", "alreadyReceived", "soraAccepted", "soraEraStart", "soraEraEnd", "soraScanNext", "pendingApprovals",
            "ethereumConfirmations", "soraPrecision", "ethDecimals", "revision", "createdAt", "updatedAt"
        ]
        for row in rows { XCTAssertTrue(Set(row.keys).isSubset(of: allowed), "\(Set(row.keys).subtracting(allowed))") }
        XCTAssertEqual(rows.count, 2)
    }

    // MARK: Codex review of the landing (a1, 2026-11-26)

    /// P0#1: a refused claim whose very bytes a node takes when they are offered again is an ordinary
    /// pending send from then on: never let go by time, its nonce never given to another transaction.
    func testARefusedSendThatANodeTakesLaterIsNeverLetGo() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        harness.ethereum.sendRejection = "max fee per gas less than block base fee"
        await assertHashiThrows(.claimWouldRevert("max fee per gas less than block base fee")) {
            try await service.authorizedClaim(transfer.id)
        }
        var aged = try harness.stored(transfer.id)
        let raw = try XCTUnwrap(aged.activeSend?.attempts.first?.raw)
        aged.ethereumSends[aged.ethereumSends.count - 1].refusedAt = Date(timeIntervalSinceNow: -(HashiBridgeContract.refusedReleaseSeconds + 20))
        _ = try harness.store().put(aged)
        // Three minutes on (and a relaunch, so the bytes may go out again at once) a node takes them.
        harness.ethereum.sendRejection = nil
        harness.restart()
        let relaunched = try harness.makeService()
        var after = try await relaunched.refresh(transfer.id)
        XCTAssertEqual(after.state, .claimSubmitted, "Taken by a node: watched, not let go")
        XCTAssertNil(after.activeSend?.refusedAt)
        XCTAssertNil(after.error)
        XCTAssertEqual(harness.ethereum.sent.map(\.raw), [raw], "The identical bytes, nothing new")
        after = try await relaunched.refresh(transfer.id)
        XCTAssertEqual(after.state, .claimSubmitted, "Still pending, still watched")
        // The next transaction does not take the held nonce, even from an endpoint that lags.
        anotherTransfer()
        let other = try await readyToClaim(relaunched)
        harness.ethereum.pendingNonce = 7
        _ = try await relaunched.authorizedClaim(other.id)
        XCTAssertEqual(try harness.stored(other.id).activeSend?.nonce, "8")
    }

    /// P0#1 (and Codex review c): a refused send is let go only by the look that offered its bytes again and saw
    /// them refused, once the time is up and no endpoint counts a pending transaction at its nonce. A look that
    /// did not offer them (they went out within the minute, perhaps from another screen) concludes nothing, and
    /// an offer with no clear answer makes it an ordinary pending send that is never let go by time.
    func testARefusedSendIsLetGoOnlyOnProofThatNoNodeHoldsIt() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        harness.ethereum.sendRejection = "max fee per gas less than block base fee"
        await assertHashiThrows(.claimWouldRevert("max fee per gas less than block base fee")) {
            try await service.authorizedClaim(transfer.id)
        }
        func age(_ id: UUID) throws {
            var aged = try harness.stored(id)
            aged.ethereumSends[aged.ethereumSends.count - 1].refusedAt = Date(timeIntervalSinceNow: -(HashiBridgeContract.refusedReleaseSeconds + 20))
            _ = try harness.store().put(aged)
        }
        // Offered again and refused, but an endpoint counts a pending transaction at the nonce: kept.
        try age(transfer.id)
        harness.ethereum.pendingNonce = 8
        harness.restart()
        let second = try harness.makeService()
        var after = try await second.refresh(transfer.id)
        XCTAssertEqual(after.state, .claimSubmitted)
        XCTAssertNotNil(after.activeSend?.refusedAt)
        // A look within the minute does not offer the bytes, so it concludes nothing, whatever the count says now.
        harness.ethereum.pendingNonce = 7
        after = try await second.refresh(transfer.id)
        XCTAssertEqual(after.state, .claimSubmitted, "Not let go by a look that did not offer the bytes")
        // Offered again (a relaunch) and refused, time up, nonce free among pending: let go; the nonce is the next used.
        harness.restart()
        let third = try harness.makeService()
        after = try await third.refresh(transfer.id)
        XCTAssertEqual(after.state, .readyToClaim)
        XCTAssertTrue(after.ethereumSends.isEmpty)
        harness.ethereum.sendRejection = nil
        _ = try await third.authorizedClaim(transfer.id)
        XCTAssertEqual(try harness.stored(transfer.id).activeSend?.nonce, "7", "The freed nonce is used, not skipped")
        XCTAssertEqual(harness.ethereum.sent.count, 1)

        // Another claim is refused; an offer of its bytes gets no clear answer: it may be in a node now. From then on
        // it is an ordinary pending send: refused offers and time never let it go.
        anotherTransfer()
        let other = try await readyToClaim(third)
        harness.ethereum.sendRejection = "max fee per gas less than block base fee"
        await assertHashiThrows(.claimWouldRevert("max fee per gas less than block base fee")) {
            try await third.authorizedClaim(other.id)
        }
        try age(other.id)
        harness.ethereum.sendFailsInTransit = true
        harness.restart()
        after = try await harness.makeService().refresh(other.id)
        XCTAssertEqual(after.state, .claimSubmitted)
        XCTAssertNil(after.activeSend?.refusedAt, "Maybe held: an ordinary pending send")
        // Much later its bytes are offered again and refused: it stays an ordinary pending send.
        harness.ethereum.sendFailsInTransit = false
        var later = try harness.stored(other.id)
        later.updatedAt = Date(timeIntervalSinceNow: -3600)
        _ = try harness.store().put(later)
        harness.restart()
        after = try await harness.makeService().refresh(other.id)
        XCTAssertEqual(after.state, .claimSubmitted, "Never let go by time once it may be held")
        XCTAssertNil(after.activeSend?.refusedAt)
        XCTAssertNotNil(after.activeSend)
    }

    /// P0#2: the SORA fee confirmed on the sheet is the most the transfer pays. A fee that rose meanwhile is
    /// not paid: nothing is saved or sent, and the owner is asked again.
    func testASoraFeeThatRoseAfterTheSheetIsNotPaid() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)
        harness.submitter.fee = quote.soraFee + 1
        await assertHashiThrows(.costChanged) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 0, "Read again before signing: nothing was signed")
        XCTAssertEqual(harness.submitter.submitted, 0, "Nothing sent")
        XCTAssertTrue(service.transfers().isEmpty, "Nothing saved")
        // The estimate holds but the signed transfer would cost more: refused after signing, nothing sent by the app.
        // The node has seen the signed bytes, so they are tracked by their hash until their era ends.
        harness.submitter.fee = quote.soraFee
        harness.submitter.preparedFee = quote.soraFee + 1
        await assertHashiThrows(.costChanged) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 1)
        XCTAssertEqual(harness.submitter.submitted, 0, "Nothing sent")
        let tracked = try XCTUnwrap(service.transfers().first)
        XCTAssertEqual(service.transfers().count, 1)
        XCTAssertEqual(tracked.state, .soraSubmitted)
        XCTAssertEqual(tracked.soraTxHash, harness.submitter.hash)
        XCTAssertEqual(tracked.error, "code:costChanged")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: tracked), .notSentWatched, "Not \"Submitted\": the app did not send it")
        XCTAssertEqual(HashiBridgeL10n.reason(of: tracked), HashiBridgeL10n.costRoseNotSent + " " + HashiBridgeL10n.watchedUntilEraEnds)
        // Its era ends with it in no block: not included, nothing spent.
        harness.sora.finalized = 2000
        let ended = try await service.refresh(tracked.id)
        XCTAssertEqual(ended.state, .failed)
        harness.sora.finalized = 1000
        harness.submitter.preparedFee = nil
        harness.submitter.fee = quote.soraFee + 1
        anotherTransfer()
        // Asked again at the new fee, it goes out; a lower fee than shown is fine too.
        let again = try await outgoingQuote(service)
        XCTAssertEqual(again.soraFee, quote.soraFee + 1)
        harness.submitter.fee = quote.soraFee
        let transfer = try await service.authorizedStartOutgoing(again)
        XCTAssertEqual(transfer.state, .soraSubmitted)
        XCTAssertNil(transfer.error)
        XCTAssertEqual(harness.submitter.submitted, 1)
    }

    /// P1#3: the sheet lists the token approvals the PIN signs. If the allowance moved after the sheet so
    /// that another approval would be needed, none is signed and the owner looks again; fewer is fine.
    func testOnlyTheApprovalsTheSheetListedAreSigned() async throws {
        let service = try harness.makeService()
        let amount = World.units(40, 6)
        harness.ethereum.setAllowance(0, for: World.usdtToken)
        let quote = try await service.quoteIncoming(option: World.option(World.usdt), ethAmount: amount)
        XCTAssertEqual(quote.approvals, [amount], "One approval, shown on the sheet")
        // Someone sets a small allowance before the PIN: approve(0) would now be needed first.
        harness.ethereum.setAllowance(5, for: World.usdtToken)
        let started = try await service.authorizedStartIncoming(quote)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        var transfer = try harness.stored(started.id)
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "approve(0) was not on the sheet: nothing signed")
        XCTAssertEqual(transfer.error, "code:allowanceChanged")
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .continueIncoming)
        // The owner's next sheet lists both, and that confirmation signs both.
        guard case let .quote(next) = try await service.preview(.continueIncoming, of: started.id) else {
            return XCTFail("Expected a quote")
        }
        XCTAssertEqual(next.approvals, [0, amount])
        _ = try await service.authorized(next)
        try await harness.waitUntil("approve(0)") { harness.ethereum.sent.count == 1 }
        let reset = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[0].raw))
        XCTAssertEqual(reset.data, try HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: 0))
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: false)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }

        // Shown [0, amount], but the allowance is already enough by the PIN: no approval at all, the deposit only.
        harness.ethereum.setAllowance(5, for: World.daiToken)
        let dai = try await service.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(10))
        XCTAssertEqual(dai.approvals, [0, World.units(10)])
        harness.ethereum.setAllowance(World.units(10), for: World.daiToken)
        let deposit = try await service.authorizedStartIncoming(dai)
        try await harness.waitUntil("the deposit") { harness.ethereum.sent.count == 2 }
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[1].raw))
        XCTAssertEqual(fields.to, HashiBridgeContract.bridge, "Straight to the deposit")
        try await harness.waitUntil("the sequence to end") { !service.isRunning(deposit.id) }
        transfer = try harness.stored(deposit.id)
        XCTAssertEqual(transfer.ethereumSends.map(\.intent), [.deposit])
    }

    /// P1#4: when the wallet cannot be read now, no Ethereum account is shown or offered (not the one saved
    /// earlier), no transfer can start, and the next look tries again.
    func testNoAddressIsOfferedWhenTheWalletCannotBeCheckedNow() async throws {
        let screen = try harness.makeService()
        var overview = await screen.overview()
        XCTAssertEqual(overview.ethereumAccount, World.ethereumAccount)
        harness.walletUnavailable = true
        overview = await screen.overview()
        XCTAssertNil(overview.ethereumAccount, "The same screen looks at the wallet again: not the address it found before")
        overview = try await harness.makeService().overview()
        XCTAssertNil(overview.ethereumAccount, "Not the cached address")
        XCTAssertTrue(overview.hasPhrase, "Not \"no phrase\": the wallet is only unavailable")
        XCTAssertFalse(overview.allowsNewTransfers)
        harness.walletUnavailable = false
        overview = try await harness.makeService().overview()
        XCTAssertEqual(overview.ethereumAccount, World.ethereumAccount)
        XCTAssertTrue(overview.allowsNewTransfers)
    }

    /// P1#11: a holding too small for six decimals reads "<0.000001", never "0"; VoiceOver says "less than".
    func testATinyAmountIsNeverShownAsZero() {
        let tiny = HashiBridgeUI.amount(1, decimals: 18, symbol: "ETH")
        XCTAssertEqual(tiny, AmountThreshold.written(step: "0.000001") + " ETH")
        XCTAssertFalse(AmountThreshold.spoken(tiny).contains("<"))
        XCTAssertEqual(HashiBridgeUI.amount(0, decimals: 18, symbol: "ETH"), "0 ETH")
        XCTAssertEqual(HashiBridgeUI.amount(World.units(1) / 1_000_000, decimals: 18, symbol: "ETH"), "0.000001 ETH")
        XCTAssertEqual(HashiBridgeUI.amount(1, decimals: 6, symbol: "USDT"), "0.000001 USDT")
        XCTAssertEqual(HashiBridgeUI.exactAmount(1, decimals: 18, symbol: "ETH"), "0.000000000000000001 ETH", "Confirm sheets keep every digit")
    }

    /// P1#3: the deposit sheets list each approval and the contract it is for, in full.
    func testTheSheetListsEachApprovalAndItsSpender() {
        XCTAssertTrue(HashiBridgeUI.approvalRows([], decimals: 6, symbol: "USDT").isEmpty)
        let rows = HashiBridgeUI.approvalRows([0, World.units(40, 6)], decimals: 6, symbol: "USDT")
        XCTAssertEqual(rows.map(\.0), [HashiBridgeL10n.tokenAllowance, HashiBridgeL10n.tokenAllowance, HashiBridgeL10n.allowanceFor])
        XCTAssertEqual(rows.map(\.1), [HashiBridgeL10n.resetAllowanceFirst, HashiBridgeL10n.allowUpTo("40 USDT"),
                                       HashiBridgeContract.bridge.checksummed])
    }


    /// Codex review c: a speed-up of a pending approval lists the allowance it signs again, in the token's own
    /// decimals, and the contract it is for.
    func testASpeedUpOfAnApprovalListsTheAllowance() async throws {
        // The first session's own loop sleeps for an hour: for the test it is dead after the restart.
        let service = try harness.makeService(pollInterval: 3600)
        let amount = World.units(40, 6)
        harness.ethereum.setAllowance(0, for: World.usdtToken)
        let started = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.usdt), ethAmount: amount))
        try await harness.waitUntil("the approval") { harness.ethereum.sent.count == 1 }
        // The app was killed while the approval waited; it has been pending for a long while.
        harness.restart()
        var old = try harness.stored(started.id)
        old.updatedAt = Date(timeIntervalSinceNow: -3600)
        _ = try harness.store().put(old)
        let relaunched = try harness.makeService()
        guard case let .quote(quote) = try await relaunched.preview(.speedUp, of: started.id) else { return XCTFail("Expected a quote") }
        XCTAssertEqual(quote.approvals, [amount])
        XCTAssertEqual(quote.tokenDecimals, 6)
        XCTAssertEqual(quote.attemptCount, 1)
        let rows = HashiBridgeUI.approvalRows(quote.approvals, decimals: quote.tokenDecimals ?? 0, symbol: "USDT")
        XCTAssertEqual(rows.map(\.1), [HashiBridgeL10n.allowUpTo("40 USDT"), HashiBridgeContract.bridge.checksummed])
        _ = try await relaunched.authorized(quote)
        XCTAssertEqual(harness.ethereum.sent.count, 2, "The approval signed again at a higher fee")
        let fields = try harness.ethereum.sent.map { try HashiBridgeRawTransaction.decode(try EthereumHex.data($0.raw)) }
        XCTAssertEqual(fields[1].nonce, fields[0].nonce)
        XCTAssertEqual(fields[1].data, fields[0].data, "The very allowance that was listed")
        harness.ethereum.setReceipt(harness.ethereum.sent[1].hash, succeeded: false)
        _ = try await relaunched.refresh(started.id)
    }

    /// Codex review c: every nonce up to the highest one a transaction of ours was mined at is consumed, so a
    /// lagging endpoint never leads to it again.
    func testANonceBelowAMinedOneIsNeverChosen() async throws {
        let service = try harness.makeService()
        let first = try await readyToClaim(service)
        harness.ethereum.pendingNonce = 8
        harness.ethereum.latestNonce = 8
        _ = try await service.authorizedClaim(first.id)
        let claim = try XCTUnwrap(try harness.stored(first.id).activeSend)
        XCTAssertEqual(claim.nonce, "8")
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.setReceipt(try XCTUnwrap(claim.hashes.first), succeeded: true, logs: [withdrawalLog()])
        harness.ethereum.confirmLatestNonce(9)
        let settled = try await service.refresh(first.id)
        XCTAssertEqual(settled.state, .done)
        // An endpoint that lags far behind still counts 7.
        anotherTransfer()
        let second = try await readyToClaim(service)
        harness.ethereum.pendingNonce = 7
        _ = try await service.authorizedClaim(second.id)
        XCTAssertEqual(try harness.stored(second.id).activeSend?.nonce, "9")
    }

    // MARK: Review e (2026-11-27)

    /// A claim that a node refused: kept and watched, its refusal noted.
    private func refusedClaim(_ service: HashiBridgeService) async throws -> HashiBridgeTransfer {
        let transfer = try await readyToClaim(service)
        harness.ethereum.sendRejection = "max fee per gas less than block base fee"
        await assertHashiThrows(.claimWouldRevert("max fee per gas less than block base fee")) {
            try await service.authorizedClaim(transfer.id)
        }
        let refused = try harness.stored(transfer.id)
        XCTAssertEqual(refused.state, .claimSubmitted)
        XCTAssertNotNil(refused.activeSend?.refusedAt)
        XCTAssertTrue(refused.hasRefusalNote)
        return refused
    }

    /// The transfer's refusal noted `seconds` ago (the time a refused send is watched is over).
    private func age(_ id: UUID, by seconds: TimeInterval = HashiBridgeContract.refusedReleaseSeconds + 20) throws {
        var aged = try harness.stored(id)
        aged.ethereumSends[aged.ethereumSends.count - 1].refusedAt = Date(timeIntervalSinceNow: -seconds)
        _ = try harness.store().put(aged)
    }

    /// Review e #1: a speed-up of a refused send that is refused too leaves the refusal standing with its first time
    /// and note, so the send can still be let go and its nonce freed; a speed-up a node takes clears both.
    func testASpeedUpOfARefusedSendKeepsOrClearsItsRefusal() async throws {
        let service = try harness.makeService()
        let refused = try await refusedClaim(service)
        let firstRefusal = try XCTUnwrap(refused.activeSend?.refusedAt)
        guard case let .quote(quote) = try await service.preview(.speedUp, of: refused.id) else { return XCTFail("Expected a quote") }
        _ = try await service.authorized(quote)
        var stored = try harness.stored(refused.id)
        XCTAssertEqual(stored.activeSend?.attempts.count, 2, "The refused speed-up is kept as an attempt of the same nonce")
        XCTAssertEqual(stored.activeSend?.refusedAt, firstRefusal, "Refused again: the refusal stands with its first time")
        XCTAssertEqual(stored.error, refused.error)
        XCTAssertEqual(HashiBridgeL10n.reason(of: stored), HashiBridgeL10n.refusedWatched)
        // So it can still be let go: its time up, offered again (a relaunch) and refused, its nonce free.
        try age(refused.id)
        harness.restart()
        stored = try await harness.makeService().refresh(refused.id)
        XCTAssertEqual(stored.state, .readyToClaim, "Let go: the nonce is free for the next step")
        XCTAssertTrue(stored.ethereumSends.isEmpty)
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Nothing was ever taken")

        // Another claim refused, then sped up, and the new bytes taken: an ordinary pending send, no refusal shown.
        harness.ethereum.sendRejection = nil
        anotherTransfer()
        harness.restart()
        let relaunched = try harness.makeService()
        let second = try await refusedClaim(relaunched)
        guard case let .quote(faster) = try await relaunched.preview(.speedUp, of: second.id) else { return XCTFail("Expected a quote") }
        harness.ethereum.sendRejection = nil
        _ = try await relaunched.authorized(faster)
        stored = try harness.stored(second.id)
        XCTAssertEqual(stored.activeSend?.attempts.count, 2)
        XCTAssertNil(stored.activeSend?.refusedAt)
        XCTAssertNil(stored.error, "Taken by a node: the refusal note goes")
        XCTAssertNil(HashiBridgeL10n.reason(of: stored))
        XCTAssertEqual(harness.ethereum.sent.count, 1, "Only the speed-up was taken")
    }

    /// Review e #2 and #5: a transfer the app signed but did not send (its fee rose) reads "not sent", and no other
    /// transfer of the account starts, before or after the PIN, until it can no longer go through, so the amount is
    /// never bridged twice. Once its era is over it ends as not included and the owner starts again; one a node
    /// sent anyway is an ordinary transfer from its block on.
    func testAfterAFeeRiseNothingStartsUntilTheUnsentTransferCanNoLongerGoThrough() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)
        harness.submitter.preparedFee = quote.soraFee + 1
        await assertHashiThrows(.costChanged) { try await service.authorizedStartOutgoing(quote) }
        harness.submitter.preparedFee = nil
        let withheld = try XCTUnwrap(service.transfers().first)
        XCTAssertTrue(withheld.isWithheld)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: withheld), .notSentWatched)
        XCTAssertEqual(HashiBridgeL10n.status(.notSentWatched), HashiBridgeL10n.notSentWatched)
        XCTAssertEqual(HashiBridgeL10n.reason(of: withheld), HashiBridgeL10n.costRoseNotSent + " " + HashiBridgeL10n.watchedUntilEraEnds)
        XCTAssertEqual(HashiBridgeProgressViewController.steps(for: withheld).first?.title, HashiBridgeL10n.notSentWatched,
                       "Not \"Sent on SORA\"")
        // Asked again at once (the screen re-quotes): refused before the PIN, and after it, signing nothing.
        anotherTransfer()
        await assertHashiThrows(.withheldTransferPending) { try await self.outgoingQuote(service) }
        await assertHashiThrows(.withheldTransferPending) { try await service.authorizedStartOutgoing(quote) }
        // Another amount and recipient just the same, also after a relaunch (from the disk), while its era lasts.
        harness.restart()
        let relaunched = try harness.makeService()
        await assertHashiThrows(.withheldTransferPending) {
            try await self.outgoingQuote(relaunched, amount: World.units(3), recipient: World.outsider)
        }
        harness.sora.finalized = 1053
        await assertHashiThrows(.withheldTransferPending) { try await relaunched.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 1, "Nothing more was signed")
        XCTAssertEqual(harness.submitter.submitted, 0)
        // Its era is over and it is in no block: not included, nothing spent, and the owner can start again.
        harness.sora.finalized = 1054
        let again = try await outgoingQuote(relaunched)
        let sent = try await relaunched.authorizedStartOutgoing(again)
        XCTAssertEqual(sent.state, .soraSubmitted)
        XCTAssertNil(sent.error)
        XCTAssertEqual(try harness.stored(withheld.id).state, .failed)
        XCTAssertEqual(try harness.stored(withheld.id).error, "notIncluded")
        XCTAssertEqual(harness.submitter.submitted, 1)

        // A node sends one anyway: from its block on it is an ordinary transfer, with no "cost went up" left, and it no
        // longer holds new transfers back.
        harness.sora.finalized = 1000
        anotherTransfer()
        harness.submitter.preparedFee = again.soraFee + 1
        await assertHashiThrows(.costChanged) { try await relaunched.authorizedStartOutgoing(again) }
        harness.submitter.preparedFee = nil
        let other = try XCTUnwrap(relaunched.transfers().first { $0.isWithheld })
        try includeOnSora(other)
        let included = try await relaunched.refresh(other.id)
        XCTAssertEqual(included.state, .soraIncluded)
        XCTAssertNil(included.error)
        XCTAssertFalse(included.isWithheld)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: included), .waitingSigners)
        anotherTransfer()
        _ = try await outgoingQuote(relaunched)
    }

    /// Review e #4: a transfer the dry run refuses after signing, or the node does not answer for, is tracked by its
    /// hash and era like one whose fee rose: shown as not sent, with why, holding new transfers back until it can
    /// no longer go through.
    func testASignedTransferTheDryRunRefusesIsTrackedUntilItsEraEnds() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)
        harness.submitter.dryRunRefusal = .dryRunFailed("BadOrigin")
        await assertHashiThrows(.dryRunFailed("BadOrigin")) { try await service.authorizedStartOutgoing(quote) }
        harness.submitter.dryRunRefusal = nil
        let refused = try XCTUnwrap(service.transfers().first)
        XCTAssertEqual(refused.soraTxHash, harness.submitter.hash)
        XCTAssertEqual(refused.soraEraStart, 990)
        XCTAssertEqual(refused.soraEraEnd, 1054)
        XCTAssertEqual(refused.error, "code:dryRunFailed:BadOrigin")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: refused), .notSentWatched)
        XCTAssertEqual(HashiBridgeL10n.reason(of: refused),
                       HashiBridgeL10n.message(for: HashiBridgeError.dryRunFailed("BadOrigin")) + " " + HashiBridgeL10n.watchedUntilEraEnds)
        anotherTransfer()
        await assertHashiThrows(.withheldTransferPending) { try await service.authorizedStartOutgoing(quote) }
        harness.sora.finalized = 1054
        let ended = try await service.refresh(refused.id)
        XCTAssertEqual(ended.state, .failed)

        // No usable answer to the dry run: the same.
        harness.sora.finalized = 1000
        harness.submitter.era = HashiBridgeEra(start: 1000, endExclusive: 1064)
        harness.submitter.dryRunUnanswered = true
        do {
            _ = try await service.authorizedStartOutgoing(quote)
            XCTFail("Expected a failure")
        } catch {}
        harness.submitter.dryRunUnanswered = false
        let unanswered = try XCTUnwrap(service.transfers().first { $0.isWithheld })
        XCTAssertEqual(unanswered.soraTxHash, harness.submitter.hash)
        XCTAssertEqual(unanswered.soraEraEnd, 1064)
        XCTAssertTrue(HashiBridgeL10n.reason(of: unanswered)?.hasSuffix(HashiBridgeL10n.watchedUntilEraEnds) == true)
        anotherTransfer()
        await assertHashiThrows(.withheldTransferPending) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.submitted, 0, "None of them was sent by the app")
    }

    /// Review e #3 and #9: while a refused send's bytes are offered again its refusal is off the disk (written ahead).
    /// An app killed right then finds an ordinary pending send, not let go by time; the next look that offers the
    /// bytes and sees them refused watches it as refused again, so it can still be let go.
    func testAKillWhileARefusedSendIsOfferedLeavesItWatchedAndItCanStillBeLetGo() async throws {
        let refused = try await refusedClaim(try harness.makeService())
        try age(refused.id)
        harness.restart()
        let looking = try harness.makeService()
        let store = try harness.store()
        let file = store.fileURL(account: World.soraAddress)
        var atKill: Data?
        var duringOffer: HashiBridgeTransfer?
        harness.ethereum.onSend = { _ in
            // The moment the bytes are out: what is on the disk if the app dies now.
            atKill = try? Data(contentsOf: file)
            duringOffer = (try? store.transfer(id: refused.id, account: World.soraAddress)) ?? nil
        }
        _ = try await looking.refresh(refused.id)
        harness.ethereum.onSend = nil
        let offered = try XCTUnwrap(duringOffer)
        XCTAssertNil(offered.activeSend?.refusedAt, "Written ahead: no refusal on the disk while the bytes are out")
        XCTAssertEqual(offered.state, .claimSubmitted)
        // The app died there: the disk is as it was at that moment.
        try XCTUnwrap(atKill).write(to: file)
        harness.restart()
        var after = try await harness.makeService().refresh(refused.id)
        XCTAssertEqual(after.state, .claimSubmitted, "Not let go by a look that found no refusal")
        XCTAssertNotNil(after.activeSend?.refusedAt, "Offered and refused again: watched as refused, its time starting now")
        XCTAssertTrue(after.hasRefusalNote)
        XCTAssertEqual(HashiBridgeL10n.reason(of: after), HashiBridgeL10n.refusedWatched)
        // Its time up, offered and refused again with its nonce free: let go.
        try age(refused.id)
        harness.restart()
        after = try await harness.makeService().refresh(refused.id)
        XCTAssertEqual(after.state, .readyToClaim)
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
    }

    /// Review e #3: a look whose screen closes while the bytes are out learns nothing, so the refusal goes back with its
    /// first time (it was taken as "maybe held", and the send could never be let go).
    func testALookCancelledWhileTheBytesAreOutPutsTheRefusalBack() async throws {
        let refused = try await refusedClaim(try harness.makeService())
        let firstRefusal = try XCTUnwrap(refused.activeSend?.refusedAt)
        harness.restart()
        let looking = try harness.makeService()
        harness.ethereum.sendFailsInTransit = true
        // The screen closes while the request is out: the look's task is cancelled.
        harness.ethereum.onSend = { _ in
            _ = withUnsafeCurrentTask { task in task?.cancel() }
        }
        let task = Task { try await looking.refresh(refused.id) }
        let after = try await task.value
        harness.ethereum.onSend = nil
        harness.ethereum.sendFailsInTransit = false
        XCTAssertEqual(after.activeSend?.refusedAt, firstRefusal, "Put back with its first time")
        XCTAssertTrue(after.hasRefusalNote)
        XCTAssertEqual(try harness.stored(refused.id).activeSend?.refusedAt, firstRefusal)
        // And it can still be let go later.
        try age(refused.id)
        harness.restart()
        let later = try await harness.makeService().refresh(refused.id)
        XCTAssertEqual(later.state, .readyToClaim)
    }

    /// Review e #6: watching a refused send saves its record (the refusal is written ahead of each offer and put back
    /// after it), but the pending transaction and its attempts stay the same, so a speed-up shown before still stands.
    func testASpeedUpShownBeforeALookAtTheSendStillStands() async throws {
        let refused = try await refusedClaim(try harness.makeService())
        harness.restart()
        let service = try harness.makeService()
        guard case let .quote(quote) = try await service.preview(.speedUp, of: refused.id) else { return XCTFail("Expected a quote") }
        let watched = try await service.refresh(refused.id)
        XCTAssertGreaterThan(watched.revision, quote.revision, "The look saved the record")
        XCTAssertNotNil(watched.activeSend?.refusedAt)
        harness.ethereum.sendRejection = nil
        let faster = try await service.authorized(quote)
        XCTAssertEqual(faster.activeSend?.attempts.count, 2, "Signed as shown, not asked again")
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(harness.ethereum.sent[0].raw))
        XCTAssertEqual(fields.nonce, 7)
        XCTAssertLessThanOrEqual(fields.maxFeePerGas, quote.maxFeePerGas)
        XCTAssertEqual(fields.gasLimit, quote.gasLimit)
    }

    /// Review e #8 and #9: an incoming step a node refused reads as refused and watched (not as a final refusal), and
    /// once a node takes the very bytes the note goes.
    func testAnIncomingRefusalIsShownAsWatchedAndClearedWhenANodeTakesIt() async throws {
        let service = try harness.makeService()
        harness.ethereum.setAllowance(0, for: World.daiToken)
        harness.ethereum.sendRejection = "max fee per gas less than block base fee"
        let started = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(10)))
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        var transfer = try harness.stored(started.id)
        XCTAssertEqual(transfer.state, .approveSubmitted)
        XCTAssertNotNil(transfer.activeSend?.refusedAt)
        XCTAssertEqual(transfer.error, "code:ethereumRefused:max fee per gas less than block base fee")
        XCTAssertEqual(HashiBridgeL10n.reason(of: transfer), HashiBridgeL10n.refusedWatched)
        // A node takes the very bytes when they are offered again (a relaunch, so they may go out at once).
        harness.ethereum.sendRejection = nil
        harness.restart()
        transfer = try await harness.makeService().refresh(started.id)
        XCTAssertEqual(transfer.state, .approveSubmitted)
        XCTAssertNotNil(transfer.activeSend)
        XCTAssertNil(transfer.activeSend?.refusedAt)
        XCTAssertNil(transfer.error)
        XCTAssertNil(HashiBridgeL10n.reason(of: transfer))
        XCTAssertEqual(harness.ethereum.sent.count, 1, "The identical approval bytes, nothing new")
    }

    /// Review e #9: when the pending count cannot be read a refused send is not let go; its refusal keeps its first time.
    func testARefusedSendIsNotLetGoWhenItsPendingNonceCannotBeRead() async throws {
        let refused = try await refusedClaim(try harness.makeService())
        try age(refused.id)
        let aged = try XCTUnwrap(try harness.stored(refused.id).activeSend?.refusedAt)
        harness.ethereum.pendingNonceFails = true
        harness.restart()
        var after = try await harness.makeService().refresh(refused.id)
        XCTAssertEqual(after.state, .claimSubmitted)
        XCTAssertEqual(after.activeSend?.refusedAt, aged)
        harness.ethereum.pendingNonceFails = false
        harness.restart()
        after = try await harness.makeService().refresh(refused.id)
        XCTAssertEqual(after.state, .readyToClaim)
    }

    /// Review e #7 and #9: while the screen looks at the wallet again nothing is shown or offered to copy, not the
    /// account and balance shown before; then the account as the wallet has it now.
    func testTheAccountCardOffersNothingUntilTheWalletIsLookedAtAgain() async throws {
        let reloading = HashiBridgeAccountDisplay.of(nil)
        XCTAssertFalse(reloading.canCopy)
        XCTAssertNil(reloading.balance)
        XCTAssertEqual(reloading.address, "—")
        let first = try harness.makeService()
        let shown = HashiBridgeAccountDisplay.of(await first.overview())
        XCTAssertEqual(shown.address, World.ethereumAccount.checksummed)
        XCTAssertTrue(shown.canCopy)
        XCTAssertFalse(shown.wraps)
        XCTAssertEqual(shown.balance, HashiBridgeUI.amount(World.units(1), decimals: 18, symbol: "ETH"))
        harness.walletUnavailable = true
        let locked = try harness.makeService()
        let unavailable = HashiBridgeAccountDisplay.of(await locked.overview())
        XCTAssertEqual(unavailable, reloading, "Not checked against the wallet now: nothing to copy")
        harness.walletUnavailable = false
        harness.hasPhrase = false
        let imported = try harness.makeService()
        let noPhrase = HashiBridgeAccountDisplay.of(await imported.overview())
        XCTAssertEqual(noPhrase.address, HashiBridgeL10n.noPhrase)
        XCTAssertFalse(noPhrase.canCopy)
        XCTAssertNil(noPhrase.balance)
    }

    // MARK: Review of 2026-11-27 (independent reviewers: FINDINGS.md)

    /// An Ethereum → SORA transfer of DAI whose allowance is already there: only the deposit is signed.
    private func startedDeposit(_ service: HashiBridgeService, amount: BigUInt) async throws -> HashiBridgeTransfer {
        harness.ethereum.setAllowance(amount, for: World.daiToken)
        let started = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: amount))
        try await harness.waitUntil("the deposit to be signed and saved") { try harness.stored(started.id).state == .depositSubmitted }
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        return try harness.stored(started.id)
    }

    /// A-c: a deposit signed and saved while the bridge was open, whose bytes never reached a node (the broadcast
    /// was lost and the app killed), is not sent on a later look while the bridge is paused, nor after the token's
    /// registration changed: it is held, with the reason, not failed. Its bytes go out once that has cleared.
    func testADepositSignedWhileOpenIsHeldWhilePausedAndSentWhenThatClears() async throws {
        let first = try harness.makeService(pollInterval: 3600)
        harness.ethereum.sendFailsInTransit = true
        let started = try await startedDeposit(first, amount: World.units(50))
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
        harness.ethereum.sendFailsInTransit = false

        harness.restart()
        let relaunched = try harness.makeService()
        harness.sora.signersReported = false
        var transfer = try await relaunched.refresh(started.id)
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Paused since it was signed: its bytes are not sent")
        XCTAssertEqual(transfer.state, .depositSubmitted, "Held, not failed")
        XCTAssertNotNil(transfer.activeSend)
        XCTAssertTrue(transfer.isHeld)
        XCTAssertEqual(transfer.error, "code:held:paused")
        XCTAssertEqual(HashiBridgeL10n.reason(of: transfer), HashiBridgeL10n.heldBack + " " + HashiBridgeL10n.paused)
        await assertHashiThrows(.paused) { try await relaunched.preview(.speedUp, of: started.id) }

        // Open again, but SORA no longer lists the token: still held, for that reason.
        harness.sora.signersReported = true
        harness.sora.assets = World.assets.filter { $0.assetId != World.dai }
        harness.restart()
        transfer = try await harness.makeService().refresh(started.id)
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
        XCTAssertEqual(transfer.error, "code:held:notRegistered")

        // Cleared: the identical bytes go out, and the note goes.
        harness.sora.assets = World.assets
        harness.restart()
        transfer = try await harness.makeService().refresh(started.id)
        XCTAssertEqual(harness.ethereum.sent.map(\.raw), [try XCTUnwrap(started.activeSend?.attempts.first?.raw)])
        XCTAssertNil(transfer.error)
        XCTAssertEqual(transfer.state, .depositSubmitted)
    }

    /// A-c, a refused send: a deposit every node refused is still let go while it is held (the bridge paused), once
    /// its time is up and no endpoint holds it, without its bytes being offered again. Held for ever, its nonce
    /// would stand in front of every later send of the account, claims included (they go on while paused).
    func testARefusedDepositIsLetGoWhileItIsHeld() async throws {
        let service = try harness.makeService(pollInterval: 3600)
        harness.ethereum.sendRejection = "insufficient funds for gas * price + value"
        let started = try await startedDeposit(service, amount: World.units(50))
        XCTAssertNotNil(started.activeSend?.refusedAt)
        harness.sora.signersReported = false
        harness.restart()
        var transfer = try await harness.makeService().refresh(started.id)
        XCTAssertEqual(transfer.state, .depositSubmitted, "Held, and not let go before its time")
        XCTAssertNotNil(transfer.activeSend)
        let offered = harness.ethereum.count(of: "eth_sendRawTransaction")
        try age(started.id)
        harness.restart()
        transfer = try await harness.makeService().refresh(started.id)
        XCTAssertEqual(harness.ethereum.count(of: "eth_sendRawTransaction"), offered, "Not offered again while paused")
        XCTAssertEqual(transfer.state, .failed, "Let go: nothing left the wallet")
        XCTAssertTrue(transfer.ethereumSends.isEmpty)
        XCTAssertTrue(transfer.hasRefusalNote, "The node's refusal is the reason shown: \(transfer.error ?? "none")")
        harness.ethereum.sendRejection = nil
    }

    /// Codex review of the fixes (A-c): the credit a signed deposit would get is read again for every token, not only
    /// TBCD. A precision SORA changed since the signature holds the deposit: it is not sent for another credit.
    func testADepositWhoseCreditChangedSinceItsSignatureIsHeld() async throws {
        let first = try harness.makeService(pollInterval: 3600)
        harness.ethereum.sendFailsInTransit = true
        let started = try await startedDeposit(first, amount: World.units(50))
        harness.ethereum.sendFailsInTransit = false
        harness.sora.assets = World.assets.map {
            $0.assetId == World.dai ? HashiBridgeRegisteredAsset(assetId: $0.assetId, kind: $0.kind, soraPrecision: 6,
                                                                 registryToken: $0.registryToken, registryDecimals: $0.registryDecimals) : $0
        }
        harness.restart()
        let transfer = try await harness.makeService().refresh(started.id)
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Not sent for another credit than the one confirmed")
        XCTAssertTrue(transfer.isHeld)
        XCTAssertEqual(transfer.state, .depositSubmitted)
    }

    /// A-b: a receipt with status 0 in a block Ethereum has not finalized ends nothing: one node's newest block
    /// can be dropped and the same deposit mined after all, and a retry signed meanwhile would deposit twice.
    func testARevertedDepositIsFinalOnlyInAFinalizedBlock() async throws {
        let service = try harness.makeService()
        let amount = World.units(50)
        let started = try await startedDeposit(service, amount: amount)
        let deposit = try XCTUnwrap(harness.ethereum.sent.first)
        harness.ethereum.finalizedHead = 23_999_990
        harness.ethereum.setReceipt(deposit.hash, succeeded: false, block: 24_000_000)
        var transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .depositSubmitted, "Reverted in a block that is not final: not failed, no retry offered")
        XCTAssertNotNil(transfer.activeSend)
        XCTAssertNil(transfer.activeSend?.outcome)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer, isRunning: false), .none)

        // The block is dropped and the very same deposit is mined after all.
        harness.ethereum.setReceipt(deposit.hash, succeeded: true, block: 24_000_003, logs: [try depositLog(amount: amount, token: World.daiToken)])
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .depositConfirmed)
        XCTAssertEqual(harness.ethereum.sent.count, 1, "One deposit, never a second")
    }

    func testARevertedDepositFailsOnceItsBlockIsFinal() async throws {
        let service = try harness.makeService()
        let started = try await startedDeposit(service, amount: World.units(50))
        let deposit = try XCTUnwrap(harness.ethereum.sent.first)
        harness.ethereum.finalizedHead = 23_999_999
        harness.ethereum.setReceipt(deposit.hash, succeeded: false, block: 24_000_000)
        var transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .depositSubmitted)
        harness.ethereum.finalizedHead = 24_000_000
        transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .failed)
        XCTAssertEqual(transfer.error, "depositReverted")
    }

    /// A-b: "replaced" needs the nonce used in Ethereum's finalized state, not only at one endpoint's head.
    func testAClaimIsReplacedOnlyOnceItsNonceIsUsedForGood() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        var claim = try await service.authorizedClaim(transfer.id)
        harness.ethereum.confirmLatestNonce(8)
        harness.ethereum.finalizedNonce = 7
        claim = try await service.refresh(transfer.id)
        harness.ethereum.head += 12
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .claimSubmitted, "Used at the head for 12 blocks, but not final: our own transaction can still come back")
        await assertHashiThrows(.nonceInUse) { try await service.authorizedClaim(transfer.id) }
        harness.ethereum.finalizedNonce = 8
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .readyToClaim)
        XCTAssertEqual(claim.error, "replaced")
    }

    /// I-D: a claim is finished only by its receipt in a finalized block. Finished transfers are never looked at
    /// again, so a receipt in a block that is later dropped must not take the claim away.
    func testAClaimIsFinishedOnlyByAReceiptInAFinalizedBlock() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        var claim = try await service.authorizedClaim(transfer.id)
        let hash = try XCTUnwrap(claim.activeSend?.attempts.first?.hash)
        harness.ethereum.finalizedHead = 23_999_990
        harness.ethereum.setReceipt(hash, succeeded: true, block: 24_000_000, logs: [withdrawalLog()])
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .claimSubmitted, "Mined, not final: still watched")
        XCTAssertEqual(claim.activeSend?.minedBlock, "24000000")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: claim), .waitingConfirmations)
        var old = claim
        old.updatedAt = Date(timeIntervalSinceNow: -3600)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: old, isRunning: false), .none, "In a block: no Speed up")
        await assertHashiThrows(.nonceInUse) { try await service.preview(.speedUp, of: transfer.id) }
        // The block is dropped: the claim is still there, pending, with its bytes.
        harness.ethereum.dropReceipt(hash)
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .claimSubmitted)
        XCTAssertNotNil(claim.activeSend)
        XCTAssertNil(claim.activeSend?.minedBlock)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: claim), .claiming)
        // Mined again, and this time finalized.
        harness.ethereum.setReceipt(hash, succeeded: true, block: 24_000_005, logs: [withdrawalLog()])
        harness.ethereum.finalizedHead = 24_000_005
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.usedNotFinal = [requestHash]
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .claimSubmitted)
        harness.ethereum.usedNotFinal = []
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .done)
    }

    /// Codex review of the fixes (A-b / I-D): a receipt is final only when its own block is the finalized chain's
    /// block at that height. A receipt from a block a reorganization replaced (a lagging backend still serves it)
    /// finishes nothing, however far the finalized block has moved past its height.
    func testAReceiptFromAReplacedBlockIsNotFinal() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        var claim = try await service.authorizedClaim(transfer.id)
        let hash = try XCTUnwrap(claim.activeSend?.attempts.first?.hash)
        harness.ethereum.finalizedHead = 24_000_010
        harness.ethereum.setReceipt(hash, succeeded: true, block: 24_000_000, logs: [withdrawalLog()])
        harness.ethereum.orphan(hash)
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .claimSubmitted, "Its block is not the finalized one at that height")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: claim), .waitingConfirmations)
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.setReceipt(hash, succeeded: true, block: 24_000_000, logs: [withdrawalLog()])
        claim = try await service.refresh(transfer.id)
        XCTAssertEqual(claim.state, .done)
    }

    /// Codex review of the fixes (I-I): what SORA says about a transfer (done, failed, included or not) is taken only
    /// from SORA mainnet. A node on another chain ends nothing.
    func testTheWatcherTakesNoStatusFromAnotherChain() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        harness.sora.set(.done, for: requestHash)
        harness.sora.onAnotherChain = true
        await assertHashiThrows(.contractMismatch) { try await service.refresh(transfer.id) }
        XCTAssertEqual(try harness.stored(transfer.id).state, .readyToClaim)
        harness.sora.onAnotherChain = false
        let unpaid = try await service.refresh(transfer.id)
        XCTAssertEqual(unpaid.state, .readyToClaim)
        harness.ethereum.usedHashes = [requestHash]
        let finished = try await service.refresh(transfer.id)
        XCTAssertEqual(finished.state, .done)
    }

    /// I-D: `used()` answered true at one node's newest block does not finish a withdrawal, and nothing is signed
    /// on it either; at the finalized block it does.
    func testAPayoutSeenOnlyAtTheNewestBlockDoesNotFinishTheWithdrawal() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.usedNotFinal = [requestHash]
        var next = try await service.refresh(transfer.id)
        XCTAssertEqual(next.state, .readyToClaim, "Paid in a block that is not final: the claim stays")
        XCTAssertFalse(next.alreadyReceived)
        await assertHashiThrows(.payoutNotFinal) { try await service.preview(.claim, of: transfer.id) }
        XCTAssertEqual(try harness.stored(transfer.id).state, .readyToClaim)
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "Nothing is signed for a payout that is already there")
        // The block was dropped and the payout with it: the claim can be made.
        harness.ethereum.usedHashes = []
        guard case .quote = try await service.preview(.claim, of: transfer.id) else { return XCTFail("Expected a quote") }
        // Paid for good.
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.usedNotFinal = []
        next = try await service.refresh(transfer.id)
        XCTAssertEqual(next.state, .done)
        XCTAssertTrue(next.alreadyReceived)
    }

    /// An Ethereum endpoint that answers as a test scripts it, by host.
    private final class ScriptedEndpoints: EthereumRPCTransport, @unchecked Sendable {
        enum Answer {
            case result(Any)
            case error(Int, String)
            case changed(Any, String, Any?)
            case silence
        }

        var answer: (_ host: String, _ method: String, _ params: [Any]) -> Answer = { _, _, _ in .silence }

        func post(_ url: URL, body: Data) async throws -> Data {
            let request = try JSONSerialization.jsonObject(with: body) as? [String: Any] ?? [:]
            let method = request["method"] as? String ?? ""
            var reply: [String: Any] = ["jsonrpc": "2.0", "id": request["id"] ?? 1]
            if method == "eth_chainId" {
                reply["result"] = "0x1"
            } else {
                switch answer(url.host ?? "", method, request["params"] as? [Any] ?? []) {
                case let .result(value): reply["result"] = value
                case let .error(code, message): reply["error"] = ["code": code, "message": message]
                case let .changed(value, key, change):
                    reply["result"] = value
                    reply[key] = change
                case .silence: throw URLError(.timedOut)
                }
            }
            return try JSONSerialization.data(withJSONObject: reply)
        }
    }

    private func scriptedClient(_ transport: ScriptedEndpoints) -> EthereumRPCClient {
        // Hosts "a", "b", "c": the names the tests' answers are keyed by.
        EthereumRPCClient(endpoints: ["a", "b", "c"].map { URL(string: "https://\($0)")! }, transport: transport)
    }

    func testReceiptSkipsMalformedAnswersAndKeepsExplicitNullPending() async throws {
        let query = EthereumHex.string(World.hash(0x32))
        let valid: [String: Any] = ["transactionHash": query, "status": "0x1", "blockNumber": "0x7",
                                    "blockHash": EthereumHex.string(World.hash(0x40)), "logs": []]
        let transport = ScriptedEndpoints()
        let client = scriptedClient(transport)
        let changes: [(String, Any?)] = [
            ("transactionHash", nil), ("transactionHash", EthereumHex.string(World.hash(0x33))),
            ("blockHash", nil), ("blockHash", "0x01"), ("blockNumber", nil),
            ("logs", nil), ("logs", "[]"), ("logs", [false]), ("status", "0x2"), ("status", "0x100000001")
        ]
        for (key, replacement) in changes {
            var broken = valid
            broken[key] = replacement
            broken["blockNumber"] = key == "blockNumber" ? nil : "0x9"
            transport.answer = { host, _, _ in .result(host == "a" ? broken : valid) }
            do {
                let receipt = try await client.receipt(query)
                XCTAssertEqual(receipt?.blockNumber, 7, key)
                XCTAssertEqual(receipt?.succeeded, true, key)
            } catch {
                XCTFail("Expected a usable receipt after invalid \(key), got \(error)")
            }
        }
        transport.answer = { host, _, _ in host == "a" ? .result(NSNull()) : .result(valid) }
        let pending = try await client.receipt(query)
        XCTAssertNil(pending)
        var reverted = valid
        reverted["status"] = "0x0"
        transport.answer = { _, _, _ in .result(reverted) }
        let failure = try await client.receipt(query)
        XCTAssertEqual(failure?.succeeded, false)
    }

    func testReceiptChecksEnvelopeBeforeTrustingResult() async throws {
        let query = EthereumHex.string(World.hash(0x32))
        let value: [String: Any] = ["transactionHash": query, "status": "0x1", "blockNumber": "0x7",
                                    "blockHash": EthereumHex.string(World.hash(0x40)), "logs": []]
        let transport = ScriptedEndpoints()
        let client = scriptedClient(transport)
        let changes: [(String, Any?)] = [
            ("id", nil), ("id", -1), ("id", "3"), ("jsonrpc", "1.0"), ("jsonrpc", nil), ("jsonrpc", 2),
            ("result", nil), ("error", ["code": 3, "message": "revert"]), ("error", NSNull())
        ]
        for (key, replacement) in changes {
            transport.answer = { host, _, _ in
                guard host == "a" else { return .result(value) }
                var other = value
                other["blockNumber"] = "0x8"
                return .changed(other, key, replacement)
            }
            let receipt = try await client.receipt(query)
            XCTAssertEqual(receipt?.blockNumber, 7, key)
        }
    }

    func testIncomingRequiresCurrentMappingAndFinalDeposit() async throws {
        let service = try harness.makeService()
        let amount = World.units(1) / 4
        let started = try await service.authorizedStartIncoming(
            try await service.quoteIncoming(option: World.option(World.eth), ethAmount: amount))
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        let deposit = try XCTUnwrap(harness.ethereum.sent.first)
        let tx = try EthereumHex.data(deposit.hash, length: 32)
        let logs = [try depositLog(amount: amount, token: .zero)]
        harness.ethereum.setReceipt(deposit.hash, succeeded: true, logs: logs)
        var next = try await service.refresh(started.id)
        XCTAssertEqual(next.state, .depositConfirmed)
        let first = World.hash(0xE1)
        let second = World.hash(0xE2)
        harness.sora.setIncoming(first, for: tx)
        harness.sora.set(.pending, for: first)
        next = try await service.refresh(started.id)
        XCTAssertEqual(next.requestHash, EthereumHex.string(first))
        harness.sora.set(.done, for: first)
        harness.sora.setIncoming(nil, for: tx)
        next = try await service.refresh(started.id)
        XCTAssertNil(next.requestHash)
        XCTAssertEqual(next.state, .depositConfirmed)
        harness.sora.setIncoming(World.hash(0), for: tx)
        harness.sora.set(.done, for: World.hash(0))
        next = try await service.refresh(started.id)
        XCTAssertNil(next.requestHash)
        XCTAssertEqual(next.state, .depositConfirmed)
        harness.sora.setIncoming(second, for: tx)
        harness.sora.set(.done, for: second)
        harness.ethereum.finalizedHead = 23_999_999
        next = try await service.refresh(started.id)
        XCTAssertNotEqual(next.state, .done)
        harness.ethereum.finalizedHead = 24_000_000
        harness.ethereum.orphan(deposit.hash)
        next = try await service.refresh(started.id)
        XCTAssertNotEqual(next.state, .done)
        harness.ethereum.setReceipt(deposit.hash, succeeded: true, logs: [])
        next = try await service.refresh(started.id)
        XCTAssertNotEqual(next.state, .done)
        harness.ethereum.setReceipt(deposit.hash, succeeded: true, logs: logs)
        next = try await service.refresh(started.id)
        XCTAssertEqual(next.requestHash, EthereumHex.string(second))
        XCTAssertEqual(next.state, .done)
    }

    func testDoneWhileAwaitingApprovalAlsoRequiresFinalizedPayout() async throws {
        let service = try harness.makeService()
        let started = try await service.authorizedStartOutgoing(try await outgoingQuote(service))
        try includeOnSora(started)
        let included = try await service.refresh(started.id)
        harness.sora.set(.done, for: requestHash)
        let waiting = try await service.refresh(started.id)
        XCTAssertEqual(waiting.state, included.state)
        harness.ethereum.usedHashes = [requestHash]
        let received = try await service.refresh(started.id)
        XCTAssertEqual(received.state, .done)
    }

    /// I-E and I-L: a broadcast is "refused" only when every endpoint that could be reached refused the bytes
    /// themselves. A rate limit sent as a JSON-RPC error, or an endpoint that did not answer, settles nothing; an
    /// endpoint that takes or already holds the bytes settles it the other way; and "unknown transaction type"
    /// is a refusal, not "already known".
    func testABroadcastIsRefusedOnlyWhenEveryEndpointRefusesTheBytes() async throws {
        let raw = Data([0x02, 0xC0])
        let signed = EthereumSignedTransaction(raw: raw, hash: try raw.keccak256(),
                                               signature: EthereumSignature(rValue: Data(), sValue: Data(), yParity: 0))
        let local = EthereumHex.string(signed.hash)
        func broadcast(_ answers: [String: ScriptedEndpoints.Answer]) async -> Result<String, EthereumRPCError> {
            let transport = ScriptedEndpoints()
            transport.answer = { host, _, _ in answers[host] ?? .silence }
            do {
                return .success(try await scriptedClient(transport).sendRawTransaction(signed))
            } catch {
                return .failure((error as? EthereumRPCError) ?? .invalidResponse)
            }
        }
        let refusal = ScriptedEndpoints.Answer.error(-32000, "insufficient funds for gas * price + value")
        var outcome = await broadcast(["a": refusal, "b": .error(-32005, "rate limit exceeded"), "c": refusal])
        XCTAssertEqual(outcome, .failure(.unavailable), "One provider's rate limit is no refusal")
        outcome = await broadcast(["a": refusal, "b": .error(-32000, "Too Many Requests"), "c": refusal])
        XCTAssertEqual(outcome, .failure(.unavailable), "Whatever code it comes with")
        outcome = await broadcast(["a": refusal, "b": .silence, "c": refusal])
        XCTAssertEqual(outcome, .failure(.unavailable), "No answer from one of them: it may hold the bytes")
        outcome = await broadcast(["a": refusal, "b": refusal, "c": refusal])
        XCTAssertEqual(outcome, .failure(.rejected(code: -32000, message: "insufficient funds for gas * price + value")))
        outcome = await broadcast(["a": refusal, "b": .result(local), "c": refusal])
        XCTAssertEqual(outcome, .success(local), "Taken by the second endpoint after the first refused")
        outcome = await broadcast(["a": refusal, "b": .error(-32000, "already known"), "c": refusal])
        XCTAssertEqual(outcome, .success(local))
        outcome = await broadcast(["a": .error(-32000, "known transaction: " + local), "b": refusal, "c": refusal])
        XCTAssertEqual(outcome, .success(local))
        let unknownType = ScriptedEndpoints.Answer.error(-32000, "unknown transaction type")
        outcome = await broadcast(["a": unknownType, "b": unknownType, "c": unknownType])
        XCTAssertEqual(outcome, .failure(.rejected(code: -32000, message: "unknown transaction type")),
                       "\"unknown transaction\" is not \"known transaction\"")
        outcome = await broadcast(["a": refusal, "b": .error(-32000, "nonce too low"), "c": refusal])
        XCTAssertEqual(outcome, .failure(.rejected(code: -32000, message: "nonce too low")), "The nonce being taken is said first")

        XCTAssertTrue(EthereumRPCClient.isAlreadyKnown("AlreadyKnown"))
        XCTAssertTrue(EthereumRPCClient.isAlreadyKnown("Transaction already imported."))
        XCTAssertFalse(EthereumRPCClient.isAlreadyKnown("unknown transaction type"))
        XCTAssertFalse(EthereumRPCClient.isAlreadyKnown("transaction type not supported"))
        XCTAssertTrue(EthereumRPCClient.isNoAnswer(code: 429, message: ""))
        XCTAssertFalse(EthereumRPCClient.isNoAnswer(code: -32000, message: "replacement transaction underpriced"))
    }

    /// I-E: a refused send is let go only on the word of at least two endpoints that none of them knows the
    /// transaction or counts one pending at its nonce; one that disagrees keeps it, one that is silent proves nothing.
    func testNoNodeHoldsASendOnlyWhenEveryAnsweringEndpointSaysSo() async {
        let signer = World.ethereumAccount
        func heldNowhere(_ answers: [String: (known: Bool, pending: Int)?], every: Bool = false) async -> Bool {
            let transport = ScriptedEndpoints()
            transport.answer = { host, method, _ in
                guard let state = answers[host] ?? nil else { return .silence }
                switch method {
                case "eth_getTransactionByHash":
                    if state.known { return .result(["hash": "0x01"]) }
                    return .result(NSNull())
                case "eth_getTransactionCount": return .result(EthereumHex.quantity(BigUInt(state.pending)))
                default: return .silence
                }
            }
            return await scriptedClient(transport).isHeldNowhere(hashes: ["0x01"], signer: signer, nonce: 7, everyEndpoint: every)
        }
        let free: (known: Bool, pending: Int)? = (false, 7)
        var held = await heldNowhere(["a": free, "b": free, "c": free])
        XCTAssertTrue(held)
        held = await heldNowhere(["a": free, "b": nil, "c": free])
        XCTAssertTrue(held, "Two endpoints agree; the third did not answer")
        held = await heldNowhere(["a": free, "b": nil, "c": nil])
        XCTAssertFalse(held, "One provider's word is not enough")
        held = await heldNowhere(["a": free, "b": (true, 7), "c": free])
        XCTAssertFalse(held, "One endpoint knows the transaction")
        held = await heldNowhere(["a": free, "b": free, "c": (false, 8)])
        XCTAssertFalse(held, "One endpoint counts a pending transaction at the nonce")
        // Where the bytes are not offered again (a held send), every endpoint must answer: a silent one may hold it.
        held = await heldNowhere(["a": free, "b": nil, "c": free], every: true)
        XCTAssertFalse(held)
        held = await heldNowhere(["a": free, "b": free, "c": free], every: true)
        XCTAssertTrue(held)
    }

    /// Codex review of the fixes (A-b): "replaced" needs no endpoint to serve a receipt of ours, on the word of two at
    /// least; one that lags or prunes answers "no receipt" for our own mined transaction.
    func testNoReceiptOfOursAnywhereNeedsTwoEndpoints() async {
        func minedNowhere(_ answers: [String: Bool?]) async -> Bool {
            let transport = ScriptedEndpoints()
            transport.answer = { host, method, _ in
                guard method == "eth_getTransactionReceipt", let has = answers[host] ?? nil else { return .silence }
                return has ? .result(["status": "0x1"]) : .result(NSNull())
            }
            return await scriptedClient(transport).isMinedNowhere(hashes: ["0x01"])
        }
        var nowhere = await minedNowhere(["a": false, "b": false, "c": false])
        XCTAssertTrue(nowhere)
        nowhere = await minedNowhere(["a": false, "b": true, "c": false])
        XCTAssertFalse(nowhere, "Another endpoint serves the receipt")
        nowhere = await minedNowhere(["a": false, "b": nil, "c": nil])
        XCTAssertFalse(nowhere, "One endpoint's word is not enough")
        nowhere = await minedNowhere(["a": false, "b": nil, "c": false])
        XCTAssertTrue(nowhere)
    }

    /// Codex review of the fixes (I-D): an endpoint that answers the finalized block with null is passed over.
    func testTheFinalizedBlockComesFromTheNextEndpointWhenOneServesNone() async throws {
        let transport = ScriptedEndpoints()
        transport.answer = { host, method, _ in
            guard method == "eth_getBlockByNumber" else { return .silence }
            return host == "a" ? .result(NSNull()) : .result(["number": "0x10", "hash": "0x" + String(repeating: "ab", count: 32)])
        }
        let number = try await scriptedClient(transport).finalizedBlockNumber()
        XCTAssertEqual(number, 16)
    }

    /// I-C: the withdrawal's record, with its hash and era, is on disk before any node sees the signed bytes
    /// (their fee query, their dry run). If the app is killed or the node never answers, the record is there,
    /// watched, and no second transfer starts: the amount cannot be bridged twice at the next nonce.
    func testTheWithdrawalIsSavedBeforeAnyNodeSeesItsSignedBytes() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)
        var onDiskWhenTheNodeSaw: HashiBridgeTransfer?
        harness.submitter.onNodeSees = { [harness] in
            onDiskWhenTheNodeSaw = (try? harness?.store().transfers(account: World.soraAddress))?.first
        }
        // The node never answers the fee query or the dry run.
        harness.submitter.dryRunUnanswered = true
        do {
            _ = try await service.authorizedStartOutgoing(quote)
            XCTFail("Expected the start to fail")
        } catch {}
        let before = try XCTUnwrap(onDiskWhenTheNodeSaw, "Saved before the node saw the bytes")
        XCTAssertEqual(before.soraTxHash, harness.submitter.hash)
        XCTAssertEqual(before.soraEraStart, 990)
        XCTAssertEqual(before.soraEraEnd, 1054)
        XCTAssertTrue(before.isWithheld, "As it would be found after a kill: signed, not sent, watched")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: before), .notSentWatched)
        XCTAssertEqual(harness.submitter.submitted, 0)

        // A second try while the first could still enter a block signs nothing.
        harness.submitter.dryRunUnanswered = false
        harness.submitter.hash = "0x" + String(repeating: "6c", count: 32)
        await assertHashiThrows(.withheldTransferPending) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 1)

        // A transfer that could not be found again (no era) never reaches the node.
        let other = HashiBridgeTestHarness()
        let lone = try other.makeService()
        other.submitter.era = nil
        var seen = false
        other.submitter.onNodeSees = { seen = true }
        await assertHashiThrows(.statusUnavailable) { try await lone.authorizedStartOutgoing(try await self.outgoingQuote(lone)) }
        XCTAssertFalse(seen, "Nothing is shown to the node")
        XCTAssertTrue(lone.transfers().isEmpty)
    }

    /// Codex review of the fixes (I-C / I-9): after the fee and the dry run the record stays withheld until the node
    /// answers the submission. A kill while the transfer is handed over leaves it blocking a second one.
    func testTheWithdrawalStaysWithheldUntilTheNodeAnswersItsSubmission() async throws {
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service)
        var atSubmission: HashiBridgeTransfer?
        harness.submitter.onSubmit = { [harness] in
            atSubmission = (try? harness?.store().transfers(account: World.soraAddress))?.first
        }
        let sent = try await service.authorizedStartOutgoing(quote)
        XCTAssertTrue(try XCTUnwrap(atSubmission).isWithheld, "On disk as withheld while it is handed over")
        XCTAssertTrue(sent.soraAccepted)
        XCTAssertFalse(sent.isWithheld)
        XCTAssertNil(sent.error)
    }

    /// The phrase's own key signs a transaction of the test's making.
    private func signedByTheWallet(_ transaction: EthereumEIP1559Transaction, phrase: String = World.phrase) throws -> EthereumSignedTransaction {
        try EthereumKeyDerivation.withKey(mnemonic: phrase) { key in
            try EthereumTransactionSigner.sign(transaction, privateKey: key.privateKey, expectedSigner: key.address)
        }
    }

    func testValReplacementChecksTheSenderAfterTheThreeApprovalOffsets() async throws {
        // VAL withdrawals go to the VAL master contract, whose sender is the last static word.
        harness.sora.balances[World.val] = World.units(1000)
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service, asset: World.val)
        let pending = try await service.authorizedClaim(transfer.id)
        let original = try XCTUnwrap(pending.activeSend?.attempts.first)
        guard case .quote = try await service.preview(.speedUp, of: transfer.id) else { return XCTFail("Valid VAL claim") }
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(original.raw))
        var data = fields.data
        data.replaceSubrange(4 + 7 * 32 + 12 ..< 4 + 8 * 32, with: World.outsider.data)
        let tx = EthereumEIP1559Transaction(chainId: fields.chainId, nonce: fields.nonce, maxPriorityFeePerGas: fields.maxPriorityFeePerGas,
                                           maxFeePerGas: fields.maxFeePerGas, gasLimit: fields.gasLimit, to: fields.to, value: fields.value, data: data)
        let signed = try signedByTheWallet(tx)
        var changed = try harness.stored(transfer.id)
        changed.ethereumSends[changed.ethereumSends.count - 1].attempts = [.init(
            hash: EthereumHex.string(signed.hash), raw: EthereumHex.string(signed.raw), maxFeePerGas: original.maxFeePerGas,
            maxPriorityFeePerGas: original.maxPriorityFeePerGas, gasLimit: original.gasLimit)]
        _ = try harness.store().put(changed)
        await assertHashiThrows(.approvedRequestMismatch("saved transaction")) { try await service.preview(.speedUp, of: transfer.id) }
    }

    func testRestartValidatesEverySavedAttemptBeforeRetryReplacementOrReceipt() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        let pending = try await service.authorizedClaim(transfer.id)
        let original = try XCTUnwrap(pending.activeSend?.attempts.first)
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(original.raw))
        let tx = EthereumEIP1559Transaction(chainId: fields.chainId, nonce: fields.nonce, maxPriorityFeePerGas: fields.maxPriorityFeePerGas,
                                           maxFeePerGas: fields.maxFeePerGas, gasLimit: fields.gasLimit, to: fields.to, value: fields.value, data: fields.data)
        let other = try signedByTheWallet(tx, phrase: "legal winner thank year wave sausage worth useful legal winner thank yellow")
        typealias Attempt = HashiBridgeEthereumSend.Attempt
        func attempt(_ hash: String, _ raw: String, fee: String? = nil) -> Attempt {
            Attempt(hash: hash, raw: raw, maxFeePerGas: fee ?? original.maxFeePerGas,
                    maxPriorityFeePerGas: original.maxPriorityFeePerGas, gasLimit: original.gasLimit)
        }
        let foreign = attempt(EthereumHex.string(other.hash), EthereumHex.string(other.raw))
        let restarted = try harness.makeService()
        let mismatch = HashiBridgeError.approvedRequestMismatch("saved transaction")
        func save(_ attempts: [Attempt]) throws {
            var changed = try harness.stored(transfer.id)
            changed.ethereumSends[changed.ethereumSends.count - 1].attempts = attempts
            _ = try harness.store().put(changed)
        }
        for offset in [0, 35] {
            var data = fields.data
            data[offset] ^= 1
            let wrongCall = EthereumEIP1559Transaction(chainId: fields.chainId, nonce: fields.nonce, maxPriorityFeePerGas: fields.maxPriorityFeePerGas,
                                                       maxFeePerGas: fields.maxFeePerGas, gasLimit: fields.gasLimit, to: fields.to, value: fields.value, data: data)
            let altered = try signedByTheWallet(wrongCall)
            try save([attempt(EthereumHex.string(altered.hash), EthereumHex.string(altered.raw))])
            await assertHashiThrows(mismatch) { try await restarted.refresh(transfer.id) }
        }
        for invalid in [foreign, attempt(foreign.hash, original.raw), attempt(original.hash, original.raw, fee: "1")] {
            try save([invalid])
            await assertHashiThrows(mismatch) { try await restarted.refresh(transfer.id) }
            try save([invalid, original])
            await assertHashiThrows(mismatch) { try await restarted.preview(.speedUp, of: transfer.id) }
        }
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        try save([foreign, original])
        harness.ethereum.usedHashes = [requestHash]
        harness.ethereum.setReceipt(foreign.hash, succeeded: true, logs: [withdrawalLog()])
        await assertHashiThrows(mismatch) { try await restarted.refresh(transfer.id) }
        XCTAssertNotNil(try harness.stored(transfer.id).activeSend)
    }

    /// I-B: a speed-up signs the destination, value and call again from the saved raw transaction, while the sheet
    /// shows the transfer's record. The two must be one transaction: bytes that are not the saved attempt, were not
    /// signed by this wallet, or pay something else than the record says are refused before the PIN.
    func testASpeedUpSignsOnlyWhatTheTransfersRecordStandsFor() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        let pending = try await service.authorizedClaim(transfer.id)
        let original = try XCTUnwrap(pending.activeSend?.attempts.first)
        guard case .quote = try await service.preview(.speedUp, of: transfer.id) else { return XCTFail("The real one can be sped up") }

        func replaceAttempt(with signed: EthereumSignedTransaction, hash: String? = nil) throws {
            var changed = try harness.stored(transfer.id)
            let index = changed.ethereumSends.count - 1
            changed.ethereumSends[index].attempts = [.init(
                hash: hash ?? EthereumHex.string(signed.hash), raw: EthereumHex.string(signed.raw), maxFeePerGas: original.maxFeePerGas,
                maxPriorityFeePerGas: original.maxPriorityFeePerGas, gasLimit: original.gasLimit)]
            _ = try harness.store().put(changed)
        }
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(original.raw))
        func transaction(to: EthereumAddress, value: BigUInt, data: Data) -> EthereumEIP1559Transaction {
            EthereumEIP1559Transaction(chainId: 1, nonce: fields.nonce, maxPriorityFeePerGas: fields.maxPriorityFeePerGas,
                                       maxFeePerGas: fields.maxFeePerGas, gasLimit: fields.gasLimit, to: to, value: value, data: data)
        }
        let mismatch = HashiBridgeError.approvedRequestMismatch("saved transaction")

        // Really signed by this wallet at the same nonce, but it sends ETH to someone else.
        try replaceAttempt(with: try signedByTheWallet(transaction(to: World.outsider, value: World.units(1), data: Data())))
        await assertHashiThrows(mismatch) { try await service.preview(.speedUp, of: transfer.id) }
        // The claim's contract, but another recipient in the call.
        var otherCall = fields.data
        otherCall.replaceSubrange(otherCall.startIndex + 4 + 2 * 32 + 12 ..< otherCall.startIndex + 4 + 3 * 32, with: World.outsider.data)
        try replaceAttempt(with: try signedByTheWallet(transaction(to: fields.to, value: 0, data: otherCall)))
        await assertHashiThrows(mismatch) { try await service.preview(.speedUp, of: transfer.id) }
        // The right call, signed by another key.
        let stranger = "legal winner thank year wave sausage worth useful legal winner thank yellow"
        try replaceAttempt(with: try signedByTheWallet(transaction(to: fields.to, value: 0, data: fields.data), phrase: stranger))
        await assertHashiThrows(mismatch) { try await service.preview(.speedUp, of: transfer.id) }
        // Bytes that are not the attempt they are saved as.
        try replaceAttempt(with: try signedByTheWallet(transaction(to: fields.to, value: 0, data: fields.data)),
                           hash: EthereumHex.string(World.hash(0x77)))
        await assertHashiThrows(mismatch) { try await service.preview(.speedUp, of: transfer.id) }
        XCTAssertEqual(harness.ethereum.sent.count, 1, "Nothing but the claim itself was ever sent")

        // The very claim, signed by the wallet again: fine.
        try replaceAttempt(with: try signedByTheWallet(transaction(to: fields.to, value: 0, data: fields.data)))
        guard case .quote = try await service.preview(.speedUp, of: transfer.id) else { return XCTFail("Expected a quote") }
        XCTAssertEqual(try HashiBridgeRawTransaction.signer(of: try EthereumHex.data(original.raw)), World.ethereumAccount)
    }

    private static let tbcd = HashiBridgeContract.tbcdAssetId
    private static let tbcdToken = World.outsider

    private func listTbcd() {
        harness.sora.assets.append(.init(assetId: Self.tbcd, kind: .thischain, soraPrecision: 18, registryToken: nil, registryDecimals: nil))
        harness.sora.balances[Self.tbcd] = World.units(100)
        harness.sora.lockedLiquidity[Self.tbcd] = World.units(10_000)
        harness.ethereum.sidechainTokens[Self.tbcd] = Self.tbcdToken
    }

    /// A-h / I-J: TBCD's Ethereum amount goes through SORA's denominator. If that changed between the sheet and
    /// the PIN, the payout would not be the one confirmed: nothing is signed.
    func testATbcdPayoutThatChangedSinceTheSheetIsNotSigned() async throws {
        listTbcd()
        let service = try harness.makeService()
        let quote = try await outgoingQuote(service, asset: Self.tbcd, amount: World.units(5))
        XCTAssertEqual(quote.ethAmount, World.units(5) * BigUInt(10).power(38))
        harness.sora.denominatorValue = BigUInt(10).power(37)
        await assertHashiThrows(.costChanged) { try await service.authorizedStartOutgoing(quote) }
        XCTAssertEqual(harness.submitter.prepared, 0, "Nothing was signed")
        XCTAssertTrue(service.transfers().isEmpty)
    }

    /// I-J: when SORA approved another amount than a TBCD withdrawal expected (the denominator changed before the
    /// request was processed), that amount is the only one the contract will ever pay: the claim takes it, and
    /// the sheet shows it before the PIN. For every other token a different amount is still refused.
    func testATbcdClaimTakesTheAmountSoraApprovedAndTheSheetSaysSo() async throws {
        listTbcd()
        let service = try harness.makeService()
        let started = try await service.authorizedStartOutgoing(try await outgoingQuote(service, asset: Self.tbcd, amount: World.units(5)))
        try includeOnSora(started)
        _ = try await service.refresh(started.id)
        let approved = World.units(5) * BigUInt(10).power(37)
        try approve(started, amount: approved)
        let transfer = try await service.refresh(started.id)
        XCTAssertEqual(transfer.state, .readyToClaim)
        guard case let .quote(quote) = try await service.preview(.claim, of: transfer.id) else { return XCTFail("Expected a quote") }
        XCTAssertEqual(quote.approvedPayout, approved, "The sheet is given the amount that will be received")
        let claimed = try await service.authorized(quote)
        XCTAssertEqual(claimed.state, .claimSubmitted)
        let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(try XCTUnwrap(harness.ethereum.sent.first).raw))
        XCTAssertEqual(BigUInt(Data(fields.data.dropFirst(4 + 32).prefix(32))), approved, "The claim carries what SORA approved")

        // A claim priced for one approved amount is not signed for another.
        anotherTransfer()
        let second = try await service.authorizedStartOutgoing(try await outgoingQuote(service, asset: Self.tbcd, amount: World.units(5)))
        try includeOnSora(second)
        _ = try await service.refresh(second.id)
        try approve(second, amount: approved)
        _ = try await service.refresh(second.id)
        guard case let .quote(shown) = try await service.preview(.claim, of: second.id) else { return XCTFail("Expected a quote") }
        try approve(second, amount: approved * 2)
        await assertHashiThrows(.costChanged) { try await service.authorized(shown) }
        XCTAssertEqual(harness.ethereum.sent.count, 1)
    }

    /// I-K: SORA's registration of the token is read again before each approval, not only before the deposit. A
    /// registration that changed while the first approval was being mined stops the run there: no second
    /// approval is signed (no gas, no allowance left on a token that will not be deposited).
    func testTheRegistrationIsReadAgainBeforeEachApproval() async throws {
        let service = try harness.makeService()
        let amount = World.units(50)
        harness.ethereum.setAllowance(1, for: World.daiToken)
        let quote = try await service.quoteIncoming(option: World.option(World.dai), ethAmount: amount)
        XCTAssertEqual(quote.approvals, [0, amount])
        let started = try await service.authorizedStartIncoming(quote)
        try await harness.waitUntil("the reset to 0") { harness.ethereum.sent.count == 1 }
        // While it is being mined, SORA registers the asset to another token.
        harness.sora.assets = World.assets.map { asset in
            asset.assetId == World.dai ? HashiBridgeRegisteredAsset(assetId: asset.assetId, kind: asset.kind, soraPrecision: 18,
                                                                    registryToken: World.usdtToken, registryDecimals: 18) : asset
        }
        harness.ethereum.setAllowance(0, for: World.daiToken)
        harness.ethereum.setReceipt(harness.ethereum.sent[0].hash, succeeded: true)
        harness.ethereum.confirmLatestNonce(8)
        try await harness.waitUntil("the sequence to end") { !service.isRunning(started.id) }
        XCTAssertEqual(harness.ethereum.sent.count, 1, "The second approval was never signed")
        let stopped = try harness.stored(started.id)
        XCTAssertEqual(stopped.state, .approveSubmitted)
        XCTAssertEqual(stopped.error, "code:tokenNotAccepted")
    }

    /// I-M: a withdrawal the bridge froze (or marked broken) after it was ready offers no claim, prices none and
    /// signs none, also when the sheet was already open.
    func testAFrozenWithdrawalIsNotClaimed() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        guard case let .quote(shown) = try await service.preview(.claim, of: transfer.id) else { return XCTFail("Expected a quote") }
        harness.sora.set(.frozen, for: requestHash)
        // The sheet was open when the bridge froze it: the PIN signs nothing.
        await assertHashiThrows(.requestOnHold(broken: false)) { try await service.authorized(shown) }
        let frozen = try await service.refresh(transfer.id)
        XCTAssertEqual(frozen.state, .readyToClaim)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: frozen, isRunning: false), .none, "No Claim button")
        await assertHashiThrows(.requestOnHold(broken: false)) { try await service.preview(.claim, of: transfer.id) }
        XCTAssertEqual(HashiBridgeL10n.message(for: HashiBridgeError.requestOnHold(broken: false)), HashiBridgeL10n.pausedByBridge)
        harness.sora.set(.broken, errors: ["Other", "Other"], for: requestHash)
        _ = try await service.refresh(transfer.id)
        await assertHashiThrows(.requestOnHold(broken: true)) { try await service.preview(.claim, of: transfer.id) }
        XCTAssertTrue(harness.ethereum.sent.isEmpty)
        // Lifted: the claim is back.
        harness.sora.set(.approvalsReady, for: requestHash)
        let ready = try await service.refresh(transfer.id)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: ready, isRunning: false), .claim)
        _ = try await service.authorizedClaim(transfer.id)
        XCTAssertEqual(harness.ethereum.sent.count, 1)
        // Frozen again while the claim is pending: no Speed up is priced (Codex review of the fixes).
        harness.sora.set(.frozen, for: requestHash)
        await assertHashiThrows(.requestOnHold(broken: false)) { try await service.preview(.speedUp, of: transfer.id) }
        XCTAssertEqual(harness.ethereum.sent.count, 1)
    }

    /// I-H: a history file that was set aside as unreadable may hold a send of this Ethereum account that no node
    /// has seen yet. While that can be, no nonce is chosen for the account (nothing is signed); a file that names
    /// another account, or was set aside long ago, does not stand in the way.
    func testAHistoryFileSetAsideHoldsItsAccountsNoncesForAWhile() async throws {
        let service = try harness.makeService()
        let transfer = try await readyToClaim(service)
        let store = try harness.store()
        let account = World.ethereumAccount.checksummed
        func setAside(_ name: String, _ text: String) throws {
            try Data(text.utf8).write(to: harness.directory.appendingPathComponent(name))
        }
        let now = Int(Date().timeIntervalSince1970)
        try setAside("transfers-other.unreadable-\(now - 60).json", "{\"ethereumAccount\":\"" + World.outsider.checksummed + "\",")
        XCTAssertNoThrow(try store.transfers(ethereumAccount: account), "Another account's damaged file")
        let name = "transfers-mine.unreadable-\(now - 60).json"
        try setAside(name, "[{\"ethereumAccount\":\"" + account + "\",\"nonce\":\"7\"")
        XCTAssertThrowsError(try store.transfers(ethereumAccount: account)) { error in
            XCTAssertEqual(error as? HashiBridgeStore.StoreError, .unreadable(name))
        }
        await assertHashiThrows(.statusUnavailable) { try await service.authorizedClaim(transfer.id) }
        XCTAssertTrue(harness.ethereum.sent.isEmpty, "No nonce is chosen while a lost send of this account may be out")
        XCTAssertEqual(try harness.stored(transfer.id).state, .readyToClaim)
        // After the hold a send it held is known to the nodes or gone.
        let later = Date().addingTimeInterval(HashiBridgeStore.setAsideHold)
        XCTAssertEqual(try store.transfers(ethereumAccount: account, now: later).map(\.id), [transfer.id])
        XCTAssertEqual(HashiBridgeStore.setAsideTime(of: name), Date(timeIntervalSince1970: TimeInterval(now - 60)))
        XCTAssertNil(HashiBridgeStore.setAsideTime(of: "transfers-mine.json"))
    }

    /// A-q: Max for ETH leaves the gas the quote and the signing will ask for (the node's estimate, with room for
    /// one block's fee rise), not the web's fixed 26,093: the amount Max writes can be quoted and sent.
    func testMaxForEtherLeavesTheGasTheDepositWillNeed() async throws {
        let service = try harness.makeService()
        let option = World.option(World.eth)
        harness.ethereum.estimate = 100_000
        let maximum = try await service.maximumAmount(option: option, outgoing: false)
        let gas = HashiBridgeGasRule.gasLimit(estimate: 100_000)
        XCTAssertEqual(maximum, World.units(1) - gas * HashiBridgeService.withHeadroom(21 * World.gwei))
        let quote = try await service.quoteIncoming(option: option, ethAmount: maximum)
        XCTAssertEqual(quote.gasLimit, gas)
        // Also after the base fee rose by a block's most (12.5 %).
        harness.ethereum.baseFee = 10 * World.gwei * 1125 / 1000
        XCTAssertGreaterThanOrEqual(World.units(1), maximum + gas * (2 * harness.ethereum.baseFee + World.gwei))
        // No estimate to be had: the web's figure, as before.
        harness.ethereum.estimateRevert = "paused"
        let fallback = try await service.maximumAmount(option: option, outgoing: false)
        XCTAssertEqual(fallback, World.units(1) - HashiBridgeGasRule.gasLimit(estimate: HashiBridgeContract.FallbackGas.sendEthToSidechain)
                       * HashiBridgeService.withHeadroom(2 * harness.ethereum.baseFee + World.gwei))
    }

    /// I-A: a wallet imported with `///password` gets no Ethereum account and no bridge. Its Ethereum key would
    /// come from the words alone, so the password that protects its SORA key would not protect it, and every
    /// password wallet of the same words would share it.
    func testAPasswordWalletHasNoEthereumAccount() async throws {
        XCTAssertTrue(HashiBridgeEthereumKeys.hasPassword(derivationPath: "///secret"))
        XCTAssertTrue(HashiBridgeEthereumKeys.hasPassword(derivationPath: "//sora/1///secret"))
        XCTAssertFalse(HashiBridgeEthereumKeys.hasPassword(derivationPath: "//sora/1"))
        XCTAssertFalse(HashiBridgeEthereumKeys.hasPassword(derivationPath: ""))
        XCTAssertFalse(HashiBridgeEthereumKeys.hasPassword(derivationPath: nil))

        harness.derivationPath = "//sora///secret"
        // An address an earlier build kept for this wallet is not offered either.
        let key = HashiBridgeEthereumKeys.cacheKey(for: World.soraAddress)
        harness.settings.set(value: World.ethereumAccount.checksummed, for: key)
        let service = try harness.makeService()
        let overview = await service.overview()
        XCTAssertNil(overview.ethereumAccount)
        XCTAssertTrue(overview.passwordProtected)
        XCTAssertFalse(overview.allowsNewTransfers)
        XCTAssertNil(harness.settings.string(for: key), "The kept address is forgotten")
        let card = HashiBridgeAccountDisplay.of(overview)
        XCTAssertEqual(card.address, HashiBridgeL10n.passwordWallet, "The screen says why")
        XCTAssertFalse(card.canCopy)
        await assertHashiThrows(.passwordWallet) { try await self.outgoingQuote(service) }
        await assertHashiThrows(.passwordWallet) {
            try await service.quoteIncoming(option: World.option(World.dai), ethAmount: World.units(1))
        }
        XCTAssertEqual(HashiBridgeL10n.message(for: HashiBridgeError.passwordWallet), HashiBridgeL10n.passwordWallet)
        // The key itself is never derived for signing.
        let keys = HashiBridgeEthereumKeys(settings: InMemorySettingsManager(), phraseOverride: { _ in World.phrase },
                                           derivationPathOverride: { _ in "///secret" })
        let transaction = EthereumEIP1559Transaction(chainId: 1, nonce: 0, maxPriorityFeePerGas: 1, maxFeePerGas: 1, gasLimit: 21_000,
                                                     to: World.outsider, value: 1, data: Data())
        XCTAssertThrowsError(try keys.sign(transaction, account: World.account, expectedSigner: World.ethereumAccount)) { error in
            XCTAssertEqual(error as? HashiBridgeEthereumKeys.Failure, .passwordProtected)
        }

        // The same words without a password: the account MetaMask opens for them, as before, with what backs it up.
        harness.derivationPath = "//sora/1"
        let plainService = try harness.makeService()
        let plain = await plainService.overview()
        XCTAssertEqual(plain.ethereumAccount, World.ethereumAccount)
        XCTAssertEqual(HashiBridgeAccountDisplay.of(plain).backupNote, HashiBridgeL10n.phraseIsBackup)
    }

    /// I-G: an unfinished bridge transfer of the account blocks its removal: the key being removed is the one
    /// that finishes it. A finished one, or another account's, does not.
    func testAnUnfinishedBridgeTransferBlocksRemovingItsAccount() throws {
        let now = Date()
        func transfer(_ state: HashiBridgeState, account: String = World.soraAddress) -> HashiBridgeTransfer {
            HashiBridgeTransfer(id: UUID(), direction: .outgoing, soraAccount: account, assetId: World.pswap, symbol: "PSWAP",
                                assetKind: .thischain, amount: "1", ethAmount: "1", ethToken: World.pswapToken.checksummed,
                                recipient: World.outsider.checksummed, ethereumAccount: World.ethereumAccount.checksummed,
                                state: state, createdAt: now, updatedAt: now)
        }
        func validate(_ transfers: [HashiBridgeTransfer]) throws {
            try WalletPendingDeletionPolicy.validate(nexusTransactions: [], polkamarktTransactions: [], bridgeTransfers: transfers,
                                                     walletId: "wallet", soraAddress: World.soraAddress)
        }
        for state in HashiBridgeState.allCases where !state.isTerminal {
            XCTAssertThrowsError(try validate([transfer(state)]), "\(state)") { error in
                XCTAssertEqual(error as? WalletPendingDeletionPreflightError, .unfinishedBridgeTransfer)
            }
        }
        XCTAssertNoThrow(try validate([transfer(.done), transfer(.failed), transfer(.readyToClaim, account: "cnOther")]))
        // Codex review of the fixes: an Ethereum → SORA transfer waiting for its owner, with nothing signed on its way,
        // does not hold the account back (a delisted token would otherwise keep it for good).
        let waiting = HashiBridgeTransfer(id: UUID(), direction: .incoming, soraAccount: World.soraAddress, assetId: World.dai,
                                          symbol: "DAI", assetKind: .sidechain, amount: "1", ethAmount: "1",
                                          ethToken: World.daiToken.checksummed, recipient: World.soraAddress,
                                          ethereumAccount: World.ethereumAccount.checksummed, state: .approveSubmitted,
                                          createdAt: now, updatedAt: now)
        XCTAssertNoThrow(try validate([waiting]))
        // The history is read in full for it: a file that is no list, or a row that cannot be read, stops the removal.
        let store = try harness.store()
        let file = store.fileURL(account: World.soraAddress)
        try Data("{}".utf8).write(to: file)
        XCTAssertThrowsError(try store.everyTransfer(account: World.soraAddress))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "Not set aside")
        try Data("[{\"id\": 1}]".utf8).write(to: file)
        XCTAssertThrowsError(try store.everyTransfer(account: World.soraAddress))
        try Data("[]".utf8).write(to: file)
        XCTAssertEqual(try store.everyTransfer(account: World.soraAddress), [])
        XCTAssertEqual(WalletPendingDeletionPreflightError.unfinishedBridgeTransfer.errorDescription,
                       WalletUX.text("This account has a HASHI bridge transfer that isn't finished. Removing the account would remove the key that finishes it. Finish the transfer first, then try again. Nothing was removed."))
    }
}

/// The 32-byte account id of a SORA address, as the Bridge's deposit takes it.
enum SS58AddressFactoryForTests {
    static func accountId(_ address: String) throws -> Data {
        try SS58AddressFactory().accountId(fromAddress: address, type: 69)
    }
}
