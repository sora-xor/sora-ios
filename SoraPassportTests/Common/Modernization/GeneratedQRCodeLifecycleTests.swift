// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import IrohaCrypto
import RobinHood
import SSFUtils
import SoraFoundation
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class GeneratedQRCodeLifecycleTests: XCTestCase {
    private var previous: AccountItem?
    private var owner: AccountItem!
    private var recipient = ""
    override func setUpWithError() throws {
        try super.setUpWithError(); previous = SelectedWalletSettings.shared.currentAccount
        owner = try account(1, name: "QR owner"); recipient = try account(2, name: "Recipient").address
        SelectedWalletSettings.shared.commitInternalValue(owner)
    }
    override func tearDown() { SelectedWalletSettings.shared.commitInternalValue(previous); super.tearDown() }
    private func account(_ byte: UInt8, name: String) throws -> AccountItem {
        let key = Data(repeating: byte, count: 32)
        return AccountItem(address: try SS58AddressFactory().address(fromAccountId: key, type: SNAddressType(chain: .sora)), cryptoType: .sr25519, networkType: 69, username: name, publicKeyData: key, settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
    }
    private struct Fixture { let model: GenerateQRViewModel; let service: GeneratedQRService; let route: GeneratedQRRoute; let view: GeneratedQRView; let output: GeneratedQROutput; let fee: GeneratedQRFee; let share: GeneratedQRShare; let balances: GeneratedQRBalances }
    private func make(scannerShown: Bool = false, assets: GeneratedQRAssets = GeneratedQRAssets()) -> Fixture {
        let service = GeneratedQRService(); let route = GeneratedQRRoute(); let view = GeneratedQRView(); let output = GeneratedQROutput(); let fee = GeneratedQRFee(); let share = GeneratedQRShare(); let network = WalletNetworkOperationFactoryProtocolMock(); network.transferFeeClosure = { try await fee.estimate($0) }
        let balances = GeneratedQRBalances(values: [WalletAssetId.xor.rawValue: 10, WalletAssetId.val.rawValue: 20])
        let model = GenerateQRViewModel(qrService: service, sharingFactory: share, accountId: owner.publicKeyData.toHex(), address: owner.address, username: owner.username,
            fiatService: GeneratedQRFiat(), assetManager: assets, assetsProvider: balances, qrEncoder: GeneratedQRCoder(), networkFacade: network,
            providerFactory: BalanceProviderFactory(accountId: "", cacheFacade: CoreDataCacheFacade.shared, networkOperationFactory: network, identifierFactory: SingleProviderIdentifierFactory()),
            feeProvider: FeeProvider(), marketCapService: GeneratedQRMarket(), isScanQRShown: scannerShown)
        model.view = view; model.wireframe = route
        model.setupReceiveView = { output.received.append($0); output.deliveryThreads.append(Thread.isMainThread) }
        model.setupRequestView = { output.requests.append($0) }; model.setupSwicherView = { output.switcher = $0; output.switchUpdates += 1 }; model.updateContent = { output.modes.append($0) }; model.showShareContent = { output.shared.append($0) }
        return Fixture(model: model, service: service, route: route, view: view, output: output, fee: fee, share: share, balances: balances)
    }
    private func pause() async { try? await Task.sleep(nanoseconds: 40_000_000) }
    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 { if condition() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }; XCTFail("QR flow did not finish", file: file, line: line)
    }
    private func scan(_ f: Fixture, amount: Decimal? = nil, asset: String? = WalletAssetId.val.rawValue) {
        f.model.scanQRCodeButtonTapped(); f.route.scanCompletion?(ScanQRResult(firstName: recipient, receiverInfo: ReceiveInfo(accountId: "recipient", assetId: asset, amount: amount.map(AmountDecimal.init(value:)), details: nil)))
    }
    func testInitialScreenPublishesBothModesAndTheOwnerRequest() {
        let f = make(); f.model.viewDidLoad(); XCTAssertEqual(f.output.switcher?.buttonViewModels.map(\.isSelected), [true, false]); XCTAssertEqual(f.output.requests.count, 1); XCTAssertEqual(f.output.requests.first?.address, owner.address); XCTAssertEqual(f.output.requests.first?.username, owner.username)
    }
    func testSwitchingModesPublishesOnlyRealSelectionChanges() {
        let f = make(); f.model.viewDidLoad(); f.output.switcher?.buttonViewModels[1].actionBlock?(); XCTAssertEqual(f.output.switcher?.buttonViewModels.map(\.isSelected), [false, true]); XCTAssertEqual(f.output.modes, [.request]); f.output.switcher?.buttonViewModels[1].actionBlock?(); XCTAssertEqual(f.output.switchUpdates, 2)
        f.output.switcher?.buttonViewModels[0].actionBlock?(); XCTAssertEqual(f.output.modes, [.request, .receive]); XCTAssertEqual(f.output.switcher?.buttonViewModels.map(\.isSelected), [true, false])
    }
    func testGenerationEncodesTheOriginalAccountWithoutAnAmount() {
        let f = make(); f.model.viewDidLoad(); XCTAssertEqual(f.service.infos, [ReceiveInfo(accountId: owner.publicKeyData.toHex(), assetId: WalletAssetId.xor.rawValue, amount: nil, details: "")]); XCTAssertGreaterThan(f.service.sizes[0].width, 0); XCTAssertEqual(f.service.sizes[0].width, f.service.sizes[0].height)
    }
    func testReceiveAddressAndNameBelongToTheGeneratedAccount() async {
        let f = make(); f.model.viewDidLoad(); f.service.complete(0); await wait { f.output.received.last?.qrImage != nil }; XCTAssertEqual(f.output.received.last?.address, owner.address); XCTAssertEqual(f.output.received.last?.name, owner.username)
    }
    func testChangingSelectedWalletWhileGeneratingCannotRelabelAnOldQR() async throws {
        let f = make(); f.model.viewDidLoad(); SelectedWalletSettings.shared.commitInternalValue(try account(3, name: "Another wallet")); f.service.complete(0); await wait { f.output.received.last?.qrImage != nil }
        XCTAssertEqual(f.output.received.last?.address, owner.address); XCTAssertEqual(f.output.received.last?.name, owner.username)
    }
    func testGenerationPublishesTheReceiveModelOnMain() async {
        let f = make(); f.model.viewDidLoad(); let done = expectation(description: "background completion")
        XCTAssertEqual(f.service.completions.count, 1)
        guard !f.service.completions.isEmpty else { return }
        let delivery = BackgroundQRDelivery(f.service.completions.removeFirst())
        DispatchQueue.global().async {
            XCTAssertFalse(Thread.isMainThread)
            delivery.complete()
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 5)
        await wait { f.output.received.last?.qrImage != nil }
        XCTAssertEqual(f.output.deliveryThreads, [true, true])
    }
    func testShareUsesTheSameAccountAndImageAsTheDisplayedQR() async {
        let f = make(); f.model.viewDidLoad(); f.service.complete(0); await wait { f.output.received.last?.qrImage != nil }; f.output.received.last?.shareHandler?()
        XCTAssertEqual(f.share.infos.first?.accountId, owner.publicKeyData.toHex()); XCTAssertTrue(f.share.images.first === f.output.received.last?.qrImage); XCTAssertEqual(f.output.shared.first?.first as? String, "share-fixture")
    }
    func testChangingWalletRevokesThePreviousReceiveCardActions() async throws {
        let f = make()
        f.model.viewDidLoad()
        f.service.complete(0)
        await wait { f.output.received.last?.qrImage != nil }
        let row = try XCTUnwrap(f.output.received.last)
        let clipboard = UIPasteboard.general.items
        defer { UIPasteboard.general.items = clipboard }
        UIPasteboard.general.string = "fixture"
        SelectedWalletSettings.shared.commitInternalValue(try account(3, name: "Other"))
        try XCTUnwrap(row.accountTapHandler)()
        try XCTUnwrap(row.shareHandler)()
        try XCTUnwrap(row.scanQRHandler)()
        XCTAssertEqual(UIPasteboard.general.string, "fixture")
        XCTAssertTrue(f.share.images.isEmpty)
        XCTAssertTrue(f.output.shared.isEmpty)
        XCTAssertEqual(f.route.scans, 0)
        SelectedWalletSettings.shared.commitInternalValue(owner)
        row.accountTapHandler?()
        XCTAssertEqual(UIPasteboard.general.string, owner.address)
    }
    func testPreviousReceiveCardCannotShareTheReplacementCode() async throws {
        let f = make()
        f.model.viewDidLoad()
        f.service.complete(0)
        await wait { f.output.received.last?.qrImage != nil }
        let stale = try XCTUnwrap(f.output.received.last?.shareHandler)
        f.model.viewDidLoad()
        let replacement = UIImage()
        f.service.complete(1, image: replacement)
        await wait { f.output.received.last?.qrImage === replacement }
        stale()
        XCTAssertTrue(f.share.images.isEmpty)
        f.output.received.last?.shareHandler?()
        XCTAssertEqual(f.share.images.count, 1)
        XCTAssertTrue(f.share.images.last === replacement)
    }
    func testReceiveCardCannotCopyAfterItsScreenModelIsReleased() async throws {
        var fixture: Fixture? = make()
        fixture?.model.viewDidLoad()
        let copy = try XCTUnwrap(fixture?.output.received.last?.accountTapHandler)
        let clipboard = UIPasteboard.general.items
        defer { UIPasteboard.general.items = clipboard }
        UIPasteboard.general.string = "fixture"
        fixture = nil
        copy()
        XCTAssertEqual(UIPasteboard.general.string, "fixture")
    }
    func testPaymentRequestCannotCopyOrShareAfterWalletRemoval() async throws {
        let service = GeneratedQRService(), share = GeneratedQRShare()
        let model = ReceiveViewModel(qrService: service, sharingFactory: share, accountId: owner.publicKeyData.toHex(),
                                     address: owner.address, selectedAsset: GeneratedQRAssets().assets[0], amount: AmountDecimal(value: 2),
                                     fiatService: nil, assetProvider: nil, assetManager: nil)
        var item: ReceiveItem?
        model.setupItems = { item = $0.first as? ReceiveItem }
        model.viewDidLoad()
        await wait { !service.completions.isEmpty }
        service.complete(0)
        await wait { item?.qrImage != nil }
        let row = try XCTUnwrap(item)
        let clipboard = UIPasteboard.general.items
        defer { UIPasteboard.general.items = clipboard }
        UIPasteboard.general.string = "fixture"
        SelectedWalletSettings.shared.commitInternalValue(nil)
        try XCTUnwrap(row.shareHandler)()
        try XCTUnwrap(row.accountTapHandler)()
        XCTAssertTrue(share.infos.isEmpty)
        XCTAssertEqual(UIPasteboard.general.string, "fixture")
        withExtendedLifetime(model) {}
    }
    func testRequestFromTheOldWalletCannotCreateAnotherCode() throws {
        let f = make()
        f.model.viewDidLoad()
        let request = try XCTUnwrap(f.output.requests.first)
        request.inputedAmount = 1
        XCTAssertTrue(request.canCreateRequest)
        SelectedWalletSettings.shared.commitInternalValue(try account(4, name: "Other"))
        XCTAssertFalse(request.canCreateRequest)
    }
    func testOutOfOrderGenerationCannotReplaceTheLatestImage() async {
        let f = make(); f.model.viewDidLoad(); f.model.viewDidLoad(); let latest = UIImage(systemName: "circle")!; let old = UIImage(systemName: "square")!
        f.service.complete(1, image: latest); await wait { f.output.received.last?.qrImage != nil }; f.service.complete(0, image: old); await pause(); XCTAssertTrue(f.output.received.last?.qrImage === latest)
    }
    func testStartingAnotherGenerationCancelsThePreviousOperation() {
        let f = make(); f.model.viewDidLoad(); f.model.viewDidLoad(); XCTAssertTrue(f.service.operations[0].isCancelled); XCTAssertFalse(f.service.operations[1].isCancelled)
    }
    func testDiscardedModelCancelsGenerationWithoutPublishing() async {
        var f: Fixture? = make(); let service = f!.service; weak let model = f!.model; let output = f!.output; f!.model.viewDidLoad(); f = nil; await pause(); XCTAssertNil(model); XCTAssertTrue(service.operations[0].isCancelled); service.complete(0); await pause(); XCTAssertEqual(output.received.count, 1); XCTAssertNil(output.received.last?.qrImage)
    }
    func testRetainingAReceiveRowDoesNotRetainItsScreenModel() async {
        var f: Fixture? = make(); let output = f!.output; weak let model = f!.model; f!.model.viewDidLoad(); f!.service.complete(0); await wait { output.received.last?.qrImage != nil }; f = nil; await pause(); XCTAssertNil(model)
    }
    func testGenerationFailureDoesNotPublishOrShareAnImage() async {
        let f = make(); f.model.viewDidLoad(); f.service.completions[0](.failure(GeneratedQRError.expected)); await pause(); XCTAssertEqual(f.output.received.last?.address, owner.address); XCTAssertNil(f.output.received.last?.qrImage); XCTAssertNil(f.output.received.last?.shareHandler); XCTAssertEqual(f.output.received.last?.isGenerating, false); XCTAssertTrue(f.output.shared.isEmpty)
    }
    func testRetryRegeneratesOnlyTheFailedCodeAndRestoresSharing() async throws {
        let f = make()
        f.model.viewDidLoad()
        f.service.completions[0](.failure(GeneratedQRError.expected))
        await wait { f.output.received.last?.retryHandler != nil }
        let retry = try XCTUnwrap(f.output.received.last?.retryHandler)
        retry()
        retry()
        XCTAssertEqual(f.service.infos.count, 2)
        XCTAssertEqual(f.service.infos.first, f.service.infos.last)
        XCTAssertTrue(f.output.received.last?.isGenerating == true)
        XCTAssertNil(f.output.received.last?.retryHandler)
        XCTAssertNil(f.output.received.last?.shareHandler)
        let recovered = UIImage()
        f.service.complete(0)
        f.service.complete(1, image: recovered)
        await wait { f.output.received.last?.qrImage === recovered }
        retry()
        XCTAssertEqual(f.service.operations.count, 2)
        XCTAssertNil(f.output.received.last?.retryHandler)
        f.output.received.last?.shareHandler?()
        XCTAssertTrue(f.share.images.first === recovered)
    }

    func testPaymentRequestRetryKeepsTheExactAmountAndAsset() async throws {
        let service = GeneratedQRService()
        let amount = try XCTUnwrap(AmountDecimal(string: "12.000000000000000001"))
        let model = ReceiveViewModel(qrService: service, sharingFactory: GeneratedQRShare(),
                                     accountId: owner.publicKeyData.toHex(), address: owner.address,
                                     selectedAsset: GeneratedQRAssets().assets[0], amount: amount,
                                     fiatService: nil, assetProvider: nil, assetManager: nil)
        var last: ReceiveItem?
        model.setupItems = { last = $0.first as? ReceiveItem }
        model.viewDidLoad()
        await wait { !service.completions.isEmpty }
        let first = try XCTUnwrap(service.completions.first)
        first(nil)
        await wait { last?.retryHandler != nil }
        let retry = try XCTUnwrap(last?.retryHandler)
        let cell = ReceiveCell(style: .default, reuseIdentifier: nil)
        cell.set(item: try XCTUnwrap(last), context: nil)
        try XCTUnwrap(cell.card.viewModel?.retryHandler)()
        retry()
        XCTAssertEqual(last?.isGenerating, true)
        XCTAssertNil(last?.shareHandler)
        XCTAssertEqual(service.infos.count, 2)
        XCTAssertEqual(service.infos.first, service.infos.last)
        XCTAssertEqual(service.infos.last?.amount, amount)
        let image = UIImage()
        service.complete(1, image: image)
        await wait { last?.qrImage === image }
        retry()
        XCTAssertEqual(service.infos.count, 2)
        XCTAssertNotNil(last?.shareHandler)
        XCTAssertNil(last?.retryHandler)
        XCTAssertEqual(last?.sendAssetViewModel?.amount, amount.stringValue)
    }

    func testShareKeepsExactRequestAndAddressTogetherInBothLanguages() throws {
        let manager = LocalizationManager.shared
        let language = manager.selectedLocalization
        defer { manager.selectedLocalization = language }
        let image = UIImage()
        let assets = GeneratedQRAssets().assets.map { asset in
            WalletAsset(identifier: asset.assetId, name: LocalizableResource { _ in asset.symbol },
                        symbol: asset.symbol, precision: Int16(asset.precision))
        }
        let factory = AccountShareFactory(address: owner.address, assets: assets, localizationManager: manager)
        var info = ReceiveInfo(accountId: owner.publicKeyData.toHex(), assetId: WalletAssetId.xor.rawValue,
                               amount: AmountDecimal(string: "12.000000000000000001"), details: nil)
        func text() throws -> String {
            let sources = factory.createSources(for: info, qrImage: image)
            XCTAssertTrue((sources.first as? UIImage) === image)
            XCTAssertEqual(sources.count, 2)
            return try XCTUnwrap(sources.last as? String)
        }
        manager.selectedLocalization = "en"
        XCTAssertEqual(try text(), "Please send 12.000000000000000001 XOR on SORA2\n" + owner.address)
        manager.selectedLocalization = "ja"
        XCTAssertEqual(try text(), "SORA2で12.000000000000000001 XORを送ってください\n" + owner.address)
        info.assetId = WalletAssetId.val.rawValue
        info.amount = AmountDecimal(string: "0.000001")
        XCTAssertTrue(try text().contains("0.000001 VAL"))
        info.assetId = "unknown"
        let addressOnly = try text()
        XCTAssertEqual(addressOnly, "SORA2の受取アドレス\n" + owner.address)
        info.assetId = WalletAssetId.xor.rawValue
        info.amount = nil
        XCTAssertEqual(try text(), addressOnly)
    }
    func testMissingGenerationResultDoesNotPublishAnImage() async {
        let f = make(); f.model.viewDidLoad(); f.service.completions[0](nil); await pause(); XCTAssertEqual(f.output.received.last?.address, owner.address); XCTAssertNil(f.output.received.last?.qrImage); XCTAssertNil(f.output.received.last?.shareHandler); XCTAssertEqual(f.output.received.last?.isGenerating, false)
    }
    func testAlreadyOpenScannerReturnsToItsOwner() {
        let f = make(scannerShown: true); f.model.scanQRCodeButtonTapped(); XCTAssertEqual(f.view.dismissals, 1); XCTAssertEqual(f.route.scans, 0)
    }
    func testScanWithoutAmountOpensAmountEntryForTheRequestedAsset() {
        let f = make(); scan(f); XCTAssertEqual(f.route.sends.count, 1); XCTAssertEqual(f.route.sends.first?.0, WalletAssetId.val.rawValue); XCTAssertEqual(f.route.sends.first?.1, recipient); XCTAssertTrue(f.fee.requests.isEmpty)
    }
    func testScanWithoutAnAssetUsesXor() {
        let f = make(); scan(f, asset: nil); XCTAssertEqual(f.route.sends.first?.0, WalletAssetId.xor.rawValue)
    }
    func testExactScannedAmountEstimatesFeeAndPreservesTransferFields() async {
        let f = make(); scan(f, amount: Decimal(string: "1.234567")!); await wait { !f.route.confirmations.isEmpty }
        XCTAssertEqual(f.route.confirmations.first?.0, WalletAssetId.val.rawValue); XCTAssertEqual(f.route.confirmations.first?.1, recipient); XCTAssertEqual(f.route.confirmations.first?.2, Decimal(string: "1.234567")); XCTAssertEqual(f.route.confirmations.first?.3, 1); XCTAssertEqual(f.fee.requests.count, 1)
        XCTAssertEqual(f.fee.requests.first?.context?[TransactionContextKeys.sourcePrecision], "6")
        XCTAssertEqual(f.route.reviewedPrecisions, [6])
    }
    func testScannedTokenPrecisionChangeWhileFeeIsPendingCannotOpenConfirmation() async {
        let token = "0x0003b1dbee890acfb1b3bc12d1bb3b4295f52755423f84d1751b2545cebf000b"
        let assets = GeneratedQRAssets()
        assets.assets.append(AssetInfo(id: token, symbol: "T", chainId: "", precision: 2, icon: nil, displayName: "Token", visible: true))
        let f = make(assets: assets)
        f.balances.values[token] = 5
        f.fee.hold = true
        scan(f, amount: Decimal(string: "1.25")!, asset: token)
        await wait { f.fee.pending.count == 1 }
        XCTAssertEqual(f.fee.requests.first?.context?[TransactionContextKeys.sourcePrecision], "2")
        assets.assets[assets.assets.count - 1].precision = 3
        f.fee.completeAll()
        await wait { f.route.errors == 1 }
        XCTAssertEqual(f.route.issue, WalletUX.text("This token is unavailable."))
        XCTAssertNil(f.route.retry)
        XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertTrue(f.route.reviewedPrecisions.isEmpty)
    }
    func testInvalidScannedAmountNeverReachesFeeEstimation() async {
        for amount in [Decimal(-1), .zero, .nan, Decimal(string: "0.0000001")!, Decimal(string: "1.0000001")!] {
            let f = make(); scan(f, amount: amount); await pause(); XCTAssertTrue(f.fee.requests.isEmpty, "invalid amount \(amount)"); XCTAssertTrue(f.route.confirmations.isEmpty)
            XCTAssertNotNil(f.route.issue)
            XCTAssertNil(f.route.retry)
            if !amount.isNaN && amount > 0 {
                XCTAssertEqual(f.route.issue, WalletUX.format("Invalid %@ amount. %@", "VAL", WalletUX.decimalLimit(6)))
            }
        }
    }
    func testUnknownScannedAssetNeverOpensTransferConfirmation() async {
        let f = make(); scan(f, amount: 1, asset: "unknown-asset"); await pause(); XCTAssertTrue(f.fee.requests.isEmpty); XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertEqual(f.route.issue, WalletUX.text("This token is unavailable."))
        XCTAssertNil(f.route.retry)
    }
    func testFailedFeeCanRetryTheSameRequest() async {
        let f = make(); f.fee.fee = 0; scan(f, amount: 2); await wait { f.route.errors == 1 }; XCTAssertTrue(f.route.confirmations.isEmpty)
        f.fee.fee = 1; f.route.retry?(); await wait { f.route.confirmations.count == 1 }; XCTAssertEqual(f.fee.requests.map { $0.amount.decimalValue }, [2, 2])
    }
    func testPreviousScannerCannotDeliverAnAddressAfterAnotherScannerOpens() throws {
        let f = make()
        f.model.scanQRCodeButtonTapped()
        let old = try XCTUnwrap(f.route.scanCompletion)
        f.model.scanQRCodeButtonTapped()
        old(ScanQRResult(firstName: recipient, receiverInfo: nil))
        XCTAssertTrue(f.route.sends.isEmpty)
        f.route.scanCompletion?(ScanQRResult(firstName: recipient, receiverInfo: nil))
        XCTAssertEqual(f.route.sends.count, 1)
    }
    func testNewScanDiscardsAnOutstandingFeeEvenWhenTheNextRequestHasNoAmount() async {
        let f = make()
        f.fee.hold = true
        scan(f, amount: 2)
        await wait { f.fee.pending.count == 1 }
        scan(f, asset: WalletAssetId.xor.rawValue)
        f.fee.completeAll()
        await pause()
        XCTAssertEqual(f.route.sends.count, 1)
        XCTAssertTrue(f.route.confirmations.isEmpty)
        XCTAssertEqual(f.route.errors, 0)
    }
    func testRetryFromAnOlderScanCannotReplaceTheNewerRequest() async throws {
        let f = make()
        f.fee.fee = 0
        scan(f, amount: 2)
        await wait { f.route.errors == 1 }
        let retry = try XCTUnwrap(f.route.retry)
        f.fee.fee = 1
        scan(f, amount: 3)
        retry()
        await wait { !f.route.confirmations.isEmpty }
        await pause()
        XCTAssertEqual(f.fee.requests.map { $0.amount.decimalValue }, [2, 3])
        XCTAssertEqual(f.route.confirmations.map { $0.2 }, [3])
    }
    func testWalletChangeBeforeTheScannedFeeTaskStartsCannotChangeTheSender() async throws {
        let f = make()
        scan(f, amount: 2)
        SelectedWalletSettings.shared.commitInternalValue(try account(4, name: "Changed"))
        await wait { f.route.errors > 0 || !f.route.confirmations.isEmpty }
        XCTAssertEqual(f.route.issue, WalletUX.text("Wallet changed. Scan the code again."))
        XCTAssertNil(f.route.retry)
        XCTAssertTrue(f.fee.requests.isEmpty)
        XCTAssertTrue(f.route.confirmations.isEmpty)
    }
    func testWalletChangeDuringFeeReadCannotOpenConfirmation() async throws {
        let f = make(); f.fee.hold = true; scan(f, amount: 2); await wait { f.fee.pending.count == 1 }; SelectedWalletSettings.shared.commitInternalValue(try account(4, name: "Changed")); f.fee.completeAll(); await wait { f.route.errors == 1 }; XCTAssertTrue(f.route.confirmations.isEmpty)
    }
}
private enum GeneratedQRError: Error { case expected }
private final class GeneratedQROutput {
    var received: [ReceiveQRViewModel] = []; var requests: [InputSendInfoViewModel] = []; var switcher: SwitcherViewModel?; var switchUpdates = 0; var modes: [GenerateQRMode] = []; var shared: [[Any]] = []; var deliveryThreads: [Bool] = []
}
/// The service hands off only its callback. No view or test fixture crosses queues.
private final class BackgroundQRDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: ((Result<UIImage, Error>?) -> Void)?

    init(_ callback: @escaping (Result<UIImage, Error>?) -> Void) {
        pending = callback
    }

    func complete() {
        let callback = lock.withLock {
            defer { pending = nil }
            return pending
        }
        guard let callback else {
            XCTFail("A QR delivery must be consumed only once")
            return
        }
        callback(.success(UIImage()))
    }
}

