// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SSFUtils
import XCTest
@testable import SoraPassport

final class HashiBridgeLogicTests: XCTestCase {
    private let recipient = try! EthereumAddress(string: "0x94b3c5Fc67b0c63beFCC74D7Afcd333baa697B2A")
    private let token = try! EthereumAddress(string: "0x6B175474E89094C44Da98b954EedeAC495271d0F")
    private let valToken = try! EthereumAddress(string: "0xe88f8313e61A97cEc1871EE37fBbe2a8bf3ed1E4")
    private let requestHash = Data(repeating: 0xAB, count: 32)

    private func request(currency: HashiBridgeApprovedRequest.Currency, amount: BigUInt = 1000,
                         to: EthereumAddress? = nil, network: BigUInt = 0, v: [UInt8] = [0, 1, 0]) -> HashiBridgeApprovedRequest {
        HashiBridgeApprovedRequest(currency: currency, amount: amount, to: to ?? recipient,
                                   from: try! EthereumAddress(string: "0x1ee82c15820c4a6b8ad9751b32d3b0c950d02d00"),
                                   txHash: requestHash, networkId: network,
                                   signatures: v.map { .init(rValue: Data(repeating: 1, count: 32), sValue: Data(repeating: 2, count: 32), vValue: $0) })
    }

    private func expectation(assetId: String, token: EthereumAddress? = nil, amount: BigUInt = 1000,
                             recipient: EthereumAddress? = nil) throws -> HashiBridgeClaimRule.Expectation {
        .init(requestHash: requestHash, assetId: try EthereumHex.data(assetId, length: 32), registeredToken: token,
              ethereumAmount: amount, recipient: recipient ?? self.recipient)
    }

    // MARK: Claim selection

    func testClaimSelection() throws {
        let dai = "0x0200060000000000000000000000000000000000000000000000000000000000"
        let sidechain = try HashiBridgeClaimRule.plan(for: request(currency: .tokenAddress(token)),
                                                      expecting: expectation(assetId: dai, token: token))
        XCTAssertEqual(sidechain.method, .receiveByEthereumAssetAddress)
        XCTAssertEqual(sidechain.contract, HashiBridgeContract.bridge)
        XCTAssertEqual(sidechain.fallbackGas, 181_000)

        let ether = try HashiBridgeClaimRule.plan(for: request(currency: .tokenAddress(.zero)),
                                                  expecting: expectation(assetId: "0x0200070000000000000000000000000000000000000000000000000000000000", token: .zero))
        XCTAssertEqual(ether.fallbackGas, 155_000)

        // VAL is chosen by its asset id: the VAL master, `from` last, used() on the master.
        let val = try HashiBridgeClaimRule.plan(for: request(currency: .tokenAddress(valToken)),
                                                expecting: expectation(assetId: HashiBridgeContract.valAssetId, token: valToken))
        XCTAssertEqual(val.method, .mintTokensByPeers)
        XCTAssertEqual(val.contract, HashiBridgeContract.valMaster)
        // `from` is the eighth (last) argument: a static word in the head, after the offsets of v, r and s.
        let fromWord = Data(val.calldata.dropFirst(4 + 7 * 32).prefix(32))
        XCTAssertEqual(fromWord, Data(repeating: 0, count: 12) + request(currency: .tokenAddress(valToken)).from.data)

        let pswap = try HashiBridgeClaimRule.plan(for: request(currency: .assetId(try EthereumHex.data(
            "0x0200050000000000000000000000000000000000000000000000000000000000", length: 32))),
                                                  expecting: expectation(assetId: "0x0200050000000000000000000000000000000000000000000000000000000000"))
        XCTAssertEqual(pswap.method, .receiveBySidechainAssetId)
        XCTAssertEqual(pswap.contract, HashiBridgeContract.bridge)
        for plan in [sidechain, ether, val, pswap] { XCTAssertNotEqual(plan.contract, HashiBridgeContract.legacyXorMaster) }
    }

