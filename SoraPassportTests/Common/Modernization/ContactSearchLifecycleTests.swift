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

@MainActor
final class ContactSearchLifecycleTests: XCTestCase {
    private var previous: AccountItem?
    override func setUp() { super.setUp(); previous = SelectedWalletSettings.shared.currentAccount; SelectedWalletSettings.shared.commitInternalValue(nil) }
    override func tearDown() { SelectedWalletSettings.shared.commitInternalValue(previous); super.tearDown() }
    private func pause(_ milliseconds: UInt64 = 40) async { try? await Task.sleep(nanoseconds: milliseconds * 1_000_000) }
    private func fixture(contacts: [SearchData] = [], local: ContactsLocalSearchEngineProtocol? = nil) -> (ContactsViewModel, ContactSearchService, ContactSearchView, ContactSearchRoutes) {
        let network = ContactSearchService(); let factory = WalletNetworkOperationFactoryProtocolMock(); let route = ContactSearchRoutes(); let view = ContactSearchView()
        let provider = SingleValueProvider<[SearchData]>(targetIdentifier: "contacts-fixture", source: AnySingleValueProviderSource { CompoundOperationWrapper(targetOperation: ClosureOperation<[SearchData]?> { contacts }) }, repository: AnyDataProviderRepository(ContactSearchCache()), updateTrigger: DataProviderEventTrigger.onInitialization)
        let model = ContactsViewModel(dataProvider: provider, walletService: network, assetId: WalletAssetId.xor.rawValue, localSearchEngine: local,
            wireframe: route, networkFacade: factory, assetManager: ContactSearchAssets(), settingsManager: SelectedWalletSettings.shared,
            qrEncoder: ContactSearchCoder(), sharingFactory: ContactSearchShare(), assetsProvider: nil,
            providerFactory: BalanceProviderFactory(accountId: "", cacheFacade: CoreDataCacheFacade.shared, networkOperationFactory: factory, identifierFactory: SingleProviderIdentifierFactory()),
            feeProvider: FeeProvider(account: nil), marketCapService: ContactSearchMarket())
        model.view = view; return (model, network, view, route)
    }
    private func contact(_ address: String) -> SearchData { SearchData(accountId: address, firstName: address, lastName: "") }
    private func titles(_ rows: [SendRecipientRow]) -> [String] { rows.compactMap { $0.choice?.address } }
    private func notes(_ rows: [SendRecipientRow]) -> [SendRecipientNote] { rows.compactMap(\.note) }
    private func recent(_ address: String) -> SendRecipientRow { .choice(SendRecipientChoice(address: address, name: nil) {}) }
    private func tap(_ rows: [SendRecipientRow]) throws { try XCTUnwrap(rows.compactMap(\.choice).first).select() }

    func testAResultFromAnEarlierSearchCannotChooseOrCancelTheCurrentSearch() async throws {
        let (model, service, _, _) = fixture()
        var rows: [SendRecipientRow] = [], chosen: [String] = []
        model.setupItems = { rows = $0 }
        model.completion = { chosen.append($0.firstName) }
        model.search("first")
        await pause(600)
        try XCTUnwrap(service.completions.first)(.success([contact("first")]))
        await pause()
        let old = try XCTUnwrap(rows.first?.choice)
        model.search("second")
        old.select()
        await pause(600)
        XCTAssertTrue(chosen.isEmpty)
        XCTAssertEqual(service.queries, ["first", "second"])
        model.search("")
    }

    func testReopeningRecentsDoesNotReactivatePreviousRows() async throws {
        let (model, _, _, _) = fixture(contacts: [contact("one"), contact("two")])
        var rows: [SendRecipientRow] = [], chosen: [String] = []
        model.setupItems = { rows = $0 }
        model.completion = { chosen.append($0.firstName) }
        model.viewDidLoad()
        await waitForTitles(["one", "two"], rows: { rows })
        let before = rows
        model.search("draft")
        model.search("")
        try tap(before)
        try XCTUnwrap(rows.last?.choice).select()
        XCTAssertEqual(chosen, ["two"])
    }

    func testSuggestionsAndNamesStayWithTheWalletThatLoadedThem() async throws {
        SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        let other = SearchData(accountId: "other", firstName: "recipient", lastName: "Savings")
        let (model, _, _, _) = fixture(contacts: [other])
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.completion = { _ in XCTFail("An old wallet's suggestions cannot choose a recipient") }
        model.viewDidLoad()
        await waitForTitles(["recipient"], rows: { rows })
        let previous = rows
        SelectedWalletSettings.shared.commitInternalValue(nil)
        try tap(previous)
        model.search("")
        XCTAssertTrue(rows.isEmpty)
        XCTAssertNil(model.name(for: "recipient"))
    }

    func testChangingWalletDuringSearchDiscardsThePreviousWalletsAnswer() async throws {
        SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        let (model, service, _, _) = fixture()
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.search("recipient")
        await pause(600)
        SelectedWalletSettings.shared.commitInternalValue(nil)
        try XCTUnwrap(service.completions.first)(.success([contact("recipient")]))
        await pause()
        XCTAssertTrue(rows.isEmpty)
    }

    func testWalletChangeClearsRecentsWithoutAnotherKeystroke() async {
        SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        let (model, _, _, _) = fixture(contacts: [contact("previous")])
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.viewDidLoad()
        await waitForTitles(["previous"], rows: { rows })
        SelectedWalletSettings.shared.commitInternalValue(nil)
        model.processSelectedAccountChanged(event: SelectedAccountChanged())
        XCTAssertTrue(rows.isEmpty)
        XCTAssertTrue(model.recentRows.isEmpty)
    }

    func testNetworkOfferRechecksWalletBeforeTheAccountChangeEventArrives() throws {
        SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        let (model, _, _, _) = fixture()
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.otherNetworkNote = { _ in
            SendRecipientNote(text: "Switch", actionTitle: "Switch") { XCTFail("Used old wallet's network offer") }
        }
        model.search("other-network")
        let switchNetwork = try XCTUnwrap(rows.first?.note?.action)
        SelectedWalletSettings.shared.commitInternalValue(nil)
        switchNetwork()
    }