private final class GeneratedQRService: WalletQRServiceProtocol {
    var infos: [ReceiveInfo] = []; var sizes: [CGSize] = []; var operations: [Operation] = []; var completions: [(Result<UIImage, Error>?) -> Void] = []
    func generate(from info: ReceiveInfo, qrSize: CGSize, runIn queue: DispatchQueue, completionBlock: @escaping (Result<UIImage, Error>?) -> Void) throws -> Operation {
        infos.append(info); sizes.append(qrSize); completions.append(completionBlock); let op = BlockOperation {}; operations.append(op); return op
    }
    func complete(_ index: Int, image: UIImage = UIImage()) { completions[index](.success(image)) }
}
private final class GeneratedQRShare: AccountShareFactoryProtocol {
    var infos: [ReceiveInfo] = []; var images: [UIImage] = []
    func createSources(for receiveInfo: ReceiveInfo, qrImage: UIImage) -> [Any] { infos.append(receiveInfo); images.append(qrImage); return ["share-fixture"] }
}
private final class GeneratedQRView: UIViewController, GenerateQRViewProtocol {
    var controller: UIViewController { self }; var dismissals = 0
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) { dismissals += 1; completion?() }
}
private final class GeneratedQRRoute: GenerateQRWireframeProtocol {
    var reviewedPrecisions = [Int16]()
    var scanCompletion: ((ScanQRResult) -> Void)?; var scans = 0; var errors = 0; var retry: (() -> Void)?; var sends: [(String?, String)] = []; var confirmations: [(String, String, Decimal, Decimal)] = []
    func showAssetSelection(assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol, assetViewModelFactory: AssetViewModelFactory, assetsProvider: AssetProviderProtocol?, assetIds: [String], marketCapService: MarketCapServiceProtocol, completion: @escaping (String) -> Void) {}
    func showReceive(selectedAsset: AssetInfo, accountId: String, address: String, amount: AmountDecimal?, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, fiatService: FiatServiceProtocol?, assetProvider: AssetProviderProtocol?, assetManager: AssetManagerProtocol?) {}
    func showScanQR(on view: UIViewController, networkFacade: WalletNetworkOperationFactoryProtocol, assetManager: AssetManagerProtocol, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, assetsProvider: AssetProviderProtocol?, providerFactory: BalanceProviderFactory, feeProvider: FeeProviderProtocol, marketCapService: MarketCapServiceProtocol, scanCompletion: @escaping (ScanQRResult) -> Void) { scans += 1; self.scanCompletion = scanCompletion }
    func showConfirmSendingAsset(on controller: UIViewController?, assetId: String, walletService: WalletServiceProtocol, assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol, recipientAddress: String, firstAssetAmount: Decimal, reviewedPrecision: Int16, fee: Decimal, assetsProvider: AssetProviderProtocol?) { reviewedPrecisions.append(reviewedPrecision); confirmations.append((assetId, recipientAddress, firstAssetAmount, fee)) }
    var issue: String?
    func showScanIssue(on controller: UIViewController?, message: String) { errors += 1; issue = message }
    func showFeeEstimationError(on controller: UIViewController?, retry: @escaping () -> Void) { errors += 1; self.retry = retry }
    func showSend(on controller: UIViewController?, selectedTokenId: String?, selectedAddress: String, fiatService: FiatServiceProtocol?, assetManager: AssetManagerProtocol?, providerFactory: BalanceProviderFactory, networkFacade: WalletNetworkOperationFactoryProtocol?, assetsProvider: AssetProviderProtocol, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, marketCapService: MarketCapServiceProtocol) { sends.append((selectedTokenId, selectedAddress)) }
}
@MainActor private final class GeneratedQRFee {
    var fee: Decimal = 1; var hold = false; var requests: [TransferInfo] = []; var pending: [CheckedContinuation<Decimal, Error>] = []
    func estimate(_ info: TransferInfo) async throws -> Decimal { requests.append(info); if hold { return try await withCheckedThrowingContinuation { pending.append($0) } }; return fee }
    func completeAll() { let values = pending; pending.removeAll(); values.forEach { $0.resume(returning: fee) } }
}
private actor GeneratedQRFiat: FiatServiceProtocol { func getFiat() async -> [PIExactFiatData] { [] } }
private final class GeneratedQRBalances: AssetProviderProtocol {
    var values: [String: Decimal]; var unavailable: Set<String> = []; var observers = 0
    init(values: [String: Decimal]) { self.values = values }
    func getBalances(with assetIds: [String]) -> [BalanceData] { assetIds.compactMap { id in values[id].map { BalanceData(identifier: id, balance: AmountDecimal(value: $0)) } } }
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> { unavailable.intersection(assetIds) }
    func add(observer: AssetProviderObserverProtocol) { observers += 1 }; func remove(observer: AssetProviderObserverProtocol) { observers -= 1 }
}
private final class GeneratedQRAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []
    var assets = [AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18, icon: nil, displayName: "SORA", visible: true), AssetInfo(id: WalletAssetId.val.rawValue, symbol: "VAL", chainId: "", precision: 6, icon: nil, displayName: "Validator", visible: true)]
    func assetInfo(for identifier: String) -> AssetInfo? { assets.first { $0.assetId == identifier } }; func getAssetList() -> [AssetInfo]? { assets }; func updateAssetList(_ list: [AssetInfo]) {}; func saveAssetList(_ list: [AssetInfo]) {}
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }; func visibleCount() -> UInt { 2 }; func setup(for accountSettings: SelectedWalletSettings) {}
}
private struct GeneratedQRCoder: WalletQREncoderProtocol { func encode(receiverInfo: ReceiveInfo) throws -> Data { Data() } }
private final class GeneratedQRMarket: MarketCapServiceProtocol { func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] } }
