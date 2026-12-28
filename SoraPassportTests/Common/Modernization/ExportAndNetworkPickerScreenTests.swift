// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import SoraFoundation
import IrohaCrypto
import SoraKeystore
import SSFUtils
import TweetNacl
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
final class ExportAndNetworkPickerScreenTests: XCTestCase {
    private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) } }
    private func export() -> (AccountExportViewController, ExportScreenPresenter, [InputField], SoramitsuButton) {
        let model = ExportScreenPresenter(); let view = AccountExportViewController(); view.presenter = model; view.localizationManager = LocalizationManager.shared; view.loadViewIfNeeded(); view.applyLocalization()
        return (view, model, views(InputField.self, in: view.view), views(SoramitsuButton.self, in: view.view)[0])
    }
    private func edit(_ fields: [InputField], first: String, second: String) {
        fields[0].sora.text = first; fields[0].textField.sendActions(for: .editingChanged); fields[1].sora.text = second; fields[1].textField.sendActions(for: .editingChanged)
    }
    func testExportStartsWithSecureEmptyInputsAndDisabledDownload() {
        let (view, _, fields, button) = export(); XCTAssertEqual(fields.count, 2); XCTAssertFalse(button.isEnabled)
        XCTAssertTrue(fields.allSatisfy { $0.textField.isSecureTextEntry && $0.textField.textContentType == .newPassword }); XCTAssertNotNil(view.navigationItem.title); XCTAssertFalse((button.sora.title ?? "").isEmpty)
    }
    func testExportValidatesBothPasswordsAndCanRecoverFromMismatch() {
        let (_, _, fields, button) = export(); edit(fields, first: "public fixture", second: "wrong")
        XCTAssertFalse(button.isEnabled); XCTAssertEqual(fields[1].sora.state, .fail); XCTAssertFalse((fields[1].sora.descriptionLabelText ?? "").isEmpty)
        edit(fields, first: "public fixture", second: "public fixture"); XCTAssertTrue(button.isEnabled); XCTAssertEqual(fields[1].sora.state, .success); XCTAssertEqual(fields[1].sora.descriptionLabelText, "")
        edit(fields, first: "", second: ""); XCTAssertFalse(button.isEnabled)
    }
    func testExportActionRejectsEmptyOrMismatchingCurrentInputs() {
        let (view, model, fields, _) = export(); view.downloadTapped(); edit(fields, first: "one", second: "two"); view.downloadTapped(); XCTAssertTrue(model.passwords.isEmpty)
    }
    func testExportActionPassesTheExactMatchingPasswordToItsPresenter() {
        let (view, model, fields, _) = export(); edit(fields, first: " public fixture ", second: " public fixture "); view.downloadTapped(); XCTAssertEqual(model.passwords, [" public fixture "])
    }
    func testExportRejectsCanonicalEquivalenceAndForwardsExactMatchingBytes() {
        let composed = "public fixture caf\u{e9}"
        let decomposed = "public fixture cafe\u{301}"
        let (view, model, fields, button) = export()
        edit(fields, first: decomposed, second: composed)
        XCTAssertFalse(button.isEnabled)
        XCTAssertEqual(fields[1].sora.state, .fail)
        view.downloadTapped()
        XCTAssertTrue(model.passwords.isEmpty)
        fields[1].textField.text = decomposed
        fields[1].textField.sendActions(for: .editingChanged)
        XCTAssertTrue(button.isEnabled)
        XCTAssertEqual(fields[1].sora.state, .success)
        view.downloadTapped()
        XCTAssertTrue(model.passwords.map { Array($0.utf8) } == [Array(decomposed.utf8)])
    }
    func testExportActionRechecksAnUnannouncedEditDespiteEnabledDownload() {
        let composed = "public fixture caf\u{e9}"
        let (view, model, fields, button) = export()
        edit(fields, first: composed, second: composed)
        XCTAssertTrue(button.isEnabled)
        // Simulate a tap after the value changed but before an editing event.
        let decomposed = "public fixture cafe\u{301}"
        fields[0].textField.text = decomposed
        // The configuration can keep the old spelling while the field shows the edit.
        fields[0].sora.text = composed
        XCTAssertTrue(fields[0].textField.text?.utf8.elementsEqual(decomposed.utf8) == true)
        XCTAssertTrue(fields[0].sora.text?.utf8.elementsEqual(composed.utf8) == true)
        view.downloadTapped()
        XCTAssertTrue(model.passwords.isEmpty)
        fields[0].textField.sendActions(for: .editingChanged)
        XCTAssertFalse(button.isEnabled)
        fields[0].textField.text = composed
        fields[0].textField.sendActions(for: .editingChanged)
        view.downloadTapped()
        XCTAssertTrue(model.passwords.map { Array($0.utf8) } == [Array(composed.utf8)])
    }
    func testExportExplainsAndRefusesShortRepeatedSequentialAndCommonPasswords() {
        let (view, model, fields, button) = export()
        XCTAssertEqual(fields[0].sora.descriptionLabelText, R.string.localizable.backupPasswordPolicyRequirements(preferredLanguages: view.localizationManager?.preferredLocalizations))
        let refused: [(String, BackupPasswordPolicy.Violation)] = [("fixture-pas", .tooShort), ("bbbbbbbbbbbb", .repeatedCharacter), ("abcdefghijkl", .sequence), ("qwerty123456", .commonPassword)]
        for (password, violation) in refused {
            edit(fields, first: password, second: password); view.downloadTapped()
            XCTAssertFalse(button.isEnabled, password); XCTAssertEqual(fields[0].sora.state, .fail, password)
            XCTAssertEqual(fields[0].sora.descriptionLabelText, BackupPasswordPolicy.guidance(for: violation, preferredLanguages: view.localizationManager?.preferredLocalizations), password)
        }
        XCTAssertTrue(model.passwords.isEmpty)
        edit(fields, first: "fixture-pass", second: "fixture-pass"); XCTAssertTrue(button.isEnabled); XCTAssertEqual(fields[0].sora.state, .success)
        XCTAssertEqual(fields[0].sora.descriptionLabelText, BackupPasswordPolicy.guidance(for: nil, preferredLanguages: view.localizationManager?.preferredLocalizations))
        view.downloadTapped(); XCTAssertEqual(model.passwords, ["fixture-pass"])
    }
    func testExportPresenterOnlySharesTheReturnedFileAndDoesNotGenerateAnotherOne() {
        let presenter = AccountExportPresenter(); let source = ExportScreenSource(); let route = ExportScreenRoute(); presenter.interactor = source; presenter.wireframe = route
        source.url = NSURL(fileURLWithPath: "/tmp/sora-fixture-export.json"); presenter.exportWith(password: "fixture")
        XCTAssertEqual(source.passwords, ["fixture"]); XCTAssertEqual(route.urls, [source.url!])
    }
    func testExportPresenterDoesNotShareWhenEncryptionFails() {
        let presenter = AccountExportPresenter(); let source = ExportScreenSource(); let route = ExportScreenRoute(); presenter.interactor = source; presenter.wireframe = route
        let host = ExportShareHost(); presenter.view = host
        presenter.exportWith(password: "fixture"); XCTAssertEqual(source.passwords, ["fixture"]); XCTAssertTrue(route.urls.isEmpty)
        // The person is told, and can try again.
        let alert = host.shown.last as? UIAlertController
        XCTAssertEqual(alert?.title, R.string.localizable.operationErrorTitle(preferredLanguages: .currentLocale))
        XCTAssertEqual(alert?.message, WalletAccountCapability.State.unavailable.reason)
        XCTAssertEqual(alert?.actions.count, 1)
    }
    func testASharedExportSaysNothing() {
        let presenter = AccountExportPresenter(); let source = ExportScreenSource(); let route = ExportScreenRoute(); presenter.interactor = source; presenter.wireframe = route
        let host = ExportShareHost(); presenter.view = host; source.url = NSURL(fileURLWithPath: "/tmp/public-test-export.json")
        presenter.exportWith(password: "fixture"); XCTAssertEqual(route.urls.count, 1); XCTAssertTrue(host.shown.isEmpty)
    }
    func testPasswordChoiceRendersAndClearsItsSelectionIndicator() {
        let view = PasswordView(title: "Use fixture password"); XCTAssertTrue(views(UILabel.self, in: view).contains { $0.text == "Use fixture password" })
        view.isSelected = true; XCTAssertTrue(views(UIImageView.self, in: view).contains { $0.image != nil })
        view.isSelected = false; XCTAssertTrue(views(UIImageView.self, in: view).allSatisfy { $0.image == nil })
    }
    private func choice(_ network: NetworkId, available: Bool = true, balance: String? = "12") -> WalletNetworkChoice {
        let account = NetworkAccount(walletId: "fixture", networkId: network, derivationVersion: 1, publicKey: Data(repeating: 1, count: 32), address: "0123456789ABCDEFGHIJKLMNOPQRSTUV")
        return WalletNetworkChoice(account: account, network: WalletNetworkDirectory.current.info(network), tag: WalletNetworkDirectory.current.tag(for: network, main: .sora2), balance: balance, unavailableReason: available ? nil : "Read only")
    }
    func testNetworkPickerRendersEveryAddressBalanceAndNetworkTag() throws {
        let choices = [choice(.sora2), choice(.minamoto), choice(.taira)]
        let view = WalletNetworkPickerViewController(choices: choices, onPick: { _ in XCTFail("No selection") }); view.loadViewIfNeeded()
        let rows = try XCTUnwrap(view.item?.rows); XCTAssertEqual(rows.count, 3)
        for (row, expected) in zip(rows, choices) {
            XCTAssertEqual(row.title, expected.network.name)
            XCTAssertEqual(row.address, "0123456789…OPQRSTUV")
            if expected.network.isLive {
                XCTAssertEqual(row.balance, "12 XOR")
            } else {
                XCTAssertNil(row.balance)
                XCTAssertNil(row.reason, "The Coming soon tag says it")
            }
            XCTAssertEqual(row.tag?.title, expected.tag?.title); XCTAssertEqual(row.identifier, "wallet.network-choice.\(expected.network.id.rawValue)")
        }
    }
    func testUnavailableNetworkCannotBeSelectedAndHasDisabledAccessibility() throws {
        var selections = 0; let choices = [choice(.taira, available: false)]
        let view = WalletNetworkPickerViewController(choices: choices, onPick: { _ in selections += 1 }); view.loadViewIfNeeded()
        let row = try XCTUnwrap(view.item?.rows.first)
        XCTAssertFalse(row.isAvailable); XCTAssertEqual(row.reason, "Read only")
        let cell = WalletNetworkChoicesCell(style: .default, reuseIdentifier: nil)
        cell.set(item: try XCTUnwrap(view.item), context: nil)
        let control = try XCTUnwrap(views(WalletNetworkChoiceControl.self, in: cell).first)
        XCTAssertTrue(control.accessibilityTraits.contains(.notEnabled))
        XCTAssertFalse(control.isEnabled)
        XCTAssertEqual(control.reason.text, "Read only")
        control.sendActions(for: .touchUpInside)
        view.pick(choices[0]); view.item?.onPick?(row); XCTAssertEqual(selections, 0)
    }
    func testReceivePickerExplainsTheAddressDirection() {
        let view = WalletNetworkPickerViewController(choices: [], onPick: { _ in XCTFail("No selection") }); view.loadViewIfNeeded()
        XCTAssertEqual(view.tableView.accessibilityIdentifier, "wallet.network-picker.receive")
        XCTAssertEqual(view.title, WalletUX.text("Receive on")); XCTAssertNotNil(view.navigationItem.rightBarButtonItem)
        XCTAssertFalse((view.item?.footer ?? "").isEmpty); XCTAssertEqual(view.item?.rows.count, 0)
    }
    func testUnknownBalanceIsOmittedWithoutInventingAZero() throws {
        let view = WalletNetworkPickerViewController(choices: [choice(.sora2, balance: nil)], onPick: { _ in }); view.loadViewIfNeeded()
        let row = try XCTUnwrap(view.item?.rows.first)
        XCTAssertEqual(row.address, "0123456789…OPQRSTUV")
        XCTAssertNil(row.balance)
        XCTAssertTrue(row.isAvailable)
    }
    func testAddressAbbreviationUsesCharactersAndKeepsShortAddressesUnchanged() {
        XCTAssertEqual(WalletNetworkAccounts.shortAddress("short"), "short"); let short = String(repeating: "a", count: 24); XCTAssertEqual(WalletNetworkAccounts.shortAddress(short), short)
        let value = String(repeating: "🙂", count: 30); XCTAssertEqual(WalletNetworkAccounts.shortAddress(value), String(repeating: "🙂", count: 10) + "…" + String(repeating: "🙂", count: 8))
    }
    func testNetworkTagsHaveAccessibleTitlesAndPositiveIntrinsicSizes() {
        for tag in [WalletNetworkTag.main, .comingSoon, .testnet] { let view = WalletNetworkTagView(networkTag: tag); view.sizeToContent(); XCTAssertEqual(view.accessibilityLabel, tag.title); XCTAssertTrue(view.isAccessibilityElement); XCTAssertGreaterThan(view.bounds.width, 0); XCTAssertGreaterThan(view.bounds.height, 0) }
    }

    func testNetworkControlsSpeakTheFullAddressAndUseNetworkSpecificBadges() throws {
        let choices = [choice(.sora2), choice(.minamoto), choice(.taira)]
        let picker = WalletNetworkPickerViewController(choices: choices, onPick: { _ in XCTFail("No selection") })
        picker.loadViewIfNeeded()
        let item = try XCTUnwrap(picker.item)
        let cell = WalletNetworkChoicesCell(style: .default, reuseIdentifier: nil)
        var picked: [NetworkId] = []
        item.onPick = { picked.append($0.choice.network.id) }
        cell.set(item: item, context: nil)
        let controls = views(WalletNetworkChoiceControl.self, in: cell)
        XCTAssertEqual(controls.count, choices.count)
        for (button, row) in zip(controls, item.rows) {
            XCTAssertTrue(button.isAccessibilityElement)
            XCTAssertEqual(button.accessibilityIdentifier, row.identifier)
            XCTAssertTrue(button.accessibilityValue?.contains(row.choice.account.address) == true)
            XCTAssertEqual(button.balance.text, row.balance)
            XCTAssertEqual(button.tagLabel.text, row.tag?.title)
            XCTAssertEqual(button.address.text, row.address)
            button.sendActions(for: .touchUpInside)
        }
        XCTAssertEqual(picked, choices.map(\.network.id))
        XCTAssertEqual(Set(controls.compactMap { $0.badge.image?.pngData() }).count, 3)
    }

    func testNarrowReceivePickerFitsLargeTextAndLongBalances() throws {
        let choices = [choice(.sora2, balance: "123,456,789,123,456,789.123456789"),
                       choice(.minamoto), choice(.taira, available: false)]
        let picker = WalletNetworkPickerViewController(choices: choices, onPick: { _ in })
        picker.loadViewIfNeeded()
        let sizes: [(CGFloat, UIContentSizeCategory)] = [
            (320, .large), (320, .accessibilityExtraExtraExtraLarge), (393, .accessibilityExtraExtraExtraLarge)
        ]
        for (width, category) in sizes {
            let cell = WalletNetworkChoicesCell(style: .default, reuseIdentifier: nil)
            if #available(iOS 17.0, *) { cell.traitOverrides.preferredContentSizeCategory = category }
            let item = try XCTUnwrap(picker.item)
            UITraitCollection(preferredContentSizeCategory: category).performAsCurrent {
                cell.set(item: item, context: nil)
            }
            let size = cell.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
            cell.frame = CGRect(origin: .zero, size: size)
            cell.layoutIfNeeded()
            for control in views(WalletNetworkChoiceControl.self, in: cell) {
                XCTAssertGreaterThanOrEqual(control.bounds.height, 44)
                if width >= 393 {
                    XCTAssertLessThanOrEqual(control.address.bounds.height, ceil(control.address.font.lineHeight) + 1)
                }
                for label in views(UILabel.self, in: control) where !label.isHidden {
                    assertLabelShowsAllItsText(label)
                    let frame = label.convert(label.bounds, to: control)
                    XCTAssertTrue(control.bounds.insetBy(dx: -1, dy: -1).contains(frame), "\(frame) in \(control.bounds)")
                }
            }
        }
    }
}
private final class ExportScreenPresenter: AccountExportPresenterProtocol { var passwords: [String] = []; func exportWith(password: String) { passwords.append(password) } }
private final class ExportScreenSource: AccountExportInteractorInputProtocol { var passwords: [String] = []; var url: NSURL?; func exportToFileWith(password: String) -> NSURL? { passwords.append(password); return url } }
private final class ExportScreenRoute: AccountExportWireframeProtocol { var urls: [NSURL] = []; func showShareFile(url: NSURL, in viewController: AccountExportViewProtocol?) { urls.append(url) } }
private final class ExportShareHost: UIViewController, AccountExportViewProtocol {
    var shown = [UIViewController]()
    override func present(_ viewControllerToPresent: UIViewController, animated: Bool, completion: (() -> Void)? = nil) { shown.append(viewControllerToPresent); completion?() }
}