    func testRemoteContactNameDoesNotLabelARowAsMyWallet() async {
        let peer = SearchData(accountId: "remote", firstName: "address", lastName: "Savings",
                              context: ContactContext(destination: .remote).toContext())
        let (model, _, _, _) = fixture(contacts: [peer])
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.viewDidLoad()
        await waitForTitles(["address"], rows: { rows })
        XCTAssertNil(rows.first?.choice?.name)
    }

    func testLocalAccountIdentityTakesPriorityOverNamedRemotePeersBeforeTheRowLimit() async {
        let remote = ContactContext(destination: .remote).toContext()
        let local = ContactContext(destination: .local).toContext()
        let peers = (0..<6).map { SearchData(accountId: "p\($0)", firstName: "peer\($0)", lastName: "P\($0)", context: remote) }
        let own = SearchData(accountId: "o", firstName: "wallet", lastName: "", context: local)
        let (model, _, _, _) = fixture(contacts: peers + [own])
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.viewDidLoad()
        for _ in 0..<100 where rows.isEmpty { await pause(10) }
        XCTAssertEqual(titles(rows), ["wallet", "peer0", "peer1", "peer2", "peer3"])
        XCTAssertNil(model.name(for: "peer0"))
        XCTAssertNil(model.name(for: "wallet"))
    }

    func testLateLocalWalletsReplacePeerAliasesAndKeepNamesBeyondTheLimit() async {
        let peers = (0..<8).map { contact("address\($0)") }
        let local = [4, 0, 2, 9, 10, 11].map {
            SearchData(accountId: "\($0)", firstName: "address\($0)", lastName: "Wallet \($0)")
        }
        let (model, _, _, _) = fixture(contacts: peers + local)
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.viewDidLoad()
        await waitForTitles(["address4", "address0", "address2", "address9", "address10"], rows: { rows })
        XCTAssertEqual(rows.first?.choice?.name, "Wallet 4")
        XCTAssertEqual(model.name(for: "address11"), "Wallet 11")
        XCTAssertNil(model.name(for: "address1"))
    }

    func testLateLocalDuplicatesLeaveSpaceForDistinctPeers() async throws {
        let (model, service, _, _) = fixture()
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.search("address")
        await pause(600)
        let peers = (0..<9).map { contact("address\($0)") }
        let own = SearchData(accountId: "1", firstName: "address1", lastName: "My wallet")
        try XCTUnwrap(service.completions.first)(.success(peers + [own, own]))
        await waitForTitles(["address1", "address0", "address2", "address3", "address4"], rows: { rows })
        XCTAssertEqual(rows.first?.choice?.name, "My wallet")
        XCTAssertNil(model.name(for: "address1"), "Search results must not replace cached wallet names")
    }

    func testUnusableCachedAndScannedAddressesCannotBecomeRecipients() async {
        SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        let invalid = ["", " current-wallet\n", "peer ", "split\naddress"]
        let (model, _, view, route) = fixture(contacts: (invalid + ["peer"]).map(contact))
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.completion = { _ in XCTFail("Invalid recipient") }
        model.viewDidLoad()
        await waitForTitles(["peer"], rows: { rows })
        for address in invalid {
            model.openQR()
            route.completion?(ScanQRResult(firstName: address))
        }
        XCTAssertEqual(view.errors.count, invalid.count)
    }

    func testDuplicateRecipientsAndBlankRowsCannotCrowdOutOtherSearchResults() async throws {
        let (model, service, _, _) = fixture()
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.search("r")
        await pause(600)
        try XCTUnwrap(service.completions.first)(.success(
            [contact("r1"), contact("r1"), contact("  "), contact("r2"), contact("r3"), contact("r4"), contact("r5")]))
        await pause()
        XCTAssertEqual(titles(rows), ["r1", "r2", "r3", "r4", "r5"])
    }

    func testEarlierScannerCannotReplaceANewerScanOrDeliverTwice() throws {
        let (model, _, _, route) = fixture()
        var chosen: [String] = []
        model.completion = { chosen.append($0.firstName) }
        model.openQR()
        let first = try XCTUnwrap(route.completion)
        model.openQR()
        let second = try XCTUnwrap(route.completion)
        first(ScanQRResult(firstName: "old"))
        second(ScanQRResult(firstName: "new"))
        second(ScanQRResult(firstName: "repeat"))
        XCTAssertEqual(chosen, ["new"])
    }

    func testEditingAndClearingInvalidatesAnEarlierScan() {
        let (model, _, _, route) = fixture()
        model.completion = { _ in XCTFail("The user has already cleared this draft") }
        model.openQR()
        model.search("changed")
        model.search("")
        route.completion?(ScanQRResult(firstName: "stale"))
    }

    func testStaleNetworkOfferCannotSwitchAnEditedRecipient() throws {
        let (model, _, _, _) = fixture()
        var rows: [SendRecipientRow] = [], switches = 0
        model.setupItems = { rows = $0 }
        model.otherNetworkNote = { _ in SendRecipientNote(text: "Switch", actionTitle: "Switch") { switches += 1 } }
        model.search("earlier")
        let old = try XCTUnwrap(rows.first?.note?.action)
        model.search("latest")
        old()
        XCTAssertEqual(switches, 0)
        rows.first?.note?.action?()
        XCTAssertEqual(switches, 1)
    }

    func testLatePasteCannotRestoreTextAfterAnEditAndClear() async {
        let card = SendRecipientCard()
        var queries: [String] = []
        card.onText = { queries.append($0) }
        card.paste(itemProviders: [NSItemProvider(object: "old" as NSString)])
        card.setText("new")
        card.setText("")
        await pause(200)
        XCTAssertEqual(card.textField.text, "")
        XCTAssertEqual(queries, ["new", ""])
    }

    func testLatePasteCannotOverwriteNewTyping() async {
        let card = SendRecipientCard()
        card.paste(itemProviders: [NSItemProvider(object: "old" as NSString)])
        card.setText("new")
        await pause(200)
        XCTAssertEqual(card.textField.text, "new")
    }

    func testCurrentPasteStillSearchesTheTrimmedAddress() async {
        let card = SendRecipientCard()
        var queries: [String] = []
        card.onText = { queries.append($0) }
        card.paste(itemProviders: [NSItemProvider(object: "  current\n" as NSString)])
        for _ in 0..<100 where queries.isEmpty { await pause(10) }
        XCTAssertEqual(queries, ["current"])
    }

