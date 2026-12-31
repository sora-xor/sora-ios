// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import NexusTransferCodec
import SoraFoundation
import SoraKeystore
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class NexusScreenBehaviorTests: XCTestCase {
    private var previousWindow: UIWindow?
    private var previousLanguage = "en"
    private var window: UIWindow!
    private var navigation: UINavigationController!
    private var previousAccount: AccountItem?
    private var oldNexus = false
    private var oldTaira = false
    private var oldAnimations = true
    private var reader: NexusScreenReader!
    private var selected: AccountItem!
    private var directories = [URL]()

    private final class TestRoot: UIViewController {
        private(set) var appeared = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared = true
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        previousLanguage = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        previousAccount = SelectedWalletSettings.shared.currentAccount
        oldNexus = SettingsManager.shared.nexusEnabled
        oldTaira = SettingsManager.shared.isTairaEnabled
        oldAnimations = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(false)
        SettingsManager.shared.nexusEnabled = true
        SettingsManager.shared.isTairaEnabled = true
        selected = AccountItem(address: "network-screen-fixture", cryptoType: .sr25519, networkType: 69,
            username: "Network screen fixture", publicKeyData: Data(repeating: 1, count: 32),
            settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
        SelectedWalletSettings.shared.commitInternalValue(selected)
        reader = NexusScreenReader()
        let root = TestRoot()
        navigation = UINavigationController(rootViewController: root)
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        previousWindow = scene?.windows.first { $0.isKeyWindow }
        window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: UIScreen.main.bounds)
        window.frame = scene?.coordinateSpace.bounds ?? UIScreen.main.bounds
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        // Even with animations disabled, the window can still be appearing when a test pushes or pops.
        await waitUntil { root.appeared }
    }
    override func tearDown() {
        navigation.popToRootViewController(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        window = nil
        navigation = nil
        SelectedWalletSettings.shared.commitInternalValue(previousAccount)
        SettingsManager.shared.nexusEnabled = oldNexus
        SettingsManager.shared.isTairaEnabled = oldTaira
        UIView.setAnimationsEnabled(oldAnimations)
        previousWindow?.makeKeyAndVisible()
        LocalizationManager.shared.selectedLocalization = previousLanguage
        directories.forEach { try? FileManager.default.removeItem(at: $0) }; directories = []
        super.tearDown()
    }
    private func account(_ configuration: NexusNetworkConfiguration) throws -> NetworkAccount {
        NetworkAccount(walletId: selected.address, networkId: configuration.networkId, derivationVersion: 1,
            publicKey: Data(repeating: 3, count: 32),
            address: try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "03", count: 32),
                                                 chainDiscriminant: configuration.i105Discriminant))
    }
    private func open(_ configuration: NexusNetworkConfiguration? = nil, coordinator: NexusTransactionCoordinator? = nil) throws -> NexusNetworkDetailViewController {
        let configuration = try configuration ?? XCTUnwrap(NexusNetworkConfiguration.taira)
        let account = try account(configuration)
        reader.account = account.address
        let controller = NexusNetworkDetailViewController(account: account, configuration: configuration,
            coordinator: coordinator, readClient: reader, mutationUnavailableReason: "Fixture journal unavailable", faucetService: ScreenNoFaucet())
        navigation.pushViewController(controller, animated: false)
        controller.loadViewIfNeeded()
        window.layoutIfNeeded()
        return controller
    }
    private func balance(_ controller: NexusNetworkDetailViewController) -> String? {
        controller.balanceItem?.balanceText
    }
    private func rows(_ controller: NexusNetworkDetailViewController) -> [ActivityContentViewModel] {
        controller.activityItem?.rows.map(\.content) ?? []
    }
    private func selectActivity(_ id: String, on controller: NexusNetworkDetailViewController) throws {
        let item = try XCTUnwrap(controller.activityItem)
        let row = try XCTUnwrap(item.rows.first { $0.content.txHash == id })
        item.openDetails?(row.details)
    }
    private func amount(_ row: ActivityContentViewModel) -> String {
        row.firstBalanceText.attributedString.string
    }
    private func historyRows(_ controller: NexusNetworkDetailViewController) -> [ActivityContentViewModel] {
        rows(controller).filter { !$0.txHash.hasPrefix(NexusActivityRows.pendingPrefix) }
    }
    private func pendingRows(_ controller: NexusNetworkDetailViewController) -> [ActivityContentViewModel] {
        rows(controller).filter { $0.txHash.hasPrefix(NexusActivityRows.pendingPrefix) }
    }
    /// The transaction details SORA2's details screen shows for a row.
    private func presentedDetails(_ controller: UIViewController) -> NexusActivityDetailsViewModel? {
        (controller.presentedViewController?.children.first as? ActivityDetailsViewController)?.viewModel
            as? NexusActivityDetailsViewModel
    }
    private func presentedReceive(_ controller: UIViewController) -> NexusReceiveViewModel? {
        ((controller.presentedViewController?.children.first as? UINavigationController)?
            .viewControllers.first as? ReceiveViewController)?.viewModel as? NexusReceiveViewModel
    }
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Fixture screen did not settle", file: file, line: line)
    }

    private func find(_ view: UIView, _ id: String) -> UIView? {
        if view.accessibilityIdentifier == id { return view }
        for child in view.subviews {
            if let match = find(child, id) { return match }
        }
        return nil
    }

    func testKeyPickerShowsCompatibilityAndRequiresConfirmation() throws {
        let controller = try open()
        XCTAssertEqual(controller.balanceItem?.signingKey, .ed25519)
        controller.balanceItem?.chooseKey?()
        let picker = try XCTUnwrap(controller.presentedViewController as? NexusKeyPicker)
        picker.loadViewIfNeeded()
        let action = try XCTUnwrap(find(picker.view, "nexus.key.apply") as? UIButton)
        let guidance = try XCTUnwrap(find(picker.view, "nexus.key.guidance") as? UILabel)
        XCTAssertEqual(picker.choice, .ed25519)
        for algorithm in NexusKeyAlgorithm.allCases {
            let row = try XCTUnwrap(find(picker.view, "nexus.key." + algorithm.name) as? UIControl)
            XCTAssertTrue(row.isEnabled)
            XCTAssertTrue(row.accessibilityLabel?.contains("signature") == true)
            guard TairaSigningPolicy.baseline.allows(algorithm) else { continue }
            row.sendActions(for: .touchUpInside)
            XCTAssertEqual(picker.choice, algorithm)
            XCTAssertTrue(row.accessibilityTraits.contains(.selected))
        }
        picker.select(.secp256k1)
        XCTAssertEqual(action.configuration?.title, "Review secp256k1")
        XCTAssertTrue(guidance.text?.contains("Funds stay") == true)
        XCTAssertEqual(controller.balanceItem?.signingKey, .ed25519)
    }

    func testEveryAlgorithmTheNetworkAdmitsCanBeReviewed() async throws {
        let algorithms = NexusKeyAlgorithm.allCases
        XCTAssertEqual(algorithms.count, 13)
        XCTAssertEqual(Set(algorithms.map(\.name)).count, 13)
        let names = Set(algorithms.map(\.signingName)), curves = Set(algorithms.map(\.curveID))
        let admission = TairaKeyAdmission(load: {
            TairaSigningPolicy(nodeSigning: names, nodeCurves: curves, chainSigning: names, chainCurves: nil)
        })
        var requested: [NexusKeyAlgorithm] = []
        let picker = NexusKeyPicker(current: .ed25519, networkId: .taira, admission: admission) { algorithm, _ in
            requested.append(algorithm)
            throw NexusKeyChangeError.pending
        } activated: { _ in XCTFail("Unexpected activation") }
        try open().present(picker, animated: false)
        let action = try XCTUnwrap(find(picker.view, "nexus.key.apply") as? UIButton)
        for algorithm in algorithms.dropFirst() {
            let row = try XCTUnwrap(find(picker.view, "nexus.key." + algorithm.name) as? UIControl)
            row.sendActions(for: .touchUpInside)
            await waitUntil { action.configuration?.title == "Review " + algorithm.name }
            XCTAssertTrue(action.isEnabled, algorithm.name)
        }
        XCTAssertEqual(picker.choice, algorithms.last)
        action.sendActions(for: .touchUpInside)
        await waitUntil { !requested.isEmpty }
        XCTAssertEqual(requested, [picker.choice])
    }

    func testTairaPickerOnlyReviewsTheMLDSAVariantAcceptedByTheNetwork() async throws {
        let admission = TairaKeyAdmission(load: {
            TairaSigningPolicy(nodeSigning: ["ml-dsa", "ml-dsa-87"], nodeCurves: [2, 16],
                               chainSigning: ["ml-dsa"], chainCurves: nil)
        })
        let picker = NexusKeyPicker(current: .ed25519, networkId: .taira, admission: admission) { _, _ in
            XCTFail("An unavailable choice must never derive a key")
            throw NexusKeyChangeError.unavailable
        } activated: { _ in XCTFail("Unexpected activation") }
        let controller = try open()
        picker.sheetPresentationController?.prefersGrabberVisible = true
        controller.present(picker, animated: false)
        let action = try XCTUnwrap(find(picker.view, "nexus.key.apply") as? UIButton)
        let message = try XCTUnwrap(find(picker.view, "nexus.key.policy") as? UILabel)
        func checkLayout(_ name: String) {
            window.layoutIfNeeded()
            XCTAssertFalse(action.bounds.isEmpty)
            XCTAssertTrue(picker.view.bounds.contains(action.convert(action.bounds, to: picker.view)))
            guard let row = find(picker.view, "nexus.key." + picker.choice.name),
                  let scroll = picker.view.subviews.compactMap({ $0 as? UIScrollView }).first else {
                return XCTFail("Missing selected option")
            }
            if row.bounds.height < scroll.bounds.height {
                let frame = row.convert(row.bounds, to: scroll)
                XCTAssertGreaterThanOrEqual(frame.minY, scroll.bounds.minY - 1)
                XCTAssertLessThanOrEqual(frame.maxY, scroll.bounds.maxY + 1)
            }
            if !message.isHidden {
                XCTAssertGreaterThanOrEqual(message.bounds.height + 1,
                    message.sizeThatFits(CGSize(width: message.bounds.width, height: .greatestFiniteMagnitude)).height)
            }
            let snapshot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let attachment = XCTAttachment(image: snapshot)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        picker.select(.mlDSA87)
        XCTAssertFalse(action.isEnabled)
        await waitUntil { action.configuration?.title == "Check again" }
        XCTAssertTrue(message.text?.contains("does not currently accept ML-DSA-87") == true)
        checkLayout("Taira unavailable")
        action.sendActions(for: .touchUpInside)
        await waitUntil { action.configuration?.title == "Check again" }
        picker.select(.mlDSA65)
        await waitUntil { action.configuration?.title == "Review ML-DSA-65" }
        XCTAssertTrue(action.isEnabled)
        XCTAssertTrue(message.isHidden)
        checkLayout("Taira enabled")
        picker.select(.mlDSA87)
        picker.select(.ed25519)
        await Task.yield()
        XCTAssertEqual(action.configuration?.title, "Done")
        XCTAssertTrue(message.isHidden)
    }

    func testProductionMLDSADisplaysCompactAddressAndCopiesTheWholeValue() async throws {
        let controller = try open(.minamoto)
        controller.balanceItem?.chooseKey?()
        let picker = try XCTUnwrap(controller.presentedViewController as? NexusKeyPicker)
        picker.select(.mlDSA65)
        XCTAssertEqual(picker.choice, .mlDSA65)
        let address = try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "03", count: 1952), algorithm: .mlDSA65,
                                                    chainDiscriminant: IrohaAddressCodec.minamotoDiscriminant)
        let model = NexusReceiveViewModel(address: address, name: "SORA Nexus", notice: nil,
                                          avatar: nil, isCurrent: { true })
        model.viewDidLoad()
        await waitUntil { model.item != nil }
        let item = try XCTUnwrap(model.item)
        XCTAssertNil(item.qrImage)
        XCTAssertNotNil(item.showFullAddress)
        XCTAssertNotNil(item.shareHandler)
        let short = NexusAddressPresentation.summary(address)
        XCTAssertTrue(short.contains("…"))
        XCTAssertLessThan(short.count, 50)
        let clipboard = UIPasteboard.general.items
        defer { UIPasteboard.general.items = clipboard }
        model.copy()
        XCTAssertEqual(UIPasteboard.general.string, address)
        model.invalidateAddress()
        UIPasteboard.general.string = "unchanged"
        model.copy()
        XCTAssertEqual(UIPasteboard.general.string, "unchanged")
    }

    func testProductionAddressScreenIsExplicitlyOfflineAndCopiesOnlyItsAddress() throws {
        let controller = try open(.minamoto)
        XCTAssertEqual(balance(controller), "Coming soon")
        XCTAssertEqual(controller.balanceItem?.showsSend, false)
        XCTAssertEqual(reader.balanceReads, 0)
        XCTAssertTrue(reader.historyCursors.isEmpty)
        let notice = WalletUX.text("Your production address is ready to copy or share. Balances, activity, and transfers will be available when the SORA Nexus production network launches.")
        XCTAssertTrue(controller.balanceItem?.notes.contains(notice) == true)
        XCTAssertNil(controller.activityItem, "An offline network has no activity card")
        XCTAssertNil(controller.balanceItem?.faucet)
        XCTAssertEqual(controller.addressItem?.assetId, reader.account)
        let clipboard = UIPasteboard.general.items
        defer { UIPasteboard.general.items = clipboard }
        controller.addressItem?.tapHandler?()
        XCTAssertEqual(UIPasteboard.general.string, reader.account)
        // Receive is SORA2's Receive screen with the production address.
        controller.balanceItem?.actionHandler?(.receive)
        let receive = try XCTUnwrap(presentedReceive(controller))
        XCTAssertEqual(receive.address, reader.account)
        XCTAssertEqual(receive.notice, notice)
    }

    func testDisabledNetworkCannotPublishAQueuedReceiveCode() async {
        var current = true
        let model = NexusReceiveViewModel(address: "fixture-address", name: "Fixture", notice: nil, avatar: nil,
                                          isCurrent: { current })
        var published = [ReceiveItem]()
        model.setupItems = { published += $0.compactMap { $0 as? ReceiveItem } }
        model.viewDidLoad()
        current = false
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(published.isEmpty)
        XCTAssertNil(model.item)
        current = true
        model.viewDidLoad()
        await waitUntil { model.item != nil }
        XCTAssertEqual(published.map(\.address), ["fixture-address"])
    }
    func testTairaReadOnlyScreenShowsExactBalanceHistoryAndJournalRecovery() async throws {
        let controller = try open()
        await waitUntil { self.balance(controller) == "12.500000001 XOR" }
        await waitUntil { self.historyRows(controller).count == 2 }
        XCTAssertEqual(controller.balanceItem?.showsSend, false, "No journal means no Send")
        XCTAssertTrue(controller.activityItem?.notice?.hasPrefix("Recovery required") == true)
        let rows = historyRows(controller)
        XCTAssertEqual(rows[0].title, "Sent")
        XCTAssertEqual(amount(rows[0]), "1.25 XOR")
        XCTAssertEqual(rows[0].subtitle, "recipient")
        XCTAssertEqual(rows[1].title, "Received")
        XCTAssertEqual(amount(rows[1]), "+ 2.5 XOR")
        XCTAssertEqual(rows[1].subtitle, "sender")
        XCTAssertEqual(reader.historyCursors.count, 1)
        XCTAssertNil(try XCTUnwrap(reader.historyCursors.first))
        XCTAssertTrue(controller.priceItem?.priceText?.hasPrefix("Taira") == true)
        XCTAssertEqual(controller.addressItem?.assetId, reader.account)
        try selectActivity("first-transaction", on: controller)
        let details = try XCTUnwrap(presentedDetails(controller))
        XCTAssertEqual(details.model.transactionId, "first-transaction")
        XCTAssertEqual(details.model.recipient, "recipient")
        XCTAssertEqual(details.model.sender, reader.account)
        XCTAssertEqual(details.model.status, .success)
        XCTAssertEqual(details.model.amount, "1.25")
    }

    private func activityViews(in parent: UIView) -> [ActivityView] {
        parent.subviews.flatMap { view -> [ActivityView] in
            if let row = view as? ActivityView { return [row] }
            return activityViews(in: view)
        }
    }
    func testSelectingSecondMovementInOneTransactionOpensItsOwnReceipt() async throws {
        reader.firstHistoryHash = "second-transaction"
        let controller = try open()
        await waitUntil { self.historyRows(controller).count == 2 }
        let cell = NexusActivityCell(style: .default, reuseIdentifier: nil)
        cell.set(item: try XCTUnwrap(controller.activityItem), context: nil)
        let received = try XCTUnwrap(activityViews(in: cell).first { $0.subtitleLabel.text == "sender" })
        received.sendActions(for: .touchUpInside)
        let details = try XCTUnwrap(presentedDetails(controller))
        XCTAssertEqual(details.model.transactionId, "second-transaction")
        XCTAssertTrue(details.model.incoming)
        XCTAssertEqual(details.model.amount, "2.5")
        XCTAssertEqual(details.model.sender, "sender")
        XCTAssertEqual(details.model.recipient, reader.account)
    }
    func testReusedNexusCellIgnoresTapsFromRemovedRows() async throws {
        let controller = try open()
        await waitUntil { self.historyRows(controller).count == 2 }
        let cell = NexusActivityCell(style: .default, reuseIdentifier: nil)
        let current = try XCTUnwrap(controller.activityItem)
        cell.set(item: current, context: nil)
        let removed = try XCTUnwrap(activityViews(in: cell).first)
        cell.set(item: current, context: nil)
        removed.sendActions(for: .touchUpInside)
        XCTAssertNil(presentedDetails(controller))
    }
    func testUnavailableBalanceCannotBeShownAsZeroOrUsedToRequestHistory() async throws {
        reader.balanceFailure = true
        let controller = try open()
        await waitUntil { self.balance(controller) == WalletUX.balanceUnavailableText }
        XCTAssertTrue(controller.activityItem?.notice?.contains("History unavailable") == true)
        XCTAssertTrue(reader.historyCursors.isEmpty)
        XCTAssertEqual(controller.balanceItem?.showsSend, false)
        XCTAssertFalse(balance(controller)?.contains("0") ?? true)
    }

    func testUnavailableHistoryKeepsBalanceAndOffersReadOnlyRefresh() async throws {
        reader.historyFailures = 1
        let controller = try open()
        await waitUntil { controller.activityItem?.notice?.contains("History unavailable") == true }
        XCTAssertEqual(balance(controller), "12.500000001 XOR")
        controller.activityItem?.openNotice?()
        let alert = try XCTUnwrap(controller.presentedViewController as? UIAlertController)
        XCTAssertEqual(alert.title, "Check connection")
        XCTAssertEqual(alert.actions.map(\.title), ["Refresh", "Technical details", "Close"])
        XCTAssertTrue(alert.message?.contains("without sending them again") == true)
    }

    func testFailedHistoryRefreshKeepsVerifiedRowsAndRetryReplacesThem() async throws {
        let controller = try open()
        await waitUntil { self.historyRows(controller).count == 2 }
        let original = historyRows(controller).map(\.txHash)
        reader.historyFailures = 1
        controller.refreshControl.sendActions(for: .valueChanged)
        await waitUntil { controller.activityItem?.notice?.contains("History unavailable") == true }
        XCTAssertEqual(historyRows(controller).map(\.txHash), original)
        XCTAssertNil(controller.activityItem?.moreTitle)
        reader.firstHistoryHash = "new-first"
        controller.refreshControl.sendActions(for: .valueChanged)
        await waitUntil { self.historyRows(controller).first?.txHash == "new-first" }
        XCTAssertEqual(historyRows(controller).map(\.txHash), ["new-first", "second-transaction"])
        XCTAssertFalse(controller.activityItem?.notice?.contains("History unavailable") == true)
    }
    func testRefreshWithoutVerifiedAssetClearsPreviouslyLoadedHistory() async throws {
        let controller = try open()
        await waitUntil { self.historyRows(controller).count == 2 }
        reader.balanceFailure = true
        controller.refreshControl.sendActions(for: .valueChanged)
        await waitUntil { self.balance(controller) == WalletUX.balanceUnavailableText }
        XCTAssertTrue(historyRows(controller).isEmpty)
        XCTAssertEqual(reader.historyCursors.count, 1)
    }
    func testHistoryPaginationFailureKeepsRowsAndRetriesTheSameCursor() async throws {
        reader.paged = true
        let controller = try open()
        await waitUntil { self.historyRows(controller).count == 1 && controller.activityItem?.moreTitle != nil }
        XCTAssertEqual(controller.activityItem?.moreTitle, "Show more")
        reader.historyFailures = 1
        controller.activityItem?.openMore?()
        await waitUntil { controller.activityItem?.notice?.contains("Could not load more") == true }
        XCTAssertEqual(historyRows(controller).first?.title, "Sent")
        XCTAssertEqual(historyRows(controller).first.map(amount), "1.25 XOR")
        controller.activityItem?.openMore?()
        await waitUntil { self.historyRows(controller).count == 2 }
        XCTAssertEqual(historyRows(controller)[1].title, "Received")
        XCTAssertEqual(reader.historyCursors.compactMap { $0 }, ["next-page", "next-page"])
        XCTAssertNil(controller.activityItem?.moreTitle, "Every transfer is listed")
    }

    func testDuplicateHistoryPageDoesNotAppendOrAdvanceCursor() async throws {
        reader.paged = true
        reader.repeatsSourceID = true
        let controller = try open()
        await waitUntil { self.historyRows(controller).count == 1 && controller.activityItem?.moreTitle != nil }
        controller.activityItem?.openMore?()
        await waitUntil { controller.activityItem?.notice?.contains("Could not load more") == true }
        XCTAssertEqual(historyRows(controller).count, 1)
        XCTAssertEqual(controller.activityItem?.moreTitle, "Show more")
        reader.repeatsSourceID = false
        controller.activityItem?.openMore?()
        await waitUntil { self.historyRows(controller).last?.title == "Received" }
        XCTAssertEqual(reader.historyCursors.compactMap { $0 }, ["next-page", "next-page"])
    }

    func testChangingSelectedWalletRevokesRetainedCopyAction() throws {
        let controller = try open(.minamoto)
        let copy = try XCTUnwrap(controller.addressItem?.tapHandler)
        let clipboard = UIPasteboard.general.items
        defer { UIPasteboard.general.items = clipboard }
        UIPasteboard.general.string = "unchanged fixture clipboard"
        SelectedWalletSettings.shared.commitInternalValue(nil)
        copy()
        XCTAssertEqual(UIPasteboard.general.string, "unchanged fixture clipboard")
        XCTAssertFalse(navigation.viewControllers.contains { $0 === controller })
    }

    func testDetailOpenedFromTheHomeIsSora2sModalAndClosesWhenTheWalletChanges() async throws {
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let account = try account(configuration)
        reader.account = account.address
        let controller = NexusNetworkDetailViewController(account: account, configuration: configuration,
            coordinator: nil, readClient: reader, mutationUnavailableReason: nil, faucetService: ScreenNoFaucet())
        let root = try XCTUnwrap(navigation.viewControllers.first)
        NexusSora2Presentation.present(controller, from: root)
        controller.loadViewIfNeeded()
        let container = try XCTUnwrap(root.presentedViewController as? BlurViewController)
        XCTAssertTrue(controller.navigationController?.parent === container)
        XCTAssertNotNil(controller.navigationItem.rightBarButtonItem, "SORA2's close button")
        SelectedWalletSettings.shared.commitInternalValue(nil)
        controller.viewWillAppear(false)
        await waitUntil { root.presentedViewController == nil }
        XCTAssertNil(root.presentedViewController, "A stale network detail must not stay on screen")
    }
}

