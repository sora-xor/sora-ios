import Foundation
import SSFUtils
import SoraFoundation
import SoraUIKit
// SPDX-License-Identifier: Apache-2.0
import UIKit
import XCTest

@testable import SoraPassport

@MainActor
final class SwapEditorFlowTests: XCTestCase {
  private var fixtures = [SwapEditorFixture]()
  private func make() -> SwapEditorFixture {
    let f = SwapEditorFixture()
    fixtures.append(f)
    return f
  }
  override func tearDown() {
    fixtures.forEach { $0.fees.releaseAll() }
    fixtures.removeAll()
    super.tearDown()
  }
  private func settle() async { try? await Task.sleep(nanoseconds: 30_000_000) }
  private func ready(_ f: SwapEditorFixture, amount: String = "2000000") async {
    let done = expectation(description: "quote and fee ready")
    f.model.updateDetails(
      params: f.params, quote: SwapValues(amount: amount, route: [f.xor, f.val]), dexId: 0
    ) { done.fulfill() }
    await fulfillment(of: [done], timeout: 1)
  }
  private func waitFees(_ f: SwapEditorFixture, _ count: Int) async {
    for _ in 0..<100 {
      if f.fees.count >= count { return }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    XCTAssertEqual(f.fees.count, count)
  }
  func testLatePricesCannotReplaceTheLatestSwapValues() async throws {
    let f = make()
    let prices = HeldEditorPrices()
    f.model.fiatService = prices
    await ready(f)
    await prices.waitForStart()
    await ready(f)
    await prices.waitForStart(count: 2)
    await prices.completeLast([
      PIExactFiatData(id: f.xor, priceUsd: try PIQuantity("3")),
      PIExactFiatData(id: f.val, priceUsd: try PIQuantity("4"))
    ])
    let deadline = Date().addingTimeInterval(2)
    while f.view.firstFiat != "$3" && Date() < deadline {
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    await prices.complete([])
    await settle()
    XCTAssertEqual(f.view.firstFiat, "$3")
    XCTAssertEqual(f.view.secondFiat, "$8")
    XCTAssertEqual(f.model.amounts?.toAmount, 2)
  }
  func testCheckingThePairDoesNotRereadItsOwnFeeBalance() {
    let f = make()
    f.balances.reads = []
    f.model.updateAssetsBalance()
    XCTAssertEqual(f.balances.reads, [f.xor, f.val])
    f.model.firstAssetId = f.pswap
    f.balances.reads = []
    _ = f.model.funds
    XCTAssertEqual(f.balances.reads, [f.xor])
  }
  func testFirstAmountWarningUsesTheNewBalanceOfTheReceivedFeeToken() async {
    let f = make()
    f.model.firstAssetId = f.val
    f.model.secondAssetId = f.xor
    f.model.inputedFirstAmount = 1
    let params = PolkaswapMainInteractorQuoteParams(
      fromAssetId: f.val, toAssetId: f.xor, amount: "1000000", swapVariant: .desiredInput,
      liquiditySources: [], filterMode: .disabled)
    let quote = SwapValues(amount: "500000000000000000", route: [f.val, f.xor])
    f.model.didLoadQuote(quote, dexId: 0, params: params)
    await awaitAmounts(f)
    XCTAssertTrue(f.view.enabled)
    f.balances.values[f.xor] = 0
    f.model.updateAssetsBalance()
    XCTAssertFalse(f.view.enabled)
    XCTAssertEqual(f.model.funds.shortfall, .feeAsset)
    XCTAssertEqual(f.view.firstFiat, R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale))
    f.balances.values[f.xor] = 1
    f.model.updateAssetsBalance()
    XCTAssertNil(f.model.funds.shortfall)
    XCTAssertEqual(f.view.firstFiat, "")
  }
  func testFirstLoadSelectsTheRequestedPairAndSubscribesToBalances() async {
    let f = make()
    f.model.viewDidLoad()
    await settle()
    XCTAssertEqual(f.model.firstAssetId, f.xor)
    XCTAssertEqual(f.model.secondAssetId, f.val)
    XCTAssertEqual(f.balances.additions, 1)
    XCTAssertNotNil(f.model.middleButtonActionHandler)
    XCTAssertEqual(f.model.selectedMarket, .smart)
  }
  func testInitialLoadDoesNotEnableReviewBeforeAQuote() async {
    let f = make()
    f.model.viewDidLoad()
    await settle()
    XCTAssertFalse(f.view.enabled)
    XCTAssertNil(f.model.amounts)
  }
  func testInputPercentageReservesTheNetworkFee() async {
    let f = make()
    await ready(f)
    f.model.focusedField = .one
    f.model.didSelect(variant: 1)
    XCTAssertEqual(f.model.inputedFirstAmount, 9)
    XCTAssertEqual(f.view.firstText, "9")
  }
  func testInputPercentageClampsToZeroWhenFeeExceedsSelectedBalance() async {
    let f = make()
    f.fees.value = 20
    await ready(f)
    f.model.focusedField = .one
    f.model.didSelect(variant: 1)
    XCTAssertEqual(f.model.inputedFirstAmount, 0)
  }
  func testOutputPercentageUsesTheOutputTokensPrecision() async {
    let f = make()
    f.balances.values[f.val] = Decimal(string: "1.23456789")!
    f.model.updateAssetsBalance()
    f.model.focusedField = .two
    f.model.didSelect(variant: 1)
    XCTAssertEqual(
      f.view.secondText,
      NumberFormatter.inputedAmoutFormatter(with: 6).stringFromDecimal(f.model.inputedSecondAmount))
  }
  func testZeroInputBalanceDoesNotReplaceTheEnteredAmount() {
    let f = make()
    f.balances.values[f.xor] = 0
    f.model.updateAssetsBalance()
    f.model.inputedFirstAmount = 3
    f.model.didSelect(variant: 1)
    XCTAssertEqual(f.model.inputedFirstAmount, 3)
  }
  func testMissingInputBalanceCannotRetainAnotherWalletsOldBalance() {
    let f = make()
    f.balances.values[f.xor] = nil
    f.model.processBalance(data: [])
    XCTAssertEqual(f.model.firstAssetBalance.balance.decimalValue, 0)
  }
  func testMissingOutputBalanceCannotRetainTheOldBalance() {
    let f = make()
    f.balances.values[f.val] = nil
    f.model.processBalance(data: [])
    XCTAssertEqual(f.model.secondAssetBalance.balance.decimalValue, 0)
  }
  func testInputAssetSelectionExcludesTheCurrentOutput() {
    let f = make()
    f.model.choiсeBaseAssetButtonTapped()
    XCTAssertEqual(f.routes.assetLists.last, [f.xor, f.pswap])
    XCTAssertEqual(f.routes.currentAssetId, f.xor)
  }
  func testOutputAssetSelectionExcludesTheCurrentInput() {
    let f = make()
    f.model.choiсeTargetAssetButtonTapped()
    XCTAssertEqual(f.routes.assetLists.last, [f.val, f.pswap])
    XCTAssertEqual(f.routes.currentAssetId, f.val)
  }
  func testSelectingAnInputAssetUpdatesThePairAndRequestsAPath() {
    let f = make()
    f.model.choiсeBaseAssetButtonTapped()
    f.routes.assetCompletion?(f.pswap)
    XCTAssertEqual(f.model.firstAssetId, f.pswap)
    XCTAssertEqual(f.interactor.paths.last?.0, f.pswap)
    XCTAssertEqual(f.interactor.paths.last?.1, f.val)
  }
  func testSelectingAnOutputAssetUpdatesThePair() {
    let f = make()
    f.model.choiсeTargetAssetButtonTapped()
    f.routes.assetCompletion?(f.pswap)
    XCTAssertEqual(f.model.secondAssetId, f.pswap)
  }
  func testCurrentPathSuccessLoadsItsMarketSources() {
    let f = make()
    f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: true)
    XCTAssertEqual(f.interactor.markets.count, 1)
    XCTAssertEqual(f.interactor.markets.first?.0, f.xor)
    XCTAssertTrue(f.view.marketLoading)
  }
  func testObsoletePathSuccessDoesNotLoadMarketSourcesForAnotherPair() {
    let f = make()
    f.model.didCheckPath(fromAssetId: f.val, toAssetId: f.pswap, isAvailable: true)
    XCTAssertTrue(f.interactor.markets.isEmpty)
  }
  func testObsoletePathFailureDoesNotDisableTheCurrentPair() {
    let f = make()
    f.view.enabled = true
    f.model.didCheckPath(fromAssetId: f.val, toAssetId: f.pswap, isAvailable: false)
    XCTAssertTrue(f.view.enabled)
  }
  func testCurrentPathFailureDisablesReview() {
    let f = make()
    f.view.enabled = true
    f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: false)
    XCTAssertFalse(f.view.enabled)
  }
  func testEmptyInputAmountIsNotReady() {
    let f = make()
    f.model.inputedFirstAmount = 0
    XCTAssertFalse(f.model.updateButtonState())
  }
  func testNegativeInputAmountIsNotReady() {
    let f = make()
    f.model.inputedFirstAmount = -1
    XCTAssertFalse(f.model.updateButtonState())
  }
  func testSameAssetPairIsNotReady() {
    let f = make()
    f.model.secondAssetId = f.xor
    XCTAssertFalse(f.model.updateButtonState())
  }
  func testReviewBeforeQuoteDoesNotOpenConfirmation() {
    let f = make()
    f.model.reviewButtonTapped()
    XCTAssertTrue(f.routes.reviews.isEmpty)
  }
  func testReadyReviewCarriesTheExactPairAmountsAndFee() async {
    let f = make()
    await ready(f)
    f.model.reviewButtonTapped()
    XCTAssertEqual(f.routes.reviews.count, 1)
    XCTAssertEqual(f.routes.reviews.first?.0, f.xor)
    XCTAssertEqual(f.routes.reviews.first?.1, f.val)
    XCTAssertEqual(f.routes.reviews.first?.2, 1)
    XCTAssertEqual(f.routes.reviews.first?.3, 2)
    XCTAssertEqual(f.routes.reviews.first?.4, 1)
  }
  func testReviewRechecksBalanceChangesBeforePresentingConfirmation() async {
    let f = make()
    await ready(f)
    f.balances.values[f.xor] = 0
    f.model.reviewButtonTapped()
    XCTAssertTrue(f.routes.reviews.isEmpty)
  }
  func testInvalidNetworkFeeCannotOpenReview() async {
    let f = make()
    f.fees.value = 0
    await ready(f)
    f.model.reviewButtonTapped()
    XCTAssertTrue(f.routes.reviews.isEmpty)
  }
  func testFailedQuoteClearsThePreviousReviewData() async {
    let f = make()
    await ready(f)
    f.model.didLoadQuote(nil, dexId: 0, params: f.params)
    f.model.reviewButtonTapped()
    XCTAssertTrue(f.routes.reviews.isEmpty)
    XCTAssertFalse(f.view.enabled)
  }
  func testMalformedReplacementClearsReviewAndRecoversOnTheNextQuote() async {
    let f = make()
    await quoted(f)
    XCTAssertTrue(f.view.enabled)
    f.view.loading = true
    f.model.didLoadQuote(SwapValues(amount: "invalid", route: [f.xor, f.val]), dexId: 0, params: f.params)
    await settle()
    XCTAssertEqual(f.view.loading, false)
    XCTAssertNil(f.model.amounts)
    XCTAssertFalse(f.view.enabled)
    f.model.reviewButtonTapped()
    XCTAssertTrue(f.routes.reviews.isEmpty)
    await quoted(f)
    XCTAssertTrue(f.view.enabled)
    XCTAssertEqual(f.model.amounts?.toAmount, 2)
  }
  func testImpactIsVisibleWithTheLimitAndClearsOnAQuoteWithoutAReference() async throws {
    let f = make()
    let done = expectation(description: "quote with reference")
    let quote = SwapValues(amount: "1800000", route: [f.xor, f.val], amountWithoutImpact: "2000000")
    f.model.updateDetails(params: f.params, quote: quote, dexId: 0) { done.fulfill() }
    await fulfillment(of: [done], timeout: 3)
    let title = WalletUX.text("Price impact")
    let impact = try XCTUnwrap(f.model.details.first { $0.title == title })
    XCTAssertFalse(impact.isSecondaryQuoteDetail)
    XCTAssertNotNil(impact.infoHandler)
    XCTAssertEqual(impact.assetAmountText.text, "-10%")
    XCTAssertTrue(f.model.details.contains { $0.swapRole == .limit })
    await ready(f)
    XCTAssertEqual(f.model.details.first { $0.title == title }?.assetAmountText.text, "—")
  }
  func testOlderFeeCompletionCannotReplaceTheNewerQuote() async {
    let f = make()
    f.fees.holding = true
    f.model.updateDetails(
      params: f.params, quote: SwapValues(amount: "2000000", route: [f.xor, f.val]), dexId: 0)
    await waitFees(f, 1)
    f.model.updateDetails(
      params: f.params, quote: SwapValues(amount: "3000000", route: [f.xor, f.val]), dexId: 0)
    await waitFees(f, 2)
    f.fees.release(1)
    await settle()
    XCTAssertEqual(f.model.amounts?.toAmount, 3)
    f.fees.release(0)
    await settle()
    XCTAssertEqual(f.model.amounts?.toAmount, 3)
  }
  func testQuoteCompletingAfterAnAssetChangeIsDiscarded() async {
    let f = make()
    f.fees.holding = true
    f.model.updateDetails(
      params: f.params, quote: SwapValues(amount: "2000000", route: [f.xor, f.val]), dexId: 0)
    await waitFees(f, 1)
    f.model.secondAssetId = f.pswap
    f.fees.release(0)
    await settle()
    XCTAssertNil(f.model.amounts)
  }
  func testQuoteCompletingAfterTheInputAmountChangesIsDiscarded() async {
    let f = make()
    f.fees.holding = true
    f.model.updateDetails(
      params: f.params, quote: SwapValues(amount: "2000000", route: [f.xor, f.val]), dexId: 0)
    await waitFees(f, 1)
    f.model.inputedFirstAmount = 2
    f.fees.release(0)
    await settle()
    XCTAssertNil(f.model.amounts)
  }
  func testReviewSaysToEnterAnAmountWhileThereIsNone() async {
    let f = make()
    f.model.inputedFirstAmount = 0
    f.model.loadQuote()
    XCTAssertFalse(f.view.enabled)
    XCTAssertEqual(f.view.hints.last ?? nil, SwapReviewBlocker.enterAmount.text)
  }
  /// A quote for the request on screen, as the node delivers it: Review comes on once its fee is in.
  private func quoted(_ f: SwapEditorFixture) async {
    f.model.didLoadQuote(SwapValues(amount: "2000000", route: [f.xor, f.val]), dexId: 0, params: f.params)
    for _ in 0..<200 where !f.view.enabled { try? await Task.sleep(nanoseconds: 10_000_000) }
  }
  func testReviewSaysNothingOnceItCanBePressed() async {
    let f = make()
    await quoted(f)
    XCTAssertTrue(f.view.enabled)
    XCTAssertEqual(f.view.hints.last ?? "not said", nil)
    XCTAssertNil(f.model.reviewBlocker)
  }
  func testReviewNamesTheTokenThatIsShort() async {
    let f = make()
    f.balances.values[f.xor] = Decimal(string: "0.5")!
    f.model.updateAssetsBalance()
    f.model.loadQuote()
    XCTAssertFalse(f.view.enabled)
    XCTAssertEqual(f.view.hints.last ?? nil, SwapReviewBlocker.insufficientBalance(symbol: "XOR").text)
  }
  func testAKeystrokeThatChangesNothingLeavesReviewOn() async {
    let f = make()
    await quoted(f)
    XCTAssertTrue(f.view.enabled)
    f.view.enabled = false  // the screen turns Review off at each keystroke
    f.model.inputedFirstAmount = 1
    f.model.recalculate(field: .one)
    XCTAssertTrue(f.view.enabled)
  }
  func testAKeystrokeThatChangesTheAmountKeepsReviewOffUntilItsQuote() async {
    let f = make()
    await quoted(f)
    f.view.enabled = false
    f.model.inputedFirstAmount = 2
    f.model.recalculate(field: .one)
    XCTAssertFalse(f.view.enabled)
    XCTAssertEqual(f.view.hints.last ?? nil, SwapReviewBlocker.fetchingQuote.text)
  }
  func testTheSameFundsRuleDecidesReviewAndItsReason() async {
    let f = make()
    await quoted(f)
    XCTAssertTrue(f.view.enabled)
    XCTAssertNil(f.model.funds.shortfall)
    f.balances.values[f.xor] = 0
    f.model.updateAssetsBalance()
    XCTAssertEqual(f.model.funds.shortfall, .source)
    XCTAssertFalse(f.view.enabled)
  }
  func testReverseActionSwapsTokensAndMovesFocusToTheOtherAmount() async {
    let f = make()
    f.model.viewDidLoad()
    await settle()
    f.model.focusedField = .one
    f.model.inputedFirstAmount = 3
    f.model.middleButtonActionHandler?()
    XCTAssertEqual(f.model.firstAssetId, f.val)
    XCTAssertEqual(f.model.secondAssetId, f.xor)
    XCTAssertEqual(f.view.focused, .two)
    XCTAssertEqual(f.model.inputedSecondAmount, 3)
  }
}
private final class SwapEditorFixture {
  let xor = WalletAssetId.xor.rawValue, val = WalletAssetId.val.rawValue,
    pswap = WalletAssetId.pswap.rawValue
  let assets = SwapEditorAssets(), balances = SwapEditorBalances(), fees = SwapEditorFees(),
    interactor = SwapEditorInteractor(), routes = SwapEditorRoutes(), view = SwapEditorView(),
    fiat = SwapEditorFiat()
  let model: SwapViewModel
  var params: PolkaswapMainInteractorQuoteParams {
    .init(
      fromAssetId: xor, toAssetId: val, amount: "1000000000000000000", swapVariant: .desiredInput,
      liquiditySources: [], filterMode: .disabled)
  }
  init() {
    model = SwapViewModel(
      selectedTokenId: xor, selectedSecondTokenId: val, wireframe: routes, fiatService: fiat,
      assetManager: assets, detailsFactory: DetailViewModelFactory(assetManager: assets),
      eventCenter: EventCenter(), interactor: interactor, networkFacade: nil,
      assetsProvider: balances, lpServiceFee: SwapEditorLPFee(), polkaswapNetworkFacade: nil,
      marketCapService: SwapEditorMarket(), feeProvider: fees)
    model.view = view
    model.firstAssetId = xor
    model.secondAssetId = val
    model.inputedFirstAmount = 1
  }
}
private final class SwapEditorBalances: AssetProviderProtocol {
  var values: [String: Decimal] = [
    WalletAssetId.xor.rawValue: 10, WalletAssetId.val.rawValue: 20,
    WalletAssetId.pswap.rawValue: 30,
  ]
  var additions = 0
  var reads: [String] = []
  func getBalances(with assetIds: [String]) -> [BalanceData] {
    reads.append(contentsOf: assetIds)
    return assetIds.compactMap { id in
      values[id].map { BalanceData(identifier: id, balance: AmountDecimal(value: $0)) }
    }
  }
  func add(observer: AssetProviderObserverProtocol) { additions += 1 }
  func remove(observer: AssetProviderObserverProtocol) {}
}
private final class SwapEditorFees: FeeProviderProtocol {
  var value: Decimal = 1, holding = false
  private let lock = NSLock()
  private var completions = [CheckedContinuation<Decimal, Never>?]()
  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return completions.count
  }
  func releaseAll() {
    lock.lock()
    let pending = completions
    completions = []
    lock.unlock()
    pending.forEach { $0?.resume(returning: value) }
  }
  func release(_ index: Int) {
    lock.lock()
    guard completions.indices.contains(index) else {
      lock.unlock()
      XCTFail("Missing pending fee request")
      return
    }
    let completion = completions[index]
    completions[index] = nil
    lock.unlock()
    completion?.resume(returning: value)
  }
  func getFee(for type: TransactionType, completion: @escaping (Decimal) -> Void) {
    completion(value)
  }
  func getFee(for type: InputRewardAmountType, completion: @escaping (Decimal) -> Void) {
    completion(value)
  }
  func getFee(for call: any RuntimeCallable) async -> Decimal { value }
  func getFee(for type: TransactionType) async -> Decimal {
    guard holding else { return value }
    return await withCheckedContinuation { continuation in
      lock.lock()
      completions.append(continuation)
      lock.unlock()
    }
  }
}
private actor SwapEditorFiat: FiatServiceProtocol {
  func getFiat() async -> [PIExactFiatData] { [] }
}
private final class SwapEditorMarket: MarketCapServiceProtocol {
  func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] }
}
private final class SwapEditorLPFee: LPFeeServiceProtocol {
  func getLpfee(with dex: UInt32) -> String { "0.3%" }
}

