// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import RobinHood
import IrohaCrypto
import SSFUtils
import SoraFoundation
import SoraKeystore
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

final class SendBalanceQualificationTests: XCTestCase {
    private let xor = WalletAssetId.xor.rawValue
    private let val = WalletAssetId.val.rawValue

    private func row(_ id: String, _ value: Decimal) -> BalanceData {
        BalanceData(identifier: id, balance: AmountDecimal(value: value))
    }

    func testXorFeeStillConsumesOneUnitAtTheBalanceLimit() throws {
        let balance = try XCTUnwrap(Decimal(string: "340282366920938463463.374607431768211455"))
        let maximum = try XCTUnwrap(Decimal(string: "340282366920938463463.374607431768211454"))
        let fee = Decimal(sign: .plus, exponent: -18, significand: 1)
        XCTAssertEqual(try Sora2TransferFeeQualification.maximumTransferAmount(
            assetBalance: balance, exactFee: fee), maximum)
        XCTAssertNoThrow(try Sora2TransferFeeQualification.requireSufficientBalances(
            amount: maximum, assetId: xor, exactFee: fee, balances: [row(xor, balance)]))
        XCTAssertThrowsError(try Sora2TransferFeeQualification.requireSufficientBalances(
            amount: balance, assetId: xor, exactFee: fee, balances: [row(xor, balance)])) { error in
            guard case WalletNetworkOperationFactoryError.insufficientBalance = error else {
                return XCTFail("Expected insufficient balance")
            }
        }
    }

    func testMaximumCannotRoundAwayTheFee() throws {
        let balance = Decimal(sign: .plus, exponent: 21, significand: 1)
        let fee = Decimal(sign: .plus, exponent: -18, significand: 1)
        XCTAssertThrowsError(try Sora2TransferFeeQualification.maximumTransferAmount(
            assetBalance: balance, exactFee: fee))
        XCTAssertThrowsError(try Sora2TransferFeeQualification.requireMaximumTransferAmount(
            amount: balance, assetBalance: balance, exactFee: fee))
    }

    func testSeparateAssetAndFeeMustBothBeCoveredInEitherOrder() {
        let token = row(val, 3)
        let fee = row(xor, 1)
        for balances in [[token, fee], [fee, token], [fee, row("other", 0), token]] {
            XCTAssertNoThrow(try Sora2TransferFeeQualification.requireSufficientBalances(
                amount: 3, assetId: val, exactFee: 1, balances: balances))
        }
        for balances in [[token], [fee], [token, row(xor, 0)], [row(val, 2), fee]] {
            XCTAssertThrowsError(try Sora2TransferFeeQualification.requireSufficientBalances(
                amount: 3, assetId: val, exactFee: 1, balances: balances))
        }
    }

    func testMalformedRowsAfterBothBalancesStillRejectTheSnapshot() {
        let valid = [row(val, 3), row(xor, 1)]
        for extra in [[row(val, 3)], [row(xor, 0)], [row("other", 1), row("other", 1)],
                      [row("other", -1)], [row("other", .nan)]] {
            XCTAssertThrowsError(try Sora2TransferFeeQualification.requireSufficientBalances(
                amount: 3, assetId: val, exactFee: 1, balances: valid + extra)) { error in
                guard case WalletNetworkOperationFactoryError.invalidContext = error else {
                    return XCTFail("Expected invalid context")
                }
            }
        }
    }
}

