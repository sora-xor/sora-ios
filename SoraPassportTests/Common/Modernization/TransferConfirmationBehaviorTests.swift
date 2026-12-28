// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import SoraFoundation
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class TransferConfirmationBehaviorTests: XCTestCase {
    private var previousLanguage = "en"
    override func setUp() {
        super.setUp()
        previousLanguage = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
    }
    override func tearDown() {
        LocalizationManager.shared.selectedLocalization = previousLanguage
        super.tearDown()
    }
    private struct Fixture {
        let model: ConfirmSendingViewModel
        let balances: ConfirmationBalances
        let fiat: ConfirmationFiat
        let route: ConfirmationRoute
    }
    private func make(asset: String = WalletAssetId.xor.rawValue, amount: Decimal = 5, fee: Decimal = 1,
                      balances: [String: Decimal], load: Bool = true) -> Fixture {
        let manager = ConfirmationAssets()
        let balances = ConfirmationBalances(values: balances)
        let fiat = ConfirmationFiat()
        let route = ConfirmationRoute()
        let model = ConfirmSendingViewModel(wireframe: route, fiatService: fiat, assetManager: manager,
            detailsFactory: DetailViewModelFactory(assetManager: manager), assetId: asset,
            recipientAddress: "fixture-recipient", firstAssetAmount: amount, reviewedPrecision: 18, transactionType: .outgoing, fee: fee,
            walletService: WalletService(operationFactory: WalletNetworkOperationFactoryProtocolMock()), assetsProvider: balances)
        if load { model.viewDidLoad() }
        return Fixture(model: model, balances: balances, fiat: fiat, route: route)
    }
    private func button(_ model: ConfirmSendingViewModel) throws -> SoramitsuButtonItem {
        try XCTUnwrap(model.items.compactMap { $0 as? SoramitsuButtonItem }.first)
    }
    private func notice(_ model: ConfirmSendingViewModel) -> String? {
        model.items.compactMap { $0 as? WalletInlineNoticeItem }.first?.message
    }
    func testAsynchronousPriceUpdatesPublishConfirmationOnTheMainThread() async {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 6], load: false)
        let updated = expectation(description: "Initial rows and asynchronous price update")
        updated.expectedFulfillmentCount = 2
        fixture.model.setupItems = { items in
            XCTAssertTrue(Thread.isMainThread, "Price completion mutated UI state off the main thread")
            XCTAssertEqual(items.count, 5)
            updated.fulfill()
        }
        fixture.model.viewDidLoad()
        await fulfillment(of: [updated], timeout: 2)
    }
    func testBackgroundBalanceNotificationPublishesRowsOnTheMainThread() async {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 6], load: false)
        let updated = expectation(description: "Balance and price updates")
        updated.expectedFulfillmentCount = 2
        fixture.model.setupItems = { _ in XCTAssertTrue(Thread.isMainThread); updated.fulfill() }
        DispatchQueue.global().async { fixture.model.processBalance(data: []) }
        await fulfillment(of: [updated], timeout: 2)
    }
    func testExactXORBalanceIncludesItsNetworkFee() throws {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 6])
        XCTAssertTrue(try button(fixture.model).isEnable)
        XCTAssertNil(notice(fixture.model))
        XCTAssertEqual(fixture.model.items.count, 5)
        XCTAssertEqual(fixture.balances.additions, 1)
        XCTAssertNotNil(fixture.model.title)
        XCTAssertNil(fixture.model.imageName)
    }
    func testReviewSaysWhatWillBeSentToWhomAndTheButtonSaysItToo() throws {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 6])
        let review = try XCTUnwrap(fixture.model.items.compactMap { $0 as? SendReviewItem }.first)
        XCTAssertEqual(review.amount, "5"); XCTAssertEqual(review.symbol, "XOR"); XCTAssertEqual(review.recipient, "fixture-recipient")
        XCTAssertEqual(try button(fixture.model).title.attributedString.string, WalletUX.format("Send %@", "5 XOR"))
    }
    func testReviewAmountButtonAndTotalKeepTheLastUnit() throws {
        let amount = try XCTUnwrap(Decimal(string: "1.000000000000000001"))
        let fee = try XCTUnwrap(Decimal(string: "0.0007"))
        let model = make(amount: amount, fee: fee, balances: [WalletAssetId.xor.rawValue: 2]).model
        let review = try XCTUnwrap(model.items.compactMap { $0 as? SendReviewItem }.first)
        XCTAssertEqual(review.amount, "1.000000000000000001")
        XCTAssertEqual(try button(model).title.attributedString.string, "Send 1.000000000000000001 XOR")
        let amounts = model.items.compactMap { $0 as? ConfirmDetailsItem }
            .flatMap(\.detailViewModels).map { $0.assetAmountText.attributedString.string }
        XCTAssertEqual(amounts, ["0.0007 XOR", "1.000700000000000001 XOR"])
    }
    func testNetworkFeeAndTotalKeepAllFractionDigits() throws {
        let fee = try XCTUnwrap(Decimal(string: "0.000700000000000001"))
        let fixture = make(fee: fee, balances: [WalletAssetId.xor.rawValue: 6])
        let amounts = fixture.model.items.compactMap { $0 as? ConfirmDetailsItem }
            .flatMap(\.detailViewModels).map { $0.assetAmountText.attributedString.string }
        XCTAssertEqual(amounts, ["0.000700000000000001 XOR", "5.000700000000000001 XOR"])
        let reminder = WarningViewModelFactory().insufficientBalanceViewModel(feeAssetSymbol: "XOR", feeAmount: fee)
        XCTAssertTrue(reminder.descriptionText.contains(amounts[0]))
    }

    func testReviewTotalsTheFeeOnlyWithTheTokenThatPaysIt() throws {
        func titles(_ model: ConfirmSendingViewModel) -> [String] { model.items.compactMap { $0 as? ConfirmDetailsItem }.flatMap(\.detailViewModels).map(\.title) }
        let total = WalletUX.text("Total including fee")
        XCTAssertTrue(titles(make(balances: [WalletAssetId.xor.rawValue: 6]).model).contains(total))
        XCTAssertFalse(titles(make(asset: WalletAssetId.val.rawValue, balances: [WalletAssetId.val.rawValue: 5, WalletAssetId.xor.rawValue: 1]).model).contains(total))
    }
    func testXORShortfallIncludesAmountAndFee() throws {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 4])
        XCTAssertFalse(try button(fixture.model).isEnable)
        XCTAssertTrue(notice(fixture.model)?.contains("2 more XOR") == true)
        fixture.model.submit()
        XCTAssertEqual(fixture.route.shown, 0)
    }
    func testXORBalanceEnoughForAmountStillRequiresFee() throws {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 5])
        XCTAssertFalse(try button(fixture.model).isEnable)
        XCTAssertTrue(notice(fixture.model)?.contains("1 more XOR") == true)
    }
    func testNonFeeTokenUsesItsOwnAmountAndSeparateXORBalance() throws {
        let fixture = make(asset: WalletAssetId.val.rawValue,
                           balances: [WalletAssetId.val.rawValue: 5, WalletAssetId.xor.rawValue: 1])
        XCTAssertTrue(try button(fixture.model).isEnable)
        XCTAssertNil(notice(fixture.model))
    }
    func testNonFeeTokenShortfallNamesTheMissingToken() throws {
        let fixture = make(asset: WalletAssetId.val.rawValue,
                           balances: [WalletAssetId.val.rawValue: 3, WalletAssetId.xor.rawValue: 10])
        XCTAssertFalse(try button(fixture.model).isEnable)
        XCTAssertTrue(notice(fixture.model)?.contains("2 more VAL") == true)
    }
    func testNonFeeTokenFeeShortfallNamesXOR() throws {
        let fixture = make(asset: WalletAssetId.val.rawValue, fee: 3,
                           balances: [WalletAssetId.val.rawValue: 10, WalletAssetId.xor.rawValue: 1])
        XCTAssertFalse(try button(fixture.model).isEnable)
        XCTAssertTrue(notice(fixture.model)?.contains("2 more XOR") == true)
    }
    func testBothShortfallsAreShownAndClearIndependently() throws {
        let xor = WalletAssetId.xor.rawValue
        let val = WalletAssetId.val.rawValue
        let fixture = make(asset: val, fee: 2, balances: [val: 3, xor: 1])
        XCTAssertEqual(notice(fixture.model), "You need 2 more VAL to send and 1 more XOR for the fee.")
        XCTAssertFalse(try button(fixture.model).isEnable)
        LocalizationManager.shared.selectedLocalization = "ja"
        fixture.model.processBalance(data: [])
        XCTAssertEqual(notice(fixture.model), "送金にあと2 VAL、手数料にあと1 XOR必要です。")
        fixture.balances.values[val] = 5
        fixture.model.processBalance(data: [])
        XCTAssertEqual(notice(fixture.model), "手数料にあと1 XOR必要です。")
        XCTAssertFalse(try button(fixture.model).isEnable)
        fixture.balances.values[xor] = 2
        fixture.model.processBalance(data: [])
        XCTAssertNil(notice(fixture.model))
        XCTAssertTrue(try button(fixture.model).isEnable)
    }
    func testAnExpiredQuoteDoesNotClaimTheFeeChanged() {
        for language in ["en", "ja"] {
            LocalizationManager.shared.selectedLocalization = language
            let expired = WalletUX.sendError(NexusToriiError.quoteExpired)
            let changed = WalletUX.sendError(NexusToriiError.quoteChanged)
            XCTAssertTrue(expired.contains(language == "en" ? "expired" : "期限"))
            XCTAssertTrue(changed.contains(language == "en" ? "fee changed" : "手数料が変わり"))
            for error: NexusToriiError in [.confirmationAlreadySubmitted, .transactionHashMismatch] {
                XCTAssertTrue(WalletUX.sendError(error).contains(language == "en" ? "Activity" : "アクティビティ"))
            }
        }
    }
    func testMissingFeeBalanceCannotEnableConfirmation() throws {
        let fixture = make(asset: WalletAssetId.val.rawValue, balances: [WalletAssetId.val.rawValue: 10])
        XCTAssertFalse(try button(fixture.model).isEnable)
        fixture.model.submit()
        XCTAssertEqual(fixture.route.shown, 0)
    }
    func testLosingAssetBalanceInvalidatesThePreviouslyAffordableScreen() throws {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 10])
        XCTAssertTrue(try button(fixture.model).isEnable)
        fixture.balances.values = [:]
        fixture.model.processBalance(data: [])
        XCTAssertFalse(try button(fixture.model).isEnable)
        XCTAssertNotNil(notice(fixture.model))
        XCTAssertEqual(notice(fixture.model), WalletUX.balanceUnavailableText)
    }
    func testBalanceUpdatesRecoverFromFeeShortfall() throws {
        let fixture = make(asset: WalletAssetId.val.rawValue,
                           balances: [WalletAssetId.val.rawValue: 5, WalletAssetId.xor.rawValue: 0])
        XCTAssertFalse(try button(fixture.model).isEnable)
        fixture.balances.values[WalletAssetId.xor.rawValue] = 1
        fixture.model.processBalance(data: [])
        XCTAssertTrue(try button(fixture.model).isEnable)
        XCTAssertNil(notice(fixture.model))
    }
    func testConfirmationRejectsCachedAmountsFlaggedUnavailableUntilTheyRecover() throws {
        let xor = WalletAssetId.xor.rawValue
        let val = WalletAssetId.val.rawValue
        for id in [xor, val] {
            let f = make(asset: val, balances: [val: 8, xor: 5])
            XCTAssertTrue(try button(f.model).isEnable)
            f.balances.unavailable = [id]
            f.model.submit()
            XCTAssertFalse(try button(f.model).isEnable, id)
            XCTAssertEqual(notice(f.model), WalletUX.balanceUnavailableText)
            XCTAssertEqual(f.route.shown, 0)
            f.balances.unavailable = []
            f.model.processBalance(data: [])
            XCTAssertTrue(try button(f.model).isEnable)
        }
    }
    func testConflictingBalanceRowsCannotEnableConfirmation() throws {
        let xor = WalletAssetId.xor.rawValue
        let val = WalletAssetId.val.rawValue
        for id in [val, xor] {
            let f = make(asset: val, balances: [val: 8, xor: 5])
            f.balances.duplicate = id
            f.model.processBalance(data: [])
            XCTAssertFalse(try button(f.model).isEnable, id)
            XCTAssertEqual(notice(f.model), WalletUX.balanceUnavailableText)
        }
    }
    func testSubmitRechecksBalancesEvenBeforeAnObserverUpdate() throws {
        let fixture = make(balances: [WalletAssetId.xor.rawValue: 10])
        XCTAssertTrue(try button(fixture.model).isEnable)
        fixture.balances.values = [:]
        fixture.model.submit()
        XCTAssertFalse(try button(fixture.model).isEnable)
        XCTAssertEqual(fixture.route.shown, 0)
    }
    func testInvalidAssetBalancesCannotEnableConfirmation() throws {
        for balance in [Decimal(-1), Decimal.nan] {
            let fixture = make(balances: [WalletAssetId.xor.rawValue: balance])
            XCTAssertFalse(try button(fixture.model).isEnable)
            XCTAssertNotNil(notice(fixture.model))
        }
    }
    func testInvalidFeeBalancesCannotEnableConfirmation() throws {
        for balance in [Decimal(-1), Decimal.nan] {
            let fixture = make(asset: WalletAssetId.val.rawValue,
                               balances: [WalletAssetId.val.rawValue: 10, WalletAssetId.xor.rawValue: balance])
            XCTAssertFalse(try button(fixture.model).isEnable)
            XCTAssertNotNil(notice(fixture.model))
        }
    }
    func testMissingAssetMetadataCannotEnableConfirmation() throws {
        let fixture = make(asset: "unknown", balances: ["unknown": 10, WalletAssetId.xor.rawValue: 1])
        XCTAssertFalse(try button(fixture.model).isEnable)
        fixture.model.submit()
        XCTAssertEqual(fixture.route.shown, 0)
    }
    func testInvalidAmountsNeverEnableConfirmation() throws {
        for amount in [Decimal.zero, Decimal(-1), Decimal.nan] {
            let fixture = make(amount: amount, balances: [WalletAssetId.xor.rawValue: 10])
            XCTAssertFalse(try button(fixture.model).isEnable)
            fixture.model.submit()
            XCTAssertEqual(fixture.route.shown, 0)
        }
    }
    func testMissingOrInvalidFeeNeverEnablesConfirmation() throws {
        for fee in [Decimal.zero, Decimal(-1), Decimal.nan] {
            let fixture = make(fee: fee, balances: [WalletAssetId.xor.rawValue: 10])
            XCTAssertFalse(try button(fixture.model).isEnable)
            XCTAssertEqual(notice(fixture.model), "Network fee unavailable")
            fixture.model.submit()
            XCTAssertEqual(fixture.route.shown, 0)
        }
    }
}

