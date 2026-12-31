// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation
import IrohaCrypto
import NexusTransferCodec
import SoraKeystore
import SSFCrypto
import SSFUtils
import XCTest
@testable import SoraPassport

final class NexusSigningKeyTests: XCTestCase {
    private let mnemonic12 = Array(repeating: "abandon", count: 11).joined(separator: " ") + " about"

    private func makeIsolatedRecoveryGate(
        settings: SettingsManagerProtocol = InMemorySettingsManager()
    ) -> WalletRecoveryCapabilityGate {
        WalletRecoveryCapabilityGate(
            settings: settings,
            unresolvedMigrationJournal: { false },
            unresolvedWalletCommitJournal: { false }
        )
    }

    private func retainedEntropySeed(_ entropy: Data) throws -> Data {
        let mnemonic = try IRMnemonicCreator(language: .english).mnemonic(fromEntropy: entropy)
        return try SeedFactory().deriveSeed(from: mnemonic.toString(), password: "").seed.miniSeed
    }

    private func retainedEntropyAccount(entropy: Data) throws -> AccountItem {
        let pair = try SR25519KeypairFactory().createKeypairFromSeed(retainedEntropySeed(entropy), chaincodeList: [])
        let publicKey = pair.publicKey().rawData()
        return AccountItem(address: try SS58AddressFactory().address(fromAccountId: publicKey,
            type: Chain.sora.addressType()), cryptoType: .sr25519, networkType: Chain.sora.addressType(),
            username: "Retained global mnemonic", publicKeyData: publicKey,
            settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 17, isSelected: true)
    }