private final class SwapEditorAssets: AssetManagerProtocol {
  static var networkAssets: [AssetInfo] = []
  let assets = [(WalletAssetId.xor, "XOR"), (.val, "VAL"), (.pswap, "PSWAP")].map {
    AssetInfo(
      id: $0.0.rawValue, symbol: $0.1, chainId: "", precision: $0.0 == .val ? 6 : 18, icon: nil,
      displayName: $0.1, visible: true)
  }
  /// Tokens whose metadata the wallet does not have yet.
  var unknown: Set<String> = []
  func assetInfo(for identifier: String) -> AssetInfo? {
    unknown.contains(identifier) ? nil : assets.first { $0.identifier == identifier }
  }
  func getAssetList() -> [AssetInfo]? { assets }
  func updateAssetList(_ list: [AssetInfo]) {}
  func saveAssetList(_ list: [AssetInfo]) {}
  func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
  func visibleCount() -> UInt { 3 }
  func setup(for accountSettings: SelectedWalletSettings) {}
}
private final class SwapEditorInteractor: PolkaswapMainInteractorInputProtocol {
  private let quoteLock = NSLock()
  private var capturedQuotes = [PolkaswapMainInteractorQuoteParams]()
  var quotes: [PolkaswapMainInteractorQuoteParams] { quoteLock.lock(); defer { quoteLock.unlock() }; return capturedQuotes }
  var paths = [(String, String)](), markets = [(String, String)]()
  func networkFeeValue(completion: @escaping (Decimal) -> Void) { completion(1) }
  func checkIsPathAvailable(fromAssetId: String, toAssetId: String) {
    paths.append((fromAssetId, toAssetId))
  }
  func loadMarketSources(fromAssetId: String, toAssetId: String) {
    markets.append((fromAssetId, toAssetId))
  }
  func quote(params: PolkaswapMainInteractorQuoteParams) { quoteLock.lock(); capturedQuotes.append(params); quoteLock.unlock() }
  func loadBalance(asset: AssetInfo) {}
  func unsubscribePoolXYK() {}
  func unsubscribePoolTBC() {}
  func subscribePoolXYK(assetId1: String, assetId2: String) {}
  func subscribePoolTBC(assetId: String) {}
  func setup() {}
  func stop() {}
}
private final class SwapEditorView: UIViewController, LiquidityViewProtocol {
  var firstText = "", secondText = "", enabled = false, marketLoading = false,
    focused: FocusedField?
  func update(details: [DetailViewModel]) {}
  func updateFirstAsset(balance: String) {}
  func updateSecondAsset(balance: String) {}
  func updateFirstAsset(symbol: String, image: UIImage?) {}
  func updateSecondAsset(symbol: String, image: UIImage?) {}
  var firstFiat = "", secondFiat = ""
  func updateFirstAsset(fiatText: String) { firstFiat = fiatText }
  func updateSecondAsset(fiatText: String) { secondFiat = fiatText }
  func updateFirstAsset(
    state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor
  ) {}
  func updateSecondAsset(
    state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor
  ) {}
  func update(slippageTolerance: String) {}
  func update(selectedMarket: String) {}
  func updateMiddleButton(isEnabled: Bool) {}
  func set(firstAmountText: String) { firstText = firstAmountText }
  func set(secondAmountText: String) { secondText = secondAmountText }
  func setupButton(isEnabled: Bool) { enabled = isEnabled }
  func setAccessoryView(isHidden: Bool) {}
  func setupMarketButton(isLoadingState: Bool) { marketLoading = isLoadingState }
  func focus(field: FocusedField) { focused = field }
  var loading: Bool?
  func update(isNeedLoadingState: Bool) { loading = isNeedLoadingState }
  func updateReviewButton(title: String) {}
  func updateFirstLiquidityWarinignView(model: WarningViewModel) {}
  func updateWarinignView(model: WarningViewModel) {}
  var hints = [String?]()
  func updateReviewHint(_ text: String?, isWaiting: Bool, isProblem: Bool, isRenewal: Bool) { hints.append(text) }
}

