// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Combine
import SoraFoundation
import SoraUIKit
import SSFCloudStorage
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class WalletScreenBehaviorTests: XCTestCase {
    private var window: UIWindow!
    private var previousWindow: UIWindow?
    private var cleanup: (() -> Void)?
    private let words = (1...24).map { "fixtureword\($0)" }

    override func setUp() async throws {
        try await super.setUp()
        let theme = SoramitsuUI.shared.themeMode
        let language = LocalizationManager.shared.selectedLocalization
        let animations = UIView.areAnimationsEnabled
        cleanup = {
            SoramitsuUI.shared.themeMode = theme
            LocalizationManager.shared.selectedLocalization = language
            UIView.setAnimationsEnabled(animations)
        }
        SoramitsuUI.shared.themeMode = .manual(.light)
        LocalizationManager.shared.selectedLocalization = "en"
        UIView.setAnimationsEnabled(false)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        previousWindow = scene?.windows.first { $0.isKeyWindow }
        window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: UIScreen.main.bounds)
        window.frame = scene?.coordinateSpace.bounds ?? UIScreen.main.bounds
    }

    override func tearDown() async throws {
        // Complete the root controller's pending appearance before removing it.
        if window?.isHidden == false { await settle() }
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        previousWindow?.makeKeyAndVisible()
        cleanup?()
        cleanup = nil
        try await super.tearDown()
    }

    private func mount(_ controller: UIViewController) {
        window.rootViewController = UINavigationController(rootViewController: controller)
        window.makeKeyAndVisible()
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
    }

    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    private func title(_ button: UIButton) -> String? {
        button.currentTitle ?? button.configuration?.attributedTitle.map { String($0.characters) } ?? button.accessibilityLabel
    }

    private func settle() async {
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
        window.layoutIfNeeded()
    }

    func testRecoveryQuizCoversEverySupportedMnemonicLengthAndUsesDistinctPositions() {
        for count in [12, 15, 18, 21, 24] {
            var generator = SeededQuizRandom(seed: UInt64(count))
            var selected = Set<Int>()
            for _ in 0..<64 {
                let quiz = Quiz(words: Array(words.prefix(count)), using: &generator)
                XCTAssertEqual(quiz.correctAnswers.count, 3)
                XCTAssertEqual(Set(quiz.correctAnswers).count, 3)
                XCTAssertEqual(quiz.quizArray.count, 3)
                for (index, choices) in zip(quiz.correctAnswers, quiz.quizArray) {
                    XCTAssertTrue((1...count).contains(index))
                    XCTAssertEqual(choices.count, 3)
                    XCTAssertEqual(Set(choices).count, choices.count)
                    XCTAssertTrue(choices.contains(words[index - 1]))
                    XCTAssertTrue(choices.allSatisfy(Array(words.prefix(count)).contains))
                    selected.insert(index)
                }
            }
            XCTAssertEqual(selected, Set(1...count), "Every recovery word must be eligible for confirmation")
        }
    }

    func testRecoveryQuizHandlesRepeatedWordsWithoutDuplicateButtons() {
        var generator = SeededQuizRandom(seed: 7)
        let repeated = Array(repeating: "abandon", count: 11) + ["about"]
        let quiz = Quiz(words: repeated, using: &generator)
        for (position, options) in zip(quiz.correctAnswers, quiz.quizArray) {
            XCTAssertEqual(Set(options).count, options.count)
            XCTAssertTrue(options.contains(repeated[position - 1]))
            XCTAssertEqual(Set(options), Set(["abandon", "about"]))
        }
    }

    func testInvalidRecoveryWordCountDoesNotOfferConfirmation() {
        for count in [0, 1, 11, 13, 25] {
            let quiz = Quiz(words: Array(repeating: "fixture", count: count))
            XCTAssertTrue(quiz.correctAnswers.isEmpty)
            XCTAssertTrue(quiz.quizArray.isEmpty)
            let model = ConfirmPassphraseViewModel(mnemonic: Array(repeating: "fixture", count: count))
            let interactor = ConfirmationRecorder()
            model.interactor = interactor
            model.setup()
            XCTAssertNil(model.numbersItem)
            XCTAssertEqual(interactor.completions, 0)
        }
    }

    func testJapaneseConfirmationKeepsRecoveryChoicesVerbatim() {
        let language = LocalizationManager.shared.selectedLocalization
        defer { LocalizationManager.shared.selectedLocalization = language }
        LocalizationManager.shared.selectedLocalization = "ja"
        let item = WordNumberItem()
        item.index = 2
        item.variants = ["search", "review", "route"]
        var chosen: String?
        item.tryHandler = { chosen = $0 }
        let cell = WordNumberCell(style: .default, reuseIdentifier: nil)
        cell.set(item: item, context: nil)
        let buttons = all(UIButton.self, in: cell)
        XCTAssertEqual(buttons.compactMap(title), item.variants)
        buttons.first?.sendActions(for: .touchUpInside)
        XCTAssertEqual(chosen, "search")
    }

    func testRecoveryConfirmationAdvancesOnlyCorrectWordsAndCompletesOnce() throws {
        let model = ConfirmPassphraseViewModel(mnemonic: Array(words.prefix(12)))
        let interactor = ConfirmationRecorder()
        let wireframe = ConfirmationRouteRecorder()
        model.interactor = interactor
        model.wireframe = wireframe
        let view = ConfirmPassphraseViewController(viewModel: model)
        model.view = view
        mount(view)
        let item = try XCTUnwrap(model.numbersItem)
        XCTAssertEqual(model.currentStage, 0)
        XCTAssertFalse(all(WordNumberCell.self, in: view.view).isEmpty)
        item.tryHandler?("not a recovery word")
        XCTAssertEqual(model.currentStage, 0)
        XCTAssertEqual(wireframe.alerts.count, 1)
        wireframe.alerts.first?.actions.first?.handler?()
        for expectedStage in 1...3 {
            let index = try XCTUnwrap(model.quiz?.correctAnswers[model.currentStage])
            item.tryHandler?(model.mnemonic[index - 1])
            XCTAssertEqual(model.currentStage, expectedStage)
            XCTAssertEqual(item.currentStage, expectedStage)
        }
        XCTAssertEqual(interactor.completions, 1)
        item.tryHandler?(words[0])
        item.tryHandler?("stale event")
        XCTAssertEqual(interactor.completions, 1)
        XCTAssertEqual(wireframe.alerts.count, 1)
    }

    /// Saving the confirmed wallet can fail (the Keychain refused a write).
    /// The person is told, and can save it again or go through the check again.
    func testAFailedSaveIsShownAndCanBeRetriedOrRestarted() throws {
        struct Refused: Error {}
        let model = ConfirmPassphraseViewModel(mnemonic: Array(words.prefix(12)))
        let interactor = ConfirmationRecorder()
        let wireframe = ConfirmationRouteRecorder()
        model.interactor = interactor
        model.wireframe = wireframe
        model.setup()
        for _ in 0 ..< 3 {
            let item = try XCTUnwrap(model.numbersItem)
            let index = try XCTUnwrap(model.quiz?.correctAnswers[model.currentStage])
            item.tryHandler?(model.mnemonic[index - 1])
        }
        XCTAssertEqual(interactor.completions, 1)
        model.didReceive(error: Refused())
        let deadline = Date().addingTimeInterval(2)
        while wireframe.alerts.isEmpty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        let alert = try XCTUnwrap(wireframe.alerts.last)
        XCTAssertEqual(alert.message, WalletUX.text(
            "The wallet could not be saved on this iPhone. Your recovery phrase is unchanged. Try again."))
        XCTAssertEqual(alert.actions.count, 2)
        alert.actions[0].handler?()
        XCTAssertEqual(interactor.completions, 2, "Try again saves the same wallet again")
        alert.actions[1].handler?()
        XCTAssertEqual(model.currentStage, 0, "Cancel goes through the check again")
        XCTAssertNotNil(model.numbersItem)
    }

    func testRecoverySetupRestartsProgressAndIgnoresDetachedCellEvents() throws {
        let model = ConfirmPassphraseViewModel(mnemonic: Array(words.prefix(12)))
        let interactor = ConfirmationRecorder()
        model.interactor = interactor
        model.setup()
        let old = try XCTUnwrap(model.numbersItem)
        old.tryHandler?(model.mnemonic[old.index - 1])
        XCTAssertEqual(model.currentStage, 1)
        model.setup()
        XCTAssertEqual(model.currentStage, 0)
        let replacement = try XCTUnwrap(model.numbersItem)
        XCTAssertFalse(replacement === old)
        old.tryHandler?(model.mnemonic[replacement.index - 1])
        XCTAssertEqual(model.currentStage, 0)
        replacement.tryHandler?(model.mnemonic[replacement.index - 1])
        XCTAssertEqual(model.currentStage, 1)
        XCTAssertEqual(interactor.completions, 0)
    }

    func testRecoveryScreenAndChoiceItemsReleaseWhenClosed() {
        weak var releasedView: ConfirmPassphraseViewController?
        weak var releasedItem: WordNumberItem?
        autoreleasepool {
            let model = ConfirmPassphraseViewModel(mnemonic: Array(words.prefix(12)))
            let view = ConfirmPassphraseViewController(viewModel: model)
            model.view = view
            view.loadViewIfNeeded()
            releasedView = view
            releasedItem = model.numbersItem
        }
        XCTAssertNil(releasedView, "Recovery phrases must not be retained by a view/model cycle")
        XCTAssertNil(releasedItem, "A cell callback must not retain its own recovery-word item")
    }

    func testWelcomeButtonsDispatchCreateAndRestoreWithoutOpeningCloudConnection() throws {
        let presenter = WelcomeRecorder()
        let view = WelcomeViewController()
        view.presenter = presenter
        mount(view)
        XCTAssertEqual(presenter.setups, 1)
        XCTAssertGreaterThanOrEqual(presenter.appearances, 1)
        let buttons = all(UIButton.self, in: view.view)
        try XCTUnwrap(buttons.first { title($0) == R.string.localizable.create_account_title(preferredLanguages: ["en"]) })
            .sendActions(for: .touchUpInside)
        try XCTUnwrap(buttons.first { title($0) == R.string.localizable.recoveryTitleV2(preferredLanguages: ["en"]) })
            .sendActions(for: .touchUpInside)
        XCTAssertEqual(presenter.actions, ["create", "restore"])
        XCTAssertEqual(view.logo.image?.size, R.image.soraLogoBig()?.size)
        view.showLoading()
        view.hideLoading()
    }

    func testWalletNameScreenPassesEditedNameAndUsesInputHandler() throws {
        let presenter = WalletNameRecorder()
        let view = SetupAccountNameViewController()
        view.presenter = presenter
        mount(view)
        XCTAssertEqual(presenter.setups, 1)
        let field = try XCTUnwrap(all(UITextField.self, in: view.view).first)
        XCTAssertEqual(field.textContentType, .nickname)
        let handler = InputHandler(value: "", required: false, predicate: NSPredicate.notEmpty,
                                   processor: ByteLengthProcessor.username)
        view.set(viewModel: InputViewModel(inputHandler: handler))
        XCTAssertTrue(view.textField(field, shouldChangeCharactersIn: NSRange(location: 0, length: 0), replacementString: "Savings"))
        field.text = handler.value
        XCTAssertEqual(field.text, "Savings")
        XCTAssertFalse(view.textFieldShouldReturn(field))
        let button = try XCTUnwrap(all(UIButton.self, in: view.view).first {
            title($0) == R.string.localizable.transactionContinue(preferredLanguages: ["en"])
        })
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(presenter.userName, "Savings")
        XCTAssertEqual(presenter.proceeds, 1)
    }

    func testLocalizationRefreshIsImmediateOnMainAndReturnsToMainFromBackground() async {
        final class Presenter: LocalizedWalletPresenter {
            @MainActor var refreshed: (() -> Void)?
            @MainActor func reload() { refreshed?() }
        }

        let presenter = Presenter()
        let observer: Localizable = presenter
        var calls = 0
        presenter.refreshed = { calls += 1 }
        observer.applyLocalization()
        XCTAssertEqual(calls, 1)

        let completed = expectation(description: "Background localization refreshed the UI")
        presenter.refreshed = {
            XCTAssertTrue(Thread.isMainThread)
            calls += 1
            completed.fulfill()
        }
        DispatchQueue.global().async { observer.applyLocalization() }
        await fulfillment(of: [completed], timeout: 10)
        XCTAssertEqual(calls, 2)
    }

    func testInformationFactoryRendersAllSectionsAndLocalizationRefresh() async throws {
        let view = try XCTUnwrap(SettingsInformationFactory.createInformation().controller as? SettingsInformationViewController)
        mount(view)
        await settle()
        let table = try XCTUnwrap(all(UITableView.self, in: view.view).first)
        XCTAssertEqual(table.numberOfSections, 3)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 2)
        XCTAssertGreaterThanOrEqual(table.numberOfRows(inSection: 1), 3)
        XCTAssertGreaterThanOrEqual(table.numberOfRows(inSection: 2), 3)
        for section in 0..<table.numberOfSections {
            for row in 0..<table.numberOfRows(inSection: section) {
                let cell = try XCTUnwrap(table.dataSource?.tableView(table, cellForRowAt: IndexPath(row: row, section: section)))
                XCTAssertTrue(cell is SettingsInformationCell)
                XCTAssertFalse(all(UILabel.self, in: cell).compactMap(\.text).isEmpty)
            }
        }
        XCTAssertEqual(view.navigationItem.title, R.string.localizable.settingsInformationTitle(preferredLanguages: ["en"]))
        (view.presenter as? SettingsInformationPresenter)?.applyLocalization()
        await settle()
        XCTAssertEqual(table.numberOfSections, 3)
    }

    func testInformationRowsDispatchOnlyTheirOwnAction() async throws {
        let view = SettingsInformationViewController()
        mount(view)
        var actions: [String] = []
        let items = [InformationItem(title: "First", subtitle: "Details", rightItem: .arrow, onTap: { actions.append("first") }),
                     InformationItem(title: "Second", rightItem: .link, onTap: { actions.append("second") })]
        items[0].position = .first
        items[1].position = .last
        let section = SettingsInformationSection(items: items)
        var snapshot = SettingsInformationSnapshot()
        snapshot.appendSections([section])
        snapshot.appendItems(items, toSection: section)
        view.update(snapshot: snapshot)
        await settle()
        let table = try XCTUnwrap(all(UITableView.self, in: view.view).first)
        view.tableView(table, didSelectRowAt: IndexPath(row: 1, section: 0))
        view.tableView(table, didSelectRowAt: IndexPath(row: 99, section: 0))
        XCTAssertEqual(actions, ["second"])
        XCTAssertNotNil(view.tableView(table, viewForFooterInSection: 0))
    }

    func testImportCompletionRendersAccountAndRoutesContinueToPin() async throws {
        let wireframe = ImportedAccountRecorder()
        let address = "screen-fixture-\(UUID().uuidString)"
        let model = AccountImportedViewModel(importedAccountAddress: address,
            backedUpAccounts: [.init(name: "Imported savings", address: address)],
            googleAccount: ImportedAccountRecorder.listedBy, wireframe: wireframe)
        let view = AccountImportedViewController()
        view.viewModel = model
        mount(view)
        await settle()
        XCTAssertEqual(model.snapshot.numberOfItems, 1)
        guard case let .accountImported(item) = try XCTUnwrap(model.snapshot.itemIdentifiers.first) else {
            return XCTFail("Expected imported account row")
        }
        XCTAssertEqual(item.accountName, "Imported savings")
        XCTAssertEqual(item.accountAddress, address)
        item.continueTapHandler?()
        XCTAssertEqual(wireframe.pinSetups, 1)
        item.loadMoreTapHandler?()
        XCTAssertEqual(wireframe.backups.map(\.address), [address])
        // The remaining backups stay tied to the Google account that listed them.
        XCTAssertEqual(wireframe.googleAccounts, [ImportedAccountRecorder.listedBy])
        let table = try XCTUnwrap(all(UITableView.self, in: view.view).first)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
    }

    func testImportIntoExistingSessionDismissesAndInvokesCompletion() {
        let wireframe = ImportedAccountRecorder()
        var completions = 0
        let model = AccountImportedViewModel(importedAccountAddress: "absent", backedUpAccounts: [],
                                            googleAccount: ImportedAccountRecorder.listedBy,
                                            wireframe: wireframe, endAddingBlock: { completions += 1 })
        model.reload()
        guard case let .accountImported(item) = model.snapshot.itemIdentifiers.first else {
            return XCTFail("Expected imported account row")
        }
        XCTAssertEqual(item.accountName, "")
        XCTAssertEqual(item.accountAddress, "")
        item.continueTapHandler?()
        XCTAssertEqual(wireframe.dismissals, 1)
        XCTAssertEqual(wireframe.pinSetups, 0)
        XCTAssertEqual(completions, 1)
    }
}