    func testNexusRecentsRefreshReappliesTheCurrentFilterAndClearsRemovedRows() {
        let model = NexusRecipientSearchViewModel(ownAddress: "self") { _ in false }
        model.search("AL")
        model.recents = ["Bob", "Alice"]
        XCTAssertEqual(titles(model.items), ["Alice"])
        model.search("AL")
        model.recents = ["Bob"]
        XCTAssertTrue(titles(model.items).isEmpty)
        XCTAssertEqual(model.items.first?.note?.isError, true)
    }

    func testNexusRecentsKeepOnlyDistinctNonemptyDestinationsBeforeLimiting() {
        let model = NexusRecipientSearchViewModel(ownAddress: "self") { _ in false }
        model.recents = ["", "A", "A", "self", " ", "B", "C", "D", "E", "F"]
        XCTAssertEqual(titles(model.items), ["A", "B", "C", "D", "E"])
    }

    func testNexusRemovedSuggestionCannotReplaceCurrentRecipient() throws {
        let model = NexusRecipientSearchViewModel(ownAddress: "self") { _ in false }
        var selected: [String] = []
        model.completion = { selected.append($0) }
        model.recents = ["old"]
        let old = try XCTUnwrap(model.items.first?.choice)
        model.recents = ["latest"]
        try tap(model.items)
        old.select()
        XCTAssertEqual(selected, ["latest"])
    }