private final class SwapEditorRoutes: LiquidityWireframeProtocol {
  var slippages = [PolkaswapSlippage](), slippageCompletion: ((PolkaswapSlippage) -> Void)?
  var offeredMarkets = [[LiquiditySourceType]](), selectedMarkets = [LiquiditySourceType](), marketCompletion: ((LiquiditySourceType) -> Void)?
  var alerts = [(String?, String?, String?)](), alertHosts = [UIViewController?]()
  func present(message: String?, title: String?, closeAction: String?, from view: ControllerBackedProtocol?) {
    alerts.append((message, title, closeAction)); alertHosts.append(view?.controller)
  }
  var currentAssetId: String?
  var assetLists = [[String]](), assetCompletion: ((String) -> Void)?,
    reviews = [(String, String, Decimal, Decimal, Decimal)]()
  func showChoiсeBaseAsset(
    on controller: UIViewController?,
    assetManager: AssetManagerProtocol,
    fiatService: FiatServiceProtocol,
    assetViewModelFactory: AssetViewModelFactory,
    assetsProvider: AssetProviderProtocol?,
    assetIds: [String],
    marketCapService: MarketCapServiceProtocol,
    completion: @escaping (String) -> Void
  ) {
    currentAssetId = assetViewModelFactory.selectedAssetId
    assetLists.append(assetIds)
    assetCompletion = completion
  }