private struct SeededQuizRandom: RandomNumberGenerator {
    var seed: UInt64
    mutating func next() -> UInt64 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return seed
    }
}

private final class ConfirmationRecorder: AccountConfirmInteractorInputProtocol {
    var completions = 0
    func requestWords() {}
    func confirm(words: [String]) {}
    func skipConfirmation() { completions += 1 }
}

private final class ConfirmationRouteRecorder: ConfirmPassphraseWireframeProtocol {
    var alerts: [AlertPresentableViewModel] = []
    func proceed(on controller: UIViewController?) {}
    func present(viewModel: AlertPresentableViewModel, style: UIAlertController.Style, from view: ControllerBackedProtocol?) {
        alerts.append(viewModel)
    }
}

private final class WelcomeRecorder: OnboardingMainPresenterProtocol {
    var setups = 0
    var appearances = 0
    var actions: [String] = []
    func setup() { setups += 1 }
    func viewWillAppear() { appearances += 1 }
    func activateSignup() { actions.append("create") }
    func activateAccountRestore() { actions.append("restore") }
    func activateCloudStorageConnection() { actions.append("cloud") }
}

private final class WalletNameRecorder: UsernameSetupPresenterProtocol {
    var userName: String?
    var setups = 0
    var proceeds = 0
    func setup() { setups += 1 }
    func proceed() { proceeds += 1 }
    func endEditing() {}
    func activateURL(_ url: URL) {}
}