@MainActor
final class SendAmountLifecycleTests: XCTestCase {
    private let xor = WalletAssetId.xor.rawValue; private let val = WalletAssetId.val.rawValue
    private var previous: AccountItem?; private var sender = ""; private var recipient = ""
    override func setUpWithError() throws {
        try super.setUpWithError(); previous = SelectedWalletSettings.shared.currentAccount
        sender = try SS58AddressFactory().address(fromAccountId: Data(repeating: 1, count: 32), type: SNAddressType(chain: .sora))
        recipient = try SS58AddressFactory().address(fromAccountId: Data(repeating: 2, count: 32), type: SNAddressType(chain: .sora))
        SelectedWalletSettings.shared.commitInternalValue(AccountItem(address: sender, cryptoType: .sr25519, networkType: 69, username: "Fixture", publicKeyData: Data(repeating: 1, count: 32), settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true))
    }
    override func tearDown() { SelectedWalletSettings.shared.commitInternalValue(previous); super.tearDown() }
    private struct Fixture { let model: InputAssetAmountViewModel; let view: SendAmountView; let balances: SendAmountBalances; let fiat: SendAmountFiat; let route: SendAmountRoutes; let fee: SendAmountFee }
    private func make(asset: String? = nil, values: [String: Decimal]? = nil, to: String?? = .none, estimate: Decimal? = nil, assets: SendAmountAssets = SendAmountAssets()) -> Fixture {
        let provider = SendAmountBalances(values: values ?? [xor: 10, val: 10]); let fiat = SendAmountFiat(); let routes = SendAmountRoutes(); let network = WalletNetworkOperationFactoryProtocolMock(); let fee = SendAmountFee()
        network.transferFeeClosure = { try await fee.estimate($0) }
        let model = InputAssetAmountViewModel(selectedTokenId: asset ?? xor, selectedAddress: to ?? recipient, fiatService: fiat, assetManager: assets,
            providerFactory: BalanceProviderFactory(accountId: "", cacheFacade: CoreDataCacheFacade.shared, networkOperationFactory: network, identifierFactory: SingleProviderIdentifierFactory()),
            networkFacade: network, wireframe: routes, assetsProvider: provider, qrEncoder: SendAmountCoder(), sharingFactory: SendAmountShare(), marketCapService: SendAmountMarket(), feeEstimate: estimate.map { fee in { fee } })
        let view = SendAmountView(); model.view = view; model.viewDidLoad(); return Fixture(model: model, view: view, balances: provider, fiat: fiat, route: routes, fee: fee)
    }
    private func pause() async { try? await Task.sleep(nanoseconds: 35_000_000) }
    private func wait(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 { if predicate() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }; XCTFail("Amount flow did not finish", file: file, line: line)
    }
    func testEditingAmountReadsFeeBalanceOnceAndReviewStillRechecksIt() {
        let f = make(asset: val)
        f.balances.reads = []
        f.model.inputedFirstAmount = 2
        XCTAssertEqual(f.balances.reads, [xor])
        XCTAssertTrue(f.view.enabled)

        f.balances.unavailable.insert(xor)
        f.model.reviewButtonTapped()
        XCTAssertFalse(f.view.enabled)
        XCTAssertEqual(f.view.steps.last, .balanceUnavailable)
        XCTAssertTrue(f.fee.requests.isEmpty)
        XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testOlderPriceReadCannotRestoreAnOutdatedSendValue() async throws {
        let f = make()
        let prices = HeldEditorPrices()
        f.model.fiatService = prices
        f.model.inputedFirstAmount = 2
        NotificationCenter.default.post(name: PICatalogs.pricesDidChange, object: nil)
        await prices.waitForStart()
        NotificationCenter.default.post(name: PICatalogs.pricesDidChange, object: nil)
        await prices.waitForStart(count: 2)
        await prices.completeLast([PIExactFiatData(id: xor, priceUsd: try PIQuantity("3"))])
        await wait { f.view.fiatText == "$6" }
        await prices.complete([PIExactFiatData(id: xor, priceUsd: try PIQuantity("1"))])
        await pause()
        XCTAssertEqual(f.view.fiatText, "$6")
        XCTAssertEqual(f.view.balance, "10 ($30)")
        XCTAssertEqual(f.model.inputedFirstAmount, 2)
        XCTAssertTrue(f.view.enabled)
    }
    func testAmountScreenStartsWithCurrentAssetRecipientAndNoReview() async {
        let f = make(); await pause(); XCTAssertEqual(f.view.symbol, "XOR"); XCTAssertEqual(f.view.recipient, recipient); XCTAssertEqual(f.view.amount, "0"); XCTAssertFalse(f.view.enabled); XCTAssertEqual(f.balances.observers, 1)
    }
    func testPositiveAmountWithinBothBalancesEnablesReview() async {
        let f = make(asset: val); f.model.inputedFirstAmount = 2; await pause(); XCTAssertTrue(f.view.enabled); XCTAssertTrue(f.model.checkBalances()); XCTAssertTrue(f.model.checkXorBalance())
    }
    func testNegativeNaNAndSubatomicAmountsCannotEnableReview() async {
        let f = make(asset: val)
        for amount in [Decimal(-1), .nan, Decimal(string: "0.0000001")!] { f.model.inputedFirstAmount = amount; await pause(); XCTAssertFalse(f.view.enabled, "Invalid amount \(amount)") }
    }
    func testBalanceRefreshKeepsPrecisionHintUntilTheUserCorrectsTheDraft() async {
        let f = make(asset: val)
        f.model.inputedFirstAmount = Decimal(string: "1.0000007")!
        f.model.processBalance(data: [])
        f.model.reviewButtonTapped()
        await pause()
        XCTAssertEqual(f.view.steps.last, .invalidPrecision)
        XCTAssertFalse(f.view.enabled)
        XCTAssertEqual(f.view.fiatText, WalletUX.decimalLimit(6))
        XCTAssertTrue(f.fee.requests.isEmpty)
        XCTAssertTrue(f.route.confirmations.isEmpty)

        f.model.inputedFirstAmount = Decimal(string: "1.2345670")!
        XCTAssertTrue(f.view.enabled)
        XCTAssertNotEqual(f.view.fiatText, WalletUX.decimalLimit(6))
        f.model.reviewButtonTapped()
        await wait { f.route.confirmations.count == 1 }
        XCTAssertEqual(f.fee.requests.first?.amount.decimalValue, Decimal(string: "1.234567"))
    }
    func testBalanceDecreaseImmediatelyRevokesAnExistingAmount() async {
        let f = make(); f.model.inputedFirstAmount = 5; XCTAssertTrue(f.view.enabled); f.balances.values[xor] = 1; f.model.processBalance(data: []); await pause(); XCTAssertFalse(f.view.enabled); XCTAssertFalse(f.model.checkBalances())
    }
    func testBalanceIncreaseReenablesAPreviouslyUnaffordableAmount() async {
        let f = make(); f.model.inputedFirstAmount = 20; XCTAssertFalse(f.view.enabled); f.balances.values[xor] = 30; f.model.processBalance(data: []); await pause(); XCTAssertTrue(f.view.enabled)
    }
    func testMissingLatestBalanceCannotLeaveAnOldSpendableValue() async {
        let f = make(); f.model.inputedFirstAmount = 5; f.balances.values.removeValue(forKey: xor); f.model.processBalance(data: []); await pause()
        XCTAssertFalse(f.view.enabled); XCTAssertTrue(f.model.firstAssetBalanceUnavailable); XCTAssertEqual(f.view.balance, WalletUX.balanceUnavailableText)
    }
    func testSwitchingToAnUnreadAssetCannotReuseThePreviousAssetBalance() async {
        let f = make(values: [xor: 10]); f.model.firstAssetId = val; f.model.inputedFirstAmount = 1; await pause(); XCTAssertFalse(f.view.enabled); XCTAssertTrue(f.model.firstAssetBalanceUnavailable)
    }
    func testUnavailableFeeBalanceRevokesReviewButDoesNotInventAnInsufficientAssetBalance() async {
        let f = make(asset: val); f.model.inputedFirstAmount = 1; f.balances.unavailable = [xor]; f.model.processBalance(data: []); await pause()
        XCTAssertFalse(f.view.enabled); XCTAssertTrue(f.model.checkBalances())
    }
    func testUnavailableAmountCannotBeReplacedByAPreset() async {
        let f = make(); f.balances.values.removeValue(forKey: xor); f.balances.unavailable = [xor]; f.model.processBalance(data: []); await pause(); f.model.didSelect(variant: 1); XCTAssertEqual(f.model.inputedFirstAmount, 0)
    }
    func testFractionalAndMaximumPresetsUseTheSelectedBalance() {
        let f = make(asset: val); f.model.didSelect(variant: Decimal(string: "0.25")!); XCTAssertEqual(f.model.inputedFirstAmount, Decimal(string: "2.5")); f.model.didSelect(variant: 1); XCTAssertEqual(f.model.inputedFirstAmount, 10)
    }
    func testPrefillAndMaxKeepAllSpendableDigitsInTheField() throws {
        let balance = try XCTUnwrap(Decimal(string: "1234.000000000000000001"))
        let f = make(values: [xor: balance])
        f.model.set(amount: balance)
        XCTAssertEqual(Decimal.parseLocalizedAmount(f.view.amount, locale: .current), balance)
        f.model.didSelect(variant: 1)
        XCTAssertEqual(Decimal.parseLocalizedAmount(f.view.amount, locale: .current), balance)
        XCTAssertEqual(f.model.inputedFirstAmount, balance)
    }
    func testPercentageStopsAtWholeAssetUnits() {
        let f = make(asset: val, values: [xor: 1, val: Decimal(string: "1.000003")!])
        f.model.didSelect(variant: Decimal(string: "0.5")!)
        XCTAssertEqual(f.model.inputedFirstAmount, Decimal(string: "0.500001"))
        XCTAssertEqual(Decimal.parseLocalizedAmount(f.view.amount, locale: .current), f.model.inputedFirstAmount)
        XCTAssertTrue(f.view.enabled)
    }
    func testPercentageBelowOneUnitClearsAnEarlierMaximum() {
        let f = make(asset: val, values: [xor: 1, val: Decimal(string: "0.000001")!])
        f.model.didSelect(variant: 1)
        XCTAssertTrue(f.view.enabled)
        f.model.didSelect(variant: 0.25)
        XCTAssertEqual(f.model.inputedFirstAmount, 0)
        XCTAssertEqual(f.view.amount, "0")
        XCTAssertEqual(f.view.steps.last, .needsAmount)
        XCTAssertFalse(f.view.enabled)
    }
    func testPercentageConsumedByTheFeeCannotKeepThePreviousSend() async {
        let f = make(values: [xor: 4])
        f.model.didSelect(variant: 1)
        f.model.reviewButtonTapped()
        await wait { f.route.confirmations.count == 1 }
        XCTAssertEqual(f.model.inputedFirstAmount, 3)
        f.model.didSelect(variant: 0.25)
        XCTAssertEqual(f.model.inputedFirstAmount, 0)
        XCTAssertEqual(f.view.steps.last, .needsAmount)
        XCTAssertFalse(f.view.enabled)
    }
    func testAmountPrefillCannotOverwriteTheNextEditInTheVisibleField() async {
        let f = make()
        let form = InputAssetAmountViewController(viewModel: f.model)
        f.model.view = form
        form.loadViewIfNeeded()
        f.model.set(amount: 2)
        let field = form.assetView.textField
        field.text = "3"
        field.sendActions(for: .editingChanged)
        await pause()
        XCTAssertEqual(field.text, "3")
        XCTAssertEqual(f.model.inputedFirstAmount, 3)
    }
    func testNetworkFormCarriesTheExactAmountIntoReview() {
        let model = NexusInputAmountViewModel(balance: "1234567890", xorImage: nil, networkId: .taira)
        let form = InputAssetAmountViewController(viewModel: model)
        model.view = form
        form.loadViewIfNeeded()
        model.set(amount: Decimal(string: "123456789.000000001")!)
        XCTAssertEqual(model.amountText, "123456789.000000001")
    }
    func testNetworkPresetsUseNetworkScaleRegardlessOfBalanceFormatting() {
        let model = NexusInputAmountViewModel(balance: "10", xorImage: nil, networkId: .taira)
        for balance in ["10", "10.0", "10.000000000"] {
            model.update(balance: balance)
            model.didSelect(variant: 0.25)
            XCTAssertEqual(model.inputedFirstAmount, 2.5)
            XCTAssertFalse(model.isMaximum)
        }
        model.update(balance: "1")
        model.didSelect(variant: 0.5)
        XCTAssertEqual(model.inputedFirstAmount, 0.5)
        model.update(balance: "1.000000003")
        model.didSelect(variant: 0.75)
        XCTAssertEqual(model.inputedFirstAmount, Decimal(string: "0.750000002"))
        let other = NexusInputAmountViewModel(balance: "1.000000003", xorImage: nil, networkId: .minamoto)
        other.didSelect(variant: 0.75)
        XCTAssertEqual(other.inputedFirstAmount, Decimal(string: "0.75000000225"))
    }
    func testTairaPreservesOverpreciseDraftAndDisablesReviewUntilCorrected() {
        let model = NexusInputAmountViewModel(balance: "20", xorImage: nil, networkId: .taira)
        let form = InputAssetAmountViewController(viewModel: model)
        model.view = form
        form.loadViewIfNeeded()
        var reviewed: [String] = []
        model.onReview = { _, amount in reviewed.append(amount) }
        model.set(amount: Decimal(string: "1.0000000001")!)
        model.set(recipient: recipient)
        XCTAssertEqual(model.amountText, "1.0000000001")
        XCTAssertEqual(form.step, .invalidPrecision)
        XCTAssertFalse(form.stepButton.button.isUserInteractionEnabled)
        XCTAssertEqual(form.assetView.sora.inputedFiatAmountText, WalletUX.format("Up to %d decimal places", 9))
        model.reviewButtonTapped()
        XCTAssertTrue(reviewed.isEmpty)

        let field = form.assetView.textField
        field.text = Decimal(string: "1.000000001")!.transactionInputText + "0"
        field.sendActions(for: .editingChanged)
        XCTAssertEqual(form.step, .ready)
        XCTAssertEqual(form.assetView.sora.inputedFiatAmountText, "")
        model.reviewButtonTapped()
        XCTAssertEqual(reviewed, ["1.000000001"])
    }
    func testInvalidPresetCannotReplaceTheEnteredAmount() {
        let f = make(); f.model.inputedFirstAmount = 2
        for variant in [Decimal.zero, -1, 2, .nan] { f.model.didSelect(variant: variant); XCTAssertEqual(f.model.inputedFirstAmount, 2) }
    }
    func testExactFeeReviewPassesTheReviewedRecipientAmountAndAsset() async {
        let f = make(asset: val); f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped(); await wait { f.route.confirmations.count == 1 }
        XCTAssertEqual(f.route.confirmations.first?.0, val); XCTAssertEqual(f.route.confirmations.first?.1, recipient); XCTAssertEqual(f.route.confirmations.first?.2, 2); XCTAssertEqual(f.route.confirmations.first?.3, 1)
        XCTAssertEqual(f.fee.requests.count, 1); XCTAssertEqual(f.fee.requests.first?.amount.decimalValue, 2)
        XCTAssertEqual(f.fee.requests.first?.context?[TransactionContextKeys.sourcePrecision], "6")
        XCTAssertEqual(f.route.reviewedPrecisions, [6])
    }
    func testTokenPrecisionChangeWhileFeeIsPendingRequiresANewReview() async {
        let token = "0x0003b1dbee890acfb1b3bc12d1bb3b4295f52755423f84d1751b2545cebf000b"
        let assets = SendAmountAssets()
        assets.assets.append(AssetInfo(id: token, symbol: "T", chainId: "", precision: 2, icon: nil, displayName: "Token", visible: true))
        let f = make(asset: token, values: [xor: 10, token: 5], assets: assets)
        f.fee.hold = true
        f.model.inputedFirstAmount = Decimal(string: "1.25")!
        f.model.reviewButtonTapped()
        await wait { f.fee.pending.count == 1 }
        XCTAssertEqual(f.fee.requests.first?.context?[TransactionContextKeys.sourcePrecision], "2")
        assets.assets[assets.assets.count - 1].precision = 3
        f.fee.completeAll()
        await wait { !f.view.alerts.isEmpty }
        XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertTrue(f.route.reviewedPrecisions.isEmpty)
    }
    func testEditedAmountCanRequestALowerFeeAfterReturningFromReview() async {
        let f = make()
        f.fee.fee = 5
        f.model.inputedFirstAmount = 1
        f.model.reviewButtonTapped()
        await wait { f.route.confirmations.count == 1 }
        XCTAssertEqual(f.view.fees.last ?? nil, "5 XOR")

        f.fee.fee = 1
        f.model.inputedFirstAmount = 9
        XCTAssertEqual(f.view.steps.last, .ready)
        XCTAssertNil(f.view.fees.last ?? nil)
        guard f.view.enabled else { return XCTFail("The earlier fee cannot block a fresh quote") }
        f.model.reviewButtonTapped()
        await wait { f.route.confirmations.count == 2 }
        XCTAssertEqual(f.route.confirmations.last?.2, 9)
        XCTAssertEqual(f.route.confirmations.last?.3, 1)
    }
    func testChangingAssetsRestoresTheEstimateWithoutUsingItToBlockMax() async {
        let f = make(asset: val, estimate: 25)
        await wait { f.view.fees.last == "25 XOR" }
        f.fee.fee = 3
        f.model.inputedFirstAmount = 1
        f.model.reviewButtonTapped()
        await wait { f.route.confirmations.count == 1 }
        XCTAssertEqual(f.view.fees.last ?? nil, "3 XOR")
        f.model.firstAssetId = xor
        f.model.didSelect(variant: 1)
        XCTAssertEqual(f.view.fees.last ?? nil, "25 XOR")
        XCTAssertEqual(f.model.inputedFirstAmount, 10)
        XCTAssertEqual(f.view.steps.last, .ready)
    }
    func testNewRecipientDoesNotInheritTheLastReviewsFee() async throws {
        let f = make(asset: val)
        f.fee.fee = 3
        f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped()
        await wait { f.route.confirmations.count == 1 }
        f.balances.values[xor] = 1
        f.model.clearRecipient()
        f.model.selectedAddress = try SS58AddressFactory().address(
            fromAccountId: Data(repeating: 4, count: 32), type: SNAddressType(chain: .sora))
        XCTAssertNil(f.view.fees.last ?? nil)
        XCTAssertEqual(f.view.steps.last, .ready)
    }
    func testAnUnavailableBalanceRowCannotBeUsedAsZeroOrAsAFeeBalance() async {
        let f = make(asset: val)
        f.model.inputedFirstAmount = 1
        f.balances.unread = [val]
        f.model.updateBalanceData()
        XCTAssertTrue(f.model.firstAssetBalanceUnavailable)
        XCTAssertEqual(f.view.steps.last, .balanceUnavailable)
        f.balances.unread = [xor]
        f.model.updateBalanceData()
        XCTAssertEqual(f.view.steps.last, .balanceUnavailable)
        f.model.reviewButtonTapped()
        await pause()
        XCTAssertTrue(f.fee.requests.isEmpty)
        f.balances.unread = []
        f.model.updateBalanceData()
        XCTAssertEqual(f.view.steps.last, .ready)
    }
    func testMaximumXorReviewReestimatesTheFeeForTheAdjustedAmount() async {
        let f = make(); f.model.didSelect(variant: 1); f.model.reviewButtonTapped(); await wait { f.route.confirmations.count == 1 }
        XCTAssertEqual(f.fee.requests.map { $0.amount.decimalValue }, [10, 9]); XCTAssertEqual(f.route.confirmations.first?.2, 9); XCTAssertEqual(f.model.inputedFirstAmount, 9); XCTAssertEqual(f.view.amount, "9")
    }
    func testNonFeeAssetPresetIsNotLimitedByTheXorFeeMagnitude() async {
        let f = make(values: [xor: 10, val: Decimal(string: "0.5")!]); f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped(); await wait { f.route.confirmations.count == 1 }
        f.model.firstAssetId = val; f.model.didSelect(variant: 1); XCTAssertEqual(f.model.inputedFirstAmount, Decimal(string: "0.5"))
    }
    func testEditingTheAmountWhileFeeIsPendingInvalidatesTheOldReview() async {
        let f = make(); f.fee.hold = true; f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped(); await wait { f.fee.pending.count == 1 }
        f.model.inputedFirstAmount = 3; f.fee.completeAll(); await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testRepeatedReviewActionCannotLaunchTwoConcurrentFeeRequests() async {
        let f = make(); f.fee.hold = true; f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped(); f.model.reviewButtonTapped(); await pause()
        XCTAssertEqual(f.fee.requests.count, 1); f.fee.completeAll(); await pause(); XCTAssertLessThanOrEqual(f.route.confirmations.count, 1)
    }
    func testReviewRereadsBalanceThatChangedWithoutAnObserverCallback() async {
        let f = make(); f.model.inputedFirstAmount = 2; f.balances.values.removeValue(forKey: xor); f.model.reviewButtonTapped(); await pause()
        XCTAssertTrue(f.route.confirmations.isEmpty); XCTAssertTrue(f.fee.requests.isEmpty); XCTAssertFalse(f.view.enabled)
    }
    func testRejectedFeeDoesNotOpenConfirmation() async {
        let f = make(); f.fee.fee = 0; f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped(); await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testChangingTheAssetResetsTheAmountAndShowsItsNewBalance() async {
        let f = make(values: [xor: 10, val: 20]); f.model.inputedFirstAmount = 2; f.model.firstAssetId = val; await pause()
        XCTAssertEqual(f.model.inputedFirstAmount, 0); XCTAssertEqual(f.view.symbol, "VAL"); XCTAssertEqual(f.view.balance, "20"); XCTAssertFalse(f.view.enabled)
    }
    func testOpeningThePickerPreservesThePreselectedTokenAndPassesAllCandidates() async {
        let f = make(asset: val, values: [xor: 10, val: 20])
        await pause()
        XCTAssertEqual(f.view.symbol, "VAL"); XCTAssertEqual(f.view.balance, "20")
        f.model.choiceBaseAssetButtonTapped()
        XCTAssertEqual(f.route.assetChoices, [xor, val])
        XCTAssertEqual(f.route.currentAssetId, val)
        f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped(); await wait { f.route.confirmations.count == 1 }
        XCTAssertEqual(f.route.confirmations.first?.0, val)
    }
    func testDiscardingTheAmountModelRemovesItsBalanceObserver() async {
        let balances: SendAmountBalances; weak var released: InputAssetAmountViewModel?
        do { let f = make(); balances = f.balances; released = f.model; await pause() }; await pause(); XCTAssertNil(released); XCTAssertEqual(balances.observers, 0)
    }
}
@MainActor private final class SendAmountFee {
    var sequence = [Decimal]()
    var fee: Decimal = 1; var hold = false; var requests: [TransferInfo] = []; var pending: [CheckedContinuation<Decimal, Error>] = []
    func estimate(_ info: TransferInfo) async throws -> Decimal { requests.append(info); if hold { return try await withCheckedThrowingContinuation { pending.append($0) } }; return sequence.isEmpty ? fee : sequence.removeFirst() }
    func completeAll() { let values = pending; pending.removeAll(); values.forEach { $0.resume(returning: fee) } }
}
private final class SendAmountView: UIViewController, InputAssetAmountViewProtocol {
    var controller: UIViewController { self }; var enabled = false; var balance = ""; var amount = ""; var symbol = ""; var recipient = ""; var alerts: [UIViewController] = []; var focuses = 0
    var fiatText = ""
    func updateFirstAsset(balance: String) { self.balance = balance }; func updateFirstAsset(symbol: String, image: UIImage?) { self.symbol = symbol }
    func updateFirstAsset(fiatText: String) { self.fiatText = fiatText }
    func updateRecipientView(with address: String) { recipient = address }; func updateFirstAsset(state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor) {}
    func set(firstAmountText: String) { amount = firstAmountText }; func setupButton(isEnabled: Bool) { enabled = isEnabled }; func focusFirstField() { focuses += 1 }; var steps: [SendStep] = []; var fees: [String?] = []; func show(step: SendStep) { steps.append(step) }; func show(fee: String?) { fees.append(fee) }; func updateWarinignView(model: WarningViewModel) {}
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) { alerts.append(viewControllerToPresent); completion?() }
}
private final class SendAmountRoutes: InputAssetAmountWireframeProtocol {
    var confirmations: [(String, String, Decimal, Decimal)] = []
    var reviewedPrecisions = [Int16]()
    var currentAssetId: String?
    var assetChoices = [String](), addressAsset: String?, names = [String?]()
    let search = SendAmountSearch()
    var chooseAsset: ((String) -> Void)?, chooseAddress: ((ScanQRResult) -> Void)?
    func showChoiceBaseAsset(on controller: UIViewController?, assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol, assetViewModelFactory: AssetViewModelFactory, assetsProvider: AssetProviderProtocol?, assetIds: [String], marketCapService: MarketCapServiceProtocol, completion: @escaping (String) -> Void) {
        currentAssetId = assetViewModelFactory.selectedAssetId
        assetChoices = assetIds
        chooseAsset = completion
    }
    func makeRecipientSearch(assetId: String, dataProvider: SingleValueProvider<[SearchData]>, walletService: WalletServiceProtocol, networkFacade: WalletNetworkOperationFactoryProtocol, assetManager: AssetManagerProtocol, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, assetsProvider: AssetProviderProtocol?, providerFactory: BalanceProviderFactory, feeProvider: FeeProviderProtocol, marketCapService: MarketCapServiceProtocol, completion: @escaping (ScanQRResult) -> Void) -> ContactsViewModelProtocol? { addressAsset = assetId; chooseAddress = completion; return search }
    func showConfirmSendingAsset(on controller: UINavigationController?, assetId: String, walletService: WalletServiceProtocol, assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol, recipientAddress: String, recipientName: String?, firstAssetAmount: Decimal, reviewedPrecision: Int16, fee: Decimal, assetsProvider: AssetProviderProtocol?) { reviewedPrecisions.append(reviewedPrecision); confirmations.append((assetId, recipientAddress, firstAssetAmount, fee)); names.append(recipientName) }
}
private final class SendAmountSearch: ContactsViewModelProtocol {
    var setupItems: (([SendRecipientRow]) -> Void)?; weak var view: ContactsViewProtocol?; var names: [String: String] = [:]
    func viewDidLoad() {}; func search(_ pattern: String) {}; func openQR() {}; func name(for address: String) -> String? { names[address] }
}
private actor SendAmountFiat: FiatServiceProtocol { func getFiat() async -> [PIExactFiatData] { [] } }
private final class SendAmountBalances: AssetProviderProtocol {
    var values: [String: Decimal]; var unavailable: Set<String> = []; var observers = 0
    var unread = Set<String>()
    init(values: [String: Decimal]) { self.values = values }
    var reads: [String] = []
    func getBalances(with assetIds: [String]) -> [BalanceData] {
        reads.append(contentsOf: assetIds)
        return assetIds.compactMap { id in
            if unread.contains(id) { return .unavailable(identifier: id, notRead: true) }
            return values[id].map { BalanceData(identifier: id, balance: AmountDecimal(value: $0)) }
        }
    }
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { unavailable.intersection(assetIds) }
    func add(observer: AssetProviderObserverProtocol) { observers += 1 }; func remove(observer: AssetProviderObserverProtocol) { observers -= 1 }
}
private final class SendAmountAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    var assets = [AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "SORA", visible: true), AssetInfo(id: WalletAssetId.val.rawValue, symbol: "VAL", chainId: "", precision: 6, icon: nil, displayName: "Validator", visible: true)]
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.assetId == identifier } }; func getAssetList() -> [AssetInfo]? { assets }; func updateAssetList(_ list: [AssetInfo]) {}; func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }; func visibleCount() -> UInt { 2 }; func setup(for accountSettings: SelectedWalletSettings) {}
}
private struct SendAmountCoder: WalletQREncoderProtocol { func encode(receiverInfo: ReceiveInfo) throws -> Data { Data() } }
private struct SendAmountShare: AccountShareFactoryProtocol { func createSources(for receiveInfo: ReceiveInfo, qrImage: UIImage) -> [Any] { [] } }
private final class SendAmountMarket: MarketCapServiceProtocol { func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] } }