@MainActor
private final class NexusScreenReader: NexusToriiReading {
    var account = ""
    var balanceFailure = false
    var balanceCancellation = false
    /// URLSession's cancelled code without this load being cancelled.
    var balanceURLCancelled = false
    var historyDelay: UInt64 = 0
    var historyFailures = 0
    var paged = false
    var repeatsSourceID = false
    /// Taira-style empty block-range pages before the first transfers.
    var emptyLeadingPages = 0
    /// A slow pipeline-status lookup for pending records.
    var statusDelay: UInt64 = 0
    /// The first finalized transfer's hash (a journal send that history lists).
    var firstHistoryHash: String?
    private(set) var balanceReads = 0
    private(set) var historyCursors: [String?] = []
    func xorAssetDefinition(configuration: NexusNetworkConfiguration) async throws -> NexusAssetDefinition {
        if balanceCancellation { throw CancellationError() }
        if balanceURLCancelled { throw URLError(.cancelled) }
        if balanceFailure { throw NexusToriiError.invalidResponse }
        return NexusAssetDefinition(id: NexusAssetDefinitionIdentity.tairaXorDefinitionID)
    }
    func accountAssets(account: String, configuration: NexusNetworkConfiguration, asset: String, limit: Int, offset: Int) async throws -> NexusAccountAssetList {
        balanceReads += 1
        let data = try JSONSerialization.data(withJSONObject: ["items": [["account_id": account, "asset": asset,
            "asset_name": "xor", "asset_alias": "xor#universal", "quantity": "12.500000001", "scope": "global"]],
            "has_more": false, "count_mode": "exact", "total": 1])
        return try JSONDecoder().decode(NexusAccountAssetList.self, from: data)
    }
    func transferHistoryPage(account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String, cursor: String?) async throws -> NexusCursorHistoryPage {
        historyCursors.append(cursor)
        if historyDelay > 0 { try await Task.sleep(nanoseconds: historyDelay) }
        if historyFailures > 0 { historyFailures -= 1; throw NexusToriiError.invalidResponse }
        let emptyIndex = cursor.flatMap { $0.hasPrefix("empty-") ? Int($0.dropFirst(6)) : nil } ?? 0
        if emptyIndex < emptyLeadingPages {
            return NexusCursorHistoryPage(items: [], sourceItemIDs: [], nextCursor: "empty-\(emptyIndex + 1)")
        }
        let first = NexusTransferHistoryItem(transactionHash: firstHistoryHash ?? "first-transaction", timestampMilliseconds: 1_700_000_000_000,
            amount: try PIQuantity("1.25"), sender: account, receiver: "recipient")
        let second = NexusTransferHistoryItem(transactionHash: "second-transaction", timestampMilliseconds: 1_700_000_100_000,
            amount: try PIQuantity("2.5"), sender: "sender", receiver: account)
        if !paged { return NexusCursorHistoryPage(items: [first, second], sourceItemIDs: ["first", "second"], nextCursor: nil) }
        if cursor == nil { return NexusCursorHistoryPage(items: [first], sourceItemIDs: ["first"], nextCursor: "next-page") }
        return NexusCursorHistoryPage(items: [second], sourceItemIDs: [repeatsSourceID ? "first" : "second"], nextCursor: nil)
    }
    func status(hash: String, configuration: NexusNetworkConfiguration) async throws -> NexusPipelineStatus {
        if statusDelay > 0 { try await Task.sleep(nanoseconds: statusDelay) }
        throw NexusToriiError.invalidResponse
    }
    func hasAuthoritativeCommittedTransaction(account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String, transactionHash: String) async throws -> Bool { false }
    func committedXorTransfers(account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String, transactionHash: String) async throws -> [NexusTransferHistoryItem] { [] }
}