private final class ImportedAccountRecorder: AccountImportedWireframeProtocol {
    var pinSetups = 0
    var dismissals = 0
    var backups: [OpenBackupAccount] = []
    func showSetupPinCode() { pinSetups += 1 }
    static let listedBy = CloudStorageAccountIdentity(userID: "imported-list-google-user", email: "imported@example.com")
    var googleAccounts = [CloudStorageAccountIdentity]()
    func showBackepedAccounts(accounts: [OpenBackupAccount], googleAccount: CloudStorageAccountIdentity) {
        backups = accounts; googleAccounts.append(googleAccount)
    }
    func dismiss(completion: (() -> Void)?) { dismissals += 1; completion?() }
}

extension WalletScreenBehaviorTests {
    func testAssetListRendersRowsSearchEmptyStateAndEditingMode() async throws {
        let model = ScreenProductRecorder()
        let view = ProductListViewController(viewModel: model)
        mount(view)
        let asset = AssetInfo(id: WalletAssetId.xor.rawValue, symbol: "XOR", chainId: "", precision: 18,
                              icon: nil, displayName: "SORA", visible: true)
        var presentation = AssetViewModel(identifier: asset.assetId, title: "SORA", subtitle: "XOR",
                                          amountText: "12 XOR", fiatText: "$2", icon: nil, mode: .view)
        presentation.priceLoadFinished = true
        model.setupItems?([AssetListItem(assetInfo: asset, assetViewModel: presentation, balance: 12)])
        await settle()
        let table = try XCTUnwrap(all(UITableView.self, in: view.view).first)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
        XCTAssertTrue(all(UILabel.self, in: view.view).contains { $0.text == "SORA" })
        XCTAssertTrue(all(UILabel.self, in: view.view).contains { $0.text == "12 XOR" }, "the amount is the row's number")
        let search = try XCTUnwrap(view.navigationItem.searchController)
        view.willPresentSearchController(search)
        search.searchBar.text = "missing token"
        view.updateSearchResults(for: search)
        XCTAssertEqual(model.searchText, "missing token")
        XCTAssertTrue(model.isActiveSearch)
        model.setupItems?([])
        await settle()
        XCTAssertEqual(table.numberOfRows(inSection: 0), 0)
        XCTAssertTrue(all(UILabel.self, in: view.view).contains {
            !$0.isHidden && $0.text == R.string.localizable.searchEmptyState(preferredLanguages: ["en"])
        })
        view.willDismissSearchController(search)
        XCTAssertFalse(model.isActiveSearch)
        view.editTapped()
        XCTAssertEqual(model.mode, .edit)
        XCTAssertTrue(table.dragInteractionEnabled)
        XCTAssertNil(view.navigationItem.rightBarButtonItem)
        view.doneTapped()
        XCTAssertEqual(model.mode, .view)
        XCTAssertFalse(table.dragInteractionEnabled)
        XCTAssertNotNil(view.navigationItem.rightBarButtonItem)
        view.crossButtonTapped()
        XCTAssertEqual(model.dismissals, 1)
    }

    func testReceiveCardReplacesAccountAndDispatchesEachAction() throws {
        let view = ReceiveQRView()
        let controller = UIViewController()
        controller.view = view
        mount(controller)
        var calls: [String] = []
        let address = WalletScreenTestAddresses.mainId
        view.viewModel = ReceiveQRViewModel(name: "Savings", address: address, qrImage: UIImage(),
            shareHandler: { calls.append("share") }, scanQRHandler: { calls.append("scan") },
            accountTapHandler: { calls.append("account") })
        let account = try XCTUnwrap(all(UIControl.self, in: view).first { $0.accessibilityLabel == "Savings, " + address })
        account.sendActions(for: .touchUpInside)
        let buttons = all(SoramitsuButton.self, in: view)
        XCTAssertEqual(buttons.count, 2)
        buttons.forEach { $0.sendActions(for: .touchUpInside) }
        XCTAssertEqual(Set(calls), Set(["share", "scan", "account"]))
        XCTAssertEqual(calls.count, 3)
        view.viewModel = ReceiveQRViewModel(name: "", address: "replacement-address", qrImage: nil)
        XCTAssertFalse(all(UILabel.self, in: view).contains { !$0.isHidden && $0.text == "Savings" })
        XCTAssertEqual(account.accessibilityLabel, "replacement-address")
        account.sendActions(for: .touchUpInside)
        XCTAssertEqual(calls.count, 3, "Reused views must not call the previous account's action")
    }

