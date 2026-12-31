// SPDX-License-Identifier: Apache-2.0
import Combine
import Foundation
import SoraFoundation
import SoraUIKit
import UIKit
import XCTest
import sorawallet
@testable import SoraPassport

@MainActor
final class RequestAmountFlowTests: XCTestCase {
    private func make() -> RequestFlowFixture { RequestFlowFixture() }
    private func settle() async { await Task.yield(); try? await Task.sleep(nanoseconds: 20_000_000) }
    private func buttons(_ root: UIView) -> [SoramitsuButton] { (root as? SoramitsuButton).map { [$0] } ?? root.subviews.flatMap(buttons) }
    func testDefaultRequestUsesXorAndTheSelectedPublicRecipient() {
        let f = make(); f.model.viewDidLoad(); f.model.inputedAmount = 2; f.send(.createQr)
        XCTAssertEqual(f.route.receives.count, 1); XCTAssertEqual(f.route.receives.first?.0, WalletAssetId.xor.rawValue); XCTAssertEqual(f.route.receives.first?.1, "public-recipient"); XCTAssertEqual(f.route.receives.first?.2, 2)
    }
    func testSelectedAssetAndExactAmountReachTheGeneratedRequest() {
        let f = make(); f.model.asset = f.assets.assets[1]; f.model.inputedAmount = Decimal(string: "1.234567")!; f.send(.createQr)
        XCTAssertEqual(f.route.receives.first?.0, WalletAssetId.val.rawValue); XCTAssertEqual(f.route.receives.first?.2, Decimal(string: "1.234567"))
    }
    func testInvalidAmountsCannotGeneratePaymentRequests() {
        let f = make(); f.model.asset = f.assets.assets[1]
        for amount in [Decimal.zero, -1, .nan, Decimal(string: "0.0000001")!] { f.model.inputedAmount = amount; f.send(.createQr) }
        XCTAssertTrue(f.route.receives.isEmpty)
    }
    func testEmptyRecipientCannotGenerateAPaymentRequest() {
        let f = make(); f.model.asset = f.assets.assets[0]; f.model.inputedAmount = 2; f.model.address = ""; f.send(.createQr)
        XCTAssertTrue(f.route.receives.isEmpty)
    }
    func testNoSelectedAssetCannotGenerateAPaymentRequest() {
        let f = make(); f.model.inputedAmount = 2; f.send(.createQr); XCTAssertTrue(f.route.receives.isEmpty)
    }
    func testPreviousAssetChooserCannotOverwriteTheLatestToken() throws {
        let f = make()
        f.send(.choiseAsset)
        let old = try XCTUnwrap(f.route.selection)
        f.send(.choiseAsset)
        let current = try XCTUnwrap(f.route.selection)
        current(WalletAssetId.val.rawValue)
        old(WalletAssetId.xor.rawValue)
        XCTAssertEqual(f.model.asset?.assetId, WalletAssetId.val.rawValue)
        current(WalletAssetId.xor.rawValue)
        XCTAssertEqual(f.model.asset?.assetId, WalletAssetId.val.rawValue)
    }
    func testChangingOnlyTheDisplayedRecipientCannotReuseTheOriginalAccountId() {
        let f = make()
        f.model.asset = f.assets.assets[0]
        f.model.inputedAmount = 2
        f.model.address = "different-recipient"
        f.send(.createQr)
        XCTAssertFalse(f.model.canCreateRequest)
        XCTAssertTrue(f.route.receives.isEmpty)
    }
    func testRequestRegistersOneBalanceObserverAndReleasesItOnClose() async {
        var fixture: RequestFlowFixture? = make()
        let provider = fixture!.balances
        fixture?.model.viewDidLoad()
        fixture?.model.viewDidLoad()
        XCTAssertEqual(provider.observers, 1)
        fixture = nil
        await settle()
        XCTAssertEqual(provider.observers, 0)
    }
    func testPriceLookupKeepsTheFirstRowAndExactDecimalsUntilReplacement() throws {
        var prices = FiatPriceLookup([
            PIExactFiatData(id: "a", priceUsd: nil),
            PIExactFiatData(id: "a", priceUsd: try PIQuantity("99")),
            PIExactFiatData(id: "b", priceUsd: try PIQuantity("1.234567890123456789")),
            PIExactFiatData(id: "b", priceUsd: try PIQuantity("98"))
        ])
        for _ in 0..<3 {
            XCTAssertNil(prices.price(for: "a"))
            XCTAssertEqual(prices.price(for: "b"), Decimal(string: "1.234567890123456789"))
        }
        XCTAssertNil(prices.price(for: "missing"))
        XCTAssertNil(prices.price(for: "a"))
        XCTAssertEqual(prices.price(for: "b"), Decimal(string: "1.234567890123456789"))
        prices = FiatPriceLookup([PIExactFiatData(id: "a", priceUsd: try PIQuantity("3"))])
        XCTAssertEqual(prices.price(for: "a"), 3)
        XCTAssertNil(prices.price(for: "b"))
    }
    func testSwitchingTokensAndReplacingPricesUpdatesTheRequestedAmount() throws {
        let f = make()
        let xor = f.assets.assets[0], val = f.assets.assets[1]
        f.model.asset = xor
        f.model.inputedAmount = 2
        f.model.fiatData = [
            PIExactFiatData(id: xor.assetId, priceUsd: try PIQuantity("2")),
            PIExactFiatData(id: val.assetId, priceUsd: try PIQuantity("3"))
        ]
        XCTAssertEqual(f.model.inputedFiatAmountText, "$4")
        f.model.asset = val
        XCTAssertEqual(f.model.inputedFiatAmountText, "$6")
        f.model.fiatData = [PIExactFiatData(id: xor.assetId, priceUsd: try PIQuantity("5"))]
        XCTAssertEqual(f.model.inputedFiatAmountText, "")
        f.model.asset = xor
        XCTAssertEqual(f.model.inputedFiatAmountText, "$10")
    }
    func testDelayedPriceReadCannotReplaceANewerPriceForTheSameRequest() async throws {
        let f = make(), prices = HeldEditorPrices()
        f.model.fiatService = prices
        f.model.viewDidLoad()
        f.model.inputedAmount = 2
        await prices.waitForStart()
        let xor = WalletAssetId.xor.rawValue
        let fresh = [PIExactFiatData(id: xor, priceUsd: try PIQuantity("3"))]
        f.model.processFiat(data: fresh)
        let shown = f.model.inputedFiatAmountText
        let balance = f.model.balanceFiatText
        await prices.complete([PIExactFiatData(id: xor, priceUsd: try PIQuantity("1"))])
        await settle()
        XCTAssertEqual(f.model.fiatData, fresh)
        XCTAssertEqual(f.model.inputedFiatAmountText, shown)
        XCTAssertEqual(f.model.balanceFiatText, balance)
    }
    func testPendingPriceReadDoesNotKeepAClosedRequestAlive() async {
        var f: RequestFlowFixture? = make()
        let prices = HeldEditorPrices()
        f?.model.fiatService = prices
        f?.model.viewDidLoad()
        await prices.waitForStart()
        weak var model = f?.model
        f = nil
        XCTAssertNil(model)
        await prices.complete([])
    }
    func testReloadedPaymentCodeIgnoresPricesFromItsFirstLoad() async throws {
        let prices = HeldEditorPrices(), assets = RequestFlowAssets()
        let model = ReceiveViewModel(
            qrService: WalletQRService(operationFactory: WalletQROperationFactory(), encoder: RequestFlowCoder()),
            sharingFactory: RequestFlowShare(), accountId: "public-account", address: "public-recipient",
            selectedAsset: assets.assets[0], amount: AmountDecimal(value: 2),
            fiatService: prices, assetProvider: nil, assetManager: assets
        )
        var last: ReceiveItem?
        model.setupItems = { last = $0.first as? ReceiveItem }
        model.viewDidLoad()
        await prices.waitForStart()
        model.viewDidLoad()
        await prices.waitForStart(count: 2)
        let xor = WalletAssetId.xor.rawValue
        await prices.completeLast([PIExactFiatData(id: xor, priceUsd: try PIQuantity("3"))])
        await settle()
        XCTAssertEqual(last?.sendAssetViewModel?.fiat, "$6")
        await prices.complete([PIExactFiatData(id: xor, priceUsd: try PIQuantity("1"))])
        await settle()
        XCTAssertEqual(last?.sendAssetViewModel?.fiat, "$6")
        withExtendedLifetime((assets, model)) {}
    }
    func testAssetChooserReceivesTheVisibleCatalogAndAppliesItsSelection() {
        let f = make(); f.send(.choiseAsset); XCTAssertEqual(f.route.selections, [f.assets.assets.map(\.assetId)])
        f.route.selection?(WalletAssetId.val.rawValue); XCTAssertEqual(f.model.assetSymbol, "VAL")
        f.send(.choiseAsset)
        XCTAssertEqual(f.route.currentAssetId, WalletAssetId.val.rawValue)
    }
    func testChangingAssetCannotRetainAnotherTokensBalance() {
        let f = make(); f.model.asset = f.assets.assets[0]; XCTAssertEqual(f.model.assetBalance.balance.decimalValue, 12)
        f.model.asset = f.assets.assets[1]; XCTAssertEqual(f.model.assetBalance.identifier, WalletAssetId.val.rawValue); XCTAssertEqual(f.model.assetBalance.balance.decimalValue, 0)
    }
    func testMissingBalanceRefreshCannotLeaveAStaleSpendableValue() {
        let f = make(); f.model.asset = f.assets.assets[0]; f.balances.values = [:]; f.model.processBalance(data: [])
        XCTAssertEqual(f.model.assetBalance.balance.decimalValue, 0)
    }
    func testUnavailableBalanceDisplaysANoticeInsteadOfTheStaleValue() {
        let f = make(); f.model.asset = f.assets.assets[0]
        f.balances.unavailable = [WalletAssetId.xor.rawValue]; f.model.processBalance(data: [])
        XCTAssertEqual(f.model.balanceFiatText, WalletUX.balanceUnavailableText)
    }
    func testUnavailableBalanceDoesNotPreventReceivingAnExactAmount() {
        let f = make(); f.balances.unavailable = [WalletAssetId.xor.rawValue]; f.model.asset = f.assets.assets[0]
        f.model.inputedAmount = 2; f.send(.createQr); XCTAssertEqual(f.route.receives.count, 1)
    }
    func testUnreadBalanceRowIsNotDisplayedAsZeroWhenRequestingPayment() {
        let f = make()
        f.balances.unread = true
        f.model.asset = f.assets.assets[0]
        XCTAssertEqual(f.model.balanceFiatText, WalletUX.balanceUnavailableText)
        f.model.inputedAmount = 2
        f.send(.createQr)
        XCTAssertEqual(f.route.receives.first?.2, 2)
    }
    func testBalanceRefreshContinuesToUseTheSelectedAsset() {
        let f = make(); f.balances.values[WalletAssetId.val.rawValue] = 3; f.model.asset = f.assets.assets[1]
        f.balances.values[WalletAssetId.val.rawValue] = 7; f.model.processBalance(data: [])
        XCTAssertEqual(f.model.assetBalance.identifier, WalletAssetId.val.rawValue); XCTAssertEqual(f.model.assetBalance.balance.decimalValue, 7)
    }
    func testBindingAReplacementModelIgnoresOldUsernameUpdates() async {
        let a = make(), b = make(); let view = InputSendInfoView(); view.viewModel = a.model; view.viewModel = b.model
        b.model.username = "Current"; await settle(); a.model.username = "Obsolete"; await settle()
        XCTAssertEqual(view.recipientView.contactView.usernameTitle.sora.text, "Current")
    }
    func testWalletFallbackShowsTheAddressOnlyOnceAndClearsItOnUnbind() async {
        let f = make()
        f.model.username = f.model.address
        let view = InputSendInfoView()
        view.viewModel = f.model
        await settle()
        XCTAssertEqual(view.recipientView.contactView.usernameTitle.sora.text, WalletUX.text("Receiving wallet"))
        XCTAssertEqual(view.recipientView.contactView.accountTitle.sora.text, f.model.address)
        XCTAssertEqual(view.recipientView.accessibilityValue, f.model.address)
        let avatar = view.recipientView.contactView.accountImageView
        XCTAssertNotNil(avatar.image)
        XCTAssertEqual(avatar.layer.shadowOpacity, 0)
        view.viewModel = nil
        XCTAssertTrue(view.recipientView.isHidden)
        XCTAssertNil(avatar.image)
        XCTAssertTrue(view.recipientView.accessibilityValue?.isEmpty == true)
    }
    func testMissingIconsUseTheAssetIdEvenWhenAnotherTokenHasTheSameSymbol() throws {
        let f = make()
        f.model.asset = f.assets.assets[0]
        let logo = try XCTUnwrap(f.model.assetImage)
        XCTAssertEqual(logo, R.image.soraLogoBig())
        var other = f.assets.assets[1]
        other.symbol = "XOR"
        f.model.asset = other
        let fallback = try XCTUnwrap(f.model.assetImage)
        XCTAssertGreaterThan(fallback.size.width, 0)
        XCTAssertNotEqual(fallback, logo)
        f.model.asset = nil
        XCTAssertNil(f.model.assetImage)
    }
    func testRequestOmitsTheSpendingBalanceAndRequiresASelectedToken() async {
        let f = make()
        f.model.asset = f.assets.assets[0]
        f.model.inputedAmount = 1
        let view = InputSendInfoView()
        view.viewModel = f.model
        await settle()
        XCTAssertTrue(view.createRequestButton.isEnabled)
        XCTAssertTrue(view.assetView.fullFiatAmountLabel.isHidden)
        f.model.asset = nil
        await settle()
        XCTAssertFalse(view.createRequestButton.isEnabled)
        XCTAssertTrue(view.assetView.fullFiatAmountLabel.isHidden)
        XCTAssertNotEqual(view.assetView.sora.assetSymbol, "XOR")
        XCTAssertEqual(view.assetView.textField.text, "1")
        f.model.asset = f.assets.assets[1]
        await settle()
        XCTAssertTrue(view.createRequestButton.isEnabled)
        XCTAssertEqual(view.assetView.sora.assetSymbol, "VAL")
        XCTAssertTrue(view.assetView.fullFiatAmountLabel.isHidden)
    }
    func testBindingAReplacementModelIgnoresOldAssetUpdates() async {
        let a = make(), b = make(); let view = InputSendInfoView(); view.viewModel = a.model; view.viewModel = b.model
        b.model.assetSymbol = "VAL"; await settle(); a.model.assetSymbol = "XOR"; await settle()
        XCTAssertEqual(view.assetView.sora.assetSymbol, "VAL")
    }
    func testRepeatedModelBindingDoesNotDuplicateCreateActions() async throws {
        let f = make(); f.model.asset = f.assets.assets[0]; f.model.inputedAmount = 2
        let view = InputSendInfoView(); view.viewModel = f.model; view.viewModel = f.model; await settle()
        let button = try XCTUnwrap(buttons(view).last); button.sendActions(for: .touchUpInside)
        // Fixture's explicit publisher has no event here; only one view button event is emitted.
        XCTAssertEqual(f.route.receives.count, 1)
    }
    func testReplacementModelOwnsTheNextCreateAction() async throws {
        let a = make(), b = make(); a.model.asset = a.assets.assets[0]; b.model.asset = b.assets.assets[0]; a.model.inputedAmount = 1; b.model.inputedAmount = 2
        let view = InputSendInfoView(); view.viewModel = a.model; view.viewModel = b.model; await settle()
        try XCTUnwrap(buttons(view).last).sendActions(for: .touchUpInside)
        XCTAssertTrue(a.route.receives.isEmpty); XCTAssertEqual(b.route.receives.count, 1)
    }
    func testRebindingRequestShowsTheAmountThatWillBeEncoded() throws {
        let first = make(), next = make()
        first.model.viewDidLoad()
        next.model.viewDidLoad()
        let view = InputSendInfoView()
        view.viewModel = first.model
        let field = view.assetView.textField
        field.text = "9"
        field.sendActions(for: .editingChanged)
        let amount = try XCTUnwrap(Decimal(string: "2.000000000000000001"))
        next.model.inputedAmount = amount
        view.viewModel = next.model
        XCTAssertEqual(field.text, amount.transactionInputText)
        let button = try XCTUnwrap(buttons(view).last)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(next.route.receives.first?.2, amount)
        view.viewModel = nil
        XCTAssertTrue(field.text?.isEmpty == true)
        XCTAssertFalse(button.isEnabled)
    }
    func testCreateButtonFollowsTheEnteredAmount() throws {
        let f = make()
        f.model.asset = f.assets.assets[0]
        let view = InputSendInfoView()
        view.viewModel = f.model
        let button = try XCTUnwrap(buttons(view).last)
        XCTAssertFalse(button.isEnabled)
        for (text, enabled) in [("1,25", true), ("", false), ("0", false), ("1", true)] {
            view.assetView.textField.text = text
            view.assetView.textField.sendActions(for: .editingChanged)
            XCTAssertEqual(button.isEnabled, enabled)
        }
    }
    func testChangingTokenPreservesDraftAndShowsItsDecimalLimitUntilCorrected() async throws {
        let f = make()
        f.model.asset = f.assets.assets[0]
        let view = InputSendInfoView()
        view.viewModel = f.model
        let button = try XCTUnwrap(buttons(view).last)
        let field = view.assetView.textField
        field.text = "1.2345678"
        field.sendActions(for: .editingChanged)
        XCTAssertTrue(button.isEnabled)

        f.model.asset = f.assets.assets[1]
        await settle()
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(field.text, "1.2345678")
        XCTAssertEqual(view.assetView.sora.inputedFiatAmountText, WalletUX.decimalLimit(6))
        XCTAssertFalse(view.assetView.inputedFiatAmountLabel.isHidden)
        f.send(.createQr)
        XCTAssertTrue(f.route.receives.isEmpty)

        field.text = "1.2345670"
        field.sendActions(for: .editingChanged)
        XCTAssertTrue(button.isEnabled)
        XCTAssertNotEqual(view.assetView.sora.inputedFiatAmountText, WalletUX.decimalLimit(6))
        f.send(.createQr)
        XCTAssertEqual(f.route.receives.first?.2, Decimal(string: "1.234567"))
    }
    func testRequestAmountDistinguishesAnEmptyFieldAndAnUnpricedOrSubcentAmount() throws {
        let f = make()
        let token = f.assets.assets[1]
        f.model.asset = token
        f.model.fiatData = [PIExactFiatData(id: token.assetId, priceUsd: try PIQuantity("1"))]
        XCTAssertEqual(f.model.inputedFiatAmountText, "")
        f.model.inputedAmount = try XCTUnwrap(Decimal(string: "0.000001"))
        XCTAssertEqual(f.model.inputedFiatAmountText, "<$0.01")
        f.model.fiatData = []
        XCTAssertEqual(f.model.inputedFiatAmountText, "")
        XCTAssertTrue(f.model.canCreateRequest)
    }
    func testTextFieldAcceptsAnExactDecimalSeparator() {
        let f = make(); let view = InputSendInfoView(); view.viewModel = f.model
        view.assetView.textField.text = "1,25"; view.assetView.textField.sendActions(for: .editingChanged); XCTAssertEqual(f.model.inputedAmount, Decimal(string: "1.25"))
    }
    func testRequestAcceptsLocalizedDigitsWithoutRounding() throws {
        let f = make()
        f.model.viewDidLoad()
        let view = InputSendInfoView()
        view.viewModel = f.model
        view.assetView.textField.text = "١٢.٥٠٠٠٠٠٠٠٠٠٠٠٠٠٠٠٠١"
        view.assetView.textField.sendActions(for: .editingChanged)
        try XCTUnwrap(buttons(view).last).sendActions(for: .touchUpInside)
        XCTAssertEqual(f.route.receives.first?.2, Decimal(string: "12.500000000000000001"))
    }
    func testPastedRequestThatWouldLoseDigitsCannotGenerateARoundedCode() throws {
        let f = make()
        f.model.viewDidLoad()
        let view = InputSendInfoView()
        view.viewModel = f.model
        let button = try XCTUnwrap(buttons(view).last)
        view.assetView.textField.text = "1." + String(repeating: "0", count: 40) + "1"
        view.assetView.textField.sendActions(for: .editingChanged)
        XCTAssertFalse(button.isEnabled)
        button.sendActions(for: .touchUpInside)
        XCTAssertTrue(f.route.receives.isEmpty)
    }
    func testPastedTrailingGarbageDoesNotBecomeAValidRequestAmount() {
        let f = make(); let view = InputSendInfoView(); view.viewModel = f.model
        view.assetView.textField.text = "12oops"; view.assetView.textField.sendActions(for: .editingChanged); XCTAssertEqual(f.model.inputedAmount, 0)
    }
    func testPastedRepeatedSeparatorsDoNotSilentlyChangeTheAmount() {
        let f = make(); let view = InputSendInfoView(); view.viewModel = f.model
        view.assetView.textField.text = "1.2.3"; view.assetView.textField.sendActions(for: .editingChanged); XCTAssertEqual(f.model.inputedAmount, 0)
    }
    func testEmptyInputClearsThePreviouslyEnteredAmount() {
        let f = make(); let view = InputSendInfoView(); view.viewModel = f.model; f.model.inputedAmount = 12
        view.assetView.textField.text = ""; view.assetView.textField.sendActions(for: .editingChanged); XCTAssertEqual(f.model.inputedAmount, 0)
    }
}
/// A populated request for the same layout and keyboard checks as the Send form.
final class RequestScreenFixture: GenerateQRViewModelProtocol {
    var setupSwicherView: ((SwitcherViewModel) -> Void)?
    var setupReceiveView: ((ReceiveQRViewModel) -> Void)?
    var setupRequestView: ((InputSendInfoViewModel) -> Void)?
    var updateContent: ((GenerateQRMode) -> Void)?
    var showShareContent: (([Any]) -> Void)?
    var closeHadler: (() -> Void)?
    private let fixture: RequestFlowFixture
    let request: InputSendInfoViewModel