extension NexusScreenBehaviorTests {
    private func pendingFixture(
        states: [NexusPendingState] = [.rejected], asset: String = NexusAssetDefinitionIdentity.tairaXorDefinitionID,
        foreignWallet: Bool = false, includesHash: Bool = true
    ) async throws -> (NexusTransactionCoordinator, NexusPendingTransactionStore, URL) {
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let boundAccount = try account(configuration)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        directories.append(directory)
        let pending = try NexusPendingTransactionStore(baseURL: directory)
        for (index, state) in states.enumerated() {
            let row = NexusPendingTransaction(
                id: UUID(), idempotencyKey: UUID(), walletId: foreignWallet ? "other-wallet" : selected.address,
                networkId: .taira, chainId: configuration.chainId,
                tairaDeployment: NexusPendingTairaDeploymentIdentity.admitted(for: configuration),
                signingNetworkId: TairaClient.networkLiteral,
                sender: boundAccount.address,
                receiver: try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "04", count: 32), chainDiscriminant: configuration.i105Discriminant),
                assetDefinitionID: asset, amount: try PIQuantity("\(index + 1).25"), fee: try PIQuantity("0.01"),
                createdAt: Date(timeIntervalSince1970: 100), updatedAt: Date(timeIntervalSince1970: TimeInterval(200 + index)),
                hash: includesHash ? String(format: "%064x", index + 1) : nil,
                state: state, terminalBlockHeight: nil, errorClass: nil, historyReconciledAt: nil)
            try await pending.put(row)
        }
        let model = NexusTransactionCoordinator(readClient: reader, submissionClient: ScreenNoSubmission(),
            signer: UnavailableNexusTransactionSigner(), finalityReader: UnavailableNexusFinalityReader(), pendingStore: pending)
        return (model, pending, directory)
    }
    func testCurrentAssetPendingRowShowsExactAmountAndRetainedStatus() async throws {
        let (coordinator, _, _) = try await pendingFixture()
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.pendingRows(controller).first.map(self.amount) == "1.25 XOR" }
        let row = try XCTUnwrap(pendingRows(controller).first)
        XCTAssertEqual(row.title, "Sent")
        XCTAssertEqual(row.subtitle, WalletUX.status(.rejected))
        XCTAssertEqual(row.status, .failed)
        XCTAssertEqual(rows(controller).first?.txHash, row.txHash, "Pending sends are listed first")
    }
    func testSelectingPendingRowShowsItsExactTransactionIdentifier() async throws {
        let (coordinator, _, _) = try await pendingFixture()
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.balance(controller) == "12.500000001 XOR" && !self.pendingRows(controller).isEmpty }
        let id = try XCTUnwrap(pendingRows(controller).first?.txHash)
        try selectActivity(id, on: controller)
        let details = try XCTUnwrap(presentedDetails(controller))
        XCTAssertEqual(details.model.statusText, WalletUX.status(.rejected))
        XCTAssertEqual(details.model.transactionId, String(format: "%064x", 1))
        XCTAssertEqual(details.model.note, WalletUX.statusDetail(.rejected))
        XCTAssertEqual(details.model.amount, "1.25")
        XCTAssertEqual(details.model.fee, "0.01")
    }
    func testFailedPreSubmissionRowDoesNotInventATransactionIdentifier() async throws {
        let (coordinator, _, _) = try await pendingFixture(states: [.failedBeforeSubmission], includesHash: false)
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.balance(controller) == "12.500000001 XOR" && !self.pendingRows(controller).isEmpty }
        let id = try XCTUnwrap(pendingRows(controller).first?.txHash)
        try selectActivity(id, on: controller)
        let details = try XCTUnwrap(presentedDetails(controller))
        XCTAssertNil(details.model.transactionId)
        XCTAssertEqual(details.model.note, WalletUX.statusDetail(.failedBeforeSubmission))
    }
    /// 2026-11-08: one Taira send waiting for Torii kept this screen on
    /// "Loading…" with no Send, because the balance waited until every pending
    /// record was reconciled. The balance and Send now come from the balance
    /// read and the journal as written; the slow status lookup follows.
    func testBalanceAndSendDoNotWaitForPendingReconciliation() async throws {
        reader.statusDelay = 5_000_000_000
        let (coordinator, _, _) = try await pendingFixture(states: [.submitted])
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.balance(controller) == "12.500000001 XOR" && controller.balanceItem?.showsSend == true }
        XCTAssertEqual(pendingRows(controller).first.map(amount), "1.25 XOR")
        XCTAssertFalse(controller.balanceItem?.notes.contains { $0.contains("Checking the network") } ?? true)
    }
    /// A send the journal holds and finalized history lists is shown once,
    /// from history, as SORA2 shows it.
    func testSendThatHistoryListsIsShownOnce() async throws {
        reader.firstHistoryHash = String(format: "%064x", 1)
        let (coordinator, _, _) = try await pendingFixture(states: [.submitted, .rejected])
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.historyRows(controller).count == 2 }
        XCTAssertEqual(pendingRows(controller).map(amount), ["2.25 XOR"], "Only the rejected send stays from the journal")
    }
    /// Taira answers the newest block ranges with empty pages and a cursor;
    /// Recent activity follows them to the first transfers.
    func testRecentActivityFollowsEmptyHistoryPagesToTheFirstTransfers() async throws {
        reader.emptyLeadingPages = 3
        let controller = try open()
        await waitUntil { self.historyRows(controller).count == 2 }
        XCTAssertEqual(reader.historyCursors, [nil, "empty-1", "empty-2", "empty-3"])
    }
    func testPendingRowsArePresentedNewestFirst() async throws {
        let (coordinator, _, _) = try await pendingFixture(states: [.rejected, .expired])
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.pendingRows(controller).count == 2 }
        XCTAssertEqual(pendingRows(controller).map(amount), ["2.25 XOR", "1.25 XOR"])
    }
    func testPendingTransfersForAnotherWalletAreNotShownOnThisAccount() async throws {
        let (coordinator, _, _) = try await pendingFixture(foreignWallet: true)
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.balance(controller) == "12.500000001 XOR" && self.historyRows(controller).count == 2 }
        XCTAssertTrue(pendingRows(controller).isEmpty)
    }
    func testUnreadablePendingJournalKeepsReadOnlyBalanceAndExplainsRecovery() async throws {
        let (coordinator, _, directory) = try await pendingFixture()
        try Data("broken journal".utf8).write(to: directory.appendingPathComponent("SORA/PendingTransactions/nexus-v1.json"))
        let controller = try open(coordinator: coordinator)
        await waitUntil { self.balance(controller) == "12.500000001 XOR" }
        await waitUntil { controller.activityItem?.notice?.hasPrefix("Recovery required") == true }
        XCTAssertEqual(controller.balanceItem?.showsSend, false)
        XCTAssertTrue(pendingRows(controller).isEmpty)
    }
    func testPullToRefreshReplacesAnUnavailableBalanceWithAFreshVerifiedRead() async throws {
        reader.balanceFailure = true
        let controller = try open()
        await waitUntil { self.balance(controller) == WalletUX.balanceUnavailableText }
        reader.balanceFailure = false; controller.refreshControl.sendActions(for: .valueChanged)
        await waitUntil { self.balance(controller) == "12.500000001 XOR" }
        await waitUntil { self.historyRows(controller).count == 2 }
        XCTAssertFalse(controller.refreshControl.isRefreshing)
    }
    func testForegroundNotificationRefreshesTheVisibleNetworkScreen() async throws {
        let controller = try open()
        await waitUntil { self.balance(controller) == "12.500000001 XOR" }
        let previousReads = reader.balanceReads
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await waitUntil { self.reader.balanceReads > previousReads }
        XCTAssertEqual(balance(controller), "12.500000001 XOR")
    }
    func testForegroundNotificationDoesNotReloadAnOffscreenRetainedController() async throws {
        let controller = try open()
        await waitUntil { self.balance(controller) == "12.500000001 XOR" }
        navigation.popViewController(animated: false)
        await waitUntil { controller.view.window == nil }
        let previousReads = reader.balanceReads
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(reader.balanceReads, previousReads)
    }
    func testDisablingTairaRevokesTheDetailAtItsNextAppearance() throws {
        let controller = try open()
        SettingsManager.shared.isTairaEnabled = false
        controller.viewWillAppear(false)
        XCTAssertFalse(navigation.viewControllers.contains { $0 === controller })
        XCTAssertFalse(controller.balanceItem?.showsSend ?? false)
    }
    func testWalletChangeDuringHistoryReadCannotPublishTheOldAccountHistory() async throws {
        reader.historyDelay = 80_000_000
        let controller = try open()
        await waitUntil { !self.reader.historyCursors.isEmpty }
        SelectedWalletSettings.shared.commitInternalValue(nil)
        await waitUntil { !self.navigation.viewControllers.contains { $0 === controller } }
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertTrue(historyRows(controller).isEmpty)
    }
    /// A request the system cancelled (a refused challenge reports
    /// URLError.cancelled) is a failure with a retry, not an endless "Loading…".
    func testSystemCancelledRequestShowsUnavailableInsteadOfLoading() async throws {
        reader.balanceURLCancelled = true
        let controller = try open()
        await waitUntil { self.balance(controller) == WalletUX.balanceUnavailableText }
        XCTAssertEqual(controller.balanceItem?.showsSend, false)
        XCTAssertFalse(controller.refreshControl.isRefreshing)
    }
    func testCancellationDoesNotMislabelTheBalanceAsUnavailable() async throws {
        reader.balanceCancellation = true
        let controller = try open()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNotEqual(balance(controller), WalletUX.balanceUnavailableText)
        XCTAssertTrue(reader.historyCursors.isEmpty)
        XCTAssertFalse(controller.refreshControl.isRefreshing)
    }
}

private struct ScreenNoSubmission: NexusToriiSubmitting {
    func submit(signedNorito: Data, idempotencyKey: UUID, expectedHash: String,
                configuration: NexusNetworkConfiguration) async throws -> NexusToriiSubmissionResult {
        XCTFail("A read-only screen must never submit a transaction")
        throw NexusToriiError.invalidResponse
    }
}

private struct ScreenNoFaucet: TairaFaucetServing {
    func hasPending(account: String) async throws -> Bool { false }
    func request(account: NetworkAccount, configuration: NexusNetworkConfiguration,
                 contextIsCurrent: @escaping @Sendable () async -> Bool,
                 progress: @escaping @Sendable (TairaFaucetService.Phase) async -> Void) async throws -> TairaFaucetClient.Outcome {
        XCTFail("Refreshing a screen cannot request faucet funds")
        throw NexusToriiError.invalidResponse
    }
}