    func testReceiveCardShowsRetryOnlyAfterFailureAndRetainsTheAddress() throws {
        let card = ReceiveQRView()
        let address = WalletScreenTestAddresses.mainId
        var retries = 0
        card.viewModel = ReceiveQRViewModel(name: address, address: address, qrImage: nil,
                                            accountTapHandler: {}, isGenerating: true)
        let spinner = try XCTUnwrap(all(UIActivityIndicatorView.self, in: card).first { $0.accessibilityIdentifier == "receive.generating" })
        let retry = try XCTUnwrap(all(UIButton.self, in: card).first { $0.accessibilityIdentifier == "receive.retry" })
        XCTAssertTrue(spinner.isAnimating)
        XCTAssertTrue(retry.isHidden)
        card.viewModel = ReceiveQRViewModel(name: address, address: address, qrImage: nil,
                                            accountTapHandler: {}, retryHandler: { retries += 1 })
        XCTAssertFalse(spinner.isAnimating)
        XCTAssertFalse(retry.isHidden)
        XCTAssertTrue(all(UILabel.self, in: card).contains { $0.text == address })
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)
        card.viewModel = ReceiveQRViewModel(name: address, address: address, qrImage: UIImage(), shareHandler: {})
        XCTAssertTrue(retry.isHidden)
        retry.sendActions(for: .touchUpInside)
        XCTAssertEqual(retries, 1)
    }

    func testReceiveCopyFeedbackFollowsConfirmedAddressAndClearsOnReuse() async throws {
        let card = ReceiveQRView()
        let address = WalletScreenTestAddresses.mainId
        var taps = 0
        var model = ReceiveQRViewModel(name: "Savings", address: address, qrImage: nil,
                                       accountTapHandler: { taps += 1 }, isGenerating: true)
        card.viewModel = model
        let copy = try XCTUnwrap(all(UIControl.self, in: card).first { $0.accessibilityIdentifier == "receive.account" })
        let title = try XCTUnwrap(all(UILabel.self, in: card).first { $0.accessibilityIdentifier == "receive.copy-title" })
        copy.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, 1)
        card.addressCopied("stale")
        XCTAssertEqual(title.text, WalletUX.text("Copy address"))
        card.addressCopied(address)
        XCTAssertEqual(title.text, WalletUX.text("Copied"))
        model.isGenerating = false
        model.retryHandler = {}
        card.viewModel = model
        XCTAssertEqual(title.text, WalletUX.text("Copied"))
        card.viewModel = ReceiveQRViewModel(name: "", address: "replacement", qrImage: nil, accountTapHandler: {})
        card.addressCopied(address)
        XCTAssertEqual(title.text, WalletUX.text("Copy address"))
        XCTAssertEqual(copy.accessibilityLabel, "replacement")
        XCTAssertEqual(copy.accessibilityHint, WalletUX.text("Copy address"))
        card.addressCopied("replacement", resetAfter: 0)
        XCTAssertEqual(title.text, WalletUX.text("Copied"))
        await settle()
        XCTAssertEqual(title.text, WalletUX.text("Copy address"))
    }

    func testReceiveScreenSwitchesRequestAndReceiveWithoutShowingBoth() async throws {
        let model = ScreenReceiveRecorder()
        let view = GenerateQRViewController(viewModel: model)
        mount(view)
        await settle()
        let receive = try XCTUnwrap(all(ReceiveQRView.self, in: view.view).first)
        let request = try XCTUnwrap(all(InputSendInfoView.self, in: view.view).first)
        XCTAssertFalse(receive.isHidden)
        XCTAssertTrue(request.isHidden)
        model.updateContent?(.request)
        await settle()
        XCTAssertTrue(receive.isHidden)
        XCTAssertFalse(request.isHidden)
        model.setupReceiveView?(ReceiveQRViewModel(name: "Main", address: WalletScreenTestAddresses.mainId, qrImage: UIImage()))
        await settle()
        XCTAssertTrue(receive.isHidden, "A late QR must not cover the active request")
        model.updateContent?(.receive)
        await settle()
        XCTAssertFalse(receive.isHidden)
        XCTAssertTrue(request.isHidden)
        XCTAssertFalse(request.assetView.textField.isFirstResponder)
        view.beginAppearanceTransition(false, animated: false)
        view.endAppearanceTransition()
        XCTAssertEqual(model.closes, 0, "Covering Receive must not restart its presenting scanner")
    }

    func testSendAmountFieldRejectsPartiallyNumericPastedInput() {
        let model = ScreenAmountRecorder()
        let view = InputAssetAmountViewController(viewModel: model)
        mount(view)
        let field = view.assetView.textField
        for text in ["1garbage", "1..2", "1e2", "-1", "NaN"] {
            field.text = text
            field.sendActions(for: .editingChanged)
            XCTAssertEqual(model.inputedFirstAmount, 0, "Invalid amount: \(text)")
        }
        field.text = "12" + (Locale.current.decimalSeparator ?? ".") + "5"
        field.sendActions(for: .editingChanged)
        XCTAssertEqual(model.inputedFirstAmount, Decimal(string: "12.5"))
    }

    func testSwapAmountFieldsRejectPartiallyNumericPastedInput() throws {
        let model = ScreenSwapRecorder()
        let view = PolkaswapViewController(viewModel: model)
        model.view = view
        mount(view)
        let fields = try XCTUnwrap(all(InputAssetsView.self, in: view.view).first)
        for field in [fields.firstAsset.textField, fields.secondAsset.textField] {
            for text in ["1garbage", "1..2", "1e2", "-1"] {
                field.text = text
                field.sendActions(for: .editingChanged)
                let amount = field === fields.firstAsset.textField ? model.inputedFirstAmount : model.inputedSecondAmount
                XCTAssertEqual(amount, 0, "Invalid amount: \(text)")
            }
        }
        XCTAssertEqual(model.recalculations, [.one, .one, .one, .one, .two, .two, .two, .two])
    }

    func testSwapUpdatesBothSidesAndInputDispatchesTheMatchingField() async throws {
        let model = ScreenSwapRecorder()
        let view = PolkaswapViewController(viewModel: model)
        model.view = view
        mount(view)
        let assets = try XCTUnwrap(all(InputAssetsView.self, in: view.view).first)
        view.updateFirstAsset(symbol: "XOR", image: nil)
        view.updateSecondAsset(symbol: "VAL", image: nil)
        view.updateFirstAsset(balance: "100 XOR")
        view.updateSecondAsset(balance: "20 VAL")
        view.updateFirstAsset(fiatText: "$3")
        view.updateSecondAsset(fiatText: "$4")
        view.set(firstAmountText: "2")
        view.set(secondAmountText: "3")
        view.update(slippageTolerance: "0.5%")
        view.update(selectedMarket: "XYK")
        view.updateMiddleButton(isEnabled: true)
        view.setupButton(isEnabled: true)
        view.updateReviewButton(title: "Review swap")
        view.updateFirstAsset(state: .default, amountColor: .fgPrimary, fiatColor: .fgSecondary)
        view.updateSecondAsset(state: .default, amountColor: .fgPrimary, fiatColor: .fgSecondary)
        view.update(isNeedLoadingState: false)
        view.setupMarketButton(isLoadingState: false)
        await settle()
        XCTAssertEqual(assets.firstAsset.sora.assetSymbol, "XOR")
        XCTAssertEqual(assets.secondAsset.sora.assetSymbol, "VAL")
        XCTAssertEqual(assets.firstAsset.textField.text, "2")
        XCTAssertEqual(assets.secondAsset.textField.text, "3")
        XCTAssertEqual(assets.firstAsset.sora.fullFiatText, "100 XOR")
        XCTAssertEqual(assets.secondAsset.sora.fullFiatText, "20 VAL")
        assets.firstAsset.textField.sendActions(for: .editingDidBegin)
        XCTAssertEqual(model.focusedField, .one)
        assets.firstAsset.textField.sendActions(for: .editingChanged)
        XCTAssertEqual(model.inputedFirstAmount, 2)
        assets.secondAsset.textField.sendActions(for: .editingDidBegin)
        assets.secondAsset.textField.sendActions(for: .editingChanged)
        XCTAssertEqual(model.focusedField, .two)
        XCTAssertEqual(model.inputedSecondAmount, 3)
        XCTAssertEqual(model.recalculations, [.one, .two])
        assets.middleButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.reversals, 1)
        view.set(firstAmountText: "0")
        view.set(secondAmountText: "0")
        await settle()
        XCTAssertEqual(assets.firstAsset.textField.text, "")
        XCTAssertEqual(assets.secondAsset.textField.text, "")
    }

    func testSendScreenDisplaysRecipientBalanceAndUpdatedAmount() async {
        let model = ScreenAmountRecorder()
        let view = InputAssetAmountViewController(viewModel: model)
        mount(view)
        view.updateFirstAsset(symbol: "XOR", image: nil)
        view.updateFirstAsset(balance: "100 XOR")
        view.updateFirstAsset(fiatText: "$2")
        view.updateRecipientView(with: WalletScreenTestAddresses.savingsId)
        view.set(firstAmountText: "5")
        view.setupButton(isEnabled: true)
        view.updateFirstAsset(state: .default, amountColor: .fgPrimary, fiatColor: .fgSecondary)
        await settle()
        XCTAssertEqual(view.assetView.textField.text, "5")
        XCTAssertEqual(view.assetView.sora.assetSymbol, "XOR")
        XCTAssertEqual(view.assetView.sora.fullFiatText, "100 XOR")
        XCTAssertEqual(view.recipientCard.address, WalletScreenTestAddresses.savingsId)
        XCTAssertFalse(view.recipientCard.selectedRow.isHidden)
        view.recipientCard.chosenView.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.addressRequests, 0)
        XCTAssertTrue(view.recipientCard.chosenView.isShowingAddress)
        XCTAssertEqual(view.assetView.textField.text, "5")
        view.recipientCard.clearRecipientButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.addressRequests, 1)
        view.updateRecipientView(with: "")
        XCTAssertTrue(view.recipientCard.selectedRow.isHidden)
        view.set(firstAmountText: "0")
        await settle()
        XCTAssertEqual(view.assetView.textField.text, "")
    }
}