    private func retainedEntropyKeyBytes(_ keys: InMemoryKeychain) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: keys.allKeyIdentifiers().map { ($0, try keys.fetchKey(for: $0)) })
    }

    func testNexusCrossPlatformKeyVectors() throws {
        // SHA-256 of the raw public key and the exact UTF-8 I105 literal, shared with Android.
        let vectors: [(NexusDerivationProfile, NexusKeyAlgorithm, String, String)] = [
            (.minamoto, .secp256k1, "36bc5f595f92ede330123d90ebb6939f07b0944f9a25f6b085eef528a4adf32e", "0bd7465398cd59836dcab899874bbc346ad9166cb92804e9d75863d620556dd4"),
            (.taira, .secp256k1, "4478ef74293dce64005d6a0c5239271be3b9b693e7eed25a82d31be42c86811a", "34f0b3d949472766a0972d50929a5c02af10805fad4fcb948e131fe69e2cccd5"),
            (.minamoto, .mlDSA65, "358b5609d507c52aab6fefb2544be4b2194d6468c7581f7710a382a02bc0804a", "62bb946e5d21c4de600188b34cb8434fff6ee58c00c51f662b1b78c3201f9337"),
            (.taira, .mlDSA65, "1dcb9d980324d83ae058d80292e1c90cd111011888abe24f479026255ebf2130", "63e8d62a2984564661f580d8b0f762f87e338aeea60cad4491e8f7841f4fae7a"),
            (.minamoto, .mlDSA87, "14977ca5f5c8ba92f2278bfe63cb02c7f10094f568b97fbfec393c22dde41142", "44eefc2c17be3c0ad8b23ba6ed3576d76d3ac712f89ee5167f749ffed2c4cb56"),
            (.taira, .mlDSA87, "30b0cf90fc4c5997f0cad4644f84eb70561b6af9316beb9a026296874a1671ec", "8fa509cdab13b6350f17cbb87eb06e9337405e4333d5e6c39fa55a2fe3e19848")
        ]
        for (profile, algorithm, keyHash, addressHash) in vectors {
            if !algorithm.isSupported {
                XCTAssertThrowsError(try NexusKeyDerivation.derive(mnemonic: mnemonic12, profile: profile, algorithm: algorithm))
                continue
            }
            var child = try NexusKeyDerivation.derive(mnemonic: mnemonic12, profile: profile, algorithm: algorithm)
            defer { child.wipe() }
            XCTAssertEqual(Data(SHA256.hash(data: child.publicKey)).soraHex.lowercased(), keyHash)
            XCTAssertEqual(Data(SHA256.hash(data: Data(child.address.utf8))).soraHex.lowercased(), addressHash)
            let parsed = try IrohaAddressCodec.parse(child.address, expectedDiscriminant: profile.i105Discriminant)
            XCTAssertEqual(parsed.algorithm, algorithm)
            // Taira's address commits to the key; the others still hold it.
            XCTAssertEqual(parsed.publicKeyHex, profile == .taira ? nil : child.publicKey.soraHex.lowercased())
            XCTAssertEqual(parsed.accountID, profile == .taira ? try NexusAccountID(publicKey: child.publicKey) : nil)
            XCTAssertThrowsError(try IrohaAddressCodec.parse(child.address, expectedDiscriminant: 0))
            XCTAssertThrowsError(try IrohaAddressCodec.parse(child.address + "1"))
            let message = Data("Nexus".utf8)
            let signature = try algorithm.sign(message, seed: child.privateKey, publicKey: child.publicKey)
            XCTAssertTrue(algorithm.verifies(signature, for: message, publicKey: child.publicKey))
            XCTAssertFalse(algorithm.verifies(signature, for: Data(), publicKey: child.publicKey))
            if profile == .taira {
                let taira = try XCTUnwrap(NexusNetworkConfiguration.taira)
                XCTAssertNoThrow(try taira.validate(address: child.address))
                if algorithm == .secp256k1 {
                    XCTAssertEqual(signature.soraHex.lowercased(), "c99217065ca7921f81f96dd29d3b74c0ae01cf56db60f282c75e823a66e34e241437af1f66d6d3f49bdef340f486088973f443985b3b588dc4e9e4fde19bb380")
                }
            }
        }
    }

    func testNexusKeySwitchReprovesPersistsAndRestoresOnlySelectedChild() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let entropy = Data(repeating: 0, count: 16)
        let account = try retainedEntropyAccount(entropy: entropy)
        let keys = InMemoryKeychain()
        try keys.saveEntropy(entropy, address: account.address)
        let originals = try retainedEntropyKeyBytes(keys)
        let settings = InMemorySettingsManager()
        let gate = makeIsolatedRecoveryGate(settings: settings)
        let lifecycle = WalletLifecycleCoordinator(recoveryGate: gate)
        let store = try WalletNetworkStore(baseURL: directory, recoveryGate: gate)
        let migrator = WalletNetworkModelMigrator(keystore: keys, store: store, settings: settings,
            lifecycleCoordinator: lifecycle, recoveryGate: gate)
        try migrator.migrate(accounts: [account], selectedAddress: account.address)
        let original = try XCTUnwrap(store.load())
        let taira = try XCTUnwrap(original.accounts.first { $0.networkId == .taira })
        let production = try XCTUnwrap(original.accounts.first { $0.networkId == .minamoto })
        let change = NexusKeyChange(store: store, keystore: keys, journal: { [] }, lifecycle: lifecycle,
                                    admission: TairaKeyAdmission(load: { .baseline }))
        let pending = NexusPendingTransaction(id: UUID(), idempotencyKey: UUID(), walletId: account.address,
            networkId: .taira, chainId: NexusNetworkConfiguration.taira?.chainId,
            sender: taira.address, receiver: taira.address, assetDefinitionID: TairaClient.xorDefinition,
            amount: try PIQuantity("1"), fee: try PIQuantity("0"), createdAt: Date(), updatedAt: Date(),
            hash: nil, state: .signing, terminalBlockHeight: nil, errorClass: nil, historyReconciledAt: nil)
        let blocked = NexusKeyChange(store: store, keystore: keys, journal: { [pending] }, lifecycle: lifecycle)
        let target = try await change.preview(.secp256k1, for: taira)
        do { _ = try await change.apply(.secp256k1, to: taira, matching: production); XCTFail("Wrong preview") }
        catch NexusKeyChangeError.unavailable {}
        do { _ = try await blocked.apply(.secp256k1, to: taira, matching: target); XCTFail("Pending send") }
        catch NexusKeyChangeError.pending {}
        var current = pending; current.signingNetworkId = TairaClient.networkLiteral
        let blockedByCurrent = NexusKeyChange(store: store, keystore: keys, journal: { [current] }, lifecycle: lifecycle,
                                              admission: TairaKeyAdmission(load: { .baseline }))
        do { _ = try await blockedByCurrent.apply(.secp256k1, to: taira, matching: target); XCTFail("Pending send") }
        catch NexusKeyChangeError.pending {}
        if NexusKeyAlgorithm.mlDSA65.isSupported {
            do { _ = try await change.preview(.mlDSA65, for: taira); XCTFail("Unsupported live algorithm") }
            catch TairaKeyAdmission.Failure.notAdmitted(.mlDSA65) {}
        }
        XCTAssertEqual(try store.load(), original)
        // A send from before a testnet reset can never settle, so it does not keep the key for good.
        var closed = pending; closed.signingNetworkId = WalletUXTests.earlierTairaGenesis
        let afterReset = NexusKeyChange(store: store, keystore: keys, journal: { [closed] }, lifecycle: lifecycle,
                                        admission: TairaKeyAdmission(load: { .baseline }))
        let switched = try await afterReset.apply(.secp256k1, to: taira, matching: target)
        XCTAssertNotEqual(switched.address, taira.address)
        let signer = try IrohaConnectWalletProvider(keystore: keys, store: store, selectedAccount: { account })
        let launch = IrohaConnectLaunch(originalURL: URL(string: "iroha://connect")!,
            sid: Data(repeating: 1, count: 32), sidText: "synthetic-session",
            network: try IrohaConnectNetworkLiteral(IrohaConnectLaunch.tairaNetworkId),
            appPublicKey: Data(repeating: 2, count: 32), nonce: Data(repeating: 3, count: 16),
            node: TairaDeploymentBinding.canonicalToriiBaseURL, networkId: .taira,
            token: "synthetic-token", relayToken: "synthetic-relay", receivedAt: Date())
        XCTAssertThrowsError(try signer.context(for: launch)) { error in
            XCTAssertEqual(error as? IrohaConnectError, .requiresEd25519)
        }
        let message = Data("transfer".utf8)
        func sign(_ identity: NetworkAccount) throws -> Data {
            try signer.sign(message, context: IrohaConnectWalletContext(walletId: identity.walletId,
                networkId: .taira, accountId: identity.address, publicKey: identity.publicKey))
        }
        XCTAssertThrowsError(try sign(taira))
        XCTAssertTrue(NexusKeyAlgorithm.secp256k1.verifies(try sign(switched), for: message, publicKey: switched.publicKey))
        try await verifyTairaTransfer(provider: signer, sender: switched, recipient: taira)
        do { _ = try await change.apply(.secp256k1, to: taira, matching: target); XCTFail("Stale identity") }
        catch NexusKeyChangeError.unavailable {}
        var active = production
        for choice in [NexusKeyAlgorithm.mlDSA65, .mlDSA87, .ed25519] where choice.isSupported && active.nexusAlgorithm != choice {
            let next = try await change.preview(choice, for: active)
            active = try await change.apply(choice, to: active, matching: next)
            try migrator.migrate(accounts: [account], selectedAddress: account.address)
            let restored = try XCTUnwrap(store.load())
            XCTAssertTrue(restored.accounts.contains(active))
            XCTAssertTrue(restored.accounts.contains(switched))
        }
        XCTAssertEqual(active, production)
        let restored = try await change.apply(.ed25519, to: switched, matching: taira)
        XCTAssertEqual(restored, taira)
        let network = try XCTUnwrap(NexusNetworkConfiguration.taira)
        for choice in [NexusKeyAlgorithm.mlDSA65, .mlDSA87] where choice.isSupported {
            var enabled = change
            enabled.admission = TairaKeyAdmission(load: {
                TairaSigningPolicy(nodeSigning: ["ed25519", choice.signingName], nodeCurves: [1, choice.curveID],
                                   chainSigning: ["ed25519", choice.signingName], chainCurves: nil)
            })
            let candidate = try await enabled.preview(choice, for: taira)
            do { _ = try await change.apply(choice, to: taira, matching: candidate); XCTFail("Policy changed") }
            catch TairaKeyAdmission.Failure.notAdmitted(let denied) { XCTAssertEqual(denied, choice) }
            XCTAssertEqual(try store.load()?.accounts, original.accounts)
            let selected = try await enabled.apply(choice, to: taira, matching: candidate)
            XCTAssertEqual(selected.nexusAlgorithm, choice)
            try migrator.migrate(accounts: [account], selectedAddress: account.address)
            XCTAssertTrue(try XCTUnwrap(store.load()).accounts.contains(selected))
            try await verifyTairaTransfer(provider: signer, sender: selected, recipient: taira, admission: enabled.admission)
            let revoked = TairaTransactionSigner(client: TairaClient(transport: { _, _ in
                XCTFail("Unexpected request after policy revocation")
                throw NexusToriiError.invalidResponse
            }), admission: change.admission)
            for (from, to) in [(selected, taira), (taira, selected)] {
                let request = NexusTransferRequest(walletId: from.walletId, networkId: .taira, sender: from.address,
                    senderPublicKey: from.publicKey, receiver: to.address, amount: try PIQuantity("1"))
                do {
                    _ = try await revoked.quoteTransfer(request, assetDefinitionID: TairaClient.xorDefinition,
                                                        configuration: network)
                    XCTFail("Policy revoked")
                } catch TairaKeyAdmission.Failure.notAdmitted(let denied) { XCTAssertEqual(denied, choice) }
            }
            _ = try await change.apply(.ed25519, to: selected, matching: taira)
            try await verifyTairaTransfer(provider: signer, sender: taira, recipient: selected, admission: enabled.admission)
        }
        XCTAssertEqual(try signer.context(for: launch).accountId, taira.address)
        XCTAssertEqual(try store.load()?.accounts, original.accounts)
        XCTAssertEqual(try retainedEntropyKeyBytes(keys), originals)
    }

    func testTairaAddressesOfLongKeysRoundTripThroughHistoryAndPendingFaucet() async throws {
        let network = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let hash = String(repeating: "a", count: 64)
        let asset = TairaClient.xorDefinition
        let first = try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "42", count: 2592),
                                                 chainDiscriminant: network.i105Discriminant)
        let second = try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "12", count: 1952),
                                                  chainDiscriminant: network.i105Discriminant)
        let request = try NexusTairaMCPToolContract.accountHistoryRequest(
            id: "history", account: first, assetDefinitionID: asset, cursor: "more")
        let args = try XCTUnwrap(request.params.objectValue?["arguments"]?.objectValue)
        XCTAssertEqual(args["path"], .object(["account_id": .string(first)]))
        // The address is short whatever the key, so a page is never cut down for it.
        XCTAssertLessThan(first.utf8.count, 256)
        XCTAssertEqual(args["limit"], .number("100"))
        XCTAssertEqual(args["cursor"], .string("more"))
        let row: NexusJSONValue = .object([
            "id": .string("\(hash):\(first):0"), "source": .string("transaction"),
            "type": .string("TRANSFER"), "timestamp_ms": .number("1775260800000"),
            "status": .string("SUCCESS"), "result_ok": .bool(true), "direction": .string("outgoing"),
            "account_id": .string(first), "counterparty_account_id": .string(second),
            "asset_id": .string("\(asset)#\(first)"), "asset_definition_id": .string(asset),
            "amount": .string("1.5"), "tx_hash": .string(hash),
            "block_height": .number("42"), "block_index": .number("0"), "movement_index": .number("0")
        ])
        let page = try NexusTransferHistoryParser.cursorPage(
            result: .object(["body": .object(["items": .array([row]), "next_cursor": .null])]),
            configuration: network, account: first, assetDefinitionID: asset)
        XCTAssertEqual(page.items.first?.sender, first)
        XCTAssertEqual(page.items.first?.receiver, second)
        let pending = TairaFaucetService.PendingClaim(network: TairaClient.networkLiteral, account: first,
            transactionHash: hash, amount: TairaFaucetClient.amount)
        let name = SHA256.hash(data: Data((TairaClient.networkLiteral + "\n" + first).utf8))
            .map { String(format: "%02x", $0) }.joined() + ".json"
        try JSONEncoder().encode(pending).write(to: directory.appendingPathComponent(name))
        let found = try await TairaFaucetService(directory: directory).hasPending(account: first)
        XCTAssertTrue(found)
    }

    /// An I105 address whose Ed25519 key is all zero bytes decodes (history
    /// still reads it), but no transfer can reach it: the send sheet must
    /// refuse it up front instead of failing late with a generic error.
    func testAddressValidationRefusesAnAllZeroEd25519Key() throws {
        let taira = try XCTUnwrap(NexusNetworkConfiguration.taira)
        // Where the address only commits to a key, such a key gets no address at all.
        XCTAssertThrowsError(try IrohaAddressCodec.encode(publicKey: Data(count: 32),
                                                          chainDiscriminant: taira.i105Discriminant))
        for network in [taira, NexusNetworkConfiguration.minamoto] {
            if network.networkId != .taira {
                let zero = try IrohaAddressCodec.encode(publicKey: Data(count: 32),
                                                        chainDiscriminant: network.i105Discriminant)
                XCTAssertEqual(try IrohaAddressCodec.parse(zero, expectedDiscriminant: network.i105Discriminant).algorithm,
                               .ed25519)
                XCTAssertThrowsError(try network.validate(address: zero), network.displayName)
            }
            let real = try IrohaAddressCodec.encode(publicKey: Data(repeating: 0x42, count: 32),
                                                    chainDiscriminant: network.i105Discriminant)
            XCTAssertNoThrow(try network.validate(address: real), network.displayName)
            let longKey = try IrohaAddressCodec.encode(publicKeyHex: String(repeating: "12", count: 1952),
                                                       chainDiscriminant: network.i105Discriminant)
            XCTAssertNoThrow(try network.validate(address: longKey), network.displayName)
        }
    }

    func testSigningPolicyRequiresConsistentNodeAndChainEvidence() throws {
        let node: NexusJSONValue = .object(["crypto": .object([
            "sm": .object(["allowed_signing": .array([.string("ml-dsa"), .string("ml-dsa-87")])]),
            "curves": .object(["allowed_curve_ids": .array([.number("2"), .number("16")])])
        ])])
        let legacy = "crypto_manifest_meta"
        let current = "crypto_admission_policy_v1"
        func entry(_ id: String, _ payload: [String: NexusJSONValue]) -> NexusJSONValue {
            .object(["id": .string(id), "payload": .object(payload)])
        }
        func parse(_ custom: [String: NexusJSONValue]) throws -> TairaSigningPolicy {
            try TairaKeyAdmission.parse(node: node, parameters: .object(["custom": .object(custom)]))
        }
        let old = entry(legacy, ["allowed_signing": .array([.string("ml-dsa"), .string("ml-dsa-87")]),
                                 "allowed_curve_ids": .array([.number("2")])])
        let new = entry(current, ["allowed_algorithms": .array([.string("ml-dsa-87")])])
        XCTAssertTrue(try parse([legacy: old]).allows(.mlDSA65))
        XCTAssertFalse(try parse([legacy: old]).allows(.mlDSA87))
        XCTAssertTrue(try parse([current: new]).allows(.mlDSA87))
        XCTAssertFalse(try parse([current: new]).allows(.mlDSA65))
        XCTAssertThrowsError(try parse([:]))
        XCTAssertEqual(try parse([legacy: old, current: new]), try parse([current: new]))
        let retained = entry(legacy, ["allowed_signing": .array([.string("ed25519"), .string("secp256k1"), .string("bls_normal")]),
                                      "allowed_curve_ids": .array([.number("1"), .number("3"), .number("4")])])
        let upgrade = entry(current, ["allowed_algorithms": .array([
            .string("ed25519"), .string("secp256k1"), .string("bls_normal"), .string("ml-dsa")
        ])])
        let effective = try parse([legacy: retained, current: upgrade])
        XCTAssertTrue(effective.allows(.mlDSA65))
        XCTAssertFalse(effective.allows(.mlDSA87))
        XCTAssertThrowsError(try parse([legacy: old, current: .null]))
        XCTAssertThrowsError(try parse([legacy: old, current: entry(current, [
            "allowed_algorithms": .array([.string("ml-dsa"), .string("ed25519")])
        ])]))
        XCTAssertThrowsError(try parse([legacy: old, current: entry(current, [
            "allowed_algorithms": .array([.string("unknown"), .string("ml-dsa")])
        ])]))
        XCTAssertThrowsError(try parse([current: old]))
        XCTAssertThrowsError(try parse([current: entry(current, [
            "allowed_algorithms": .array([.string("ml-dsa")]), "allowed_curve_ids": .array([.number("16")])
        ])]))
        XCTAssertThrowsError(try parse([current: entry(current, ["allowed_algorithms":
            .array([.string("ml-dsa"), .string("ml-dsa")])])]))
        XCTAssertThrowsError(try parse([legacy: entry(legacy, [
            "allowed_signing": .array([.string("ml-dsa")]), "allowed_curve_ids": .array([.string("2")])
        ])]))
    }

    func testLiveTairaSigningPolicy() async throws {
        guard ProcessInfo.processInfo.environment["SORA_LIVE_TAIRA_READS"] == "1" else {
            throw XCTSkip("Opt in with TEST_RUNNER_SORA_LIVE_TAIRA_READS=1 for the public Taira read")
        }
        let policy = try await NexusToriiClient().signingPolicy()
        XCTAssertTrue(policy.allows(.ed25519))
        XCTAssertTrue(policy.allows(.secp256k1))
        XCTAssertTrue(policy.allows(.mlDSA65), "Taira must admit ml-dsa and advertise curve 2")
        XCTAssertTrue(policy.allows(.mlDSA87), "Taira must admit ml-dsa-87 and advertise curve 16")
        print("Taira signing algorithms", NexusKeyAlgorithm.allCases.filter(policy.allows).map { $0.name })
    }

    func testLiveTairaMLDSAAccountReads() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SORA_LIVE_TAIRA_READS"] == "1",
                          "Opt in to public Taira reads with TEST_RUNNER_SORA_LIVE_TAIRA_READS=1")
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let client = NexusToriiClient()
        let xor = NexusAssetDefinitionIdentity.tairaXorDefinitionID
        for algorithm in [NexusKeyAlgorithm.mlDSA65, .mlDSA87] {
            try XCTSkipUnless(algorithm.isSupported, "ML-DSA requires iOS 26 or later")
            // Only the I105 address from the public test vector goes to Torii.
            var key = try NexusKeyDerivation.derive(mnemonic: mnemonic12, profile: .taira, algorithm: algorithm)
            let address = key.address
            key.wipe()
            let assets = try await client.accountAssets(account: address, configuration: configuration, asset: xor)
            _ = try NexusBalanceValidator.xorBalance(
                in: assets, account: address, configuration: configuration, assetDefinitionID: xor
            )
            let page = try await client.transferHistoryPage(
                account: address, configuration: configuration, assetDefinitionID: xor, cursor: nil
            )
            XCTAssertLessThanOrEqual(page.items.count, 25, algorithm.name)
        }
    }

    private actor PolicySwitch {
        var active = true
        func setActive(_ active: Bool) { self.active = active }
    }

    private func verifyTairaTransfer(
        provider: IrohaConnectWalletProvider, sender: NetworkAccount, recipient: NetworkAccount,
        admission: TairaKeyAdmission = TairaKeyAdmission(load: { .baseline })
    ) async throws {
        let network = try XCTUnwrap(NexusNetworkConfiguration.taira)
        XCTAssertEqual(try TairaFaucetService.validatedPublicKey(account: sender, configuration: network), sender.publicKey)
        let header = try IrohaAddressCodec.parse(sender.address).canonicalHex
        let algorithm = try XCTUnwrap(sender.nexusAlgorithm)
        let client = TairaClient(transport: { request, _ in
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Iroha-Account"), header)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Iroha-Public-Key"), sender.publicKey.base64EncodedString())
            let timestamp = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Iroha-Timestamp-Ms").flatMap(UInt64.init))
            let nonce = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Iroha-Nonce"))
            let body = try XCTUnwrap(request.httpBody)
            let encoded = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Iroha-Signature"))
            let signature = try XCTUnwrap(Data(base64Encoded: encoded))
            let message = TairaClient.authMessage(body: body, timestamp: timestamp, nonce: nonce)
            XCTAssertTrue(algorithm.verifies(signature, for: message, publicKey: sender.publicKey))
            let response: [String: Any] = [
                "intent": ["payer": "authority", "value": ["charge_limits": [], "gas_limit": NSNull()]],
                "observation": ["ledger_time_ms": 1, "next_block_height": 73, "route_dataspace_id": 0],
                "components": [], "capacities": [],
                "decision": ["status": "accepted", "value": [
                    "debit_source": ["kind": "account", "value": sender.address], "program_revision": NSNull()
                ]]
            ]
            return try JSONSerialization.data(withJSONObject: response)
        })
        let policy = PolicySwitch()
        let observed = TairaKeyAdmission(load: {
            guard await policy.active else { return .baseline }
            return try await admission.load()
        })
        let signer = TairaTransactionSigner(client: client, admission: observed,
                                            signMessage: { try provider.sign($0, context: $1) })
        let request = NexusTransferRequest(walletId: sender.walletId, networkId: .taira,
            sender: sender.address, senderPublicKey: sender.publicKey, receiver: recipient.address, amount: try PIQuantity("1"))
        let asset = TairaClient.xorDefinition
        if algorithm.isPostQuantum {
            let previous = try await signer.quoteTransfer(request, assetDefinitionID: asset, configuration: network)
            await policy.setActive(false)
            do {
                _ = try await signer.signTransfer(request, assetDefinitionID: asset, quote: previous, configuration: network)
                XCTFail("A revoked policy must block a reviewed transfer")
            } catch TairaKeyAdmission.Failure.notAdmitted(let denied) { XCTAssertEqual(denied, algorithm) }
            await policy.setActive(true)
            do {
                _ = try await signer.signTransfer(request, assetDefinitionID: asset, quote: previous, configuration: network)
                XCTFail("Re-enabling a key must require a new review")
            } catch NexusToriiError.quoteChanged {}
        }
        let quote = try await signer.quoteTransfer(request, assetDefinitionID: asset, configuration: network)
        let signed = try await signer.signTransfer(request, assetDefinitionID: asset, quote: quote, configuration: network)
        XCTAssertFalse(signed.payload.isEmpty)
        XCTAssertEqual(signed.pipelineHash.count, 64)
    }
}