    func testNexusRecentsRefreshDoesNotActOnAWholeAddressTwice() {
        let model = NexusRecipientSearchViewModel(ownAddress: "self") { $0 == "complete" }
        var selected: [String] = []
        model.completion = { selected.append($0) }
        model.search("complete")
        model.recents = ["first", "second"]
        XCTAssertEqual(selected, ["complete"])
        XCTAssertEqual(titles(model.items), ["first", "second"])
    }
    func testLocalSearchParametersFollowTheCurrentAccountWhenTheFormStartsWithoutOne() throws {
        let engine = ContactLocalMatches()
        let (model, _, _, _) = fixture(local: engine)
        for value: UInt8 in [3, 4] {
            let key = Data(repeating: value, count: 32)
            let address = try SS58AddressFactory().addressFromAccountId(data: key, type: 69)
            let account = AccountItem(address: address, cryptoType: .sr25519, networkType: 69, username: "Wallet",
                                      publicKeyData: key, settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []),
                                      order: 0, isSelected: true)
            SelectedWalletSettings.shared.commitInternalValue(account)
            model.search("part")
            model.search("partial")
            XCTAssertEqual(engine.lastParameters?.accountId, key.toHex(includePrefix: true))
            XCTAssertEqual(engine.lastParameters?.assetId, WalletAssetId.xor.rawValue)
        }
    }

    func testReleasingFormBeforeDebounceDoesNotStartARead() async {
        weak var released: ContactsViewModel?
        let service: ContactSearchService
        do {
            let (model, source, _, _) = fixture()
            service = source
            released = model
            model.search("partial")
        }
        XCTAssertNil(released)
        await pause(600)
        XCTAssertTrue(service.queries.isEmpty)
    }

    func testReleasingFormCancelsAnActiveRead() async {
        let service: ContactSearchService
        do {
            let (model, source, _, _) = fixture()
            service = source
            model.search("partial")
            await pause(600)
            withExtendedLifetime(model) {}
        }
        XCTAssertEqual(service.calls.first?.cancellations, 1)
    }

    func testContactSearchDebouncesEditsAndUsesTheLatestPattern() async {
        let (model, source, _, _) = fixture(); model.search("first"); model.search("second"); model.search("third"); await pause(600)
        XCTAssertEqual(source.queries, ["third"])
    }
    func testClearingSearchCancelsTheScheduledReadAndShowsRecentRows() async {
        let (model, source, _, _) = fixture(); model.recentRows = [recent("recent")]; var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.search("query"); model.search(""); await pause(600); XCTAssertTrue(source.queries.isEmpty); XCTAssertEqual(titles(rows), ["recent"])
    }
    func testClearingSearchCancelsActiveReadAndIgnoresItsLateCompletion() async {
        let (model, source, _, _) = fixture(); model.recentRows = [recent("recent")]; var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.search("query"); await pause(600); model.search(""); source.completions[0](.success([contact("stale")])); await pause()
        XCTAssertEqual(source.calls[0].cancellations, 1); XCTAssertEqual(titles(rows), ["recent"])
    }
    func testOlderSearchCannotReplaceTheLatestResults() async {
        let (model, source, _, _) = fixture(); var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.search("first"); await pause(600); model.search("second"); await pause(600)
        source.completions[1](.success([contact("current")])); source.completions[0](.success([contact("stale")])); await pause(); XCTAssertEqual(titles(rows), ["current"])
    }
    func testRepeatingAQueryDoesNotReadmitTheCancelledRequestsResponse() async {
        let (model, source, _, _) = fixture(); var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.search("same"); await pause(600); model.search("other"); model.search("same"); await pause(600)
        source.completions[1](.success([contact("current")])); source.completions[0](.success([contact("obsolete")])); await pause()
        XCTAssertEqual(titles(rows), ["current"])
    }
    func testCancellingAReadCannotDeliverItsReentrantCompletion() async {
        let (model, source, _, _) = fixture(); var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.search("same"); await pause(600); source.calls[0].onCancel = { source.completions[0](.success([self.contact("obsolete")])) }
        model.search("same"); await pause(); XCTAssertFalse(titles(rows).contains("obsolete")); model.search("")
    }
    func testContactSearchTrimsPastedAddressWhitespace() async {
        let (model, source, _, _) = fixture(); model.search("  recipient\n"); await pause(600); XCTAssertEqual(source.queries, ["recipient"])
    }
    func testEmptySearchResultShowsNoResultsWithoutUnrelatedRecipients() async {
        let (model, source, _, _) = fixture(); model.recentRows = [recent("recent")]; var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.search("empty"); await pause(600); source.completions[0](.success(nil)); await pause()
        XCTAssertTrue(titles(rows).isEmpty); XCTAssertEqual(notes(rows).map(\.isError), [true])
    }
    func testContactSearchPublishesBackgroundCompletionOnMain() async {
        let (model, source, _, _) = fixture(); let shown = expectation(description: "main results"); model.setupItems = { rows in guard !self.titles(rows).isEmpty else { return }; XCTAssertTrue(Thread.isMainThread); shown.fulfill() }
        model.search("query"); await pause(600); let completion = source.completions[0]; DispatchQueue.global().async { completion(.success([SearchData(accountId: "receiver", firstName: "receiver", lastName: "")])) }
        await fulfillment(of: [shown], timeout: 2)
    }
    func testContactRowRoutesItsCurrentRecipientWithoutSending() async throws {
        let (model, source, view, _) = fixture(); var result: ScanQRResult?; var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }; model.completion = { result = $0 }
        model.search("query"); await pause(600); source.completions[0](.success([contact("recipient")])); await pause()
        try tap(rows)
        XCTAssertEqual(view.dismissals, 0); XCTAssertEqual(result?.firstName, "recipient")
    }
    func testContactScannerResultUsesTheProvidedRecipient() {
        let (model, _, view, route) = fixture(); var result: ScanQRResult?; model.completion = { result = $0 }; model.openQR(); route.completion?(ScanQRResult(firstName: "scanned"))
        XCTAssertEqual(route.opens, 1); XCTAssertEqual(view.dismissals, 0); XCTAssertEqual(result?.firstName, "scanned")
    }
    private func form(_ model: ContactsViewModelProtocol) -> InputAssetAmountViewController {
        let form = InputAssetAmountViewController(viewModel: ContactFormModel(search: model)); form.loadViewIfNeeded(); return form
    }
    private func all(_ root: UIView) -> [UIView] { [root] + root.subviews.flatMap(all) }
    func testRecipientCardForwardsEditsAndClearOrScanActions() {
        let model = ContactScreenModel(); let card = form(model).recipientCard; XCTAssertEqual(model.loads, 1)
        card.fieldAction.sendActions(for: .touchUpInside); XCTAssertEqual(model.scans, 1)
        card.textField.text = "recipient"; card.textField.sendActions(for: .editingChanged); XCTAssertEqual(model.queries, ["recipient"])
        XCTAssertTrue(card.pasteButton.isHidden, "The room is the text's")
        card.fieldAction.sendActions(for: .touchUpInside); XCTAssertEqual(model.queries, ["recipient", ""]); XCTAssertEqual(model.scans, 1); XCTAssertEqual(card.textField.text, "")
        XCTAssertFalse(card.pasteButton.isHidden)
        XCTAssertEqual(card.pasteButton.maximumContentSizeCategory, .large)
    }
    func testPastedAddressLosesItsLineBreaksAndIsSearchedAtOnce() {
        let model = ContactScreenModel(); let card = form(model).recipientCard
        card.pasted("  recipient\n"); XCTAssertEqual(model.queries, ["recipient"]); XCTAssertEqual(card.textField.text, "recipient")
    }
    func testNothingIsPastedOverAChosenRecipient() {
        let model = ContactScreenModel(); let card = form(model).recipientCard
        card.show(address: "chosen", name: nil, image: nil); card.pasted("another")
        XCTAssertTrue(model.queries.isEmpty); XCTAssertEqual(card.address, "chosen")
    }
    func testRecipientErrorIsClearedWhenTheAddressChanges() {
        let model = ContactScreenModel(); let screen = form(model); let card = screen.recipientCard; screen.show(error: "Invalid recipient")
        XCTAssertEqual(card.errorText, "Invalid recipient"); XCTAssertTrue(all(card).compactMap { ($0 as? UILabel)?.text }.contains("Invalid recipient"))
        card.textField.text = "new"; card.textField.sendActions(for: .editingChanged); XCTAssertNil(card.errorText)
        XCTAssertEqual(card.textField.autocorrectionType, .no); XCTAssertEqual(card.textField.autocapitalizationType, .none)
    }
    func testRecipientCardRendersItsRowsAndTheirNotes() async {
        let model = ContactScreenModel(); let card = form(model).recipientCard; var taps = 0, retries = 0
        let address = "cnVkoGs3rEMqLqY27c2nfVXJRGdzNJk2ns78DcqtppaSRe8qm"
        model.setupItems?([.choice(SendRecipientChoice(address: address, name: "Savings") { taps += 1 }),
                           .choice(SendRecipientChoice(address: address, name: nil) {}),
                           .note(SendRecipientNote(text: "Search unavailable", isError: true, actionTitle: "Retry") { retries += 1 })])
        await pause()
        let rows = all(card).compactMap { $0 as? SendRecipientRowView }.filter { $0 !== card.chosenView }; XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].titleLabel.text, "Savings"); XCTAssertEqual(rows[0].subtitleLabel.text, "cnVkoGs3…paSRe8qm"); XCTAssertEqual(rows[0].accessibilityLabel, "Savings, " + address)
        XCTAssertEqual(rows[1].titleLabel.text, "cnVkoGs3…paSRe8qm"); XCTAssertTrue(rows[1].subtitleLabel.isHidden); XCTAssertEqual(rows[1].accessibilityLabel, address)
        rows[0].sendActions(for: .touchUpInside); XCTAssertEqual(taps, 1)
        let note = all(card).compactMap { $0 as? SendRecipientNoteView }.first; XCTAssertEqual(note?.label.text, "Search unavailable")
        note?.button?.sendActions(for: .touchUpInside); XCTAssertEqual(retries, 1)
    }
    func testChosenRecipientCanBeInspectedAndCopiedWithoutClearingIt() {
        let model = ContactScreenModel(), owner = ContactFormModel(search: model); let screen = InputAssetAmountViewController(viewModel: owner); screen.loadViewIfNeeded()
        let card = screen.recipientCard; XCTAssertTrue(card.selectedRow.isHidden)
        card.setText("typed"); screen.updateRecipientView(with: "cnVkoGs3rEMqLqY27c2nfVXJRGdzNJk2ns78DcqtppaSRe8qm")
        XCTAssertFalse(card.selectedRow.isHidden); XCTAssertEqual(card.chosenView.titleLabel.text, "cnVkoGs3…paSRe8qm"); XCTAssertEqual(card.textField.text, "")
        let address = card.address
        var copies: [String] = []
        card.copyAddress = { copies.append($0) }
        card.chosenView.sendActions(for: .touchUpInside)
        XCTAssertEqual(card.chosenView.fullAddress.text, address)
        XCTAssertTrue(card.chosenView.isShowingAddress)
        XCTAssertFalse(card.copyButton.isHidden)
        card.copyButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(copies, [address])
        XCTAssertEqual(card.address, address)
        card.chosenView.sendActions(for: .touchUpInside)
        XCTAssertFalse(card.chosenView.isShowingAddress)
        XCTAssertTrue(card.copyButton.isHidden)
        XCTAssertEqual(owner.clears, 0)
        card.clearRecipientButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(owner.clears, 1)
    }

    func testRecipientsWithIdenticalPreviewsShowDistinctFullAddressesAndKeepTheirActions() {
        let card = SendRecipientCard()
        let first = "cnVkoGs3rEMqLqY27c2nfVXJRGdzNJk2ns78DcqtppaSRe8qm"
        let second = first.replacingOccurrences(of: "RGdz", with: "BvWa")
        let other = "cnUVLAjzRsrXrzEiqjxMpBwvb6YgdBy8DKibonvZgtcQY5ZKe"
        XCTAssertEqual(SendAddress.short(first), SendAddress.short(second))
        var selected: [String] = []
        card.show(rows: [first, second, other].map { address in
            .choice(SendRecipientChoice(address: address, name: "Savings") { selected.append(address) })
        })
        let rows = all(card).compactMap { $0 as? SendRecipientRowView }.filter { $0 !== card.chosenView }
        XCTAssertEqual(rows.filter(\.isShowingAddress).compactMap { $0.fullAddress.text }, [first, second])
        XCTAssertEqual(rows.last?.subtitleLabel.text, SendAddress.short(other))
        rows.forEach { $0.sendActions(for: .touchUpInside) }
        XCTAssertEqual(selected, [first, second, other])
    }

    func testAddressRefreshKeepsExpandedStateButANewRecipientCannotCopyThePreviousValue() {
        let card = SendRecipientCard()
        let original = "testQﾌrPSmｱxｱ2ﾒﾃｷoﾗiWｴﾚAｵ4EwBtﾎｴSｻjﾂ6ﾇG3ｷｺﾐﾅﾑb79bHUDｳfWNﾜヰﾓKﾏrSXJRLXN"
        let next = "cnVkoGs3rEMqLqY27c2nfVXJRGdzNJk2ns78DcqtppaSRe8qm"
        var copies: [String] = []
        card.copyAddress = { copies.append($0) }
        card.show(address: original, name: nil, image: nil)
        card.chosenView.sendActions(for: .touchUpInside)
        card.show(address: original, name: "Savings", image: nil)
        XCTAssertTrue(card.chosenView.isShowingAddress)
        card.copyButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(copies, [original])
        card.show(address: next, name: nil, image: nil)
        XCTAssertFalse(card.chosenView.isShowingAddress)
        card.copyButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(copies, [original])
        card.chosenView.sendActions(for: .touchUpInside)
        card.copyButton.sendActions(for: .touchUpInside)
        card.show(address: "", name: nil, image: nil)
        card.copyButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(copies, [original, next])
    }

    func testLockedOrReplacedNetworkControlsCannotSwitchTheDraft() throws {
        let bar = SendNetworkPills()
        let choices = [SendNetworkOption(network: .sora2, title: "SORA2", tag: nil),
                       SendNetworkOption(network: .taira, title: "Taira", tag: "Testnet")]
        var selected: [NetworkId] = []
        bar.onSelect = { selected.append($0) }
        bar.show(choices, selected: .sora2)
        let old = try XCTUnwrap(bar.pills.last)
        bar.isLocked = true
        XCTAssertTrue(old.accessibilityTraits.contains(.notEnabled))
        old.sendActions(for: .touchUpInside)
        bar.show(choices, selected: .sora2)
        XCTAssertTrue(bar.pills.allSatisfy { !$0.isEnabled })
        bar.isLocked = false
        old.sendActions(for: .touchUpInside)
        bar.pills.first?.sendActions(for: .touchUpInside)
        XCTAssertTrue(selected.isEmpty)
        bar.pills.last?.sendActions(for: .touchUpInside)
        XCTAssertEqual(selected, [.taira])
    }
    /// The provider publishes insertions and refreshes, including the same cached rows more than once.
    /// These routing tests wait for the desired state, not a one-shot notification.
    private func waitForTitles(_ expected: [String], rows: () -> [SendRecipientRow],
                               file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<300 {
            if titles(rows()) == expected { return }
            await pause(10)
        }
        XCTAssertEqual(titles(rows()), expected, file: file, line: line)
    }

    private func selectedAccount() -> AccountItem {
        AccountItem(address: "current-wallet", cryptoType: .sr25519, networkType: 69, username: "Current", publicKeyData: Data(repeating: 3, count: 32), settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
    }
    func testNoRecentRecipientsShowNothingToReadOrTap() async {
        let (model, _, _, _) = fixture(); var published = 0, rows: [SendRecipientRow] = [recent("before")]
        model.setupItems = { rows = $0; published += 1 }; model.viewDidLoad()
        for _ in 0..<100 where published == 0 { await pause(20) }
        XCTAssertTrue(rows.isEmpty)
    }
    func testInitialContactLoadPublishesCachedRecipients() async {
        let (model, _, _, _) = fixture(contacts: [contact("first"), contact("second")])
        var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.viewDidLoad(); await waitForTitles(["first", "second"], rows: { rows })
        XCTAssertEqual(rows.count, 2)
    }
    func testRecentRecipientReturnsTheChosenAccountWithoutAnySearchOrSend() async throws {
        let (model, source, view, _) = fixture(contacts: [contact("recipient")])
        var rows: [SendRecipientRow] = [], result: ScanQRResult?
        model.setupItems = { rows = $0 }; model.completion = { result = $0 }
        model.viewDidLoad(); await waitForTitles(["recipient"], rows: { rows })
        try tap(rows)
        XCTAssertEqual(result?.firstName, "recipient"); XCTAssertEqual(view.dismissals, 0); XCTAssertTrue(source.queries.isEmpty)
    }
    func testRecentRecipientRechecksTheCurrentWalletAtSelectionTime() async throws {
        let (model, _, view, _) = fixture(contacts: [contact("current-wallet")])
        var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }
        model.completion = { _ in XCTFail("Cannot send to the current wallet") }
        model.viewDidLoad(); await waitForTitles(["current-wallet"], rows: { rows })
        SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        try tap(rows)
        XCTAssertEqual(view.errors.count, 1); XCTAssertEqual(view.dismissals, 0)
    }
    func testScannerCannotReturnTheCurrentWalletAsItsOwnRecipient() {
        let (model, _, view, route) = fixture(); SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        model.completion = { _ in XCTFail("Cannot send to the current wallet") }; model.openQR(); route.completion?(ScanQRResult(firstName: "current-wallet"))
        XCTAssertEqual(view.errors.count, 1); XCTAssertEqual(view.dismissals, 0)
    }
    func testSearchFiltersTheSelectedAccountOutOfServerResults() async {
        let (model, source, _, _) = fixture(); SelectedWalletSettings.shared.commitInternalValue(selectedAccount()); var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }; model.search("wallet"); await pause(600)
        source.completions[0](.success([contact("current-wallet"), contact("recipient")])); await pause()
        XCTAssertEqual(titles(rows), ["recipient"])
    }
    func testRemoteRowRechecksASelectionChangeBeforeReturningItsRecipient() async throws {
        let (model, source, view, _) = fixture(); var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }; model.search("wallet"); await pause(600); source.completions[0](.success([contact("current-wallet")])); await pause()
        SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        try tap(rows)
        XCTAssertEqual(view.errors.count, 1); XCTAssertEqual(view.dismissals, 0)
    }
    func testWholeValidAddressIsTheRecipientAtOnceWithoutARowOrALookup() async {
        let local = ContactLocalMatches(), (model, source, view, _) = fixture(local: local)
        local.results = [ContactViewModel(firstName: "local-recipient", lastName: "", accountId: "0102", image: nil, name: "Local recipient")]
        model.recentRows = [recent("recent")]
        var rows: [SendRecipientRow] = [], result: ScanQRResult?
        model.setupItems = { rows = $0 }; model.completion = { result = $0 }; model.search(" local-recipient ")
        XCTAssertEqual(result?.firstName, "local-recipient"); XCTAssertNil(result?.receiverInfo); XCTAssertEqual(local.queries, ["local-recipient"])
        XCTAssertEqual(titles(rows), ["recent"], "The next time the field opens it starts from the recents"); XCTAssertEqual(view.dismissals, 0)
        await pause(600); XCTAssertTrue(source.queries.isEmpty)
    }
    func testOwnAddressIsRefusedInWordsAndNeverLookedUp() async {
        let local = ContactLocalMatches(), (model, source, view, _) = fixture(local: local); local.results = []
        var rows: [SendRecipientRow] = [recent("before")]; model.setupItems = { rows = $0 }; model.completion = { _ in XCTFail("Cannot send to the current wallet") }
        model.search("self"); XCTAssertTrue(rows.isEmpty)
        XCTAssertEqual(view.errors, [R.string.localizable.invoiceScanErrorMatch(preferredLanguages: .currentLocale)])
        await pause(600); XCTAssertTrue(source.queries.isEmpty)
    }
    func testWholeAddressOfTheSelectedWalletIsRefusedEvenWhenTheLocalMatchOffersIt() {
        let local = ContactLocalMatches(), (model, _, view, _) = fixture(local: local); SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        local.results = [ContactViewModel(firstName: "current-wallet", lastName: "", accountId: "0102", image: nil, name: "Current")]
        model.completion = { _ in XCTFail("Cannot send to the current wallet") }; model.search("current-wallet"); XCTAssertEqual(view.errors.count, 1)
    }
    func testAddressOfAnotherNetworkOffersThatNetworkAndNeverGoesThereItself() async throws {
        let (model, source, _, _) = fixture(local: ContactLocalMatches()); var rows: [SendRecipientRow] = [], switches = 0
        model.setupItems = { rows = $0 }; model.completion = { _ in XCTFail("No address is good on two networks") }
        model.otherNetworkNote = { $0 == "taira-address" ? SendRecipientNote(text: "Taira address", actionTitle: "Send on Taira") { switches += 1 } : nil }
        model.search("taira-address"); let note = try XCTUnwrap(notes(rows).first)
        XCTAssertEqual(note.text, "Taira address"); XCTAssertEqual(switches, 0); note.action?(); XCTAssertEqual(switches, 1)
        await pause(600); XCTAssertTrue(source.queries.isEmpty)
        model.search("other"); await pause(600); XCTAssertEqual(source.queries, ["other"])
    }
    func testOwnOtherWalletsComeFirstWithTheirNamesAndTheSelectedWalletIsNotListed() async {
        let own = SearchData(accountId: "a", firstName: "savings-wallet", lastName: "Savings")
        let current = SearchData(accountId: "b", firstName: "current-wallet", lastName: "Current")
        let (model, _, _, _) = fixture(contacts: [contact("recent"), current, own]); SelectedWalletSettings.shared.commitInternalValue(selectedAccount())
        var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }; model.viewDidLoad()
        await waitForTitles(["savings-wallet", "recent"], rows: { rows })
        XCTAssertEqual(rows.compactMap(\.choice).map(\.name), ["Savings", nil]); XCTAssertEqual(model.name(for: "savings-wallet"), "Savings"); XCTAssertNil(model.name(for: "recent"))
    }
    func testRecentRecipientsStopAtAFewRows() async {
        let (model, _, _, _) = fixture(contacts: (0..<9).map { contact("recipient-\($0)") })
        var rows: [SendRecipientRow] = []; model.setupItems = { rows = $0 }; model.viewDidLoad()
        await waitForTitles((0..<ContactsViewModel.maximumRecentRows).map { "recipient-\($0)" }, rows: { rows })
    }
    func testFailedSearchOffersRetryForTheVisibleQuery() async throws {
        let (model, source, _, _) = fixture()
        var rows: [SendRecipientRow] = []
        model.setupItems = { rows = $0 }
        model.search("query"); await pause(600)
        source.completions[0](.failure(NSError(domain: "fixture", code: 1))); await pause()
        XCTAssertTrue(titles(rows).isEmpty)
        let retry = try XCTUnwrap(notes(rows).first)
        retry.action?(); await pause(600)
        XCTAssertEqual(source.queries, ["query", "query"])
    }
}
private final class ContactSearchView: UIViewController, ContactsViewProtocol {
    var controller: UIViewController { self }; var dismissals = 0; var errors: [String] = []
    func show(error: String) { errors.append(error) }
    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) { dismissals += 1; completion?() }
}
private final class ContactScreenModel: ContactsViewModelProtocol {
    weak var view: ContactsViewProtocol?
    var setupItems: (([SendRecipientRow]) -> Void)?; var loads = 0; var scans = 0; var queries: [String] = []
    func viewDidLoad() { loads += 1 }; func search(_ pattern: String) { queries.append(pattern) }; func openQR() { scans += 1 }
}
private final class ContactFormModel: InputAssetAmountViewModelProtocol {
    var inputedFirstAmount: Decimal = 0; let recipientSearch: ContactsViewModelProtocol?; var clears = 0
    init(search: ContactsViewModelProtocol) { recipientSearch = search }
    func viewDidLoad() {}; func choiceBaseAssetButtonTapped() {}; func reviewButtonTapped() {}; func didSelect(variant: Decimal) {}; func clearRecipient() { clears += 1 }
}
private final class ContactSearchRoutes: ContactsWireframeProtocol {
    var opens = 0; var completion: ((ScanQRResult) -> Void)?
    func showScanQR(on view: UIViewController?, networkFacade: WalletNetworkOperationFactoryProtocol, assetManager: AssetManagerProtocol, qrEncoder: WalletQREncoderProtocol, sharingFactory: AccountShareFactoryProtocol, assetsProvider: AssetProviderProtocol?, providerFactory: BalanceProviderFactory, feeProvider: FeeProviderProtocol, marketCapService: MarketCapServiceProtocol, completion: ((ScanQRResult) -> Void)?) { opens += 1; self.completion = completion }
}
private final class ContactSearchAssets: AssetManagerProtocol {
    static var networkAssets: [AssetInfo] = []; func assetInfo(for identifier: String) -> AssetInfo? { nil }; func getAssetList() -> [AssetInfo]? { [] }
    func updateAssetList(_ list: [AssetInfo]) {}; func saveAssetList(_ list: [AssetInfo]) {}; func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset] { list }; func visibleCount() -> UInt { 0 }; func setup(for accountSettings: SelectedWalletSettings) {}
}
private struct ContactSearchCoder: WalletQREncoderProtocol { func encode(receiverInfo: ReceiveInfo) throws -> Data { Data() } }
private struct ContactSearchShare: AccountShareFactoryProtocol { func createSources(for receiveInfo: ReceiveInfo, qrImage: UIImage) -> [Any] { [] } }
private final class ContactSearchMarket: MarketCapServiceProtocol { func getMarketCap(for assets: [String]) async -> Set<MarketCapInfo> { [] } }
private final class ContactSearchCall: CancellableCall { var cancellations = 0; var onCancel: (() -> Void)?; func cancel() { cancellations += 1; onCancel?() } }