private final class ScreenProductRecorder: Produtable {
    let searchBarPlaceholder = "Search tokens"
    let navigationTitle = "Assets"
    var searchText = ""
    var mode: WalletViewMode = .view { didSet { setupNavigationBar?(mode) } }
    var isActiveSearch = false
    var setupNavigationBar: ((WalletViewMode) -> Void)?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var dismiss: ((Bool) -> Void)?
    var dismissals = 0
    func viewDidLoad() { setupNavigationBar?(mode); setupItems?([]) }
    func viewdismissed() { dismissals += 1 }
}

private final class ScreenReceiveRecorder: GenerateQRViewModelProtocol {
    var setupSwicherView: ((SwitcherViewModel) -> Void)?
    var setupReceiveView: ((ReceiveQRViewModel) -> Void)?
    var setupRequestView: ((InputSendInfoViewModel) -> Void)?
    var updateContent: ((GenerateQRMode) -> Void)?
    var showShareContent: (([Any]) -> Void)?
    var closes = 0
    var closeHadler: (() -> Void)? { { [weak self] in self?.closes += 1 } }
    func viewDidLoad() {
        setupSwicherView?(SwitcherViewModel(buttonViewModels: [
            .init(title: "Receive", isSelected: true), .init(title: "Request", isSelected: false)]))
        setupReceiveView?(ReceiveQRViewModel(name: "Main", address: WalletScreenTestAddresses.mainId, qrImage: UIImage()))
        updateContent?(.receive)
    }
}

private final class ScreenAmountRecorder: InputAssetAmountViewModelProtocol {
    var inputedFirstAmount: Decimal = 0
    var addressRequests = 0
    func viewDidLoad() {}
    func choiceBaseAssetButtonTapped() {}
    func reviewButtonTapped() {}
    func clearRecipient() { addressRequests += 1 }
    func didSelect(variant: Decimal) {}
}

private final class ScreenSwapRecorder: LiquidityViewModelProtocol {
    weak var view: PolkaswapViewController?
    var title: String? { "Swap" }
    var imageName: String? { nil }
    var firstFieldEmptyStateFullFiatText: String? { "Pay" }
    var secondFieldEmptyStateFullFiatText: String? { "Receive" }
    var isSwap: Bool { true }
    var actionButtonImage: UIImage? { nil }
    var inputedFirstAmount: Decimal = 0
    var inputedSecondAmount: Decimal = 0
    lazy var middleButtonActionHandler: (() -> Void)? = { [weak self] in self?.reversals += 1 }
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var focusedField: FocusedField = .one
    var recalculations: [FocusedField] = []
    var reversals = 0
    func viewDidLoad() { view?.setupButton(isEnabled: false) }
    func choiсeBaseAssetButtonTapped() {}
    func choiсeTargetAssetButtonTapped() {}
    func changeSlippageTolerance() {}
    func reviewButtonTapped() {}
    func recalculate(field: FocusedField) { recalculations.append(field) }
    func didSelect(variant: Decimal) {}
}

extension WalletScreenBehaviorTests {
    private func detail(_ title: String = "Reward", fiat: String? = "$1", progress: Float? = nil) -> DetailViewModel {
        DetailViewModel(title: title,
            assetAmountText: SoramitsuTextItem(text: "10 XOR", fontData: FontType.textM, textColor: .fgPrimary),
            fiatAmountText: fiat.map { SoramitsuTextItem(text: $0, fontData: FontType.textS, textColor: .fgSecondary) },
            type: progress.map(DetailsType.progress) ?? .casual)
    }

    func testClaimSnapshotIdentityIncludesRewardAndAdmissionChanges() {
        let original = ClaimRewardsItem(rewardText: "1 XOR", amountText: "", image: nil, claimPossible: false, detailsViewModel: [])
        let changedReward = ClaimRewardsItem(rewardText: "2 XOR", amountText: "", image: nil, claimPossible: false, detailsViewModel: [])
        let changedAdmission = ClaimRewardsItem(rewardText: "1 XOR", amountText: "", image: nil, claimPossible: true, detailsViewModel: [])
        XCTAssertNotEqual(original, changedReward)
        XCTAssertNotEqual(original, changedAdmission)
        XCTAssertEqual(Set([original, changedReward, changedAdmission]).count, 3)
    }

    func testDetailSnapshotIdentityIncludesFiatTitleProgressAndInformationAvailability() {
        let original = detail()
        let changedFiat = detail(fiat: "$2")
        let changedTitle = detail("Network fee")
        let changedProgress = detail(progress: 0.5)
        let changedInfo = detail()
        changedInfo.infoHandler = {}
        XCTAssertNotEqual(original, changedFiat)
        XCTAssertNotEqual(original, changedTitle)
        XCTAssertNotEqual(original, changedProgress)
        XCTAssertNotEqual(original, changedInfo)
        XCTAssertEqual(Set([original, changedFiat, changedTitle, changedProgress, changedInfo]).count, 5)
        XCTAssertEqual(original, detail())
    }