  func showSlippageTolerance(
    on controller: UINavigationController?,
    currentLocale: PolkaswapSlippage,
    completion: @escaping (PolkaswapSlippage) -> Void
  ) { slippages.append(currentLocale); slippageCompletion = completion }

  func showChoiсeMarket(
    on controller: UINavigationController?,
    selectedMarket: LiquiditySourceType,
    markets: [LiquiditySourceType],
    completion: @escaping (LiquiditySourceType) -> Void
  ) { offeredMarkets.append(markets); selectedMarkets.append(selectedMarket); marketCompletion = completion }

  func showSupplyLiquidityConfirmation(
    on controller: UINavigationController?,
    baseAssetId: String,
    targetAssetId: String,
    fiatService: FiatServiceProtocol,
    poolsService: PoolsServiceInputProtocol,
    assetManager: AssetManagerProtocol,
    firstAssetAmount: Decimal,
    secondAssetAmount: Decimal,
    slippageTolerance: PolkaswapSlippage,
    details: [DetailViewModel],
    transactionType: TransactionType,
    fee: Decimal,
    operationFactory: WalletNetworkOperationFactoryProtocol,
    feeChangeHandler: @escaping () -> Void
  ) {}

  func showRemoveLiquidityConfirmation(
    on controller: UINavigationController?,
    poolInfo: PoolInfo,
    poolsService: PoolsServiceInputProtocol,
    assetManager: AssetManagerProtocol,
    firstAssetAmount: Decimal,
    secondAssetAmount: Decimal,
    slippageTolerance: PolkaswapSlippage,
    details: [DetailViewModel],
    fee: Decimal,
    operationFactory: WalletNetworkOperationFactoryProtocol,
    feeChangeHandler: @escaping () -> Void,
    completionHandler: (() -> Void)?
  ) {}

