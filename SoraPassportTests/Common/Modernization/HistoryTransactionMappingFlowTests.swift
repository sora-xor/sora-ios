// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
import sorawallet

@testable import SoraPassport

final class HistoryTransactionMappingFlowTests: XCTestCase {
  private let owner = "history-owner"
  private func mapper() -> HistoryTransactionMapper {
    HistoryTransactionMapper(myAddress: owner, assets: [])
  }
  private func params(_ values: [String: String]) -> [TxHistoryItemParam] {
    values.map { .init(paramName: $0.key, paramValue: $0.value) }
  }
  private func item(
    _ path: KmmCallCodingPath, _ values: [String: String]? = [:], success: Bool = true,
    nested: [TxHistoryItemNested]? = nil
  ) -> TxHistoryItem {
    TxHistoryItem(
      id: "0xtransaction", blockHash: "0xblock", module: path.moduleName, method: path.callName,
      timestamp: "1700000000", networkFee: "1000000000000000", success: success, data: values.map(params),
      nestedData: nested)
  }
  private func mapped<T>(_ type: T.Type, _ item: TxHistoryItem) throws -> T {
    try XCTUnwrap(try mapper().map(items: [item]).first as? T)
  }
  private var transfer: [String: String] {
    ["from": owner, "to": "peer", "amount": "1.000000000000000001", "assetId": "VAL"]
  }
  private var swap: [String: String] {
    [
      "baseAssetId": "XOR", "targetAssetId": "VAL", "baseAssetAmount": "2.5",
      "targetAssetAmount": "7.25", "selectedMarket": "XYKPool",
    ]
  }
  private var liquidity: [String: String] {
    [
      "baseAssetId": "XOR", "targetAssetId": "VAL", "baseAssetAmount": "2.5",
      "targetAssetAmount": "7.25",
    ]
  }
  private var farm: [String: String] {
    ["baseAssetId": "XOR", "assetId": "VAL", "rewardAssetId": "PSWAP", "amount": "12.5"]
  }
  private func nested(_ method: String, module: String = "poolXYK") -> TxHistoryItemNested {
    .init(
      module: module, method: method, hash: "0xnested",
      data: params([
        "input_asset_a": "XOR", "input_asset_b": "VAL", "input_a_desired": "2.5",
        "input_b_desired": "7.25",
      ]))
  }
  func testOutgoingTransferPreservesExactAmountAndPeer() throws {
    let tx = try mapped(TransferTransaction.self, item(.transfer, transfer))
    XCTAssertEqual(tx.amount.decimalValue, Decimal(string: "1.000000000000000001"))
    XCTAssertEqual(tx.peer, "peer")
    XCTAssertEqual(tx.tokenId, "VAL")
    XCTAssertEqual(tx.transferType, .outcoming)
  }
  func testIncomingTransferUsesSenderAsPeer() throws {
    let tx = try mapped(
      TransferTransaction.self,
      item(.transfer, ["from": "peer", "to": owner, "amount": "1", "assetId": "VAL"]))
    XCTAssertEqual(tx.peer, "peer")
    XCTAssertEqual(tx.transferType, .incoming)
  }
  func testKeepAliveTransferUsesTheSameMapping() throws {
    XCTAssertEqual(
      try mapped(TransferTransaction.self, item(.transferKeepAlive, transfer)).tokenId, "VAL")
  }
  func testCapitalizedTransferUsesTheSameMapping() throws {
    XCTAssertEqual(
      try mapped(TransferTransaction.self, item(.adarTransfer, transfer)).tokenId, "VAL")
  }
  func testContradictoryTransfersAreOmittedWithoutHidingAdjacentPayments() throws {
    for path: KmmCallCodingPath in [.transfer, .transferKeepAlive, .adarTransfer] {
      let incoming = ["from": "sender", "to": owner, "amount": "2", "assetId": "XOR"]
      let unrelated = ["from": "sender", "to": "other", "amount": "3", "assetId": "VAL"]
      var items = [item(path, transfer), item(path, unrelated), item(path, unrelated, success: false)]
      for field in ["from", "to", "assetId"] {
        var incomplete = field == "from" ? incoming : transfer
        incomplete[field] = nil
        items.append(item(path, incomplete))
        incomplete[field] = ""
        items.append(item(path, incomplete))
      }
      items.append(item(path, incoming, success: false))
      let rows = try mapper().map(items: items)
      XCTAssertEqual(rows.count, 2)
      let first = try XCTUnwrap(rows.first as? TransferTransaction)
      let last = try XCTUnwrap(rows.last as? TransferTransaction)
      XCTAssertEqual(first.peer, "peer")
      XCTAssertEqual(first.transferType, .outcoming)
      XCTAssertEqual(last.peer, "sender")
      XCTAssertEqual(last.transferType, .incoming)
      XCTAssertEqual(last.base.status, .failed)
    }
  }
  func testSelfTransferKeepsTheIncomingInterpretation() throws {
    var fields = transfer
    fields["to"] = owner
    let tx = try mapped(TransferTransaction.self, item(.transfer, fields))
    XCTAssertEqual(tx.peer, owner)
    XCTAssertEqual(tx.transferType, .incoming)
  }
  func testContradictoryEndpointsDoNotBypassAmountOrFeeValidation() {
    var fields = transfer
    fields["from"] = "unrelated"
    let tx = item(.transfer, fields)
    let badFee = TxHistoryItem(
      id: tx.id, blockHash: tx.blockHash, module: tx.module, method: tx.method,
      timestamp: tx.timestamp, networkFee: "1.5", success: true, data: tx.data, nestedData: nil)
    XCTAssertThrowsError(try mapper().map(items: [badFee]))
    fields["amount"] = "1trailing"
    XCTAssertThrowsError(try mapper().map(items: [item(.transfer, fields)]))
  }
  func testBaseTransactionPreservesHashBlockTimestampAndFee() throws {
    let tx = try mapped(TransferTransaction.self, item(.transfer, transfer))
    XCTAssertEqual(tx.base.txHash, "0xtransaction")
    XCTAssertEqual(tx.base.blockHash, "0xblock")
    XCTAssertEqual(tx.base.timestamp, "1700000000")
    XCTAssertEqual(tx.base.fee.decimalValue, Decimal(string: "1000000000000000"))
    XCTAssertEqual(tx.base.status, .success)
  }
  func testHistoryIntegersRemainExactAcrossTheUInt64Boundary() throws {
    for text in [
      "0", "1000000000000000", "9007199254740993", "18446744073709551615",
      "18446744073709551616", "340282366920938463463374607431768211455",
    ] {
      let amount = try HistoryTransactionMapper.validatedAmount(text)
      let fee = try HistoryTransactionMapper.validatedFee(text)
      XCTAssertEqual(amount, fee)
      XCTAssertEqual(NSDecimalNumber(decimal: fee.decimalValue).stringValue, text)
    }
    let inexact = "340282366920938463463374607431768211456"
    XCTAssertThrowsError(try HistoryTransactionMapper.validatedFee(inexact))
    XCTAssertThrowsError(try HistoryTransactionMapper.validatedAmount(inexact + ".000"))
  }
  func testHistoryAllowsInsignificantFractionZerosOnlyOnAmounts() throws {
    for (text, expected) in [
      ("0.000", "0"), ("100.00", "100"), ("120.012300", "120.0123"),
      ("0.00000000000000000100", "0.000000000000000001"),
    ] {
      let amount = try HistoryTransactionMapper.validatedAmount(text)
      XCTAssertEqual(amount.decimalValue, Decimal(string: expected))
      XCTAssertFalse(PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(try PIQuantity(text)))
      XCTAssertThrowsError(try HistoryTransactionMapper.validatedFee(text))
    }
    let rounded = "1." + String(repeating: "0", count: 38) + "1"
    XCTAssertThrowsError(try HistoryTransactionMapper.validatedAmount(rounded))
  }
  func testHistoryRequiresWholeUnsignedWireValuesBeforeConversion() throws {
    XCTAssertFalse(PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(nil))
    XCTAssertFalse(PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(try PIQuantity("-0")))
    XCTAssertTrue(PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(try PIQuantity("0")))
    for text in [
      "", "-0", "-0.0", "+1", "00", "01", ".1", "1.", "1e2", "1,5", "１", "1.٢",
      " 1", "1\n", "1\r\n", "1\u{0}", "1\u{2028}", "1.0x",
      "1." + String(repeating: "0", count: PIQuantity.maximumWireBytes - 1),
    ] {
      XCTAssertThrowsError(try HistoryTransactionMapper.validatedAmount(text), text.debugDescription)
      XCTAssertThrowsError(try HistoryTransactionMapper.validatedFee(text), text.debugDescription)
    }
  }
  func testFailedCallRemainsFailed() throws {
    XCTAssertEqual(
      try mapped(TransferTransaction.self, item(.transfer, transfer, success: false)).base.status,
      .failed)
  }
  func testReferralBondAndUnbondRetainTheirKinds() throws {
    let bond = try mapped(
      ReferralBondTransaction.self, item(.bondReferralBalance, ["amount": "12.5"]))
    let unbond = try mapped(
      ReferralBondTransaction.self, item(.unbondReferralBalance, ["amount": "12.5"]))
    XCTAssertEqual(bond.type, .bond)
    XCTAssertEqual(unbond.type, .unbond)
    XCTAssertEqual(bond.amount.decimalValue, Decimal(string: "12.5"))
  }
  func testReferralRowsUseXorWhenNoAssetMetadataIsAvailable() throws {
    for path: KmmCallCodingPath in [.bondReferralBalance, .unbondReferralBalance] {
      let tx = try mapped(ReferralBondTransaction.self, item(path, ["amount": "2"]))
      XCTAssertEqual(tx.tokenId, WalletAssetId.xor.rawValue)
    }
    let tx = try mapped(SetReferrerTransaction.self, item(.setReferral, ["from": owner, "to": "other"]))
    XCTAssertEqual(tx.tokenId, WalletAssetId.xor.rawValue)
  }
  func testOwnReferrerUsesDestination() throws {
    let tx = try mapped(
      SetReferrerTransaction.self, item(.setReferral, ["from": owner, "to": "referrer"]))
    XCTAssertTrue(tx.isMyReferrer)
    XCTAssertEqual(tx.who, "referrer")
  }
  func testReferralFromAnotherAccountUsesSender() throws {
    let tx = try mapped(
      SetReferrerTransaction.self, item(.setReferral, ["from": "referral", "to": owner]))
    XCTAssertFalse(tx.isMyReferrer)
    XCTAssertEqual(tx.who, "referral")
  }
  func testSwapPreservesBothTokenAndAmountAssociations() throws {
    let tx = try mapped(Swap.self, item(.swap, swap))
    XCTAssertEqual(tx.fromTokenId, "XOR")
    XCTAssertEqual(tx.toTokenId, "VAL")
    XCTAssertEqual(tx.fromAmount.decimalValue, Decimal(string: "2.5"))
    XCTAssertEqual(tx.toAmount.decimalValue, Decimal(string: "7.25"))
  }
  func testUnknownSwapMarketFallsBackToSmart() throws {
    var fields = swap
    fields["selectedMarket"] = "unknown"
    XCTAssertEqual(try mapped(Swap.self, item(.swap, fields)).market, .smart)
  }
  func testDepositLiquidityKeepsAmountsWithTheirOriginalTokens() throws {
    let tx = try mapped(Liquidity.self, item(.depositLiquidity, liquidity))
    XCTAssertEqual(tx.firstTokenId, "XOR")
    XCTAssertEqual(tx.firstAmount.decimalValue, Decimal(string: "2.5"))
    XCTAssertEqual(tx.secondTokenId, "VAL")
    XCTAssertEqual(tx.secondAmount.decimalValue, Decimal(string: "7.25"))
    XCTAssertEqual(tx.type, .add)
  }
  func testWithdrawLiquidityKeepsAmountsWithTheirOriginalTokens() throws {
    let tx = try mapped(Liquidity.self, item(.withdrawLiquidity, liquidity))
    XCTAssertEqual(tx.firstTokenId, "XOR")
    XCTAssertEqual(tx.secondTokenId, "VAL")
    XCTAssertEqual(tx.type, .withdraw)
  }
  func testFarmDepositUsesTheAccountWhoseHistoryWasRequested() throws {
    let tx = try mapped(FarmLiquidity.self, item(.farmDeposit, farm))
    XCTAssertEqual(tx.sender, owner)
    XCTAssertEqual(tx.firstTokenId, "XOR")
    XCTAssertEqual(tx.secondTokenId, "VAL")
    XCTAssertEqual(tx.rewardTokenId, "PSWAP")
    XCTAssertEqual(tx.type, .add)
  }
  func testFarmWithdrawUsesTheRequestedAccountAndExactAmount() throws {
    let tx = try mapped(FarmLiquidity.self, item(.farmWithdraw, farm))
    XCTAssertEqual(tx.sender, owner)
    XCTAssertEqual(tx.amount.decimalValue, Decimal(string: "12.5"))
    XCTAssertEqual(tx.type, .withdraw)
  }
  func testRewardClaimUsesTheRequestedHistoryAccount() throws {
    let tx = try mapped(
      ClaimReward.self, item(.getRewards, ["amount": "3.25", "assetId": "PSWAP"]))
    XCTAssertEqual(tx.peer, owner)
    XCTAssertEqual(tx.rewardTokenId, "PSWAP")
    XCTAssertEqual(tx.amount.decimalValue, Decimal(string: "3.25"))
  }
  func testBatchDepositMapsItsNestedAmounts() throws {
    let tx = try mapped(Liquidity.self, item(.batchUtility, nested: [nested("depositLiquidity")]))
    XCTAssertEqual(tx.firstTokenId, "XOR")
    XCTAssertEqual(tx.secondTokenId, "VAL")
    XCTAssertEqual(tx.firstAmount.decimalValue, Decimal(string: "2.5"))
    XCTAssertEqual(tx.type, .add)
  }
  func testAtomicBatchDepositMapsItsNestedAmounts() throws {
    XCTAssertEqual(
      try mapped(Liquidity.self, item(.batchAllUtility, nested: [nested("depositLiquidity")])).type,
      .add)
  }
  func testBatchWithdrawalMapsItsNestedAmounts() throws {
    let tx = try mapped(Liquidity.self, item(.batchUtility, nested: [nested("withdrawLiquidity")]))
    XCTAssertEqual(tx.firstTokenId, "XOR")
    XCTAssertEqual(tx.secondAmount.decimalValue, Decimal(string: "7.25"))
    XCTAssertEqual(tx.type, .withdraw)
  }
  func testAtomicBatchWithdrawalMapsItsNestedAmounts() throws {
    XCTAssertEqual(
      try mapped(Liquidity.self, item(.batchAllUtility, nested: [nested("withdrawLiquidity")]))
        .type, .withdraw)
  }
  func testForeignNestedModuleCannotMasqueradeAsPoolLiquidity() throws {
    XCTAssertTrue(
      try mapper().map(items: [
        item(.batchUtility, nested: [nested("depositLiquidity", module: "unknown")])
      ]).isEmpty)
  }
  func testUnsupportedCallProducesNoFakeTransaction() throws {
    XCTAssertTrue(
      try mapper().map(items: [item(.init(moduleName: "system", callName: "remark"))]).isEmpty)
  }
  func testEmptyBatchProducesNoFakeLiquidity() throws {
    XCTAssertTrue(try mapper().map(items: [item(.batchUtility, nested: [])]).isEmpty)
  }
  func testMissingDataForKnownCallIsRejected() {
    for path in [
      KmmCallCodingPath.transfer, .bondReferralBalance, .unbondReferralBalance, .setReferral, .swap,
      .depositLiquidity, .withdrawLiquidity, .getRewards, .farmDeposit, .farmWithdraw,
    ] { XCTAssertThrowsError(try mapper().map(items: [item(path, nil)]), path.callName) }
  }
  func testEveryAmountBearingCallRejectsMalformedAmounts() {
    for path in [
      KmmCallCodingPath.transfer, .bondReferralBalance, .unbondReferralBalance, .getRewards,
      .farmDeposit, .farmWithdraw,
    ] {
      var f = transfer.merging(farm) { _, n in n }
      f["amount"] = "1trailing"
      XCTAssertThrowsError(try mapper().map(items: [item(path, f)]), path.callName)
    }
  }
  func testSwapValidatesTheSecondAmount() {
    var f = swap
    f["targetAssetAmount"] = "-1"
    XCTAssertThrowsError(try mapper().map(items: [item(.swap, f)]))
  }
  func testLiquidityValidatesTheSecondAmount() {
    var f = liquidity
    f["targetAssetAmount"] = "NaN"
    XCTAssertThrowsError(try mapper().map(items: [item(.depositLiquidity, f)]))
  }
  func testMappingPreservesSourceOrderWithoutDroppingKnownRows() throws {
    let rows = try mapper().map(items: [
      item(.transfer, transfer), item(.getRewards, ["amount": "1", "assetId": "PSWAP"]),
    ])
    XCTAssertEqual(rows.count, 2)
    XCTAssertTrue(rows[0] is TransferTransaction)
    XCTAssertTrue(rows[1] is ClaimReward)
  }
}