    func testClaimScreenRefreshesUnpricedRewardAndButtonWhenSnapshotChanges() async throws {
        let model = ScreenClaimRecorder()
        let view = ClaimRewardsViewController(viewModel: model)
        mount(view)
        var claims: [String] = []
        let first = ClaimRewardsItem(rewardText: "1 XOR", amountText: "", image: nil, claimPossible: false,
                                    detailsViewModel: [detail(), detail("Staked", fiat: nil, progress: 0.25)])
        first.onClaim = { claims.append("old") }
        model.show(first)
        await settle()
        let table = try XCTUnwrap(all(UITableView.self, in: view.view).first)
        XCTAssertEqual(table.numberOfRows(inSection: 0), 1)
        var cell = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 0, section: 0)) as? ClaimRewardsCell)
        XCTAssertTrue(all(UILabel.self, in: cell).contains { $0.text == "1 XOR" })
        XCTAssertFalse(try XCTUnwrap(all(SoramitsuButton.self, in: cell).first).isEnabled)
        let second = ClaimRewardsItem(rewardText: "2 XOR", amountText: "", image: nil, claimPossible: true,
                                     detailsViewModel: first.detailsViewModel)
        second.onClaim = { claims.append("new") }
        model.show(second)
        await settle()
        cell = try XCTUnwrap(table.cellForRow(at: IndexPath(row: 0, section: 0)) as? ClaimRewardsCell)
        XCTAssertTrue(all(UILabel.self, in: cell).contains { $0.text == "2 XOR" })
        let button = try XCTUnwrap(all(SoramitsuButton.self, in: cell).first)
        XCTAssertTrue(button.isEnabled)
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(claims, ["new"])
    }

    func testFarmCellClearsMissingIconsWithoutClaimingTheyAreLoading() throws {
        for (first, second) in [(UIImage(), nil as UIImage?), (nil, UIImage())] {
            let item = FarmDetailsItem(title: "XOR / VAL", subtitle: "Farm", firstAssetImage: first,
                secondAssetImage: second, rewardAssetImage: nil, detailsViewModel: [], typeImage: .activeFarming,
                stackingState: .startStacking, areThereRewards: false, supplyItem: nil)
            let cell = FarmDetailsCell(style: .default, reuseIdentifier: nil)
            cell.set(item: item, context: nil)
            let header = try XCTUnwrap(all(PoolDetailsHeaderView.self, in: cell).first)
            XCTAssertEqual(header.firstCurrencyImageView.image, first)
            XCTAssertEqual(header.secondCurrencyImageView.image, second)
            XCTAssertEqual(header.firstCurrencyImageView.sora.loadingPlaceholder.type, .none)
            XCTAssertEqual(header.secondCurrencyImageView.sora.loadingPlaceholder.type, .none)
        }
    }

    func testFarmCellRebindingChangesActionsAndRendersAllStakingStates() throws {
        let cell = FarmDetailsCell(style: .default, reuseIdentifier: nil)
        var calls: [Int] = []
        for (index, state) in [FarmDetailsBottomButtonState.startStacking, .startStackingWithRewards, .editFarm, .stackingUnavailable].enumerated() {
            let item = FarmDetailsItem(title: "Farm \(index)", subtitle: "XOR / VAL", firstAssetImage: UIImage(),
                secondAssetImage: UIImage(), rewardAssetImage: UIImage(), detailsViewModel: [detail(), detail("Share", progress: 0.75)],
                typeImage: index.isMultiple(of: 2) ? .activeFarming : .incativeFarming,
                stackingState: state, areThereRewards: index.isMultiple(of: 2), supplyItem: nil)
            item.onTapTopButton = { calls.append(index * 10) }
            item.onTapBottomButton = { calls.append(index) }
            cell.set(item: item, context: nil)
            let buttons = all(SoramitsuButton.self, in: cell.containerView)
            XCTAssertEqual(buttons.count, 2)
            XCTAssertEqual(buttons[0].isHidden, !item.areThereRewards)
            XCTAssertEqual(buttons[1].isUserInteractionEnabled, state != .stackingUnavailable)
            XCTAssertEqual(all(DetailView.self, in: cell).count, 2, "Rebinding must replace prior details")
            buttons[0].sendActions(for: .touchUpInside)
            buttons[1].sendActions(for: .touchUpInside)
            XCTAssertEqual(Array(calls.suffix(2)), [index * 10, index])
        }
    }
}

private final class ScreenClaimRecorder: ClaimRewardsViewModelProtocol {
    @Published private var snapshot = ClaimRewardsSnapshot()
    var snapshotPublisher: Published<ClaimRewardsSnapshot>.Publisher { $snapshot }
    private let section = ClaimRewardsSection(items: [])
    func show(_ item: ClaimRewardsItem) {
        var next = ClaimRewardsSnapshot()
        next.appendSections([section])
        next.appendItems([.claim(item)], toSection: section)
        snapshot = next
    }
    func claimButtonTapped() {}
    func networkFeeInfoButtonTapped() {}
    func viewDidLoad() {}
}