  func showSwapConfirmation(
    on controller: UINavigationController?,
    baseAssetId: String,
    targetAssetId: String,
    assetManager: AssetManagerProtocol,
    eventCenter: EventCenterProtocol,
    firstAssetAmount: Decimal,
    secondAssetAmount: Decimal,
    slippageTolerance: PolkaswapSlippage,
    market: LiquiditySourceType,
    details: [DetailViewModel],
    amounts: SwapQuoteAmounts,
    fee: Decimal,
    swapVariant: SwapVariant,
    networkFacade: WalletNetworkOperationFactoryProtocol?,
    minMaxValue: Decimal,
    dexId: UInt32,
    quoteParams: PolkaswapMainInteractorQuoteParams,
    assetsProvider: AssetProviderProtocol?,
    fiatData: [PIExactFiatData],
    polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol?
  ) { reviews.append((baseAssetId, targetAssetId, firstAssetAmount, secondAssetAmount, fee)) }
}

extension SwapEditorFlowTests {
    private func awaitQuote(_ f: SwapEditorFixture, count: Int = 1) async throws -> PolkaswapMainInteractorQuoteParams {
        let deadline = Date().addingTimeInterval(3)
        while f.interactor.quotes.count < count && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        return try XCTUnwrap(f.interactor.quotes.last)
    }
    func testCurrentMarketDiscoveryBuildsAnExactInputQuote() async throws {
        let f = make(); f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        let quote = try await awaitQuote(f)
        XCTAssertEqual(quote.fromAssetId, f.xor); XCTAssertEqual(quote.toAssetId, f.val)
        XCTAssertEqual(quote.amount, "1000000000000000000"); XCTAssertEqual(quote.swapVariant, .desiredInput)
        XCTAssertEqual(quote.filterMode, .disabled); XCTAssertEqual(quote.liquiditySources, [LiquiditySourceType.xyk.rawValue])
        XCTAssertFalse(f.view.marketLoading)
    }
    func testExactOutputQuoteUsesTheRequestedTokensPrecision() async throws {
        let f = make(); f.model.swapVariant = .desiredOutput; f.model.inputedSecondAmount = Decimal(string: "1.234567")!
        f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        let quote = try await awaitQuote(f)
        XCTAssertEqual(quote.amount, "1234567"); XCTAssertEqual(quote.swapVariant, .desiredOutput)
    }
    func testExplicitMarketQuoteEnablesTheSelectedSourceFilter() async throws {
        let f = make(); f.model.selectedMarket = .tbc
        f.model.didLoadMarketSources([LiquiditySourceType.tbc.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        let quote = try await awaitQuote(f)
        XCTAssertEqual(quote.filterMode, .allowSelected); XCTAssertEqual(quote.liquiditySources, [LiquiditySourceType.tbc.rawValue])
    }
    func testAChosenMarketIsQuotedOnThatMarketAloneWhenSeveralAreListed() async throws {
        let f = make(); f.model.selectedMarket = .tbc
        f.model.didLoadMarketSources(
            [LiquiditySourceType.xyk.rawValue, LiquiditySourceType.tbc.rawValue], fromAssetId: f.xor, toAssetId: f.val
        )
        let quote = try await awaitQuote(f)
        XCTAssertEqual(quote.filterMode, .allowSelected); XCTAssertEqual(quote.liquiditySources, [LiquiditySourceType.tbc.rawValue])
    }
    func testObsoleteMarketDiscoveryDoesNotChangeTheCurrentMarketOrScheduleAQuote() async {
        let f = make(); f.view.marketLoading = true
        f.model.didLoadMarketSources([LiquiditySourceType.tbc.rawValue], fromAssetId: f.val, toAssetId: f.pswap)
        await settle(); XCTAssertFalse(f.model.marketSourcer?.isLoaded() == true)
        XCTAssertTrue(f.interactor.quotes.isEmpty); XCTAssertTrue(f.view.marketLoading)
    }
    func testMissingMarketSourceCannotProcessADiscoveryResult() {
        let f = make(); f.model.marketSourcer = nil
        f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        XCTAssertTrue(f.interactor.quotes.isEmpty)
    }
    func testMarketRemovalSelectsTheLastAvailableSource() {
        let f = make(); let sources = SwapMarketSourcer(fromAssetId: f.xor, toAssetId: f.val)
        sources.setMarketSources([.xyk, .tbc]); f.model.marketSourcer = sources; f.model.selectedMarket = .smart
        f.model.updateSelectedMarketSourceIfNecessary(); XCTAssertEqual(f.model.selectedMarket, .tbc)
    }
    func testEmptyOrMissingMarketListFallsBackWithoutEnablingReview() {
        let f = make(); let sources = SwapMarketSourcer(fromAssetId: f.xor, toAssetId: f.val)
        sources.setMarketSources([]); f.model.marketSourcer = sources; f.model.selectedMarket = .tbc
        f.model.updateSelectedMarketSourceIfNecessary(); XCTAssertEqual(f.model.selectedMarket, .smart)
        XCTAssertFalse(f.model.updateButtonState()); XCTAssertFalse(f.view.enabled)
        f.model.marketSourcer = nil; f.model.updateSelectedMarketSourceIfNecessary(); XCTAssertEqual(f.model.selectedMarket, .smart)
    }
    func testSlippagePickerReceivesTheCurrentValueAndAppliesItsResult() throws {
        let f = make(); let chosen = try XCTUnwrap(PolkaswapSlippage(basisPoints: 125))
        f.model.changeSlippageTolerance(); XCTAssertEqual(f.routes.slippages, [.defaultValue])
        try XCTUnwrap(f.routes.slippageCompletion)(chosen); XCTAssertEqual(f.model.slippageTolerance, chosen)
    }
    func testMarketPickerOffersOnlySmartAndBondingCurveSources() throws {
        let f = make(); let sources = SwapMarketSourcer(fromAssetId: f.xor, toAssetId: f.val)
        sources.setMarketSources([.xyk, .tbc, .smart]); f.model.marketSourcer = sources
        f.model.changeMarket(); XCTAssertEqual(f.routes.offeredMarkets, [[.tbc, .smart]])
        XCTAssertEqual(f.routes.selectedMarkets, [.smart]); try XCTUnwrap(f.routes.marketCompletion)(.tbc)
        XCTAssertEqual(f.model.selectedMarket, .tbc)
    }
    func testMissingMarketProviderStillOffersSmartRouting() {
        let f = make(); f.model.marketSourcer = nil; f.model.changeMarket()
        XCTAssertEqual(f.routes.offeredMarkets, [[.smart]])
    }
    func testNewBlockRefreshInvalidatesOldAmountsBeforeRequestingAnotherQuote() async throws {
        let f = make(); await ready(f); XCTAssertNotNil(f.model.amounts)
        f.model.marketSourcer?.didLoad([LiquiditySourceType.xyk.rawValue])
        f.model.processNewBlockAppeared(event: NewBlockEvent())
        XCTAssertNil(f.model.amounts); XCTAssertFalse(f.view.enabled)
        _ = try await awaitQuote(f)
    }
    func testPoolNotificationsCoalesceIntoOneCurrentQuote() async throws {
        let f = make(); f.model.marketSourcer?.didLoad([LiquiditySourceType.xyk.rawValue])
        f.model.didUpdatePoolSubscription(); f.model.didUpdatePoolSubscription()
        _ = try await awaitQuote(f); XCTAssertEqual(f.interactor.quotes.count, 1)
    }
    func testSwappingSidesWhileEditingOutputMovesThatAmountToTheInput() async {
        let f = make(); f.model.viewDidLoad(); await settle(); f.model.focusedField = .two
        // Typed, as the controller passes a keystroke on: the amount, then the recalculation.
        f.model.inputedSecondAmount = 7; f.model.recalculate(field: .two); f.model.middleButtonActionHandler?()
        XCTAssertEqual(f.model.firstAssetId, f.val); XCTAssertEqual(f.model.secondAssetId, f.xor)
        XCTAssertEqual(f.model.inputedFirstAmount, 7); XCTAssertEqual(f.view.focused, .one)
    }
    func testExactOutputWithNoPositiveRequestedAmountIsNotReady() {
        let f = make(); f.model.swapVariant = .desiredOutput; f.model.inputedSecondAmount = 0
        XCTAssertFalse(f.model.updateButtonState()); XCTAssertFalse(f.view.enabled)
    }
    func testExactOutputCannotUseAnUnquotedSlippageLimit() {
        let f = make(); f.model.swapVariant = .desiredOutput; f.model.inputedSecondAmount = 1
        XCTAssertFalse(f.model.checkBalances()); XCTAssertFalse(f.view.enabled)
    }
    func testThreeFeeInfoActionsKeepTheirMessagesAndHostTogether() {
        let f = make(); f.model.minMaxReceivedInfoButtonTapped(); f.model.networkFeeInfoButtonTapped(); f.model.swapFeeInfoButtonTapped()
        XCTAssertEqual(f.routes.alerts.count, 3); XCTAssertEqual(f.routes.alerts.first?.0, f.model.swapVariant.message)
        XCTAssertEqual(f.routes.alerts.first?.1, f.model.swapVariant.title)
        XCTAssertTrue(f.routes.alerts.allSatisfy { !($0.0 ?? "").isEmpty && !($0.1 ?? "").isEmpty && $0.2 != nil })
        XCTAssertTrue(f.routes.alertHosts.allSatisfy { $0 === f.view })
    }
    func testSuccessfulCurrentQuoteEnablesReviewAfterItsFeeArrives() async {
        let f = make(); f.model.didLoadQuote(SwapValues(amount: "2000000", route: [f.xor, f.val]), dexId: 4, params: f.params)
        let deadline = Date().addingTimeInterval(2)
        while !f.view.enabled && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(f.view.enabled); XCTAssertEqual(f.model.amounts?.fromAmount, 1); XCTAssertEqual(f.model.amounts?.toAmount, 2)
    }
    /// The switch starts Review's wait for a quote; a pair the chain cannot route ends it.
    func testAPairWithNoRouteEndsTheWaitTheSwitchStarted() async {
        let f = make(); f.model.viewDidLoad(); await settle()
        f.model.inputedFirstAmount = 1; f.model.middleButtonActionHandler?()
        XCTAssertEqual(f.view.loading, true)
        f.model.didCheckPath(fromAssetId: f.val, toAssetId: f.xor, isAvailable: false)
        XCTAssertEqual(f.view.loading, false); XCTAssertFalse(f.view.enabled)
    }
    /// A node that fails to answer reads as "no route": the pair is looked up again on every new block until it is found.
    func testAPairAnsweredAsHavingNoRouteIsLookedUpAgainOnANewBlock() async {
        let f = make(); f.model.viewDidLoad(); await settle()
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: false)
        let lookups = f.interactor.paths.count, markets = f.interactor.markets.count
        f.model.processNewBlockAppeared(event: NewBlockEvent())
        XCTAssertEqual(f.interactor.paths.count, lookups + 1)
        XCTAssertEqual(f.interactor.paths.last?.0, f.xor); XCTAssertEqual(f.interactor.paths.last?.1, f.val)
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: true)
        XCTAssertEqual(f.interactor.markets.count, markets + 1, "found after all: its markets are asked for")
        f.model.processNewBlockAppeared(event: NewBlockEvent())
        XCTAssertEqual(f.interactor.paths.count, lookups + 1, "a pair with a route is not looked up again")
    }
    /// A look-up the node never answers (a failed one is dropped) is asked again after three blocks, and only one
    /// is on its way at a time, however slow the node.
    func testAnUnansweredRouteLookupIsAskedAgainOneAtATime() async {
        let f = make(); f.model.viewDidLoad(); await settle()
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: false)
        let lookups = f.interactor.paths.count
        for _ in 0..<4 { f.model.processNewBlockAppeared(event: NewBlockEvent()) }
        XCTAssertEqual(f.interactor.paths.count, lookups + 1, "one look-up on its way at a time")
        f.model.processNewBlockAppeared(event: NewBlockEvent())
        XCTAssertEqual(f.interactor.paths.count, lookups + 2, "asked again after three blocks without an answer")
    }
    /// A pair whose markets never came (that look-up failed and was dropped) is looked up again after three blocks.
    func testAPairWhoseMarketsNeverCameIsLookedUpAgain() async {
        let f = make(); f.model.viewDidLoad(); await settle()
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: true)
        let lookups = f.interactor.paths.count
        for _ in 0..<3 { f.model.processNewBlockAppeared(event: NewBlockEvent()) }
        XCTAssertEqual(f.interactor.paths.count, lookups, "its markets were still on their way")
        f.model.processNewBlockAppeared(event: NewBlockEvent())
        XCTAssertEqual(f.interactor.paths.count, lookups + 1)
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: true)
        f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        for _ in 0..<5 { f.model.processNewBlockAppeared(event: NewBlockEvent()) }
        XCTAssertEqual(f.interactor.paths.count, lookups + 1, "a pair with its markets is not looked up again")
    }
    /// A late answer to a look-up asked again, after the pair's markets came, asks for no markets again; an answer
    /// of "no route" stops the market button's shimmer.
    func testALateRouteAnswerAsksForNoMarketsAgain() async {
        let f = make(); f.model.viewDidLoad(); await settle()
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: true)
        f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        let markets = f.interactor.markets.count
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.val, isAvailable: true)
        XCTAssertEqual(f.interactor.markets.count, markets, "its markets are known")
        XCTAssertEqual(f.view.marketLoading, false)

        let g = make(); g.model.viewDidLoad(); await settle()
        g.model.didCheckPath(fromAssetId: g.xor, toAssetId: g.val, isAvailable: true)
        XCTAssertEqual(g.view.marketLoading, true, "markets asked for")
        g.model.didCheckPath(fromAssetId: g.xor, toAssetId: g.val, isAvailable: false)
        XCTAssertEqual(g.view.marketLoading, false, "no route: no markets to wait for")
    }
    /// A pair chosen before one of its tokens is known asks for no route until the token is known, then asks once
    /// and takes the markets that come.
    func testAPairWhoseTokenBecomesKnownLaterIsLookedUpThen() async {
        let f = make(); f.model.viewDidLoad(); await settle()
        f.assets.unknown = [f.pswap]
        f.model.secondAssetId = f.pswap
        let lookups = f.interactor.paths.count
        for _ in 0..<5 { f.model.processNewBlockAppeared(event: NewBlockEvent()) }
        XCTAssertEqual(f.interactor.paths.count, lookups, "no look-up while a token of the pair is not known")
        f.assets.unknown = []
        f.model.processNewBlockAppeared(event: NewBlockEvent())
        XCTAssertEqual(f.interactor.paths.count, lookups + 1)
        XCTAssertEqual(f.interactor.paths.last?.0, f.xor); XCTAssertEqual(f.interactor.paths.last?.1, f.pswap)
        f.model.didCheckPath(fromAssetId: f.xor, toAssetId: f.pswap, isAvailable: true)
        f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.pswap)
        XCTAssertTrue(f.model.marketSourcer?.isLoaded() ?? false, "the markets of the pair on screen are taken")
    }
    /// Clearing the amount the switch started waiting for ends the wait.
    func testClearingTheAmountEndsTheWaitTheSwitchStarted() async {
        let f = make(); f.model.viewDidLoad(); await settle()
        f.model.inputedFirstAmount = 1; f.model.middleButtonActionHandler?()
        XCTAssertEqual(f.view.loading, true)
        f.model.inputedSecondAmount = 0; f.model.recalculate(field: .two)
        XCTAssertEqual(f.view.loading, false)
    }
    func testSuccessfulQuoteCannotEnableReviewAfterFundsDisappear() async {
        let f = make(); f.balances.values[f.xor] = 0; f.model.processBalance(data: [])
        f.model.didLoadQuote(SwapValues(amount: "2000000", route: [f.xor, f.val]), dexId: 4, params: f.params)
        let deadline = Date().addingTimeInterval(2)
        while f.model.amounts == nil && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(f.model.amounts); XCTAssertFalse(f.view.enabled)
    }
}