private final class ContactSearchService: WalletServiceProtocol {
    var queries: [String] = []; var completions: [SearchCompletionBlock] = []; var calls: [ContactSearchCall] = []
    private let unused = WalletService(operationFactory: WalletNetworkOperationFactoryProtocolMock())
    func search(for searchString: String, runCompletionIn queue: DispatchQueue, completionBlock: @escaping SearchCompletionBlock) -> CancellableCall {
        queries.append(searchString); completions.append(completionBlock); let call = ContactSearchCall(); calls.append(call); return call
    }
    func fetchBalance(for assets: [String], runCompletionIn queue: DispatchQueue, completionBlock: @escaping BalanceCompletionBlock) -> CancellableCall { unused.fetchBalance(for: assets, runCompletionIn: queue, completionBlock: completionBlock) }
    func fetchTransactionHistory(for filter: WalletHistoryRequest, pagination: Pagination, runCompletionIn queue: DispatchQueue, completionBlock: @escaping TransactionHistoryBlock) -> CancellableCall { unused.fetchTransactionHistory(for: filter, pagination: pagination, runCompletionIn: queue, completionBlock: completionBlock) }
    func fetchTransferMetadata(for info: TransferMetadataInfo, runCompletionIn queue: DispatchQueue, completionBlock: @escaping TransferMetadataCompletionBlock) -> CancellableCall { unused.fetchTransferMetadata(for: info, runCompletionIn: queue, completionBlock: completionBlock) }
    func transfer(info: TransferInfo, runCompletionIn queue: DispatchQueue, completionBlock: @escaping DataResultCompletionBlock) -> CancellableCall { XCTFail("Contacts attempted a transfer"); return ContactSearchCall() }
    func prepareTransferSubmission(for info: TransferInfo, preSigningValidation: @escaping () throws -> Void) async throws -> PreparedSora2TransferSubmission { XCTFail("Contacts attempted to sign"); throw CancellationError() }
    func submitPreparedTransfer(_ submission: PreparedSora2TransferSubmission, info: TransferInfo, preTransportValidation: @escaping () throws -> Void) async throws -> Data { XCTFail("Contacts attempted a submission"); throw CancellationError() }
    func fetchContacts(runCompletionIn queue: DispatchQueue, completionBlock: @escaping SearchCompletionBlock) -> CancellableCall { unused.fetchContacts(runCompletionIn: queue, completionBlock: completionBlock) }
    func fetchWithdrawalMetadata(for info: WithdrawMetadataInfo, runCompletionIn queue: DispatchQueue, completionBlock: @escaping WithdrawalMetadataCompletionBlock) -> CancellableCall { unused.fetchWithdrawalMetadata(for: info, runCompletionIn: queue, completionBlock: completionBlock) }
    func withdraw(info: WithdrawInfo, runCompletionIn queue: DispatchQueue, completionBlock: @escaping DataResultCompletionBlock) -> CancellableCall { XCTFail("Contacts attempted withdrawal"); return ContactSearchCall() }
}


    private final class ContactSearchCache: DataProviderRepositoryProtocol {
        typealias Model = SingleValueProviderObject

        private let lock = NSLock()
        private var stored: [String: SingleValueProviderObject] = [:]

        var all: [SingleValueProviderObject] { lock.lock(); defer { lock.unlock() }; return Array(stored.values) }

        func balances(of account: String) -> [BalanceData]? {
            all.first { $0.identifier == account }.flatMap { try? JSONDecoder().decode([BalanceData].self, from: $0.payload) }
        }

        func fetchAllOperation(with _: RepositoryFetchOptions) -> BaseOperation<[SingleValueProviderObject]> {
            ClosureOperation { self.all }
        }

        func saveOperation(_ updates: @escaping () throws -> [SingleValueProviderObject],
                           _ deletions: @escaping () throws -> [String]) -> BaseOperation<Void> {
            ClosureOperation { [self] in
                let changed = try updates()
                let removed = try deletions()
                lock.lock()
                defer { lock.unlock() }
                removed.forEach { stored[$0] = nil }
                changed.forEach { stored[$0.identifier] = $0 }
            }
        }

        func saveBatchOperation(_ updates: @escaping () throws -> [SingleValueProviderObject],
                                _ deletions: @escaping () throws -> [String]) -> BaseOperation<Void> {
            saveOperation(updates, deletions)
        }

        func fetchOperation(by ids: @escaping () throws -> [String],
                            options _: RepositoryFetchOptions) -> BaseOperation<[SingleValueProviderObject]> {
            ClosureOperation { let selected = try ids(); return self.all.filter { selected.contains($0.identifier) } }
        }

        func fetchOperation(by id: @escaping () throws -> String,
                            options _: RepositoryFetchOptions) -> BaseOperation<SingleValueProviderObject?> {
            ClosureOperation { let selected = try id(); return self.all.first { $0.identifier == selected } }
        }

        func fetchOperation(by _: RepositorySliceRequest,
                            options: RepositoryFetchOptions) -> BaseOperation<[SingleValueProviderObject]> {
            fetchAllOperation(with: options)
        }

        func replaceOperation(_ models: @escaping () throws -> [SingleValueProviderObject]) -> BaseOperation<Void> {
            saveOperation(models, { self.all.map(\.identifier) })
        }

        func deleteAllOperation() -> BaseOperation<Void> { replaceOperation { [] } }
        func fetchCountOperation() -> BaseOperation<Int> { ClosureOperation { self.all.count } }
    }