@MainActor
final class PolkaswapScreenInteractionCoverageTests: RootActionFixtureTests {
    private func open(swap: Bool = true) -> (PolkaswapViewController, PolkaswapInteractionModel) {
        let model = PolkaswapInteractionModel(); model.isSwap = swap
        let controller = PolkaswapViewController(viewModel: model); mount(UINavigationController(rootViewController: controller))
        return (controller, model)
    }
    private func assets(_ controller: UIViewController) throws -> InputAssetsView { try XCTUnwrap(all(InputAssetsView.self, controller.view).first) }
    private func options(_ controller: UIViewController) throws -> OptionsView { try XCTUnwrap(all(OptionsView.self, controller.view).first) }
    private func review(_ controller: UIViewController) throws -> SoramitsuButton {
        try XCTUnwrap(all(SoramitsuButton.self, controller.view).first { $0.sora.title == R.string.localizable.review(preferredLanguages: ["en"]) })
    }
    private func detail(_ title: String, icon: UIImage? = nil, fiat: String? = nil) -> DetailViewModel {
        DetailViewModel(title: title, rewardAssetImage: icon,
            assetAmountText: SoramitsuTextItem(text: "2 XOR", fontData: FontType.textS, textColor: .fgPrimary),
            fiatAmountText: fiat.map { SoramitsuTextItem(text: $0, fontData: FontType.textS, textColor: .fgSecondary) })
    }
    func testFirstAndSecondTokenChoicesRouteIndependently() throws {
        let (controller, model) = open(), assets = try assets(controller)
        try XCTUnwrap(assets.firstAsset.sora.assetChoiceHandler)(); try XCTUnwrap(assets.secondAsset.sora.assetChoiceHandler)()
        XCTAssertEqual(model.choices, ["base", "target"])
    }
    func testSlippageAndMarketActionsRouteToTheMatchingEditor() throws {
        let (controller, model) = open(), options = try options(controller)
        options.slipageButton.sendActions(for: .touchUpInside); options.marketButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.slippageRequests, 1); XCTAssertEqual(model.marketRequests, 1)
    }
    func testReviewActionRunsOnlyTheReviewRoute() async throws {
        let (controller, model) = open(); controller.setupButton(isEnabled: true); await settle()
        try review(controller).sendActions(for: .touchUpInside)
        XCTAssertEqual(model.reviewRequests, 1); XCTAssertTrue(model.choices.isEmpty)
    }
    func testPoolScreenHidesTheMarketAndProvidesThePoolInformationAction() throws {
        let (controller, model) = open(swap: false), options = try options(controller)
        XCTAssertTrue(options.marketButton.isHidden); XCTAssertTrue(options.marketLabel.isHidden)
        XCTAssertNotNil(controller.navigationItem.leftBarButtonItem)
        controller.infoTapped(); XCTAssertEqual(model.informationRequests, 1)
    }
    func testPoolMiddleButtonDoesNotRotateThePair() throws {
        let (controller, model) = open(swap: false), assets = try assets(controller)
        assets.middleButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(model.middleRequests, 1); XCTAssertEqual(assets.middleButton.transform, .identity)
    }
    func testAppearanceRefreshesTheModelWithoutReloadingTheScreen() {
        let (controller, model) = open(); let appearances = model.appearances
        controller.viewWillAppear(false)
        XCTAssertEqual(model.loads, 1); XCTAssertEqual(model.appearances, appearances + 1)
    }
    func testDetailReplacementRemovesOldRowsAndTheirInfoActions() throws {
        let (controller, _) = open(); var oldTaps = 0, currentTaps = 0
        let first = detail("Old fee"), current = detail("Current fee")
        first.infoHandler = { oldTaps += 1 }; current.infoHandler = { currentTaps += 1 }
        controller.update(details: [first]); controller.update(details: [current])
        let rows = all(DetailView.self, controller.view)
        XCTAssertEqual(rows.count, 1); XCTAssertEqual(rows.first?.titleLabel.sora.text, "Current fee")
        try XCTUnwrap(rows.first).infoButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(currentTaps, 1); XCTAssertEqual(oldTaps, 0)
    }
    func testDetailWithoutFiatOrInformationDoesNotLeaveEmptyAccessoriesVisible() throws {
        let (controller, _) = open(); controller.update(details: [detail("Network fee")])
        let row = try XCTUnwrap(all(DetailView.self, controller.view).first)
        XCTAssertTrue(row.assetImageView.isHidden); XCTAssertTrue(row.fiatValueLabel.isHidden); XCTAssertTrue(row.infoButton.isHidden)
    }
    func testFeeCanBeInspectedAnywhereInTheRowAndIsSpokenAsOneValue() throws {
        let (controller, _) = open()
        let fee = detail("Network fee", fiat: "$1")
        var calls = 0
        fee.infoHandler = { calls += 1 }
        controller.update(details: [fee])
        let row = try XCTUnwrap(all(DetailView.self, controller.view).first)
        XCTAssertEqual(row.accessibilityLabel, "Network fee")
        XCTAssertEqual(row.accessibilityValue, "2 XOR, $1")
        XCTAssertTrue(row.accessibilityTraits.contains(.button))
        row.sendActions(for: .touchUpInside)
        XCTAssertEqual(calls, 1)
    }

    func testSettingsUseOneLineOnlyWhenBothValuesFit() throws {
        let (controller, _) = open()
        let settings = try options(controller)
        settings.marketButton.sora.title = "Smart"
        settings.slipageButton.sora.title = "0.5%"
        settings.prepare(forWidth: 528)
        XCTAssertEqual(settings.stackView.axis, .horizontal)
        settings.marketButton.sora.title = "A market with a very long name"
        settings.prepare(forWidth: 320)
        XCTAssertEqual(settings.stackView.axis, .vertical)
        settings.showsMarket = false
        settings.prepare(forWidth: 528)
        XCTAssertEqual(settings.stackView.axis, .vertical)
    }
    func testDetailWithRewardImageAndFiatDisplaysBoth() throws {
        let (controller, _) = open(); let model = detail("Reward", icon: UIImage(), fiat: "$1")
        model.infoHandler = {}; controller.update(details: [model])
        let row = try XCTUnwrap(all(DetailView.self, controller.view).first)
        XCTAssertFalse(row.assetImageView.isHidden); XCTAssertFalse(row.fiatValueLabel.isHidden); XCTAssertFalse(row.infoButton.isHidden)
        XCTAssertEqual(row.fiatValueLabel.attributedText?.string, "$1")
    }
    func testQuoteDetailsKeepLimitAndFeesVisibleWhenCollapsedAndRefreshInPlace() throws {
        let (controller, _) = open()
        let limit = detail("Minimum received")
        let fee = detail("Network fee")
        func rate(_ name: String) -> DetailViewModel {
            DetailViewModel(title: name, assetAmountText: fee.assetAmountText, swapRole: .rate)
        }
        controller.update(details: [limit, rate("XOR / VAL"), fee])
        let toggle = try XCTUnwrap(all(UIButton.self, controller.view).first { $0.accessibilityIdentifier == "swap.details" })
        func titles() -> [String] {
            all(DetailView.self, controller.view).compactMap { $0.titleLabel.text }
        }
        XCTAssertEqual(titles(), ["Minimum received", "Network fee"])
        toggle.sendActions(for: .touchUpInside)
        XCTAssertEqual(titles(), ["Minimum received", "Network fee", "XOR / VAL"])
        controller.update(details: [limit, rate("VAL / XOR"), fee])
        XCTAssertEqual(titles(), ["Minimum received", "Network fee", "VAL / XOR"])
        toggle.sendActions(for: .touchUpInside)
        XCTAssertEqual(titles(), ["Minimum received", "Network fee"])
        controller.update(details: [])
        XCTAssertFalse(toggle.isDescendant(of: controller.view))
    }

    func testEmptyDetailRefreshRemovesAllPriorRows() {
        let (controller, _) = open(); controller.update(details: [detail("Old"), detail("Second")]); controller.update(details: [])
        XCTAssertTrue(all(DetailView.self, controller.view).isEmpty)
    }
    func testKeyboardNotificationsKeepTheFormAboveTheKeyboard() throws {
        let (controller, _) = open(); let container = try XCTUnwrap(all(ScrollableContainerView.self, controller.view).first)
        // A keyboard standing on the bottom of the screen, 240 points high.
        let screen: UICoordinateSpace = controller.view.window?.screen.coordinateSpace ?? UIScreen.main.coordinateSpace
        let keyboard = CGRect(x: 0, y: screen.bounds.height - 240, width: screen.bounds.width, height: 240)
        let data = [UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: keyboard)]
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil, userInfo: data)
        // What it covers of this screen's bottom: all 240 points where the screen reaches the bottom.
        let covered = controller.view.convert(keyboard, from: screen).intersection(controller.view.bounds)
        XCTAssertGreaterThan(covered.height, 0); XCTAssertEqual(controller.keyboardCover, controller.view.bounds.maxY - covered.minY, accuracy: 0.5)
        // Review stands above it, and the form scrolls in the room above Review.
        controller.view.layoutIfNeeded()
        let button = try review(controller), frame = button.convert(button.bounds, to: controller.view)
        XCTAssertLessThanOrEqual(frame.maxY, covered.minY + 0.5)
        XCTAssertLessThanOrEqual(container.convert(container.bounds, to: controller.view).maxY, frame.minY)
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: data)
        XCTAssertEqual(controller.keyboardCover, 0); XCTAssertEqual(container.stackView.layoutMargins.top, 16)
    }
    func testMalformedKeyboardNotificationPreservesExistingMargins() throws {
        let (controller, _) = open(); let container = try XCTUnwrap(all(ScrollableContainerView.self, controller.view).first)
        container.stackView.layoutMargins.bottom = 99
        NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil)
        XCTAssertEqual(container.stackView.layoutMargins.bottom, 99)
    }
    func testAccessoryPercentagesForwardTheExactDecimalFractions() throws {
        let (controller, model) = open(), assets = try assets(controller)
        let accessory = try XCTUnwrap(assets.firstAsset.textField.inputAccessoryView as? InputAccessoryView)
        XCTAssertTrue(assets.secondAsset.textField.inputAccessoryView === accessory)
        all(SoramitsuButton.self, accessory).forEach { $0.sendActions(for: .touchUpInside) }
        XCTAssertEqual(model.percentages, [Decimal(string: "0.25")!, Decimal(string: "0.5")!, Decimal(string: "0.75")!, 1])
    }
    func testAccessoryVisibilityFollowsTheFocusedAssetEligibility() async throws {
        let (controller, _) = open(), assets = try assets(controller)
        let accessory = try XCTUnwrap(assets.firstAsset.textField.inputAccessoryView)
        controller.setAccessoryView(isHidden: true); await settle(); XCTAssertTrue(accessory.isHidden)
        controller.setAccessoryView(isHidden: false); await settle(); XCTAssertFalse(accessory.isHidden)
    }
    func testProgrammaticFocusChoosesTheRequestedAmountField() async throws {
        let (controller, model) = open(), assets = try assets(controller)
        controller.focus(field: .one); await settle(); XCTAssertTrue(assets.firstAsset.textField.isFirstResponder); XCTAssertEqual(model.focusedField, .one)
        controller.focus(field: .two); await settle(); XCTAssertTrue(assets.secondAsset.textField.isFirstResponder); XCTAssertEqual(model.focusedField, .two)
        controller.view.endEditing(true)
    }
    func testReviewAndMarketLoadingPlaceholdersReturnToNormalTogether() async throws {
        let (controller, _) = open(), options = try options(controller), review = try review(controller)
        controller.update(isNeedLoadingState: true); controller.setupMarketButton(isLoadingState: true); await settle()
        XCTAssertEqual(review.sora.loadingPlaceholder.type, .shimmer); XCTAssertEqual(options.marketButton.sora.loadingPlaceholder.type, .shimmer)
        controller.update(isNeedLoadingState: false); controller.setupMarketButton(isLoadingState: false); await settle()
        XCTAssertEqual(review.sora.loadingPlaceholder.type, .none); XCTAssertEqual(options.marketButton.sora.loadingPlaceholder.type, .none)
    }
    func testTwoIndependentWarningsKeepTheirOwnMessageAndVisibility() async throws {
        let (controller, _) = open()
        controller.updateWarinignView(model: WarningViewModel(descriptionText: "Balance warning", isHidden: false, containterBackgroundColor: .bgSurface, contentColor: .statusError))
        controller.updateFirstLiquidityWarinignView(model: WarningViewModel(descriptionText: "First pool", isHidden: true, containterBackgroundColor: .bgSurface, contentColor: .fgSecondary))
        await settle(); let warnings = all(WarningView.self, controller.view)
        let balance = try XCTUnwrap(warnings.first { $0.descriptionLabel.sora.text == "Balance warning" })
        let pool = try XCTUnwrap(warnings.first { $0.descriptionLabel.sora.text == "First pool" })
        XCTAssertFalse(balance.isHidden); XCTAssertTrue(pool.isHidden)
    }
}