    func testClaimIsBoundToTheSavedTransfer() throws {
        let dai = "0x0200060000000000000000000000000000000000000000000000000000000000"
        let good = request(currency: .tokenAddress(token))
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(for: good, expecting: .init(
            requestHash: Data(repeating: 1, count: 32), assetId: try EthereumHex.data(dai, length: 32), registeredToken: token,
            ethereumAmount: 1000, recipient: recipient)))
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(for: request(currency: .tokenAddress(token), network: 1),
                                                           expecting: expectation(assetId: dai, token: token)))
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(for: good, expecting: expectation(assetId: dai, token: valToken)))
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(for: good, expecting: expectation(assetId: dai, token: token, amount: 999))) { error in
            XCTAssertEqual(error as? HashiBridgeError, .amountMismatch(expected: "999", approved: "1000"))
        }
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(for: good, expecting: expectation(assetId: dai, token: token, recipient: valToken))) { error in
            XCTAssertEqual(error as? HashiBridgeError, .recipientMismatch)
        }
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(for: request(currency: .tokenAddress(token), to: .zero),
                                                           expecting: expectation(assetId: dai, token: token, recipient: .zero))) { error in
            XCTAssertEqual(error as? HashiBridgeError, .invalidRecipient)
        }
        // An AssetId for another asset, or VAL paid as an AssetId, is refused.
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(for: request(currency: .assetId(Data(repeating: 9, count: 32))),
                                                           expecting: expectation(assetId: dai)))
        XCTAssertThrowsError(try HashiBridgeClaimRule.plan(
            for: request(currency: .assetId(try EthereumHex.data(HashiBridgeContract.valAssetId, length: 32))),
            expecting: expectation(assetId: HashiBridgeContract.valAssetId)))
    }

    func testVValues() throws {
        func signatures(_ values: [Int]) -> JSON {
            let approvals = values.map { ["r": Array(repeating: 1, count: 32), "s": Array(repeating: 2, count: 32), "v": $0] as [String: Any] }
            let body: [String: Any] = ["Transfer": ["currency_id": ["AssetId": "0x" + String(repeating: "02", count: 32)],
                                                    "amount": "0x10", "to": recipient.lowercased, "from": recipient.lowercased,
                                                    "tx_hash": "0x" + String(repeating: "ab", count: 32),
                                                    "network_id": "0x" + String(repeating: "00", count: 32)]]
            return try! HashiBridgeFixture.json(["Ok": [[body, approvals]]])
        }
        let parsed = try HashiBridgeParser.approvedRequests(signatures([0, 1, 27, 28]))
        XCTAssertEqual(parsed.first?.signatures.map(\.contractV), [27, 28, 27, 28])
        for bad in [2, 26, 29, 255] {
            XCTAssertThrowsError(try HashiBridgeParser.approvedRequests(signatures([0, bad])), "v=\(bad)")
        }
    }

    // MARK: Amounts

    func testOutgoingExcessDigitsAreRejectedNotTruncated() throws {
        // USDT: 18 SORA digits, 6 on Ethereum.
        XCTAssertEqual(HashiBridgeAmountRule.outgoingDecimals(kind: .sidechain, soraPrecision: 18, ethDecimals: 6), 6)
        XCTAssertEqual(HashiBridgeAmountRule.outgoingDecimals(kind: .thischain, soraPrecision: 18, ethDecimals: 6), 18)
        XCTAssertNoThrow(try HashiBridgeAmountRule.validateOutgoing(BigUInt("1234560000000000000"), kind: .sidechain,
                                                                    soraPrecision: 18, ethDecimals: 6))
        XCTAssertThrowsError(try HashiBridgeAmountRule.validateOutgoing(BigUInt("1234560000000000001"), kind: .sidechain,
                                                                        soraPrecision: 18, ethDecimals: 6)) { error in
            XCTAssertEqual(error as? HashiBridgeError, .amountHasExcessDigits)
        }
        // Zero is never valid.
        XCTAssertThrowsError(try HashiBridgeAmountRule.validateOutgoing(0, kind: .thischain, soraPrecision: 18, ethDecimals: 18))
        // Typed input with too many digits is refused, never cut.
        XCTAssertEqual(HashiBridgeAmountRule.parse("1.234567", decimals: 6), BigUInt(1_234_567))
        XCTAssertNil(HashiBridgeAmountRule.parse("1.2345678", decimals: 6))
        XCTAssertEqual(HashiBridgeAmountRule.parse("0,5", decimals: 2), BigUInt(50))
        XCTAssertNil(HashiBridgeAmountRule.parse("1.2.3", decimals: 6))
        // Review 2026-11-27 (Fable I-7): a separator that could group thousands as well as mark the decimal point
        // is not guessed. Where "." is the decimal point, "1,234" is refused (it was read as 1.234); where ","
        // is, "1.234" is.
        XCTAssertNil(HashiBridgeAmountRule.parse("1,234", decimals: 6, decimalSeparator: "."))
        XCTAssertNil(HashiBridgeAmountRule.parse("12,345", decimals: 6, decimalSeparator: "."))
        XCTAssertTrue(HashiBridgeAmountRule.isAmbiguous("1,234", decimalSeparator: "."))
        XCTAssertEqual(HashiBridgeAmountRule.parse("1.234", decimals: 6, decimalSeparator: "."), BigUInt(1_234_000))
        XCTAssertNil(HashiBridgeAmountRule.parse("1.234", decimals: 6, decimalSeparator: ","))
        XCTAssertEqual(HashiBridgeAmountRule.parse("1,234", decimals: 6, decimalSeparator: ","), BigUInt(1_234_000))
        // Nothing to mistake: no thousands are grouped like these.
        XCTAssertEqual(HashiBridgeAmountRule.parse("1,5", decimals: 6, decimalSeparator: "."), BigUInt(1_500_000))
        XCTAssertEqual(HashiBridgeAmountRule.parse("0,125", decimals: 6, decimalSeparator: "."), BigUInt(125_000))
        XCTAssertEqual(HashiBridgeAmountRule.parse("1234,567", decimals: 6, decimalSeparator: "."), BigUInt(1_234_567_000))
        XCTAssertEqual(HashiBridgeAmountRule.parse("1,2345", decimals: 6, decimalSeparator: "."), BigUInt(1_234_500))
        // What Max writes reads back as the same amount in either notation.
        for separator in [".", ","] {
            let text = HashiBridgeAmountRule.fieldText(BigUInt(1_234_000), decimals: 6, maximumFractionDigits: 6, decimalSeparator: separator)
            XCTAssertEqual(text, "1" + separator + "234")
            XCTAssertEqual(HashiBridgeAmountRule.parse(text, decimals: 6, decimalSeparator: separator), BigUInt(1_234_000))
        }
        // Where the decimal separator is neither ("٫"), "." is the decimal point as before, and what Max writes reads back.
        XCTAssertEqual(HashiBridgeAmountRule.parse("1.234", decimals: 6, decimalSeparator: "٫"), BigUInt(1_234_000))
        let arabic = HashiBridgeAmountRule.fieldText(BigUInt(1_234_000), decimals: 6, maximumFractionDigits: 6, decimalSeparator: "٫")
        XCTAssertEqual(HashiBridgeAmountRule.parse(arabic, decimals: 6, decimalSeparator: "٫"), BigUInt(1_234_000))
        XCTAssertEqual(HashiBridgeL10n.message(for: HashiBridgeError.ambiguousAmount),
                       WalletUX.text("Type the amount with one decimal separator and no thousands separators."))
        XCTAssertNil(HashiBridgeAmountRule.parse("-1", decimals: 6))
        XCTAssertEqual(HashiBridgeAmountRule.format(BigUInt("2724999999999999994633471"), decimals: 18, maximumFractionDigits: 4), "2724999.9999")
    }

    /// The pallet converts precision for a SidechainOwned token too and drops
    /// the remainder without `NonZeroDust` (that check is for Sidechain only),
    /// so the wallet refuses those digits: SORA would debit them and Ethereum
    /// would never pay them.
    func testOwnedOutgoingRejectsDigitsBelowEthereumDecimals() throws {
        XCTAssertEqual(HashiBridgeAmountRule.outgoingDecimals(kind: .sidechainOwned, soraPrecision: 18, ethDecimals: 6), 6)
        XCTAssertThrowsError(try HashiBridgeAmountRule.validateOutgoing(1, kind: .sidechainOwned, soraPrecision: 18,
                                                                        ethDecimals: 6)) { error in
            XCTAssertEqual(error as? HashiBridgeError, .amountHasExcessDigits)
        }
        XCTAssertThrowsError(try HashiBridgeAmountRule.validateOutgoing(BigUInt("1234560000000000001"), kind: .sidechainOwned,
                                                                        soraPrecision: 18, ethDecimals: 6))
        let whole = BigUInt("1234560000000000000")
        XCTAssertNoThrow(try HashiBridgeAmountRule.validateOutgoing(whole, kind: .sidechainOwned, soraPrecision: 18, ethDecimals: 6))
        XCTAssertEqual(HashiBridgeAmountRule.ethereumAmount(soraAmount: whole, kind: .sidechainOwned, soraPrecision: 18,
                                                            ethDecimals: 6, factor: 1), BigUInt(1_234_560))
        // VAL (18 on both sides) keeps every digit; Thischain assets have no precision change.
        XCTAssertEqual(HashiBridgeAmountRule.outgoingDecimals(kind: .sidechainOwned, soraPrecision: 18, ethDecimals: 18), 18)
        XCTAssertNoThrow(try HashiBridgeAmountRule.validateOutgoing(1, kind: .sidechainOwned, soraPrecision: 18, ethDecimals: 18))
        XCTAssertNoThrow(try HashiBridgeAmountRule.validateOutgoing(1, kind: .thischain, soraPrecision: 18, ethDecimals: 6))
        // An Ethereum token with more decimals than SORA loses nothing.
        XCTAssertEqual(HashiBridgeAmountRule.outgoingDecimals(kind: .sidechainOwned, soraPrecision: 6, ethDecimals: 18), 6)
        XCTAssertNoThrow(try HashiBridgeAmountRule.validateOutgoing(1, kind: .sidechainOwned, soraPrecision: 6, ethDecimals: 18))
    }

    func testMaximumHonorsPrecisionAndChainBoundsInBothDirections() throws {
        typealias Rule = HashiBridgeAmountRule
        let maxSora = Rule.u128Max
        let maxEth = (BigUInt(1) << 256) - 1
        let high = Rule.maximumIncoming(balance: maxEth, kind: .sidechain, soraPrecision: 2, ethDecimals: 4, factor: 3)
        XCTAssertEqual(high, maxSora / 100 * 300)
        XCTAssertEqual(try Rule.expectedSoraAmount(ethAmount: high, kind: .sidechain, soraPrecision: 2,
                                                   ethDecimals: 4, factor: 3), maxSora / 100)
        XCTAssertThrowsError(try Rule.expectedSoraAmount(ethAmount: high + 300, kind: .sidechain, soraPrecision: 2,
                                                         ethDecimals: 4, factor: 3))
        XCTAssertEqual(Rule.maximumIncoming(balance: 299, kind: .sidechain, soraPrecision: 2, ethDecimals: 4, factor: 3), 0)
        XCTAssertEqual(Rule.maximumOutgoing(balance: 299, kind: .sidechainOwned, soraPrecision: 4, ethDecimals: 2, factor: 3), 200)
        XCTAssertEqual(Rule.maximumOutgoing(balance: maxEth, kind: .thischain, soraPrecision: 18, ethDecimals: 18,
                                             factor: maxSora), maxSora)
        XCTAssertEqual(Rule.maximumOutgoing(balance: 2, kind: .sidechain, soraPrecision: 0, ethDecimals: 77, factor: 1), 1)
        XCTAssertThrowsError(try Rule.expectedSoraAmount(ethAmount: maxEth + 1, kind: .thischain, soraPrecision: 18,
                                                         ethDecimals: 18, factor: maxEth + 1))
    }

    func testEthereumAmountsFollowThePallet() throws {
        let factor = BigUInt(10).power(38)
        // USDT out: SORA 18 → Ethereum 6.
        XCTAssertEqual(HashiBridgeAmountRule.ethereumAmount(soraAmount: BigUInt("1234560000000000000"), kind: .sidechain,
                                                            soraPrecision: 18, ethDecimals: 6, factor: 1), BigUInt(1_234_560))
        // TBCD out: × 10^38, no precision change for a Thischain asset.
        XCTAssertEqual(HashiBridgeAmountRule.ethereumAmount(soraAmount: 5, kind: .thischain, soraPrecision: 18, ethDecimals: 18,
                                                            factor: factor), 5 * factor)
        // In: ÷ factor with zero remainder, then precision for Sidechain only.
        XCTAssertEqual(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: 5 * factor, kind: .thischain, soraPrecision: 18,
                                                                    ethDecimals: 18, factor: factor), 5)
        XCTAssertThrowsError(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: 5 * factor + 1, kind: .thischain,
                                                                          soraPrecision: 18, ethDecimals: 18, factor: factor))
        XCTAssertEqual(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: 1_234_567, kind: .sidechain, soraPrecision: 18,
                                                                    ethDecimals: 6, factor: 1), BigUInt("1234567000000000000"))
        XCTAssertThrowsError(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: 1, kind: .sidechain, soraPrecision: 2,
                                                                          ethDecimals: 4, factor: 1))
        XCTAssertEqual(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: 100, kind: .sidechain, soraPrecision: 2,
                                                                    ethDecimals: 4, factor: 1), 1)
        XCTAssertThrowsError(try HashiBridgeAmountRule.expectedSoraAmount(ethAmount: 0, kind: .sidechainOwned, soraPrecision: 18,
                                                                          ethDecimals: 18, factor: 1))
    }

    func testApproveZeroFirst() {
        XCTAssertEqual(HashiBridgeApprovalRule.approvals(currentAllowance: 0, amount: 100), [100])
        XCTAssertEqual(HashiBridgeApprovalRule.approvals(currentAllowance: 100, amount: 100), [])
        XCTAssertEqual(HashiBridgeApprovalRule.approvals(currentAllowance: 500, amount: 100), [])
        XCTAssertEqual(HashiBridgeApprovalRule.approvals(currentAllowance: 30, amount: 100), [0, 100])
    }

    func testGasRules() {
        let gwei = HashiBridgeGasRule.gwei
        XCTAssertEqual(HashiBridgeGasRule.fees(baseFee: 10 * gwei, suggestedPriority: 5 * gwei),
                       .init(maxPriorityFeePerGas: 3 * gwei, maxFeePerGas: 23 * gwei))
        XCTAssertEqual(HashiBridgeGasRule.fees(baseFee: 10 * gwei, suggestedPriority: gwei),
                       .init(maxPriorityFeePerGas: gwei, maxFeePerGas: 21 * gwei))
        XCTAssertEqual(HashiBridgeGasRule.gasLimit(estimate: 100_000), 120_000)
        XCTAssertEqual(HashiBridgeGasRule.gasLimit(estimate: 26_093), 31_312)
        let previous = HashiBridgeGasRule.Fees(maxPriorityFeePerGas: 1000, maxFeePerGas: 8000)
        let bumped = HashiBridgeGasRule.speedUp(previous, current: .init(maxPriorityFeePerGas: 1, maxFeePerGas: 1))
        XCTAssertEqual(bumped, .init(maxPriorityFeePerGas: 1125, maxFeePerGas: 9000))
        XCTAssertGreaterThanOrEqual(bumped.maxPriorityFeePerGas * 1000, previous.maxPriorityFeePerGas * 1125)
    }

    // MARK: Availability (amendment A)

    private func inputs(spec: UInt32 = 142, recovery: [String: Data]? = nil, legacy: Data? = Data([1]), guardian: Data? = nil,
                        status: Data? = Data([0]), heights: [Int?] = [], report: HashiBridgeSignerReport? = nil,
                        now: Date = Date(), signed: [Bool] = [], pendingPeer: Bool = false) throws -> HashiBridgeAvailabilityInputs {
        let live: [String: Data] = try [
            "policy": EthereumHex.data("0x1f4e11427a9c0a61a4868af40c9e0bdf263bb44a9ee59886a537c52164f3cdbb"),
            "status": EthereumHex.data("0x010000001f4e11427a9c0a61a4868af40c9e0bdf263bb44a9ee59886a537c52164f3cdbb04d7030000000000000000000000"),
            "active-policy": EthereumHex.data("0x1f4e11427a9c0a61a4868af40c9e0bdf263bb44a9ee59886a537c52164f3cdbb"),
            "branch-anchor": EthereumHex.data("0x15f8dc66c3be19d8de14acfe2558209a9140bc94c64aaf00b36507020f6aae75"),
            "terminal-audit": EthereumHex.data("0x1f4e11427a9c0a61a4868af40c9e0bdf263bb44a9ee59886a537c52164f3cdbb76a489b033fd34c72c9ff7970565d0243bd6f1cf2c2c3550ca26a2a5e35835d9d7030000"),
            "incoming-audit-pending": EthereumHex.data("0x00000000")
        ]
        return HashiBridgeAvailabilityInputs(specVersion: spec, recovery: recovery ?? live, legacyHalt: legacy, guardianHalt: guardian,
                                             bridgeStatus: status, finalizedBlock: 28_499_137, queuedSubmissionHeights: heights,
                                             peers: 3, pendingPeer: pendingPeer, report: report, now: now,
                                             signerActivity: signed.map { HashiBridgeSignerActivity(nonceBefore: 7, nonceNow: $0 ? 8 : 7) })
    }

    private func report(active: Int = 3, peers: Int = 3, required: Int = 3, age: TimeInterval = 60, now: Date) -> HashiBridgeSignerReport {
        let formatter = ISO8601DateFormatter()
        return HashiBridgeSignerReport(reportedAt: formatter.string(from: now.addingTimeInterval(-age)), activeSigners: active,
                                       registeredPeers: peers, requiredSignatures: required)
    }

    /// Mainnet on 2026-12-24: no report was ever published, and the three signers handle every transfer.
    func testSignersSeenOnChainOpenTheBridgeWithoutAReport() throws {
        let now = Date()
        XCTAssertTrue(HashiBridgeAvailabilityRule.evaluate(try inputs(signed: [true, true, true])).allowsNewTransfers)
        XCTAssertTrue(HashiBridgeAvailabilityRule.evaluate(try inputs(report: report(age: 7200, now: now), now: now,
                                                                      signed: [true, true, true])).allowsNewTransfers)
        // Three of three must approve: one quiet signer, one unread, or a peer change under way keeps it closed.
        for closed in [try inputs(signed: [true, true, false]), try inputs(signed: [true, true]), try inputs(signed: []),
                       try inputs(signed: [true, true, true], pendingPeer: true)] {
            XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(closed).reasons, [.signersUnverified])
        }
        // What the operators report now outweighs what the signers did days ago, and no other check is waived.
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(report: report(active: 2, now: now), now: now,
                                                                       signed: [true, true, true])).reasons, [.signersDown])
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(guardian: Data([1]), signed: [true, true, true])).reasons, [.guardianHalt])
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(heights: [28_499_137 - 301], signed: [true, true, true])).reasons,
                       [.stalledRequest])
    }

    /// Key read on mainnet for the first registered signer.
    func testSystemAccountKey() throws {
        let signer = try EthereumHex.data("0x297c03e65c2930daa7c6067a2bb853819b61ed49b70de2f3219a2eb6ec0364aa")
        XCTAssertEqual(try EthereumHex.string(HashiBridgeContract.systemAccountKey(accountId: signer)),
                       "0x26aa394eea5630e07c48ae0c9558cef7b99d880ec681799c0cf30e8886371da9a2ae8a650a2976e94da6dd93b02587f6"
                           + "297c03e65c2930daa7c6067a2bb853819b61ed49b70de2f3219a2eb6ec0364aa")
    }

    func testWithoutAReportOrSignerActivityTheBridgeIsPaused() throws {
        // Recovery complete (the legacy latch is ignored on 142), no guardian halt, Initialized, empty queue, no report.
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs()).reasons, [.signersUnverified])
        let now = Date()
        XCTAssertTrue(HashiBridgeAvailabilityRule.evaluate(try inputs(report: report(now: now), now: now)).allowsNewTransfers)
    }

    func testEveryCheckBlocksOnItsOwn() throws {
        let now = Date()
        let good = report(now: now)
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(spec: 141, report: good, now: now)).reasons, [.legacyHalt])
        XCTAssertTrue(HashiBridgeAvailabilityRule.evaluate(try inputs(spec: 141, legacy: nil, report: good, now: now)).allowsNewTransfers)
        var unfinished = try inputs().recovery
        unfinished["incoming-active"] = Data()
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(recovery: unfinished, report: good, now: now)).reasons, [.recoveryIncomplete])
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(guardian: Data([1]), report: good, now: now)).reasons, [.guardianHalt])
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(status: Data([1]), report: good, now: now)).reasons, [.bridgeNotInitialized])
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(status: nil, report: good, now: now)).reasons, [.bridgeNotInitialized])
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(heights: [28_499_137 - 301], report: good, now: now)).reasons, [.stalledRequest])
        XCTAssertTrue(HashiBridgeAvailabilityRule.evaluate(try inputs(heights: [28_499_137 - 300], report: good, now: now)).allowsNewTransfers)
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(heights: [nil], report: good, now: now)).reasons, [.stalledRequest])
        XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(report: report(active: 2, now: now), now: now)).reasons, [.signersDown])
        for bad in [report(age: 3601, now: now), report(age: -30, now: now), report(peers: 4, now: now), report(required: 2, now: now)] {
            XCTAssertEqual(HashiBridgeAvailabilityRule.evaluate(try inputs(report: bad, now: now)).reasons, [.signersUnverified])
        }
        XCTAssertEqual(HashiBridgeSignerReportRule.requiredSignatures(peers: 4, pendingPeer: false), 3)
        XCTAssertEqual(HashiBridgeSignerReportRule.requiredSignatures(peers: 4, pendingPeer: true), 4)
        XCTAssertEqual(HashiBridgeSignerReportRule.requiredSignatures(peers: 7, pendingPeer: false), 5)
    }

    func testScaleVectors() throws {
        let peers = try EthereumHex.data("0x0c" + String(repeating: "11", count: 96))
        XCTAssertEqual(try HashiBridgeScale.vectorCount(peers, itemSize: 32), 3)
        XCTAssertThrowsError(try HashiBridgeScale.vectorCount(peers.dropLast(), itemSize: 32))
        XCTAssertEqual(try HashiBridgeScale.vectorItems(Data([0]), itemSize: 32), [])
        XCTAssertEqual(try HashiBridgeScale.u32(try EthereumHex.data("0xd3bbb201")), 28_490_707)
        XCTAssertEqual(try HashiBridgeScale.u128(try EthereumHex.data("0x0000000040228a097ac4865aa84c3b4b")), BigUInt(10).power(38))
    }

    private final class SnapshotProtocol: URLProtocol {
        static let lock = NSLock()
        static var calls: [String] = []
        static let head = EthereumHex.string(Data(repeating: 0x21, count: 32))

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}

        static func takeCalls() -> [String] {
            lock.lock()
            defer { calls = []; lock.unlock() }
            return calls
        }

        override func startLoading() {
            do {
                var data = request.httpBody ?? Data()
                if data.isEmpty, let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        if count <= 0 { break }
                        data.append(buffer, count: count)
                    }
                }
                let call = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let method = try XCTUnwrap(call["method"] as? String)
                let params = call["params"] as? [String] ?? []
                Self.lock.lock()
                Self.calls.append(([method] + params).joined(separator: " "))
                Self.lock.unlock()
                let result: String
                if method == "chain_getFinalizedHead" {
                    result = Self.head
                } else {
                    let hash = EthereumHex.string(Data(repeating: 0xAB, count: 32))
                    let statusKey = HashiBridgeContract.requestStatusKey(requestHash: Data(repeating: 0xAB, count: 32))
                    let zero = EthereumHex.string(Data(repeating: 0, count: 32))
                    result = params.first == EthereumHex.string(statusKey) ? "0x04" : (request.url?.host == "absent.invalid" ? zero : hash)
                }
                var answer: [String: Any] = ["id": call["id"] ?? 1, "jsonrpc": "2.0", "result": result]
                if method == "system_dryRun" {
                    // What the public nodes answer.
                    answer["result"] = nil
                    answer["error"] = ["code": -32601, "message": "RPC call is unsafe to be called externally"]
                } else if method == "state_call" {
                    answer["result"] = params.last == "0x01" ? "0x0000" : "0x000102"
                }
                let body = try JSONSerialization.data(withJSONObject: answer)
                let url = try XCTUnwrap(request.url)
                let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                            headerFields: ["Content-Type": "application/json"]))
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
            }
        }
    }

    /// Public nodes refuse `system_dryRun`, and a transfer without a dry run is signed and never sent.
    func testTheDryRunUsesACallThatPublicNodesAnswer() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SnapshotProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let node = HashiBridgeSoraRPC(engine: Sora2BoundedHTTPJSONRPCEngine(
            nodeURL: try XCTUnwrap(URL(string: "https://public.invalid")), session: session), runtime: nil)
        _ = SnapshotProtocol.takeCalls()
        let accepted = try await node.dryRun("0x01")
        XCTAssertEqual(accepted, .ok)
        let refused = try await node.dryRun("0x02")
        XCTAssertEqual(refused, .dispatchError("BadOrigin"))
        XCTAssertEqual(SnapshotProtocol.takeCalls(), ["state_call BlockBuilder_apply_extrinsic 0x01",
                                                      "state_call BlockBuilder_apply_extrinsic 0x02"])
    }

    func testIncomingStatusUsesTheSameFinalizedBlockAsItsMapping() async throws {
        let tx = Data(repeating: 0x41, count: 32)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SnapshotProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        func reader(_ host: String) throws -> HashiBridgeSoraRPC {
            let url = try XCTUnwrap(URL(string: "https://" + host + ".invalid"))
            return HashiBridgeSoraRPC(engine: Sora2BoundedHTTPJSONRPCEngine(nodeURL: url, session: session), runtime: nil)
        }

        _ = SnapshotProtocol.takeCalls()
        let result = try await reader("present").incomingRequest(ethereumTxHash: tx)
        XCTAssertEqual(result?.0, requestHash)
        XCTAssertEqual(result?.1?.status, .done)
        let mapping = EthereumHex.string(HashiBridgeContract.loadToIncomingRequestHashKey(ethereumTxHash: tx))
        let status = EthereumHex.string(HashiBridgeContract.requestStatusKey(requestHash: requestHash))
        let head = SnapshotProtocol.head
        let readMapping = "state_getStorage \(mapping) \(head)"
        XCTAssertEqual(SnapshotProtocol.takeCalls(), ["chain_getFinalizedHead", readMapping, "state_getStorage \(status) \(head)"])

        let absent = try await reader("absent").incomingRequest(ethereumTxHash: tx)
        XCTAssertNil(absent)
        XCTAssertEqual(SnapshotProtocol.takeCalls(), ["chain_getFinalizedHead", readMapping])
    }

    /// A read that fails is "cannot continue", never "open".
    func testOverviewFailsClosedWhenReadsFail() async throws {
        final class DeadEngine: JSONRPCEngine {
            var url: URL?
            var pendingEngineRequests: [JSONRPCRequest] { [] }
            func callMethod<P: Codable, T: Decodable>(_ method: String, params: P?, options: JSONRPCOptions,
                                                     completion closure: ((Result<T, Error>) -> Void)?) throws -> UInt16 {
                throw HashiBridgeError.statusUnavailable
            }
            func subscribe<P: Codable, T: Decodable>(_ method: String, params: P?, updateClosure: @escaping (T) -> Void,
                                                    failureClosure: @escaping (Error, Bool) -> Void) throws -> UInt16 { 0 }
            func cancelForIdentifier(_ identifier: UInt16) {}
            func generateRequestId() -> UInt16 { 1 }
            func addSubscription(_ subscription: JSONRPCSubscribing) {}
            func reconnect(url: URL) {}
            func connectIfNeeded() {}
            func disconnectIfNeeded() {}
            func unsubsribe(_ identifier: UInt16) throws {}
        }
        final class NoReport: HashiBridgeSignerReportFetching {
            func fetchReport() async throws -> HashiBridgeSignerReport? { nil }
        }
        final class NoSubmitter: HashiBridgeSoraSubmitting {
            func estimateFee(assetId: String, to: EthereumAddress, amount: BigUInt) async throws -> BigUInt { throw HashiBridgeError.cancelled }
            func prepareAndDryRun(assetId: String, to: EthereumAddress, amount: BigUInt,
                                  signed: (_ hash: String, _ era: HashiBridgeEra?) throws -> Void) async throws -> HashiBridgePreparedTransfer {
                XCTFail("Nothing may be signed")
                throw HashiBridgeError.cancelled
            }
            func submit(_ prepared: HashiBridgePreparedTransfer) async -> HashiBridgeSoraSubmission { .notSent(reason: "") }
            func era(of extrinsicHash: String) -> HashiBridgeEra? { nil }
        }
        let account = AccountItem(address: "cnSBot6vTtpckdo7HQhjk2hiAAKfDJX34DZsyLVs7B5Y2Gv6T", cryptoType: .sr25519, networkType: 69,
                                  username: "t", publicKeyData: Data(repeating: 1, count: 32),
                                  settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = HashiBridgeService(
            account: account, sora: HashiBridgeSoraRPC(engine: DeadEngine(), runtime: nil), submitter: NoSubmitter(),
            ethereum: EthereumRPCClient(endpoints: []), keys: HashiBridgeEthereumKeys(phraseOverride: { _ in nil }),
            store: try HashiBridgeStore(directory: directory), reports: NoReport(), assetInfo: { _ in nil })
        let overview = await service.overview()
        XCTAssertEqual(overview.status, .unavailable)
        XCTAssertFalse(overview.hasPhrase)
        let quote = HashiBridgeOutgoingQuote(
            option: .init(asset: .init(assetId: HashiBridgeContract.xorAssetId, kind: .thischain, soraPrecision: 18,
                                       registryToken: nil, registryDecimals: nil), symbol: "XOR", name: "SORA", icon: nil),
            token: .init(asset: .init(assetId: HashiBridgeContract.xorAssetId, kind: .thischain, soraPrecision: 18,
                                      registryToken: nil, registryDecimals: nil), token: recipient, ethDecimals: 18),
            amount: 1, ethAmount: 1, recipient: recipient, ethereumAccount: recipient, soraFee: 1, claimGasLimit: 1,
            maxFeePerGas: nil, ethBalance: nil)
        do {
            _ = try await service.authorizedStartOutgoing(quote)
            XCTFail("A failed read must block the transfer")
        } catch {}
        XCTAssertTrue(service.transfers().isEmpty)
    }

    // MARK: State machine and resume

    private func transfer(_ direction: HashiBridgeDirection = .outgoing, state: HashiBridgeState) -> HashiBridgeTransfer {
        HashiBridgeTransfer(id: UUID(), direction: direction, soraAccount: "acc", assetId: HashiBridgeContract.xorAssetId,
                            symbol: "XOR", assetKind: .thischain, amount: "1", ethAmount: "1", ethToken: recipient.checksummed,
                            recipient: recipient.checksummed, ethereumAccount: recipient.checksummed, state: state,
                            createdAt: Date(), updatedAt: Date())
    }

    private func send(_ intent: HashiBridgeEthereumSend.Intent, hash: String = "0x01") -> HashiBridgeEthereumSend {
        HashiBridgeEthereumSend(intent: intent, nonce: "7", attempts: [.init(hash: hash, raw: "0x02", maxFeePerGas: "1",
                                                                             maxPriorityFeePerGas: "1", gasLimit: "1")])
    }

    func testOutgoingHappyPath() throws {
        var item = transfer(state: .soraSubmitted)
        item = try HashiBridgeStateMachine.apply(.soraIncluded(blockHash: "0xb", requestHash: "0xr"), to: item)
        XCTAssertEqual(item.state, .soraIncluded)
        item = try HashiBridgeStateMachine.apply(.requestStatus(.pending), to: item)
        XCTAssertEqual(item.state, .waitingApprovals)
        item = try HashiBridgeStateMachine.apply(.requestStatus(.frozen), to: item)
        XCTAssertEqual(item.state, .waitingApprovals, "Frozen is not final")
        XCTAssertEqual(item.bridgeStatus, "Frozen")
        item = try HashiBridgeStateMachine.apply(.requestStatus(.approvalsReady), to: item)
        XCTAssertEqual(item.state, .readyToClaim)
        XCTAssertNil(item.bridgeStatus)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: item), .waitForOwner)
        item = try HashiBridgeStateMachine.apply(.ethereumSent(send(.claim)), to: item)
        XCTAssertEqual(item.state, .claimSubmitted)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: item), .watchEthereumSend)
        XCTAssertFalse(HashiBridgeResumePolicy.maySignAgain(item.activeSend))
        item = try HashiBridgeStateMachine.apply(.ethereumAttempt(.init(hash: "0x02", raw: "0x02", maxFeePerGas: "2",
                                                                        maxPriorityFeePerGas: "2", gasLimit: "1")), to: item)
        XCTAssertEqual(item.activeSend?.hashes, ["0x01", "0x02"])
        item = try HashiBridgeStateMachine.apply(.ethereumSucceeded(hash: "0x02"), to: item)
        XCTAssertEqual(item.state, .done)
        XCTAssertEqual(item.ethTxHash, "0x02")
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: item), .none)
        XCTAssertThrowsError(try HashiBridgeStateMachine.apply(.ethereumSucceeded(hash: "0x09"), to: item))
    }

    func testOutgoingFailuresAndRetries() throws {
        XCTAssertEqual(try HashiBridgeStateMachine.apply(.soraFailed(reason: "RecoveryHalted"), to: transfer(state: .soraSubmitted)).error,
                       "RecoveryHalted")
        XCTAssertEqual(try HashiBridgeStateMachine.apply(.soraNotIncluded, to: transfer(state: .soraSubmitted)).state, .failed)
        let broken = try HashiBridgeStateMachine.apply(.requestStatus(.broken), to: transfer(state: .waitingApprovals))
        XCTAssertEqual(broken.state, .waitingApprovals)
        XCTAssertEqual(broken.bridgeStatus, "Broken")
        XCTAssertEqual(try HashiBridgeStateMachine.apply(.requestStatus(.failed), to: transfer(state: .waitingApprovals)).state, .failed)
        // A reverted claim can be claimed again (used() keeps a claim single); a replaced one too.
        var claim = try HashiBridgeStateMachine.apply(.ethereumSent(send(.claim)), to: transfer(state: .readyToClaim))
        claim = try HashiBridgeStateMachine.apply(.ethereumReverted(hash: "0x01"), to: claim)
        XCTAssertEqual(claim.state, .readyToClaim)
        XCTAssertTrue(HashiBridgeResumePolicy.maySignAgain(claim.ethereumSends.last))
        var replaced = try HashiBridgeStateMachine.apply(.ethereumSent(send(.claim)), to: transfer(state: .readyToClaim))
        replaced = try HashiBridgeStateMachine.apply(.ethereumReplaced, to: replaced)
        XCTAssertEqual(replaced.ethereumSends.last?.outcome, .replaced)
        XCTAssertEqual(try HashiBridgeStateMachine.apply(.alreadyReceived, to: transfer(state: .readyToClaim)).alreadyReceived, true)
        XCTAssertThrowsError(try HashiBridgeStateMachine.apply(.ethereumSent(send(.deposit)), to: transfer(state: .readyToClaim)))
        XCTAssertThrowsError(try HashiBridgeStateMachine.apply(.soraIncluded(blockHash: "", requestHash: ""), to: transfer(state: .done)))
    }

    func testIncomingPathNeedsTheTransferRequestDone() throws {
        var item = transfer(.incoming, state: .approveSubmitted)
        item.pendingApprovals = ["0", "100"]
        item = try HashiBridgeStateMachine.apply(.ethereumSent(send(.approveZero, hash: "0xa0")), to: item)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: item), .watchEthereumSend)
        item = try HashiBridgeStateMachine.apply(.ethereumSucceeded(hash: "0xa0"), to: item)
        XCTAssertEqual(item.pendingApprovals, ["100"])
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: item), .waitForOwner, "The next approval waits for the owner after a restart")
        item = try HashiBridgeStateMachine.apply(.ethereumSent(send(.approve, hash: "0xa1")), to: item)
        item = try HashiBridgeStateMachine.apply(.ethereumSucceeded(hash: "0xa1"), to: item)
        XCTAssertEqual(item.pendingApprovals, [])
        item = try HashiBridgeStateMachine.apply(.ethereumSent(send(.deposit, hash: "0xd")), to: item)
        XCTAssertEqual(item.state, .depositSubmitted)
        item = try HashiBridgeStateMachine.apply(.ethereumSucceeded(hash: "0xd"), to: item)
        XCTAssertEqual(item.state, .depositConfirmed)
        XCTAssertEqual(HashiBridgeResumePolicy.action(for: item), .pollIncomingRequest)
        item = try HashiBridgeStateMachine.apply(.incomingStatus(nil), to: item)
        XCTAssertEqual(item.state, .depositConfirmed, "Not imported yet: still waiting for confirmations")
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: item), .waitingConfirmations)
        item = try HashiBridgeStateMachine.apply(.incomingRequest(hash: "0xh"), to: item)
        XCTAssertEqual(item.state, .waitingSora)
        XCTAssertEqual(HashiBridgeStatusKind.kind(for: item), .waitingSigners)
        item = try HashiBridgeStateMachine.apply(.incomingStatus(nil), to: item)
        XCTAssertEqual(item.state, .waitingSora, "Once imported it never goes back to counting confirmations")
        item = try HashiBridgeStateMachine.apply(.incomingStatus(.pending), to: item)
        XCTAssertEqual(item.state, .waitingSora)
        item = try HashiBridgeStateMachine.apply(.incomingStatus(.broken), to: item)
        XCTAssertEqual(item.state, .waitingSora)
        XCTAssertEqual(item.bridgeStatus, "Broken")
        item = try HashiBridgeStateMachine.apply(.incomingStatus(.done), to: item)
        XCTAssertEqual(item.state, .done)
        let reverted = try HashiBridgeStateMachine.apply(.ethereumReverted(hash: "0x01"),
                                                         to: HashiBridgeStateMachine.apply(.ethereumSent(send(.approve)), to: transfer(.incoming, state: .approveSubmitted)))
        XCTAssertEqual(reverted.state, .failed)
    }

    /// Nothing a restart does is a signature.
    func testResumeNeverSigns() {
        for state in HashiBridgeState.allCases {
            let action = HashiBridgeResumePolicy.action(for: transfer(state: state))
            XCTAssertTrue([.none, .findSoraInclusion, .pollOutgoingRequest, .waitForOwner, .watchEthereumSend, .pollIncomingRequest]
                .contains(action))
        }
    }

    /// The progress screen offers one action, and only the ones the owner must take.
    func testProgressActionsAndSteps() throws {
        var ready = transfer(state: .readyToClaim)
        ready.requestHash = "0x01"
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: ready, isRunning: false), .claim)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: transfer(state: .waitingApprovals), isRunning: false), .none)
        let incoming = transfer(.incoming, state: .approveSubmitted)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: incoming, isRunning: false), .continueIncoming)
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: incoming, isRunning: true), .none)
        var pending = try HashiBridgeStateMachine.apply(.ethereumSent(send(.claim)), to: ready, at: Date(timeIntervalSinceNow: -3600))
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: pending, isRunning: false), .speedUp)
        pending.updatedAt = Date()
        XCTAssertEqual(HashiBridgeProgressViewController.action(for: pending, isRunning: false), .none)
        let steps = HashiBridgeProgressViewController.steps(for: ready)
        XCTAssertEqual(steps.map(\.status), [.done, .done, .current, .pending])
        var frozen = transfer(state: .waitingApprovals)
        frozen.requestHash = "0x01"
        frozen.bridgeStatus = "Frozen"
        XCTAssertEqual(HashiBridgeProgressViewController.steps(for: frozen)[1].detail, HashiBridgeL10n.pausedByBridge)
        XCTAssertEqual(HashiBridgeProgressViewController.statusText(frozen), HashiBridgeL10n.pausedByBridge)
        let failed = try HashiBridgeStateMachine.apply(.soraFailed(reason: "RecoveryHalted"), to: transfer(state: .soraSubmitted))
        XCTAssertEqual(HashiBridgeProgressViewController.steps(for: failed).first?.status, .failed)
    }

    func testStorePersistsPerAccount() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HashiBridgeStore(directory: directory)
        var item = try store.put(transfer(state: .soraSubmitted))
        item.state = .soraIncluded
        item = try store.put(item)
        XCTAssertEqual(item.revision, 1)
        XCTAssertEqual(try store.transfers(account: "acc"), [item])
        XCTAssertEqual(try store.transfers(account: "other"), [])
        XCTAssertEqual(try HashiBridgeStore(directory: directory).transfer(id: item.id, account: "acc"), item)
    }

    // MARK: Dry run, events, receipts

    func testDryRunDecoding() throws {
        XCTAssertEqual(try HashiBridgeDryRun.decode("0x0000"), .ok)
        XCTAssertEqual(try HashiBridgeDryRun.decode("0x0001031f60000000"), .dispatchError("RecoveryHalted"))
        XCTAssertEqual(try HashiBridgeDryRun.decode("0x0001031f4c000000"), .dispatchError("NonZeroDust"))
        // Module { index: u8, error: [u8; 4] }: six bytes with the variant.
        XCTAssertEqual(try HashiBridgeDryRun.decode("0x0001036305000000", moduleName: { $0 == 99 ? "BridgeProxy" : nil }),
                       .dispatchError("BridgeProxy error 5"))
        XCTAssertEqual(try HashiBridgeDryRun.decode("0x0001036304000000", moduleError: { $0 == 99 && $1 == 4 ? "TransferLimitReached" : nil }),
                       .dispatchError("TransferLimitReached"))
        XCTAssertThrowsError(try HashiBridgeDryRun.decode("0x00010363050000"), "A short module error is malformed, not guessed")
        // What the owner is told for the refusals the app can explain.
        XCTAssertEqual(HashiBridgeDryRun.error(for: .invalid("InvalidTransaction.Payment")), .insufficientXorForFee)
        XCTAssertEqual(HashiBridgeDryRun.error(for: .dispatchError("TransferLimitReached")), .transferLimitReached)
        XCTAssertEqual(HashiBridgeDryRun.error(for: .dispatchError("NotEnoughLockedLiquidity")), .notEnoughLockedLiquidity)
        XCTAssertEqual(HashiBridgeDryRun.error(for: .dispatchError("NonZeroDust")), .amountHasExcessDigits)
        XCTAssertEqual(HashiBridgeDryRun.error(for: .dispatchError("RecoveryHalted")), .paused)
        XCTAssertEqual(HashiBridgeDryRun.error(for: .dispatchError("BadOrigin")), .dryRunFailed("BadOrigin"))
        XCTAssertNil(HashiBridgeDryRun.error(for: .ok))
        XCTAssertEqual(try HashiBridgeDryRun.decode("0x000102"), .dispatchError("BadOrigin"))
        XCTAssertEqual(try HashiBridgeDryRun.decode("0x010001"), .invalid("InvalidTransaction.Payment"))
        XCTAssertThrowsError(try HashiBridgeDryRun.decode("0x02"))
    }

    func testRequestRegisteredEventGivesTheRequestHash() throws {
        let requestHash = "0x" + String(repeating: "cd", count: 32)
        let records = [
            HashiBridgeEventRecord(extrinsicIndex: 1, section: "EthBridge", method: "RequestRegistered", data: .arrayValue([.stringValue(requestHash)])),
            HashiBridgeEventRecord(extrinsicIndex: 1, section: "System", method: "ExtrinsicSuccess", data: .arrayValue([])),
            HashiBridgeEventRecord(extrinsicIndex: 2, section: "System", method: "ExtrinsicSuccess", data: .arrayValue([]))
        ]
        let outcome = try XCTUnwrap(try HashiBridgeEventParser.outcome(of: records, extrinsicIndex: 1))
        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(outcome.requestHash.map { EthereumHex.string($0) }, requestHash)
        let failed = [HashiBridgeEventRecord(extrinsicIndex: 3, section: "System", method: "ExtrinsicFailed", data: try HashiBridgeFixture.json(
            [["Module": ["index": "31", "error": ["96", "0", "0", "0"]]], ["weight": "1"]]))]
        XCTAssertEqual(try HashiBridgeEventParser.outcome(of: failed, extrinsicIndex: 3)?.failure, "RecoveryHalted")
        XCTAssertNil(try HashiBridgeEventParser.outcome(of: records, extrinsicIndex: 9))
    }

    func testReceiptLogsMustMatch() throws {
        let destination = Data(repeating: 0x1e, count: 32)
        let depositData = destination + (try EthereumABI.word(500)) + Data(repeating: 0, count: 12) + token.data + Data(repeating: 0, count: 32)
        let deposit = EthereumLog(address: HashiBridgeContract.bridge, topics: [HashiBridgeReceiptRule.depositTopic], data: depositData)
        let receipt = EthereumReceipt(succeeded: true, blockNumber: 1, logs: [deposit])
        XCTAssertTrue(HashiBridgeReceiptRule.hasDeposit(receipt, destination: destination, amount: 500, token: token))
        XCTAssertFalse(HashiBridgeReceiptRule.hasDeposit(receipt, destination: destination, amount: 501, token: token))
        XCTAssertFalse(HashiBridgeReceiptRule.hasDeposit(receipt, destination: destination, amount: 500, token: valToken))
        XCTAssertFalse(HashiBridgeReceiptRule.hasDeposit(EthereumReceipt(succeeded: false, blockNumber: 1, logs: [deposit]),
                                                         destination: destination, amount: 500, token: token))
        let foreign = EthereumLog(address: token, topics: [HashiBridgeReceiptRule.depositTopic], data: depositData)
        XCTAssertFalse(HashiBridgeReceiptRule.hasDeposit(EthereumReceipt(succeeded: true, blockNumber: 1, logs: [foreign]),
                                                         destination: destination, amount: 500, token: token))
        let withdrawal = EthereumLog(address: HashiBridgeContract.bridge, topics: [HashiBridgeReceiptRule.withdrawalTopic], data: requestHash)
        XCTAssertTrue(HashiBridgeReceiptRule.hasClaim(EthereumReceipt(succeeded: true, blockNumber: 1, logs: [withdrawal]),
                                                      txHash: requestHash, valToken: nil, recipient: recipient, amount: 1))
        XCTAssertFalse(HashiBridgeReceiptRule.hasClaim(EthereumReceipt(succeeded: true, blockNumber: 1, logs: [withdrawal]),
                                                       txHash: Data(repeating: 1, count: 32), valToken: nil, recipient: recipient, amount: 1))
        let mint = EthereumLog(address: valToken, topics: [HashiBridgeReceiptRule.transferTopic, Data(repeating: 0, count: 32),
                                                           Data(repeating: 0, count: 12) + recipient.data], data: try EthereumABI.word(77))
        XCTAssertTrue(HashiBridgeReceiptRule.hasClaim(EthereumReceipt(succeeded: true, blockNumber: 1, logs: [mint]),
                                                      txHash: requestHash, valToken: valToken, recipient: recipient, amount: 77))
        XCTAssertEqual(EthereumHex.string(HashiBridgeReceiptRule.transferTopic),
                       "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef")
    }

    func testRevertReasonAndRLP() throws {
        let reason = try EthereumHex.data("0x08c379a0" + "0000000000000000000000000000000000000000000000000000000000000020"
            + "0000000000000000000000000000000000000000000000000000000000000013"
            + "74784861736820616c72656164792075736564" + String(repeating: "00", count: 13))
        XCTAssertEqual(EthereumABI.revertReason(reason), "txHash already used")
        XCTAssertEqual(EthereumRLP.encode(.bytes(Data())), Data([0x80]))
        XCTAssertEqual(EthereumRLP.encode(.bytes(Data([0x7f]))), Data([0x7f]))
        XCTAssertEqual(EthereumRLP.encode(.bytes(Data([0x80]))), Data([0x81, 0x80]))
        XCTAssertEqual(EthereumRLP.encode(.list([])), Data([0xc0]))
        XCTAssertEqual(EthereumRLP.encode(.uint(0)), Data([0x80]))
        XCTAssertEqual(EthereumRLP.encode(.bytes(Data(repeating: 1, count: 56))).prefix(2), Data([0xb8, 56]))
        XCTAssertEqual(EthereumHex.quantity(0), "0x0")
        XCTAssertEqual(try EthereumHex.parseQuantity("0x1"), 1)
        XCTAssertThrowsError(try EthereumHex.parseQuantity("1"))
        XCTAssertThrowsError(try EthereumABI.word(EthereumABI.maxUInt256 + 1))
    }

    // MARK: Review of 2026-11-27

    /// I-I: the node the bridge reads must be on SORA mainnet (its block 0), whatever genesis the app's connection
    /// settings name.
    func testTheConnectedChainMustBeSoraMainnet() {
        let genesis = "0x7e4e32d0feafd4f9c9414b0be86373f9a1efa904809b683453a9af6856d38ad5"
        XCTAssertEqual(HashiBridgeContract.soraGenesisHash, genesis)
        XCTAssertNoThrow(try HashiBridgeAvailabilityRule.verifyGenesis(genesis))
        XCTAssertNoThrow(try HashiBridgeAvailabilityRule.verifyGenesis(genesis.uppercased().replacingOccurrences(of: "0X", with: "0x")))
        XCTAssertNoThrow(try HashiBridgeAvailabilityRule.verifyGenesis(String(genesis.dropFirst(2))))
        for other in [nil, "", "0x", "0x91b171bb158e2d3848fa23a9f1c25182fb8e20313b2c1eb49219da7a70ce90c3",
                      String(genesis.dropLast(2)), genesis + "00"] as [String?] {
            XCTAssertThrowsError(try HashiBridgeAvailabilityRule.verifyGenesis(other), other ?? "nil") { error in
                XCTAssertEqual(error as? HashiBridgeError, .contractMismatch)
            }
        }
    }

    func testSavedTransactionHasOneEncodingAndAnEthereumSignature() throws {
        func raw(_ access: EthereumRLP.Item = .list([]), nonce: EthereumRLP.Item = .uint(0),
                 parity: BigUInt = 0, r: BigUInt = 1, s: BigUInt = 1) -> Data {
            let fields: [EthereumRLP.Item] = [.uint(1), nonce, .uint(2), .uint(3), .uint(21000), .bytes(recipient.data),
                                             .uint(0), .bytes(Data()), access, .uint(parity), .uint(r), .uint(s)]
            return Data([0x02]) + EthereumRLP.encode(.list(fields))
        }
        XCTAssertEqual(try HashiBridgeRawTransaction.decode(raw()).to, recipient)
        XCTAssertNoThrow(try HashiBridgeRawTransaction.signer(of: raw(s: Secp256k1.halfOrder)))
        for invalid in [raw(.bytes(Data())), raw(.list([.uint(1)])), raw(nonce: .bytes(Data([0]))),
                        raw(nonce: .list([])), raw(parity: 2), raw(r: 0), raw(r: Secp256k1.order),
                        raw(s: 0), raw(s: Secp256k1.halfOrder + 1)] {
            XCTAssertThrowsError(try HashiBridgeRawTransaction.decode(invalid))
            XCTAssertThrowsError(try HashiBridgeRawTransaction.signer(of: invalid))
        }
    }

    /// I-R: a damaged saved transaction is an error, never a trap (a length that overflows, a length past the end,
    /// nothing after a prefix).
    func testADamagedSavedTransactionIsRefusedWithoutATrap() {
        let damaged: [[UInt8]] = [
            [0x02],
            [0x02, 0xC0],
            [0x02, 0xF8],
            [0x02, 0xF8, 0x05],
            [0x02, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF],
            [0x02, 0xC9, 0xBF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF],
            [0x02, 0xC5, 0xBB, 0xFF, 0xFF, 0xFF, 0xFF],
            [0x02, 0xC2, 0xB8, 0x7F],
            [0x02, 0xC1, 0x85],
            [0x02, 0xCC] + [UInt8](repeating: 0x01, count: 11) + [0xB8]
        ]
        for bytes in damaged {
            XCTAssertThrowsError(try HashiBridgeRawTransaction.decode(Data(bytes)), "\(bytes)")
            XCTAssertThrowsError(try HashiBridgeRawTransaction.signer(of: Data(bytes)), "\(bytes)")
        }
    }

    func testAnOversizedEthereumAnswerIsDroppedAtTheLimit() async throws {
        let session = PIStubIndexerProtocol.session()
        defer { session.invalidateAndCancel(); PIStubIndexerProtocol.uninstall() }
        let transport = URLSessionEthereumTransport(session: session)
        let url = try XCTUnwrap(HashiBridgeContract.ethereumEndpoints.first)
        let limit = URLSessionEthereumTransport.maximumResponseBytes
        let text = String(repeating: "a", count: limit)
        PIStubIndexerProtocol.install { _ in .init(body: text, contentLength: limit) }
        let data = try await transport.post(url, body: Data())
        XCTAssertEqual(data, Data(text.utf8))

        // Never send EOF. The first excess byte must be enough to stop the transport.
        let stopped = expectation(description: "Oversized Ethereum stream cancelled")
        PIStubIndexerProtocol.install { _ in .init(body: text + "x", holdOpen: {}, onStop: { stopped.fulfill() }) }
        let read = Task { try await transport.post(url, body: Data()) }
        await fulfillment(of: [stopped], timeout: 10)
        read.cancel()
        do {
            _ = try await read.value
            XCTFail("Expected the read to stop")
        } catch EthereumRPCError.unavailable {}
    }

    func testBridgeConfigChecksSizeAndIdentityLengthBeforeParsing() async throws {
        let session = PIStubIndexerProtocol.session()
        defer { session.invalidateAndCancel(); PIStubIndexerProtocol.uninstall() }
        let reports = HashiBridgeRemoteConfigReportFetcher(session: session)
        PIStubIndexerProtocol.install { _ in .init(body: "{}", contentLength: 2) }
        let absent = try await reports.fetchReport()
        XCTAssertNil(absent)
        for length in [0, 1, 3, 1_048_577] {
            PIStubIndexerProtocol.install { _ in .init(body: "{}", contentLength: length) }
            do {
                _ = try await reports.fetchReport()
                XCTFail("Invalid config length accepted")
            } catch HashiBridgeError.statusUnavailable {}
        }

        let stopped = expectation(description: "Oversized config stream cancelled")
        PIStubIndexerProtocol.install { _ in
            .init(body: String(repeating: " ", count: 1_048_577), holdOpen: {}, onStop: { stopped.fulfill() })
        }
        let read = Task { try await reports.fetchReport() }
        await fulfillment(of: [stopped], timeout: 5)
        read.cancel()
        do {
            _ = try await read.value
            XCTFail("The config reader waited for EOF beyond the size limit")
        } catch HashiBridgeError.statusUnavailable {}
    }
}