final class HistoryPageValidationTests: XCTestCase {
  private typealias Validator = PIHistoryCheckpointValidator

  private actor CheckpointCalls {
    private(set) var heights: [Int] = []
    private(set) var peak = 0
    private var active = 0

    func record(_ height: Int, until gate: TestGate?, started: XCTestExpectation?) async {
      heights.append(height)
      active += 1
      peak = max(peak, active)
      started?.fulfill()
      await gate?.passed()
      active -= 1
    }
  }

  private func history(_ heights: [Int], hash: String) throws -> [PIHistoryElement] {
    try heights.enumerated().map { index, height in
      PIHistoryElement(
        id: "row-\(index)", type: "TRANSFER", timestamp: 1, blockHash: hash, blockHeight: height,
        module: "assets", method: "transfer", address: "owner", networkFee: try PIQuantity("1"),
        execution: .object(["success": .bool(true)]), data: nil, dataFrom: nil, dataTo: nil,
        dataAssets: nil, callNames: nil, calls: nil)
    }
  }

  func testCheckpointChecksRefillFreeSlotsAndValidateEachDistinctHeightOnce() async throws {
    let hash = "0x" + String(repeating: "1", count: 64)
    let rows = try history(Array(1...23) + [3, 9], hash: hash)
    let calls = CheckpointCalls()
    let slow = TestGate()
    let first = expectation(description: "Seven slow heights started")
    first.expectedFulfillmentCount = 7
    let last = expectation(description: "The eighth slot reaches the indexed checkpoint")
    let check = Task {
      try await Validator.validate(rows, expectedAddress: "owner", finalizedCheckpoint: 24,
                                   indexedCheckpointHash: hash) { height in
        await calls.record(height, until: height <= 7 ? slow : nil,
                           started: height <= 7 ? first : (height == 24 ? last : nil))
        return hash
      }
    }
    await fulfillment(of: [first, last], timeout: 5)
    slow.open()
    try await check.value
    let heights = await calls.heights
    let peak = await calls.peak
    XCTAssertEqual(heights.sorted(), Array(1...24))
    XCTAssertLessThanOrEqual(peak, 8)
  }