private final class ContactLocalMatches: ContactsLocalSearchEngineProtocol {
    var results: [ContactViewModelProtocol]?; var queries: [String] = []
    var lastParameters: ContactModuleParameters?
    func search(query: String, parameters: ContactModuleParameters, locale: Locale,
                delegate: ContactViewModelDelegate?) -> [ContactViewModelProtocol]? {
        queries.append(query)
        lastParameters = parameters
        return results
    }
}

@MainActor
final class LocalContactAddressBoundaryTests: XCTestCase {
    private let account = Data(repeating: 3, count: 32), recipient = Data(repeating: 4, count: 32)
    private func address(_ key: Data, network: SNAddressType = 69) throws -> String { try SS58AddressFactory().addressFromAccountId(data: key, type: network) }
    private func parameters() -> ContactModuleParameters { ContactModuleParameters(accountId: account.toHex(), assetId: WalletAssetId.xor.rawValue) }
    func testSoraAddressResolvesLocallyToTheExactPublicKeyAndIdenticon() throws {
        let factory = ContactsViewModelFactory(dataStorageFacade: UserDataStorageTestFacade()), engine = ContactsLocalSearchEngine(networkType: 69, contactViewModelFactory: factory)
        let expected = try address(recipient), rows = try XCTUnwrap(engine.search(query: expected, parameters: parameters(), locale: Locale(identifier: "en"), delegate: nil))
        let row = try XCTUnwrap(rows.first); XCTAssertEqual(rows.count, 1); XCTAssertEqual(row.accountId, recipient.toHex()); XCTAssertEqual(row.firstName, expected); XCTAssertEqual(row.name, expected); XCTAssertNotNil(row.image)
    }
    func testOwnAddressIsAnAuthoritativeEmptyLocalResult() throws {
        let engine = ContactsLocalSearchEngine(networkType: 69, contactViewModelFactory: ContactsViewModelFactory(dataStorageFacade: UserDataStorageTestFacade()))
        let rows = engine.search(query: try address(account), parameters: parameters(), locale: .current, delegate: nil)
        XCTAssertNotNil(rows); XCTAssertEqual(rows?.count, 0)
    }
    func testMalformedAddressAllowsRemoteSearchInsteadOfInventingAnIdentity() {
        let engine = ContactsLocalSearchEngine(networkType: 69, contactViewModelFactory: ContactsViewModelFactory(dataStorageFacade: UserDataStorageTestFacade()))
        for text in ["", "invalid", "0x01"] { XCTAssertNil(engine.search(query: text, parameters: parameters(), locale: .current, delegate: nil)) }
    }
    func testMalformedOwnerIdentityDoesNotProduceALocalRecipient() throws {
        let engine = ContactsLocalSearchEngine(networkType: 69, contactViewModelFactory: ContactsViewModelFactory(dataStorageFacade: UserDataStorageTestFacade()))
        XCTAssertNil(engine.search(query: try address(recipient), parameters: ContactModuleParameters(accountId: "not-hex", assetId: WalletAssetId.xor.rawValue), locale: .current, delegate: nil))
    }
    func testContactFactoryRejectsItsOwnIdentityAndInvalidAddresses() throws {
        let factory = ContactsViewModelFactory(dataStorageFacade: UserDataStorageTestFacade())
        XCTAssertNil(factory.createContactViewModelFromContact(SearchData(accountId: account.toHex(), firstName: try address(account), lastName: ""), parameters: parameters(), locale: .current, delegate: nil))
        XCTAssertNil(factory.createContactViewModelFromContact(SearchData(accountId: recipient.toHex(), firstName: "invalid-address", lastName: ""), parameters: parameters(), locale: .current, delegate: nil))
    }
}