/// The editor's fixture gives VAL 6 decimals and XOR 18, so an amount scaled by the other asset's decimals shows.
extension SwapEditorFlowTests {
    private func awaitAmounts(_ f: SwapEditorFixture) async {
        let deadline = Date().addingTimeInterval(3)
        while f.model.amounts == nil && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
    }
    /// The amount to receive is fixed at 2 VAL; the node answers with the XOR it costs.
    func testFixedOutputQuoteFillsTheSourceFieldInSourceUnitsAndReviewsBothAmounts() async {
        let f = make(); f.model.focusedField = .two; f.model.inputedSecondAmount = 2; f.model.recalculate(field: .two)
        let params = PolkaswapMainInteractorQuoteParams(fromAssetId: f.xor, toAssetId: f.val, amount: "2000000",
            swapVariant: .desiredOutput, liquiditySources: [], filterMode: .disabled)
        f.model.didLoadQuote(SwapValues(amount: "1500000000000000000", route: [f.xor, f.val]), dexId: 4, params: params)
        await awaitAmounts(f)
        XCTAssertEqual(f.model.amounts?.fromAmount, 2); XCTAssertEqual(f.model.amounts?.toAmount, Decimal(string: "1.5"))
        XCTAssertEqual(f.model.amounts?.sourcePrecision, 18); XCTAssertEqual(f.model.amounts?.destinationPrecision, 6)
        XCTAssertEqual(f.model.inputedFirstAmount, Decimal(string: "1.5")); XCTAssertEqual(f.view.firstText, "1.5")
        f.model.reviewButtonTapped()
        let review = f.routes.reviews.last
        XCTAssertEqual(review?.2, Decimal(string: "1.5")); XCTAssertEqual(review?.3, 2)
    }
    func testExtraInputDigitsInvalidateAnOlderQuoteForTheTruncatedAmount() async {
        let f = make(); f.model.firstAssetId = f.val; f.model.secondAssetId = f.xor
        f.model.inputedFirstAmount = Decimal(string: "1.0000005")!
        XCTAssertFalse(f.model.updateButtonState())
        let params = PolkaswapMainInteractorQuoteParams(fromAssetId: f.val, toAssetId: f.xor, amount: "1000000",
            swapVariant: .desiredInput, liquiditySources: [], filterMode: .disabled)
        f.model.didLoadQuote(SwapValues(amount: "2000000000000000000", route: [f.val, f.xor]), dexId: 4, params: params)
        await settle()
        f.model.reviewButtonTapped()
        XCTAssertEqual(f.model.inputedFirstAmount, Decimal(string: "1.0000005"))
        XCTAssertEqual(f.model.reviewBlocker, .invalidPrecision(6))
        XCTAssertNil(f.model.amounts)
        XCTAssertTrue(f.routes.reviews.isEmpty)
    }
    func testOutputPrecisionWarningClearsWhenAmountCanBeQuotedExactly() async throws {
        let f = make()
        f.model.swapVariant = .desiredOutput
        f.model.inputedSecondAmount = Decimal(string: "1.2345678")!
        f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        await settle()
        XCTAssertEqual(f.model.reviewBlocker, .invalidPrecision(6))
        XCTAssertFalse(f.view.enabled)
        XCTAssertTrue(f.interactor.quotes.isEmpty)
        f.model.inputedSecondAmount = Decimal(string: "1.2345670")!
        f.model.didLoadMarketSources([LiquiditySourceType.xyk.rawValue], fromAssetId: f.xor, toAssetId: f.val)
        let quote = try await awaitQuote(f)
        XCTAssertEqual(quote.amount, "1234567")
        XCTAssertEqual(quote.swapVariant, .desiredOutput)
    }
    func testShareOfABalanceIsCutToWholeUnitsOfItsAsset() {
        let f = make(); f.model.firstAssetId = f.val; f.model.secondAssetId = f.xor
        f.balances.values[f.val] = Decimal(string: "0.000003")!; f.model.updateAssetsBalance()
        f.model.focusedField = .one; f.model.didSelect(variant: Decimal(string: "0.5")!)
        XCTAssertEqual(f.model.inputedFirstAmount, Decimal(string: "0.000001"))
    }
    /// After the pair turns over, the amount that moved to the second field is written with that field's asset: XOR's 18 decimals, not VAL's 6.
    func testReversedPairWritesEachAmountWithTheDecimalsOfItsNewAsset() async {
        let f = make(); f.model.viewDidLoad(); await settle(); f.model.focusedField = .one
        let amount = Decimal(string: "1.234567890123456789")!
        f.model.inputedFirstAmount = amount
        f.model.middleButtonActionHandler?()
        XCTAssertEqual(f.model.firstAssetId, f.val); XCTAssertEqual(f.model.secondAssetId, f.xor)
        XCTAssertEqual(f.view.secondText, amount.transactionInputText)
        XCTAssertEqual(f.model.inputedSecondAmount, amount)
        XCTAssertEqual(Decimal.parseLocalizedAmount(f.view.secondText, locale: .current), amount)
    }
}