  func testCancellationStopsCheckpointRefillsEvenIfTheResolverReturnsSuccess() async throws {
    let hash = "0x" + String(repeating: "1", count: 64)
    let rows = try history(Array(1...24), hash: hash)
    let calls = CheckpointCalls()
    let gate = TestGate()
    let started = expectation(description: "All eight slots occupied")
    started.expectedFulfillmentCount = 8
    let check = Task {
      try await Validator.validate(rows, expectedAddress: "owner", finalizedCheckpoint: 24) { height in
        await calls.record(height, until: gate, started: height <= 8 ? started : nil)
        return hash
      }
    }
    await fulfillment(of: [started], timeout: 5)
    check.cancel()
    gate.open()
    do {
      try await check.value
      XCTFail("Cancelled history passed validation")
    } catch is CancellationError {}
    let heights = await calls.heights
    XCTAssertEqual(heights.sorted(), Array(1...8))
  }

  func testMismatchAtRefilledHeightCancelsOutstandingBlockRequest() async throws {
    let hash = "0x" + String(repeating: "1", count: 64)
    let rows = try history(Array(1...9), hash: hash)
    let session = PIStubIndexerProtocol.session()
    defer { session.invalidateAndCancel(); PIStubIndexerProtocol.uninstall() }
    let engine = Sora2BoundedHTTPJSONRPCEngine(
      nodeURL: try XCTUnwrap(URL(string: "https://rpc.test/")), session: session)
    defer { engine.disconnectIfNeeded() }
    let started = TestGate()
    let stopped = expectation(description: "The unfinished block hash request was cancelled")
    PIStubIndexerProtocol.install { _ in
      .init(body: "{", holdOpen: { started.open() }, onStop: { stopped.fulfill() })
    }
    let check = Task {
      try await Validator.validate(rows, expectedAddress: "owner", finalizedCheckpoint: 9) { height in
        if height == 1 {
          return try await PISoraHistoryBlockResolver.canonicalBlockHash(at: height, engine: engine)
        }
        if height == 9 {
          await started.passed()
          return "0x" + String(repeating: "2", count: 64)
        }
        return hash
      }
    }
    await fulfillment(of: [stopped], timeout: 5)
    started.open()
    session.invalidateAndCancel()
    do {
      try await check.value
      XCTFail("An invalid block hash qualified the page")
    } catch PIIndexerError.invalidChainIdentity {}
    XCTAssertEqual(PIStubIndexerProtocol.requests.count, 1)
  }