extension SendAmountLifecycleTests {
    func testAssetPickerReceivesAvailableAssetsAndUpdatesTheSelectedToken() async {
        let f = make(); f.model.inputedFirstAmount = 4; f.model.choiceBaseAssetButtonTapped()
        XCTAssertEqual(f.route.assetChoices, [xor, val]); f.route.chooseAsset?(val); await pause()
        XCTAssertEqual(f.model.firstAssetId, val); XCTAssertEqual(f.view.symbol, "VAL"); XCTAssertEqual(f.model.inputedFirstAmount, 0)
    }
    func testMissingFiatServiceDoesNotOpenAnIncompleteAssetPicker() {
        let f = make(); f.model.fiatService = nil; f.model.choiceBaseAssetButtonTapped()
        XCTAssertNil(f.route.chooseAsset); XCTAssertTrue(f.route.assetChoices.isEmpty)
    }
    func testAddressPickerUsesTheCurrentAssetAndReturnsTheExactSelectedRecipient() {
        let f = make(asset: val); XCTAssertNotNil(f.model.recipientSearch)
        XCTAssertEqual(f.route.addressAsset, val); f.route.chooseAddress?(.init(firstName: sender, receiverInfo: nil))
        XCTAssertEqual(f.model.selectedAddress, sender); XCTAssertEqual(f.view.recipient, sender); XCTAssertEqual(f.view.focuses, 1)
    }
    func testInvoiceSelectionAlsoChangesTheRequestedAsset() async {
        let f = make(); XCTAssertNotNil(f.model.recipientSearch)
        f.route.chooseAddress?(.init(firstName: recipient, receiverInfo: .init(accountId: recipient, assetId: val, amount: nil, details: nil)))
        await pause(); XCTAssertEqual(f.model.firstAssetId, val); XCTAssertEqual(f.view.symbol, "VAL"); XCTAssertEqual(f.view.focuses, 1)
    }
    func testClearingRecipientImmediatelyDisablesReview() {
        let f = make(); f.model.inputedFirstAmount = 2; XCTAssertTrue(f.view.enabled)
        f.model.clearRecipient(); XCTAssertNil(f.model.selectedAddress); XCTAssertEqual(f.view.recipient, ""); XCTAssertFalse(f.view.enabled)
        f.model.reviewButtonTapped(); XCTAssertTrue(f.fee.requests.isEmpty)
    }
    func testUnknownTokenCannotReuseAnotherTokensMetadataForReview() async {
        let f = make(); f.model.firstAssetId = "unknown-token"; f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped(); await pause(); XCTAssertFalse(f.view.enabled); XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testAccountDisappearingBeforeTheReviewTaskStartsCannotRequestAFee() async {
        let f = make(); f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped()
        SelectedWalletSettings.shared.commitInternalValue(nil)
        await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.fee.requests.isEmpty); XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testReviewCannotPickUpAnEditMadeBeforeTheFeeTaskStarts() async {
        let f = make()
        f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped()
        f.model.inputedFirstAmount = 3
        await wait { !f.view.alerts.isEmpty || !f.route.confirmations.isEmpty }
        XCTAssertTrue(f.fee.requests.isEmpty)
        XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertEqual(f.model.inputedFirstAmount, 3)
        f.model.reviewButtonTapped()
        await wait { !f.route.confirmations.isEmpty }
        XCTAssertEqual(f.route.confirmations.first?.2, 3)
    }
    func testLateFeeCannotPushAReviewOverAnotherScreen() async {
        let f = make()
        let navigation = UINavigationController(rootViewController: f.view)
        f.fee.hold = true
        f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped()
        await wait { f.fee.pending.count == 1 }
        navigation.pushViewController(UIViewController(), animated: false)
        f.fee.completeAll()
        await wait { f.view.steps.last != .reviewing }
        XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertTrue(f.view.alerts.isEmpty)
        navigation.popViewController(animated: false)
        f.fee.hold = false
        f.model.inputedFirstAmount = 3
        f.model.reviewButtonTapped()
        await wait { f.view.steps.last != .reviewing }
        XCTAssertEqual(f.route.confirmations.map { $0.2 }, [3])
    }

    func testRemovingTheSendFormDuringMaxStopsTheSecondFeeRead() async {
        let f = make()
        let navigation = UINavigationController(rootViewController: f.view)
        f.fee.hold = true
        f.model.didSelect(variant: 1)
        f.model.reviewButtonTapped()
        await wait { f.fee.pending.count == 1 }
        navigation.setViewControllers([UIViewController()], animated: false)
        f.fee.hold = false
        f.fee.completeAll()
        await wait { f.view.steps.last != .reviewing }
        XCTAssertEqual(f.fee.requests.count, 1)
        XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertTrue(f.view.alerts.isEmpty)
        XCTAssertEqual(f.model.inputedFirstAmount, 10)
    }

    func testFormWithoutAWalletCannotQuoteOrAdoptALaterSelection() async throws {
        let original = try XCTUnwrap(SelectedWalletSettings.shared.currentAccount)
        SelectedWalletSettings.shared.commitInternalValue(nil)
        let f = make()
        f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped()
        await wait { !f.view.alerts.isEmpty }
        XCTAssertTrue(f.fee.requests.isEmpty)
        SelectedWalletSettings.shared.commitInternalValue(original)
        f.model.reviewButtonTapped()
        await wait { !f.view.enabled || !f.route.confirmations.isEmpty }
        await pause()
        XCTAssertFalse(f.view.enabled)
        XCTAssertTrue(f.fee.requests.isEmpty)
        XCTAssertTrue(f.route.confirmations.isEmpty)
    }

    func testTheOpenFormCannotStartAReviewForAReplacementWallet() async throws {
        let f = make()
        f.model.inputedFirstAmount = 2
        XCTAssertTrue(f.view.enabled)
        let key = Data(repeating: 3, count: 32)
        let address = try SS58AddressFactory().address(fromAccountId: key, type: SNAddressType(chain: .sora))
        SelectedWalletSettings.shared.commitInternalValue(AccountItem(
            address: address, cryptoType: .sr25519, networkType: 69, username: "Second", publicKeyData: key,
            settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 1, isSelected: true))
        f.model.reviewButtonTapped()
        await wait { !f.view.enabled || !f.route.confirmations.isEmpty }
        await pause()
        XCTAssertFalse(f.view.enabled)
        XCTAssertTrue(f.fee.requests.isEmpty)
        XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testReviewCannotUseAnotherSelectedWalletBeforeTheFeeTaskStarts() async throws {
        let f = make()
        let key = Data(repeating: 3, count: 32)
        let address = try SS58AddressFactory().address(fromAccountId: key, type: SNAddressType(chain: .sora))
        f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped()
        SelectedWalletSettings.shared.commitInternalValue(AccountItem(
            address: address, cryptoType: .sr25519, networkType: 69, username: "Second", publicKeyData: key,
            settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 1, isSelected: true))
        await wait { !f.view.alerts.isEmpty || !f.route.confirmations.isEmpty }
        XCTAssertTrue(f.fee.requests.isEmpty)
        XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testEditingDuringTheMaximumFeeAdjustmentStopsFurtherQuotes() async {
        let f = make()
        f.fee.hold = true
        f.model.didSelect(variant: 1)
        f.model.reviewButtonTapped()
        await wait { f.fee.pending.count == 1 }
        f.fee.completeAll()
        await wait { f.fee.pending.count == 1 }
        f.model.inputedFirstAmount = 4
        f.fee.hold = false
        f.fee.fee = 2
        f.fee.completeAll()
        await wait { !f.view.alerts.isEmpty }
        XCTAssertEqual(f.fee.requests.map { $0.amount.decimalValue }, [10, 9])
        XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertEqual(f.model.inputedFirstAmount, 4)
    }
    func testRecipientChangeDuringFeeCalculationCannotOpenAnOldReview() async {
        let f = make(); f.fee.hold = true; f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped()
        await wait { f.fee.pending.count == 1 }; f.model.selectedAddress = sender; f.fee.completeAll()
        await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testSelectedWalletChangeDuringFeeCalculationCannotOpenAnOldReview() async {
        let f = make(); f.fee.hold = true; f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped()
        await wait { f.fee.pending.count == 1 }; SelectedWalletSettings.shared.commitInternalValue(nil); f.fee.completeAll()
        await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testMaximumSendRecomputesItsAmountWhenTheAdjustedFeeChanges() async {
        let f = make(); f.fee.sequence = [1, 2, 2]; f.model.didSelect(variant: 1); f.model.reviewButtonTapped()
        await wait { !f.route.confirmations.isEmpty }
        XCTAssertEqual(f.fee.requests.map { $0.amount.decimalValue }, [10, 9, 8])
        XCTAssertEqual(f.fee.requests.map { $0.context?[TransactionContextKeys.sourcePrecision] }, ["18", "18", "18"])
        XCTAssertEqual(f.route.reviewedPrecisions, [18])
        XCTAssertEqual(f.route.confirmations.first?.2, 8); XCTAssertEqual(f.route.confirmations.first?.3, 2)
    }
    func testMaximumSendRejectsAZeroFeeForTheAdjustedAmount() async {
        let f = make(); f.fee.sequence = [1, 0]; f.model.didSelect(variant: 1); f.model.reviewButtonTapped()
        await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertEqual(f.fee.requests.map { $0.amount.decimalValue }, [10, 9])
    }
    func testMaximumSendDoesNotApproveAnUnstableFeeAfterItsBoundedRetries() async {
        let f = make(); f.fee.sequence = [1, 2, 3, 4]; f.model.didSelect(variant: 1); f.model.reviewButtonTapped()
        await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertEqual(f.fee.requests.count, 4)
    }
    func testFeeLargerThanAvailableXorCannotApproveANonFeeAssetSend() async {
        let f = make(asset: val, values: [xor: Decimal(string: "0.5")!, val: 10]); f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped(); await wait { !f.view.alerts.isEmpty }; XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testFormWithoutARecipientOpensByItselfAndAsksForOne() async {
        let f = make(to: .some(nil)); await pause()
        XCTAssertEqual(f.view.steps.last, .needsRecipient); XCTAssertTrue(f.view.alerts.isEmpty, "Nothing is stacked over the form"); XCTAssertEqual(f.view.recipient, "")
        f.route.chooseAddress?(.init(firstName: sender, receiverInfo: nil)); XCTAssertNil(f.route.chooseAddress, "The recipients are read only once the form asks for them")
        XCTAssertNotNil(f.model.recipientSearch); f.route.chooseAddress?(.init(firstName: sender, receiverInfo: nil))
        XCTAssertEqual(f.view.steps.last, .needsAmount); XCTAssertEqual(f.view.focuses, 1)
    }
    func testButtonSaysTheNextMissingThingInOrder() async {
        let f = make(to: .some(nil)); await pause(); f.model.inputedFirstAmount = 2; XCTAssertEqual(f.view.steps.last, .needsRecipient)
        f.model.selectedAddress = recipient; XCTAssertEqual(f.view.steps.last, .ready)
        f.model.inputedFirstAmount = 0; XCTAssertEqual(f.view.steps.last, .needsAmount)
        f.model.inputedFirstAmount = 11; XCTAssertEqual(f.view.steps.last, .notEnough("XOR"))
        f.balances.values.removeValue(forKey: xor); f.model.processBalance(data: []); await pause(); XCTAssertEqual(f.view.steps.last, .balanceUnavailable)
    }
    func testButtonNamesTheTokenThatIsShort() async {
        let f = make(asset: val, values: [xor: 10, val: 1]); f.model.inputedFirstAmount = 2; XCTAssertEqual(f.view.steps.last, .notEnough("VAL"))
    }
    func testReviewShowsThatItIsWorkingAndKeepsTheFormAsItWas() async {
        let f = make(); f.fee.hold = true; f.model.inputedFirstAmount = 2; f.model.reviewButtonTapped(); await wait { f.fee.pending.count == 1 }
        XCTAssertEqual(f.view.steps.last, .reviewing)
        XCTAssertNotNil(f.model.recipientSearch); f.model.clearRecipient(); f.route.chooseAddress?(.init(firstName: sender, receiverInfo: nil))
        XCTAssertEqual(f.model.selectedAddress, recipient, "Nothing changes under a review that is being prepared")
        f.fee.completeAll(); await wait { f.route.confirmations.count == 1 }; await pause(); XCTAssertEqual(f.view.steps.last, .ready)
    }
    func testPaymentRequestAlsoFillsItsAmount() async {
        let f = make(); XCTAssertNotNil(f.model.recipientSearch); let amount = AmountDecimal(string: "3.25")
        f.route.chooseAddress?(.init(firstName: sender, receiverInfo: .init(accountId: sender, assetId: val, amount: amount, details: nil)))
        XCTAssertEqual(f.model.firstAssetId, val); XCTAssertEqual(f.model.inputedFirstAmount, Decimal(string: "3.25")); XCTAssertEqual(f.view.steps.last, .ready); XCTAssertEqual(f.view.focuses, 0)
    }
    func testFeeEstimateIsShownButNeverCheckedAgainst() async {
        let f = make(values: [xor: 10], estimate: 100); await wait { f.view.fees.contains("100 XOR") }
        f.model.inputedFirstAmount = 10; XCTAssertEqual(f.view.steps.last, .ready, "Only the exact fee of the review decides")
    }
    func testUnknownFeeShowsNoFee() async { let f = make(estimate: 0); await pause(); XCTAssertFalse(f.view.fees.contains { $0 != nil }) }
    func testReviewNamesTheUsersOwnAccount() async {
        let f = make(); f.route.search.names = [recipient: "Savings"]; XCTAssertNotNil(f.model.recipientSearch); f.model.inputedFirstAmount = 2
        f.model.reviewButtonTapped(); await wait { f.route.confirmations.count == 1 }; XCTAssertEqual(f.route.names, ["Savings"])
    }
}