private final class PolkaswapInteractionModel: LiquidityViewModelProtocol {
    var title: String? = "Swap fixture", imageName: String?
    var isSwap = true
    var actionButtonImage: UIImage? { nil }
    var inputedFirstAmount: Decimal = 0, inputedSecondAmount: Decimal = 0
    lazy var middleButtonActionHandler: (() -> Void)? = { [weak self] in self?.middleRequests += 1 }
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?, reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var focusedField: FocusedField = .one
    var choices = [String](), percentages = [Decimal]()
    var loads = 0, appearances = 0, middleRequests = 0, slippageRequests = 0, marketRequests = 0, reviewRequests = 0, informationRequests = 0
    func viewDidLoad() { loads += 1 }
    func viewWillAppear() { appearances += 1 }
    func infoButtonTapped() { informationRequests += 1 }
    func choiсeBaseAssetButtonTapped() { choices.append("base") }
    func choiсeTargetAssetButtonTapped() { choices.append("target") }
    func changeSlippageTolerance() { slippageRequests += 1 }
    func changeMarket() { marketRequests += 1 }
    func reviewButtonTapped() { reviewRequests += 1 }
    func recalculate(field: FocusedField) {}
    func didSelect(variant: Decimal) { percentages.append(variant) }
}

// Public, invented addresses keep production-screen tests independent of Debug sample mode.
private enum WalletScreenTestAddresses {
    static let mainId = "cnRsfMpGQ24tCKDLBbwde6NrS9ttrXN3hjX3zMHnVDeQokoBA"
    static let savingsId = "cnSG3F5hh3Z5JzV2Qzn6Ez71CL8NUTi68wr9zrjdNedrJht1C"
}

extension WalletScreenBehaviorTests {
    func testOnlyWalletRoutesCountAsSuccessfulApplicationRoutes() {
        XCTAssertTrue(RetainedMigrationEvidenceApplicationRoute.localAuthentication.isSuccessfulWalletRoute)
        XCTAssertTrue(RetainedMigrationEvidenceApplicationRoute.pincodeSetup.isSuccessfulWalletRoute)
        XCTAssertFalse(RetainedMigrationEvidenceApplicationRoute.onboarding.isSuccessfulWalletRoute)
        XCTAssertFalse(RetainedMigrationEvidenceApplicationRoute.recovery.isSuccessfulWalletRoute)
    }

    func testPickerInfoAndSwitchSheetsDispatchExactlyOnceAfterRebuild() throws {
        func mountSheet(_ controller: UIViewController) {
            controller.loadViewIfNeeded()
            controller.view.frame = window.bounds
            controller.view.layoutIfNeeded()
        }
        let picker = PortfolioPickerSheet(title: "Pick")
        picker.note = "Choose a wallet"
        picker.options = [.init(id: "one", icon: .allWallets, title: "One", subtitle: "Local", value: "$1", detail: nil)]
        var picked: [String] = []
        picker.onPick = { picked.append($0) }
        mountSheet(picker)
        picker.rebuild()
        try XCTUnwrap(all(PortfolioOptionRow.self, in: picker.view).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(picked, ["one"])
        XCTAssertTrue(all(UILabel.self, in: picker.view).compactMap { $0.text ?? $0.attributedText?.string }.contains("Choose a wallet"))
        let info = PortfolioInfoSheet(title: "Info")
        info.paragraphs = ["First", "Second"]
        info.bullets = ["Third"]
        info.buttonTitle = "Continue"
        var calls = 0
        info.onButton = { calls += 1 }
        mountSheet(info)
        try XCTUnwrap(all(PortfolioPrimaryButton.self, in: info.view).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(all(UILabel.self, in: info.view).compactMap { $0.text ?? $0.attributedText?.string }.contains("•  Third"))
        let confirmation = PortfolioSwitchSheet(title: "Switch")
        confirmation.walletName = "Savings"
        confirmation.onConfirm = { calls += 1 }
        mountSheet(confirmation)
        let button = try XCTUnwrap(all(PortfolioPrimaryButton.self, in: confirmation.view).first)
        XCTAssertEqual(button.accessibilityLabel, PortfolioStrings.switchAndReview("Savings"))
        button.sendActions(for: .touchUpInside)
        XCTAssertEqual(calls, 2)
    }
}