  func testCanonicalHistoryIdentifiersKeepSyntheticEventsSeparateFromPendingHashes() {
    let digits = String(repeating: "aB", count: 32)
    let canonical = "0x" + digits.lowercased()
    for hash in [digits, "0X" + digits, canonical] {
      XCTAssertEqual(Validator.canonicalHistoryIdentifier(hash), canonical)
      XCTAssertEqual(Validator.normalizedTransactionHash(hash), canonical)
    }
    XCTAssertEqual(Validator.normalizedBlockHash("0X" + digits), canonical)
    XCTAssertNil(Validator.normalizedBlockHash(digits))
    for id in [canonical + "-mint", "イベント-1", String(repeating: "é", count: 256)] {
      XCTAssertEqual(Validator.canonicalHistoryIdentifier(id), id)
      XCTAssertNil(Validator.normalizedTransactionHash(id))
    }
    let zero = String(repeating: "0", count: 64)
    for id in ["", zero, "0X" + zero, " " + digits, digits + "\n", "a\u{0}b",
               String(repeating: "é", count: 257)] {
      XCTAssertNil(Validator.canonicalHistoryIdentifier(id))
      XCTAssertNil(Validator.normalizedTransactionHash(id))
    }
  }

  func testConnectionChecksBoundsBeforeReadingIdentitiesAndStopsAtTheFirstDuplicate() {
    let page = PIConnection<String>(
      nodes: nil, edges: ["a", "a", "b"].map { .init(cursor: nil, node: $0) },
      pageInfo: .init(hasNextPage: false, hasPreviousPage: false, startCursor: nil, endCursor: nil),
      totalCount: 3)
    var visits = 0
    func validate(size: Int) throws {
      try PIIndexerClient.validateConnectionPage(
        page, requestedSize: size, hasPriorPage: false,
        itemIdentity: { id in
          visits += 1
          return id
        })
    }
    XCTAssertThrowsError(try validate(size: 2))
    XCTAssertEqual(visits, 0)
    visits = 0
    XCTAssertThrowsError(try validate(size: 3))
    XCTAssertEqual(visits, 2)
  }