    @MainActor init(address: String) {
        let fixture = RequestFlowFixture(address: address)
        self.fixture = fixture
        request = fixture.model
        request.username = "Savings"
        request.asset = fixture.assets.assets[0]
        request.inputedAmount = Decimal(string: "125.5")!
    }

    func viewDidLoad() {
        setupSwicherView?(SwitcherViewModel(buttonViewModels: [
            .init(title: R.string.localizable.commonReceive(preferredLanguages: .currentLocale), isSelected: false),
            .init(title: R.string.localizable.commonRequest(preferredLanguages: .currentLocale), isSelected: true)
        ]))
        setupRequestView?(request)
        updateContent?(.request)
    }
}

@MainActor private final class RequestFlowFixture {
    let assets = RequestFlowAssets(), balances = RequestFlowBalances(values: [WalletAssetId.xor.rawValue: 12]), fiat = RequestFlowFiat(), route = RequestFlowRoute(), input = PassthroughSubject<InputSendInfoViewModel.Input, Never>()
    let model: InputSendInfoViewModel
    var output: AnyCancellable?
    init(address: String = "public-recipient") {
        model = InputSendInfoViewModel(address: address, accountId: "public-account", username: "Fixture", fiatService: fiat, assetManager: assets, assetsProvider: balances, wireframe: route, qrEncoder: RequestFlowCoder(), sharingFactory: RequestFlowShare(), marketCapService: RequestFlowMarket())
        output = model.transform(input: input.eraseToAnyPublisher()).sink { _ in }
    }
    func send(_ event: InputSendInfoViewModel.Input) { input.send(event) }
}
private final class RequestFlowShare: AccountShareFactoryProtocol {
    var infos: [ReceiveInfo] = []; var images: [UIImage] = []
    func createSources(for receiveInfo: ReceiveInfo, qrImage: UIImage) -> [Any] { infos.append(receiveInfo); images.append(qrImage); return ["share-fixture"] }
}
private final class RequestFlowView: UIViewController, GenerateQRViewProtocol {
    var controller: UIViewController { self }; var dismissals = 0
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) { dismissals += 1; completion?() }
}
private final class RequestFlowRoute: GenerateQRWireframeProtocol {
    var currentAssetId: String?
    var receives = [(String, String, Decimal?)](), selections = [[String]](), selection: ((String) -> Void)?
    var scanCompletion: ((ScanQRResult) -> Void)?; var scans = 0; var errors = 0; var retry: (() -> Void)?; var sends: [(String?, String)] = []; var confirmations: [(String, String, Decimal, Decimal)] = []
    func showAssetSelection(assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol, assetViewModelFactory: AssetViewModelFactory, assetsProvider: AssetProviderProtocol?, assetIds: [String], marketCapService: MarketCapServiceProtocol, completion: @escaping (String) -> Void) {
        currentAssetId = assetViewModelFactory.selectedAssetId
        selections.append(assetIds)
        selection = completion
    }
    func showReceive(selectedAsset: AssetInfo, accountId: String, address: String, amount: AmountDecimal?, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, fiatService: FiatServiceProtocol?, assetProvider: AssetProviderProtocol?, assetManager: AssetManagerProtocol?) { receives.append((selectedAsset.assetId, address, amount?.decimalValue)) }
    func showScanQR(on view: UIViewController, networkFacade: WalletNetworkOperationFactoryProtocol, assetManager: AssetManagerProtocol, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, assetsProvider: AssetProviderProtocol?, providerFactory: BalanceProviderFactory, feeProvider: FeeProviderProtocol, marketCapService: MarketCapServiceProtocol, scanCompletion: @escaping (ScanQRResult) -> Void) { scans += 1; self.scanCompletion = scanCompletion }
    func showConfirmSendingAsset(on controller: UIViewController?, assetId: String, walletService: WalletServiceProtocol, assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol, recipientAddress: String, firstAssetAmount: Decimal, reviewedPrecision: Int16, fee: Decimal, assetsProvider: AssetProviderProtocol?) { confirmations.append((assetId, recipientAddress, firstAssetAmount, fee)) }
    func showScanIssue(on controller: UIViewController?, message: String) { errors += 1 }
    func showFeeEstimationError(on controller: UIViewController?, retry: @escaping () -> Void) { errors += 1; self.retry = retry }
    func showSend(on controller: UIViewController?, selectedTokenId: String?, selectedAddress: String, fiatService: FiatServiceProtocol?, assetManager: AssetManagerProtocol?, providerFactory: BalanceProviderFactory, networkFacade: WalletNetworkOperationFactoryProtocol?, assetsProvider: AssetProviderProtocol, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, marketCapService: MarketCapServiceProtocol) { sends.append((selectedTokenId, selectedAddress)) }
}
actor HeldEditorPrices: FiatServiceProtocol {
    private var waiting: [CheckedContinuation<[PIExactFiatData], Never>] = []
    func getFiat() async -> [PIExactFiatData] {
        await withCheckedContinuation { waiting.append($0) }
    }
    func waitForStart(count: Int = 1) async {
        for _ in 0..<200 {
            if waiting.count >= count { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Missing price read")
    }
    func completeLast(_ values: [PIExactFiatData]) {
        waiting.popLast()?.resume(returning: values)
    }
    func complete(_ values: [PIExactFiatData]) {
        let requests = waiting
        waiting.removeAll()
        requests.forEach { $0.resume(returning: values) }
    }
}
private actor RequestFlowFiat: FiatServiceProtocol { func getFiat() async -> [PIExactFiatData] { [] } }
private final class RequestFlowBalances: AssetProviderProtocol {
    var values: [String: Decimal]; var unavailable: Set<String> = []; var observers = 0
    var unread = false
    init(values: [String: Decimal]) { self.values = values }
    func getBalances(with assetIds: [String]) -> [BalanceData] {
        if unread { return assetIds.map { .unavailable(identifier: $0) } }
        return assetIds.compactMap { id in values[id].map { BalanceData(identifier: id, balance: AmountDecimal(value: $0)) } }
    }
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { unavailable.intersection(assetIds) }
    func add(observer: AssetProviderObserverProtocol) { observers += 1 }; func remove(observer: AssetProviderObserverProtocol) { observers -= 1 }
}
private final class RequestFlowAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    let assets = [AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "SORA", visible: true), AssetInfo(id: WalletAssetId.val.rawValue, symbol: "VAL", chainId: "", precision: 6, icon: nil, displayName: "Validator", visible: true)]
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.assetId == identifier } }; func getAssetList() -> [AssetInfo]? { assets }; func updateAssetList(_ list: [AssetInfo]) {}; func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }; func visibleCount() -> UInt { 2 }; func setup(for accountSettings: SelectedWalletSettings) {}
}
private struct RequestFlowCoder: WalletQREncoderProtocol { func encode(receiverInfo: ReceiveInfo) throws -> Data { Data() } }
private final class RequestFlowMarket: MarketCapServiceProtocol { func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] } }