private actor ConfirmationFiat: FiatServiceProtocol {
    func getFiat() async -> [PIExactFiatData] { [] }
}
private final class ConfirmationBalances: AssetProviderProtocol {
    var values: [String: Decimal]
    var unavailable = Set<String>()
    var duplicate: String?
    var additions = 0
    init(values: [String: Decimal]) { self.values = values }
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { unavailable.intersection(assetIds) }
    func getBalances(with assetIds: [String]) -> [BalanceData] {
        var rows = assetIds.compactMap { id in values[id].map { BalanceData(identifier: id, balance: AmountDecimal(value: $0)) } }
        if let duplicate, assetIds.contains(duplicate) {
            rows.append(BalanceData(identifier: duplicate, balance: AmountDecimal(value: 0)))
        }
        return rows
    }
    func add(observer: AssetProviderObserverProtocol) { additions += 1 }
    func remove(observer: AssetProviderObserverProtocol) { additions -= 1 }
}
private final class ConfirmationAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    private var assets = [AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "SORA", visible: true),
                          AssetInfo(id: WalletAssetId.val.rawValue, symbol: "VAL", chainId: "", precision: 18, icon: nil, displayName: "Validator", visible: true)]
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.assetId == identifier } }
    func getAssetList() -> [AssetInfo]? { assets }
    func updateAssetList(_ list: [AssetInfo]) { assets = list }
    func saveAssetList(_ list: [AssetInfo]) { assets = list }
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }
    func visibleCount() -> UInt { UInt(assets.count) }
    func setup(for accountSettings: SelectedWalletSettings) {}
}
private final class ConfirmationRoute: ConfirmWireframeProtocol {
    var shown = 0
    var hidden = 0
    func showActivityIndicator() { shown += 1 }
    func hideActivityIndicator() { hidden += 1 }
    func showActivityDetails(on controller: UIViewController?, model: Transaction, assetManager: AssetManagerProtocol, completion: (() -> Void)?) { completion?() }
}