  func testValidatedNodesAndEdgesKeepTheServerOrder() throws {
    let info = PIPageInfo(
      hasNextPage: false, hasPreviousPage: false, startCursor: nil, endCursor: nil)
    let rows = ["z", "a"]
    let pages = [
      PIConnection(nodes: rows, edges: nil, pageInfo: info, totalCount: rows.count),
      PIConnection<String>(
        nodes: nil, edges: rows.map { .init(cursor: nil, node: $0) },
        pageInfo: info, totalCount: rows.count),
    ]
    for page in pages {
      let values = try PIIndexerClient.validateConnectionPage(
        page, requestedSize: 10, hasPriorPage: false, itemIdentity: { $0 })
      XCTAssertEqual(values, rows)
    }
  }

  func testLaterHistoryPageCannotContainMoreRowsThanTheReportedTotal() throws {
    let rows = try JSONDecoder().decode(
      [PIHistoryElement].self, from: Data(#"[{"id":"first"},{"id":"second"}]"#.utf8))
    let page = PIConnection(
      nodes: rows, edges: nil,
      pageInfo: .init(hasNextPage: false, hasPreviousPage: true, startCursor: nil, endCursor: nil),
      totalCount: 1)
    XCTAssertThrowsError(try PIHistoryPageValidator.validate(page, hasPriorPage: true, pageSize: 10))
  }
}