final class AccountExportFileBoundaryTests: XCTestCase {
    private let exportPassword = "public fixture"
    private func exportStore() throws -> AccountExportFileStore {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return AccountExportFileStore(temporaryDirectory: root)
    }
    private func accounts(_ count: Int = 2) throws -> (InMemoryKeychain, InMemorySettingsManager, [AccountItem]) {
        let keys = InMemoryKeychain(), settings = InMemorySettingsManager(); var accounts: [AccountItem] = []
        for index in 0..<count {
            try AccountCreationHelper.createAccountFromSeed("0x" + String(repeating: String(format: "%02x", index + 7), count: 32),
                cryptoType: .ed25519, name: "Public fixture \(index)", keychain: keys, settings: settings)
            accounts.append(try XCTUnwrap(settings.currentAccount))
        }
        return (keys, settings, accounts)
    }
    private func interactor(_ keys: InMemoryKeychain, _ settings: InMemorySettingsManager, _ accounts: [AccountItem],
                            _ store: AccountExportFileStore = AccountExportFileStore()) -> AccountExportInteractor {
        AccountExportInteractor(keystore: keys, settings: settings, accounts: accounts, fileStore: store)
    }
    private func decodeBatch(_ data: Data, password: String?) throws -> (EncodedAccounts, [KeystoreDefinition]) {
        let envelope = try JSONDecoder().decode(EncodedAccounts.self, from: data)
        let bytes = try XCTUnwrap(Data(base64Encoded: envelope.encoded)), parameters = try SoraPassport.ScryptParameters(data: bytes)
        XCTAssertEqual(parameters.scryptN, 32768); XCTAssertEqual(parameters.scryptP, 1); XCTAssertEqual(parameters.scryptR, 8)
        let key = try IRScryptKeyDeriviation().deriveKey(from: Data((password ?? "").utf8), salt: parameters.salt,
            scryptN: UInt(parameters.scryptN), scryptP: UInt(parameters.scryptP), scryptR: UInt(parameters.scryptR), length: 32)
        let nonceStart = SoraPassport.ScryptParameters.encodedLength, payloadStart = nonceStart + 24
        let opened = try NaclSecretBox.open(box: Data(bytes.dropFirst(payloadStart)), nonce: Data(bytes[nonceStart..<payloadStart]), key: key)
        return (envelope, try JSONDecoder().decode([KeystoreDefinition].self, from: opened))
    }
    private func decodePrivateBatch(_ data: Data, password: String?) throws -> [KeystoreDefinition] {
        let (envelope, definitions) = try decodeBatch(data, password: password)
        let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(outer.keys), ["accounts", "encoded", "encoding"])
        XCTAssertTrue(envelope.accounts.isEmpty)
        let encoding = try XCTUnwrap(outer["encoding"] as? [String: Any])
        XCTAssertEqual(Set(encoding.keys), ["content", "type", "version"])
        XCTAssertEqual(envelope.encoding.content, ["batch-pkcs8"])
        XCTAssertEqual(envelope.encoding.type, ["scrypt", "xsalsa20-poly1305"])
        XCTAssertEqual(envelope.encoding.version, "3")
        return definitions
    }
    private func assertRestores(_ definitions: [KeystoreDefinition], accounts: [AccountItem],
                                source: InMemoryKeychain, password: String) throws {
        XCTAssertEqual(definitions.count, accounts.count)
        for (definition, expected) in zip(definitions, accounts) {
            XCTAssertEqual(definition.address, expected.address)
            let name = try XCTUnwrap(definition.meta?.name)
            XCTAssertEqual(name, expected.username)
            XCTAssertEqual(definition.meta?.genesisHash, Chain.sora.genesisHash())
            XCTAssertGreaterThan(try XCTUnwrap(definition.meta?.createdAt), 0)
            XCTAssertEqual(definition.encoding.content, ["pkcs8", "ed25519"])
            XCTAssertEqual(definition.encoding.type, ["scrypt", "xsalsa20-poly1305"])
            XCTAssertEqual(definition.encoding.version, "3")
            let keys = InMemoryKeychain(), settings = InMemorySettingsManager()
            try AccountCreationHelper.createAccountFromKeystoreData(JSONEncoder().encode(definition), password: password,
                keychain: keys, settings: settings, networkType: .sora, cryptoType: .ed25519, username: name)
            let restored = try XCTUnwrap(settings.currentAccount)
            XCTAssertEqual(restored.address, expected.address)
            XCTAssertEqual(restored.publicKeyData, expected.publicKeyData)
            XCTAssertEqual(restored.username, expected.username)
            let original = try XCTUnwrap(source.fetchSecretKeyForAddress(expected.address))
            let recovered = try XCTUnwrap(keys.fetchSecretKeyForAddress(restored.address))
            XCTAssertGreaterThanOrEqual(original.count, 32)
            XCTAssertTrue(recovered == original.prefix(32) + expected.publicKeyData)
        }
    }
    func testEmptyExportDoesNotCreateAFile() {
        XCTAssertNil(interactor(InMemoryKeychain(), InMemorySettingsManager(), []).exportToFileWith(password: exportPassword))
    }
    func testSingleAccountFileCanRestoreTheSamePublicIdentity() throws {
        let (keys, settings, values) = try accounts(1), expected = values[0]
        let url = try XCTUnwrap(interactor(keys, settings, values).exportToFileWith(password: exportPassword)) as URL
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(url.lastPathComponent, expected.address + ".json")
        let data = try Data(contentsOf: url)
        let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(outer.keys), ["address", "meta", "encoded", "encoding"])
        let definition = try JSONDecoder().decode(KeystoreDefinition.self, from: data)
        try assertRestores([definition], accounts: values, source: keys, password: exportPassword)
    }
    func testBatchFileContainsOrderedMetadataAndIndividuallyRestorableAccounts() throws {
        let (keys, settings, values) = try accounts()
        let url = try XCTUnwrap(interactor(keys, settings, values).exportToFileWith(password: exportPassword)) as URL
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(url.lastPathComponent.hasPrefix("batch_exported_account_")); XCTAssertEqual(url.pathExtension, "json")
        let definitions = try decodePrivateBatch(Data(contentsOf: url), password: exportPassword)
        try assertRestores(definitions, accounts: values, source: keys, password: exportPassword)
    }
    func testLegacyPublicLabelsDoNotChangeTheSealedDefinitions() throws {
        let (keys, _, values) = try accounts()
        let data = try KeystoreExportWrapper(keystore: keys).export(accounts: values, password: exportPassword)
        let (envelope, original) = try decodeBatch(data, password: exportPassword)
        // Keep the same encrypted blob and add historical, stale public labels in reverse order.
        let stale = EncodedAccounts(encoded: envelope.encoded, encoding: envelope.encoding, accounts: values.reversed().map {
            .init(address: $0.address, meta: .init(genesisHash: Chain.sora.genesisHash(), name: "Stale", whenCreated: 0))
        })
        let (old, opened) = try decodeBatch(JSONEncoder().encode(stale), password: exportPassword)
        XCTAssertEqual(old.accounts.map(\.address), values.reversed().map(\.address))
        XCTAssertEqual(old.accounts.map(\.meta.name), ["Stale", "Stale"])
        XCTAssertEqual(opened.map(\.encoded), original.map(\.encoded))
        try assertRestores(opened, accounts: values, source: keys, password: exportPassword)
    }
    func testExportIsProtectedExcludedFromBackupAndKeptOutOfDocuments() throws {
        let (keys, settings, values) = try accounts(1), store = try exportStore()
        let url = try XCTUnwrap(interactor(keys, settings, values, store).exportToFileWith(password: exportPassword)) as URL
        XCTAssertEqual(url.lastPathComponent, values[0].address + ".json")
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL.path, store.directory.standardizedFileURL.path)
        XCTAssertEqual(try FileProtectionMetadata.protectionClass(at: url, fileManager: .default), .complete)
        for item in [url, store.directory] {
            XCTAssertEqual(try URL(fileURLWithPath: item.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true, item.lastPathComponent)
        }
        let documents = try XCTUnwrap(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first)
        let production = AccountExportFileStore().directory
        XCTAssertEqual(production.deletingLastPathComponent().standardizedFileURL.path, FileManager.default.temporaryDirectory.standardizedFileURL.path)
        XCTAssertFalse(production.standardizedFileURL.path.hasPrefix(documents.standardizedFileURL.path))
    }
    func testStaleExportIsRemovedWhenTheScreenOpensAndBeforeTheNextExport() throws {
        let (keys, settings, values) = try accounts(1), store = try exportStore()
        func leaveStaleExport() throws -> URL {
            try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
            let url = store.directory.appendingPathComponent("batch_exported_account_0.json")
            try Data("public fixture".utf8).write(to: url); return url
        }
        let beforeOpening = try leaveStaleExport(), exporter = interactor(keys, settings, values, store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: beforeOpening.path))
        let beforeExport = try leaveStaleExport()
        let url = try XCTUnwrap(exporter.exportToFileWith(password: exportPassword)) as URL
        XCTAssertFalse(FileManager.default.fileExists(atPath: beforeExport.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.directory.path), [url.lastPathComponent])
    }
    func testExportRefusesWeakPasswordsBeforeWritingAnything() throws {
        let (keys, settings, values) = try accounts(), store = try exportStore()
        for exporter in [interactor(keys, settings, values, store), interactor(keys, settings, [values[0]], store)] {
            for password in ["fixture", "123456", "fixture-pas", "aaaaaaaaaaaa", "123456789012", "abcdefghijkl", "password1234"] {
                XCTAssertNil(exporter.exportToFileWith(password: password), password)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
    }
    func testShortLegacyPasswordsStillImportExistingJSONExportsAndDriveBackups() throws {
        // Files made under the old six-character rule must stay importable:
        // the creation policy is never applied on import or restore.
        let legacy = "123456"; XCTAssertEqual(BackupPasswordPolicy.violation(for: legacy), .tooShort)
        let (keys, _, values) = try accounts(), wrapper = KeystoreExportWrapper(keystore: keys)
        let single = try wrapper.export(account: values[0], password: legacy)
        try assertRestores([JSONDecoder().decode(KeystoreDefinition.self, from: single)], accounts: [values[0]], source: keys, password: legacy)
        try assertRestores(decodePrivateBatch(wrapper.export(accounts: values, password: legacy), password: legacy),
                           accounts: values, source: keys, password: legacy)
        // A Google Drive backup carries the same JSON; restore opens it with the legacy password.
        let driveJSON = try XCTUnwrap(String(data: single, encoding: .utf8))
        XCTAssertFalse(try WalletCloudBackupRecoveryService.extractJSONSecret(driveJSON, password: legacy, account: values[0]).isEmpty)
        XCTAssertThrowsError(try WalletCloudBackupRecoveryService.extractJSONSecret(driveJSON, password: "1234567", account: values[0]))
    }
    func testPasswordlessBatchUsesTheDocumentedEmptyPasswordAndKeepsEveryAccount() throws {
        let (keys, _, values) = try accounts()
        let data = try KeystoreExportWrapper(keystore: keys).export(accounts: values, password: nil)
        let definitions = try decodePrivateBatch(data, password: nil)
        try assertRestores(definitions, accounts: values, source: keys, password: "")
    }
    func testBatchEncryptionAuthenticatesThePasswordAndRandomizesTheCiphertext() throws {
        let (keys, _, values) = try accounts(1), wrapper = KeystoreExportWrapper(keystore: keys)
        let first = try wrapper.export(accounts: values, password: "fixture"), second = try wrapper.export(accounts: values, password: "fixture")
        XCTAssertNotEqual(first, second); XCTAssertThrowsError(try decodeBatch(first, password: "wrong"))
        let definitions = try decodePrivateBatch(first, password: "fixture")
        try assertRestores(definitions, accounts: values, source: keys, password: "fixture")
    }
    #if DEBUG || WALLET_TESTING
    func testBatchWipesInnerJSONDerivedKeyAndPasswordInReverseOrder() throws {
        let (keys, _, values) = try accounts()
        let password = "public test fixture for batch cleanup 123456789"
        let previous = WalletSecretWipe.observer, thread = Thread.current
        var events: [WalletSecretWipe.Event] = []
        WalletSecretWipe.observer = { event in
            if Thread.current === thread { events.append(event) }
        }
        defer { WalletSecretWipe.observer = previous }
        let data = try KeystoreExportWrapper(keystore: keys).export(accounts: values, password: password)
        let final = events.suffix(3)
        let envelope = try JSONDecoder().decode(EncodedAccounts.self, from: data)
        let packet = try XCTUnwrap(Data(base64Encoded: envelope.encoded))
        let overhead = SoraPassport.ScryptParameters.encodedLength + 24 + 16 // nonce and authentication tag
        XCTAssertEqual(final.map(\.count), [packet.count - overhead, 32, password.utf8.count])
        XCTAssertTrue(final.allSatisfy(\.erased))
        // The password is Swift-owned. Through iOS 26 a bridged NSData such as
        // the scrypt result can copy on mutation, as covered by WalletSecretWipeTests.
        XCTAssertEqual(final.last?.inPlace, true)
        if #available(iOS 27, *) {
            XCTAssertTrue(final.allSatisfy(\.inPlace))
        }
        print("Batch cleanup lengths \(final.map(\.count)), in place \(final.map(\.inPlace))")
    }
    #endif
    func testSingleAccountWithNoRecoverableMaterialCannotExportAFile() throws {
        let (_, settings, values) = try accounts(1)
        XCTAssertNil(interactor(InMemoryKeychain(), settings, values).exportToFileWith(password: exportPassword))
    }
    func testBatchFailsAsAWholeWhenOneAccountHasNoRecoverableMaterial() throws {
        let (keys, settings, values) = try accounts(), store = try exportStore()
        for tag in try keys.allKeyIdentifiers() where tag.contains(values[1].address) { try keys.deleteKey(for: tag) }
        XCTAssertThrowsError(try KeystoreExportWrapper(keystore: keys).export(accounts: values, password: exportPassword)) {
            XCTAssertEqual($0 as? KeystoreExportWrapperError, .missingSecretKey)
        }
        XCTAssertNil(interactor(keys, settings, values, store).exportToFileWith(password: exportPassword))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
    }
    func testExportPreservesTheSourceSecretsByteForByte() throws {
        let (keys, _, values) = try accounts(); let tags = try keys.allKeyIdentifiers()
        let before = try Dictionary(uniqueKeysWithValues: tags.map { ($0, try keys.fetchKey(for: $0)) })
        _ = try KeystoreExportWrapper(keystore: keys).export(accounts: values, password: "fixture")
        XCTAssertEqual(Set(try keys.allKeyIdentifiers()), Set(tags))
        for (tag, bytes) in before { XCTAssertEqual(try keys.fetchKey(for: tag), bytes) }
    }
    func testFileWriterReportsAnUnavailableSubdirectoryWithoutCreatingIt() throws {
        let store = try exportStore(), nested = UUID().uuidString
        for name in [nested + "/fixture.json", "..", ".", ""] {
            XCTAssertThrowsError(try store.write(Data("public fixture".utf8), name: name), name)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(nested).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path))
    }
    func testExportFileStoreReplacesItsExportAndRemovesOnlyItsOwnFiles() throws {
        let store = try exportStore(), outside = store.directory.deletingLastPathComponent().appendingPathComponent("outside.json")
        try Data("public fixture".utf8).write(to: outside)
        let first = try store.write(Data("first public fixture".utf8), name: "first.json")
        XCTAssertEqual(try Data(contentsOf: first), Data("first public fixture".utf8))
        XCTAssertEqual(try FileProtectionMetadata.protectionClass(at: first, fileManager: .default), .complete)
        XCTAssertEqual(try URL(fileURLWithPath: first.path).resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        let second = try store.write(Data("second public fixture".utf8), name: "second.json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        store.remove(outside); XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        store.remove(second); XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
        _ = try store.write(Data("third public fixture".utf8), name: "third.json"); store.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
    }
    @MainActor
    func testFinishingTheShareSheetRemovesTheExportWhetherSharedOrCancelled() throws {
        let store = try exportStore(), route = AccountExportWireframe(localizationManager: LocalizationManager.shared, fileStore: store)
        for completed in [false, true] {
            let url = try store.write(Data("public fixture".utf8), name: "fixture.json"), host = ExportShareHost()
            route.showShareFile(url: url as NSURL, in: host)
            let activity = try XCTUnwrap(host.shown.last as? UIActivityViewController); XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            activity.completionWithItemsHandler?(completed ? UIActivity.ActivityType.copyToPasteboard : nil, completed, nil, nil)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "completed: \(completed)")
        }
        let unshown = try store.write(Data("public fixture".utf8), name: "fixture.json")
        route.showShareFile(url: unshown as NSURL, in: nil); XCTAssertFalse(FileManager.default.fileExists(atPath: unshown.path))
    }
    /// Making the file, or closing the share sheet, leaves no copy with the owner.
    @MainActor
    func testOnlyAFileThatWasHandedOnEndsTheBackupReminder() throws {
        let store = try exportStore(), route = AccountExportWireframe(localizationManager: LocalizationManager.shared, fileStore: store)
        var shared = 0; route.onShared = { shared += 1 }
        for (activity, completed, expected) in [(nil, false, 0), (.copyToPasteboard, true, 0), (.airDrop, false, 0), (.airDrop, true, 1)] as [(UIActivity.ActivityType?, Bool, Int)] {
            shared = 0
            let url = try store.write(Data("public fixture".utf8), name: "fixture.json"), host = ExportShareHost()
            route.showShareFile(url: url as NSURL, in: host)
            XCTAssertEqual(shared, 0)
            (host.shown.last as? UIActivityViewController)?.completionWithItemsHandler?(activity, completed, nil, nil)
            XCTAssertEqual(shared, expected, "\(String(describing: activity)) \(completed)")
        }
    }
    @MainActor
    func testTheAppsExportScreenMarksExactlyTheAccountsInTheFile() throws {
        let previous = UserDefaults.standard.object(forKey: "savedAddresses")
        defer { UserDefaults.standard.set(previous, forKey: "savedAddresses") }
        UserDefaults.standard.set(["other"], forKey: "savedAddresses")
        let values = try accounts().2
        let screen = try XCTUnwrap(AccountExportViewFactory.createView(accounts: values) as? AccountExportViewController)
        XCTAssertEqual(UserDefaults.standard.array(forKey: "savedAddresses") as? [String], ["other"])
        let route = try XCTUnwrap((screen.presenter as? AccountExportPresenter)?.wireframe as? AccountExportWireframe)
        route.onShared?()
        XCTAssertEqual(UserDefaults.standard.array(forKey: "savedAddresses") as? [String], ["other"] + values.map(\.address))
    }
    private func legacyDocuments() throws -> URL {
        let documents = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: documents) }
        return documents
    }
    private func isExcludedFromBackup(_ url: URL) -> Bool {
        (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
    }
    private func legacyAddress(_ byte: UInt8) throws -> String {
        try SS58AddressFactory().address(fromAccountId: Data(repeating: byte, count: 32), type: Chain.sora.addressType())
    }
    func testLegacyDocumentsExportsGetCompleteProtectionAndNoBackupButAreNeverChanged() throws {
        let documents = try legacyDocuments(), files = FileManager.default
        // The names 3.9.1 and earlier gave single and batch exports in Documents.
        let legacy = [documents.appendingPathComponent(try legacyAddress(7) + ".json"): Data("single public fixture".utf8),
                      documents.appendingPathComponent("batch_exported_account_1686812345.123456.json"): Data("batch public fixture".utf8),
                      documents.appendingPathComponent("batch_exported_account_1700000000.0.json"): Data("second batch fixture".utf8)]
        for (url, data) in legacy { try data.write(to: url) }
        XCTAssertEqual(Set(LegacyAccountExportFiles.exports(in: documents).map(\.lastPathComponent)), Set(legacy.keys.map(\.lastPathComponent)))
        XCTAssertEqual(LegacyAccountExportFiles.protect(in: documents), [])
        for (url, data) in legacy {
            XCTAssertEqual(try Data(contentsOf: url), data, url.lastPathComponent)
            XCTAssertEqual(try FileProtectionMetadata.protectionClass(at: url, fileManager: files), .complete, url.lastPathComponent)
            XCTAssertTrue(isExcludedFromBackup(url), url.lastPathComponent)
        }
        // The next launch finds nothing left to do, and every file is still there.
        XCTAssertEqual(LegacyAccountExportFiles.protect(in: documents), [])
        XCTAssertEqual(Set(try files.contentsOfDirectory(atPath: documents.path)), Set(legacy.keys.map(\.lastPathComponent)))
        for (url, data) in legacy { XCTAssertEqual(try Data(contentsOf: url), data, url.lastPathComponent) }
    }
    func testOnlyRegularTopLevelFilesWithLegacyExportNamesAreProtected() throws {
        let documents = try legacyDocuments(), outside = try legacyDocuments(), files = FileManager.default
        let address = try legacyAddress(7)
        var damaged = Array(address); damaged[damaged.count - 1] = damaged.last == "z" ? "y" : "z"
        // Same length and network prefix as a real address; only the checksum is wrong.
        XCTAssertNotNil(try? SS58AddressFactory().type(fromAddress: String(damaged)))
        XCTAssertNil(try? SS58AddressFactory().accountId(fromAddress: String(damaged), type: 69), "The fixture must fail the SS58 checksum")
        var untouched: [URL] = []
        for name in ["notes.json", String(damaged) + ".json", address + ".txt", address + ".json.bak", "batch_exported_account_.json",
                     "batch_exported_account_12a.json", "batch_exported_account_1.2.3.json", "batch_exported_accounts_1.0.json"] {
            let url = documents.appendingPathComponent(name); try Data("public fixture".utf8).write(to: url); untouched.append(url)
        }
        // A folder named like an export, an export in a subfolder, and a link to a file outside Documents.
        let folder = documents.appendingPathComponent(try legacyAddress(8) + ".json", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let nested = documents.appendingPathComponent("WalletSetAside", isDirectory: true).appendingPathComponent(address + ".json")
        try files.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nested public fixture".utf8).write(to: nested)
        let target = outside.appendingPathComponent("target.json"); try Data("outside public fixture".utf8).write(to: target)
        let link = documents.appendingPathComponent(try legacyAddress(9) + ".json")
        try files.createSymbolicLink(at: link, withDestinationURL: target)
        untouched += [folder, nested, target]
        XCTAssertEqual(LegacyAccountExportFiles.exports(in: documents), [])
        XCTAssertEqual(LegacyAccountExportFiles.protect(in: documents), [])
        for url in untouched {
            XCTAssertTrue(files.fileExists(atPath: url.path), url.lastPathComponent)
            XCTAssertFalse(isExcludedFromBackup(url), url.lastPathComponent)
            XCTAssertNotEqual(try? FileProtectionMetadata.protectionClass(at: url, fileManager: files), .complete, url.lastPathComponent)
        }
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(LegacyAccountExportFiles.exports(in: documents.appendingPathComponent("missing", isDirectory: true)), [])
    }
}

extension AccountExportFileBoundaryTests {
    @MainActor
    private func rawSeedFixture(keys: InMemoryKeychain? = nil) throws -> (AccountExportRawSeedInteractor, RawSeedExportOutput, InMemoryKeychain, AccountItem) {
        let (generatedKeys, settings, accounts) = try accounts(1)
        let source = keys ?? generatedKeys
        let output = RawSeedExportOutput()
        let interactor = AccountExportRawSeedInteractor(keystore: source, settings: settings, account: accounts[0])
        interactor.presenter = output
        return (interactor, output, source, accounts[0])
    }
    @MainActor
    func testRawSeedExportReadsTheExactProvenSeedWithoutChangingStoredKeys() throws {
        let (interactor, output, keys, _) = try rawSeedFixture()
        let tags = try keys.allKeyIdentifiers()
        let before = try Dictionary(uniqueKeysWithValues: tags.map { ($0, try keys.fetchKey(for: $0)) })
        interactor.exportRawSeed()
        XCTAssertEqual(output.values.map(\.0), ["0x" + String(repeating: "07", count: 32)])
        XCTAssertEqual(output.values.map(\.1), [""])
        XCTAssertEqual(Set(try keys.allKeyIdentifiers()), Set(tags))
        for (tag, bytes) in before { XCTAssertEqual(try keys.fetchKey(for: tag), bytes) }
    }
    /// Wallet-stealing malware reads the clipboard: showing the raw seed never puts it there.
    @MainActor
    func testRawSeedExportNeverTouchesTheClipboard() throws {
        let originalChangeCount = UIPasteboard.general.changeCount
        let (interactor, output, _, _) = try rawSeedFixture()
        let view = RawSeedExportView(), presenter = AccountExportRawSeedPresenter()
        presenter.view = view; presenter.interactor = interactor; interactor.presenter = presenter
        presenter.exportRawSeed()
        XCTAssertTrue(output.values.isEmpty)
        XCTAssertEqual(view.values.map(\.0), ["0x" + String(repeating: "07", count: 32)])
        XCTAssertEqual(UIPasteboard.general.changeCount, originalChangeCount)
    }
    @MainActor
    func testRawSeedExportWithMissingMaterialPublishesOnlyEmptyValues() throws {
        let (interactor, output, _, _) = try rawSeedFixture(keys: InMemoryKeychain())
        interactor.exportRawSeed()
        XCTAssertEqual(output.values.count, 1)
        XCTAssertEqual(output.values.first?.0, ""); XCTAssertEqual(output.values.first?.1, "")
    }
    @MainActor
    func testRawSeedExportRejectsASeedThatDoesNotMatchTheAccount() throws {
        let (interactor, output, keys, account) = try rawSeedFixture()
        try keys.saveKey(Data(repeating: 8, count: 32), with: KeystoreTag.seedTagForAddress(account.address))
        interactor.exportRawSeed()
        XCTAssertEqual(output.values.first?.0, ""); XCTAssertEqual(output.values.first?.1, "")
    }
    @MainActor
    func testFailedSecondExportPublishesNoSeed() throws {
        let (interactor, output, keys, _) = try rawSeedFixture()
        interactor.exportRawSeed()
        for tag in try keys.allKeyIdentifiers() { try keys.deleteKey(for: tag) }
        interactor.exportRawSeed()
        XCTAssertEqual(output.values.count, 2); XCTAssertEqual(output.values.last?.0, "")
    }
    @MainActor
    func testRawSeedPresenterDrivesTheRealInteractorAndForwardsItsValues() throws {
        let (interactor, _, _, _) = try rawSeedFixture()
        let view = RawSeedExportView(), presenter = AccountExportRawSeedPresenter()
        presenter.view = view; presenter.interactor = interactor; interactor.presenter = presenter
        presenter.exportRawSeed()
        XCTAssertEqual(view.values.map(\.0), ["0x" + String(repeating: "07", count: 32)])
        XCTAssertEqual(view.values.map(\.1), [""])
    }
    /// With a seed the screen offers Show and nothing to copy; without one, only Export JSON.
    @MainActor
    func testRawSeedScreenOffersNoCopyAndExportJSONOnlyWithoutASeed() throws {
        let originalChangeCount = UIPasteboard.general.changeCount
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let controller = AccountExportRawSeedViewController()
        controller.pathPasteboard = pasteboard
        let presenter = RawSeedScreenPresenter(); controller.presenter = presenter
        controller.loadViewIfNeeded()
        func buttons() -> [SoramitsuButton] { soramitsuButtons(in: controller.view).filter { !$0.isHidden } }
        func titles() -> [String] { buttons().map { $0.sora.title ?? "" } }
        controller.set(rawSeed: "0xPUBLIC_SYNTHETIC_SEED", derivationPath: "//public")
        let reveal = try XCTUnwrap(soramitsuDescendants(controller.view).first {
            $0.accessibilityIdentifier == "wallet-raw-seed-reveal" } as? UIButton)
        reveal.sendActions(for: .touchUpInside)
        XCTAssertFalse(titles().contains(R.string.localizable.copyToClipboard(preferredLanguages: .currentLocale)))
        XCTAssertFalse(titles().contains("Export JSON"))
        // Every other control on the revealed screen (the derivation path's Copy among them).
        let controls = soramitsuDescendants(controller.view).compactMap { $0 as? UIControl }
            .filter { !$0.isHidden && $0 !== reveal }
        XCTAssertFalse(controls.isEmpty)
        for control in controls {
            control.sendActions(for: .touchUpInside)
            control.sendActions(for: .primaryActionTriggered)
            XCTAssertNotEqual(pasteboard.string, "0xPUBLIC_SYNTHETIC_SEED")
        }
        XCTAssertEqual(pasteboard.string, "//public", "only the path was copied")
        XCTAssertEqual(UIPasteboard.general.changeCount, originalChangeCount)
        controller.set(rawSeed: "", derivationPath: "")
        let export = try XCTUnwrap(buttons().first { $0.sora.title == "Export JSON" })
        export.sendActions(for: .touchUpInside)
        XCTAssertEqual(presenter.exports, 1)
    }
    @MainActor
    func testRawSeedPresenterRequestsJsonOnlyWhenTheUserChoosesIt() {
        let presenter = AccountExportRawSeedPresenter(); var calls = 0
        presenter.exportJSON()
        presenter.exportJSONAction = { calls += 1 }
        XCTAssertEqual(calls, 0); presenter.exportJSON(); XCTAssertEqual(calls, 1)
    }
}
private final class RawSeedExportOutput: AccountExportRawSeedInteractorOutputProtocol {
    var values = [(String, String)]()
    func set(rawSeed: String, derivationPath: String) { values.append((rawSeed, derivationPath)) }
}
@MainActor private final class RawSeedExportView: UIViewController, @MainActor AccountExportRawSeedViewProtocol {
    var values = [(String, String)]()
    func set(rawSeed: String, derivationPath: String) { values.append((rawSeed, derivationPath)) }
}

private final class RawSeedScreenPresenter: AccountExportRawSeedPresenterProtocol {
    var exports = 0
    func exportRawSeed() {}
    func exportJSON() { exports += 1 }
}

private func soramitsuDescendants(_ view: UIView) -> [UIView] {
    view.subviews + view.subviews.flatMap(soramitsuDescendants)
}

private func soramitsuButtons(in view: UIView) -> [SoramitsuButton] {
    soramitsuDescendants(view).compactMap { $0 as? SoramitsuButton }
}
