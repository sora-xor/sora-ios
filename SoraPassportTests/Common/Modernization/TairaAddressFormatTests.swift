import CryptoKit
import Foundation
import NexusTransferCodec
import SoraKeystore
import XCTest
@testable import SoraPassport

extension IrohaAddressCodec {
    /// Tests name keys by their bytes. The bytes alone do not tell the algorithm.
    static func encode(publicKey: Data, algorithm: NexusKeyAlgorithm = .ed25519, chainDiscriminant: Int) throws -> String {
        try encode(XCTUnwrap(NexusPublicKey(publicKey, algorithm)), chainDiscriminant: chainDiscriminant)
    }

    static func encode(publicKeyHex: String, algorithm: NexusKeyAlgorithm = .ed25519, chainDiscriminant: Int) throws -> String {
        try encode(publicKey: Data(hex: publicKeyHex), algorithm: algorithm, chainDiscriminant: chainDiscriminant)
    }
}

/// Taira addresses commit to a key since 2026-12-11. Everything saved before that holds the
/// address that contains the key, which the network now refuses.
final class TairaAddressFormatTests: XCTestCase {
    // One key in both forms, and Minamoto's, from Iroha's own vectors (V1 and N7).
    private let key = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
    private let current = "testQｺK1ｽevヰhﾄヰKｱCﾀpFﾊsｾW3mヱSPJﾚqｦﾖｾB2ﾉｿWeﾔﾊhpﾒfQqﾓｷScｺｽｶdﾜﾖｽﾇﾂYQFBX1"
    private var retired: String { try! retiredAddress(Data(hex: key)) }

    /// The address layout before 2026-12-11, written here independently of the app's codec.
    private func retiredAddress(_ key: Data) throws -> String {
        let head: [UInt8] = key.count == 32 ? [2, 0, 1, 32]
            : [2, 2, key.count == 1952 ? 2 : 16, UInt8(key.count >> 8), UInt8(key.count & 255)]
        return try IrohaAddressCodec.encodeCanonicalHex((Data(head) + key).soraHex, chainDiscriminant: 369)
    }

    func testAnAddressBelongsToItsNetworksOwnFormat() throws {
        let taira = try IrohaAddressCodec.parse(current, expectedDiscriminant: 369)
        XCTAssertEqual(try IrohaAddressCodec.encode(publicKeyHex: key, chainDiscriminant: 369), current)
        XCTAssertEqual(taira.accountID, NexusAccountID(try XCTUnwrap(NexusPublicKey(Data(hex: key), .ed25519))))
        XCTAssertEqual(taira.algorithm, .ed25519)
        XCTAssertNil(taira.publicKeyHex)
        // Minamoto still takes the key itself, and refuses the new form.
        let minamoto = try IrohaAddressCodec.encode(publicKeyHex: key, chainDiscriminant: 753)
        XCTAssertEqual(try IrohaAddressCodec.parse(minamoto).publicKeyHex, key)
        XCTAssertNil(try IrohaAddressCodec.parse(minamoto).accountID)
        for (address, network) in [
            (retired, 369),
            (try IrohaAddressCodec.encodeCanonicalHex(taira.canonicalHex, chainDiscriminant: 753), 753),
        ] {
            XCTAssertThrowsError(try IrohaAddressCodec.parse(address, expectedDiscriminant: network)) {
                XCTAssertEqual(($0 as? IrohaAddressError)?.code, .invalidNormVersion)
            }
        }
    }

    func testEveryKeyTypeHasAShortAddress() throws {
        let phrase = Array(repeating: "abandon", count: 11).joined(separator: " ") + " about"
        for algorithm in NexusKeyAlgorithm.allCases {
            var child = try NexusKeyDerivation.derive(mnemonic: phrase, profile: .taira, algorithm: algorithm)
            defer { child.wipe() }
            XCTAssertTrue(child.address.hasPrefix("test"), algorithm.name)
            XCTAssertEqual(child.address.count, 69, algorithm.name)
            XCTAssertEqual(try IrohaAddressCodec.parse(child.address).algorithm, algorithm)
        }
    }

    func testARetiredAddressIsReplacedByTheAddressOfTheSameKeyOnly() throws {
        XCTAssertTrue(retired.hasPrefix("testu"))
        XCTAssertEqual(IrohaAddressCodec.replacement(forRetired: retired), current)
        XCTAssertEqual(IrohaAddressCodec.current(retired), current)
        for algorithm in [NexusKeyAlgorithm.mlDSA65, .mlDSA87] {
            let long = Data(repeating: 0x42, count: algorithm.publicKeySize)
            XCTAssertEqual(IrohaAddressCodec.replacement(forRetired: try retiredAddress(long)),
                           try IrohaAddressCodec.encode(publicKey: long, algorithm: algorithm, chainDiscriminant: 369))
        }
        // Everything else stays exactly as it was typed, so the ordinary checks still judge it.
        var damaged = Array(retired); damaged.swapAt(10, 11)
        for text in [current, String(damaged), String(retired.dropLast()), retired + "1", " " + retired, "", "test", "abc",
                     try IrohaAddressCodec.encode(publicKeyHex: key, chainDiscriminant: 753),
                     try retiredAddress(Data(count: 32))] {
            XCTAssertNil(IrohaAddressCodec.replacement(forRetired: text), text)
            XCTAssertEqual(IrohaAddressCodec.current(text), text)
        }
    }

    func testAccountsNoWalletKeyOwnsAreReadButNeverPaid() throws {
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        // Multisig, protocol-owned, and a curve Iroha has not assigned.
        for prefix in ["0c00", "1400", "0406"] {
            let address = try IrohaAddressCodec.encodeCanonicalHex(prefix + String(repeating: "5a", count: 48), chainDiscriminant: 369)
            XCTAssertEqual(try IrohaAddressCodec.parse(address, expectedDiscriminant: 369).i105, address)
            XCTAssertNil(try IrohaAddressCodec.parse(address).algorithm)
            XCTAssertThrowsError(try configuration.validate(address: address))
        }
        XCTAssertNoThrow(try configuration.validate(address: current))
        XCTAssertThrowsError(try configuration.validate(address: retired))
    }

    // MARK: Saved accounts

    private func snapshot(_ address: String, key: Data) -> WalletNetworkSnapshot {
        WalletNetworkSnapshot(
            schemaVersion: 1, selectedWalletId: "public-fixture",
            wallets: [WalletIdentity(id: "public-fixture", displayName: "Public fixture",
                                     existingSoraAddress: "public-fixture", secretSource: .mnemonicEntropy)],
            accounts: [
                NetworkAccount(walletId: "public-fixture", networkId: .sora2, derivationVersion: 0,
                               publicKey: Data(repeating: 7, count: 32), address: "public-fixture"),
                NetworkAccount(walletId: "public-fixture", networkId: .minamoto, derivationVersion: 1, publicKey: key,
                               address: try! IrohaAddressCodec.encode(publicKey: key, chainDiscriminant: 753)),
                NetworkAccount(walletId: "public-fixture", networkId: .taira, derivationVersion: 1, publicKey: key, address: address),
            ], createdAt: Date(timeIntervalSince1970: 1))
    }

    /// Writes a snapshot as an earlier version left it, past this version's own checks.
    private func save(_ snapshot: WalletNetworkSnapshot, in base: URL) throws -> URL {
        let folder = base.appendingPathComponent("SORA/WalletNetworks", isDirectory: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(snapshot), name = "wallet-network-\(UUID().uuidString).json"
        let file = folder.appendingPathComponent(name), pointer = folder.appendingPathComponent("active.json")
        try data.write(to: file)
        try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1, "fileName": name, "sha256": Data(SHA256.hash(data: data)).soraHex.lowercased(),
        ], options: [.sortedKeys]).write(to: pointer)
        for url in [file, pointer] {
            try FileProtectionMetadata.setProtectionClass(.completeUntilFirstUserAuthentication, at: url, fileManager: .default)
        }
        return file
    }

    private func store() throws -> (WalletNetworkStore, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let gate = WalletRecoveryCapabilityGate(settings: InMemorySettingsManager(), unresolvedMigrationJournal: { false },
                                                unresolvedWalletCommitJournal: { false })
        return (try WalletNetworkStore(baseURL: directory, recoveryGate: gate), directory)
    }

    /// An update opens the same wallet: the saved file is read as it is, and only its Taira address is new.
    func testAWalletSavedWithTheOldAddressOpensWithTheNewOne() throws {
        let publicKey = try Data(hex: key), (store, directory) = try store()
        let expected = snapshot(current, key: publicKey)
        let file = try save(snapshot(retired, key: publicKey), in: directory)
        let before = try Data(contentsOf: file)
        XCTAssertTrue(String(decoding: before, as: UTF8.self).contains(retired))
        XCTAssertEqual(try store.load(), expected)
        XCTAssertEqual(try Data(contentsOf: file), before, "Reading changes nothing on disk")
        // The next ordinary save writes the new address.
        try store.stageAndActivate(expected)
        XCTAssertEqual(try store.load(), expected)
    }

    /// Only the retired address of the account's own key is replaced. Another address beside a
    /// key is damage, and still stops the wallet as before.
    func testASavedAddressOfAnotherKeyIsStillRefused() throws {
        let publicKey = try Data(hex: key)
        for wrong in [try retiredAddress(Data(repeating: 0x42, count: 32)),
                      try IrohaAddressCodec.encode(publicKey: Data(repeating: 0x42, count: 32), chainDiscriminant: 369)] {
            let (store, directory) = try store()
            _ = try save(snapshot(wrong, key: publicKey), in: directory)
            XCTAssertThrowsError(try store.load())
        }
    }

    func testOtherNetworksKeepTheirSavedAddress() throws {
        let publicKey = try Data(hex: key)
        for account in snapshot(current, key: publicKey).accounts {
            XCTAssertEqual(try JSONDecoder().decode(NetworkAccount.self, from: JSONEncoder().encode(account)), account)
        }
        let odd = NetworkAccount(walletId: "w", networkId: .minamoto, derivationVersion: 1, publicKey: publicKey, address: retired)
        XCTAssertEqual(try JSONDecoder().decode(NetworkAccount.self, from: JSONEncoder().encode(odd)), odd)
    }

    // MARK: Contacts, QR codes and history

    @MainActor
    func testATypedOrSuggestedOldAddressBecomesTheOneThatWorks() throws {
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.taira)
        let own = try IrohaAddressCodec.encode(publicKey: Data(repeating: 3, count: 32), chainDiscriminant: 369)
        let model = NexusRecipientSearchViewModel(ownAddress: own) { (try? configuration.validate(address: $0)) != nil }
        var chosen: [String] = []
        model.completion = { chosen.append($0) }
        model.search("  \(retired)\n")
        model.search(current)
        XCTAssertEqual(chosen, [current, current])
        // The old form of the wallet's own address is still its own address.
        model.search(try retiredAddress(Data(repeating: 3, count: 32)))
        XCTAssertEqual(chosen.count, 2)
        XCTAssertTrue(WalletSendSheet.isAddress(retired, on: .taira))
        XCTAssertFalse(WalletSendSheet.isAddress(retired, on: .minamoto))
    }

    private func row(genesis: String, receiver: String) throws -> NexusPendingTransaction {
        let time = Date(timeIntervalSince1970: 1_792_000_000)
        return NexusPendingTransaction(
            id: UUID(), idempotencyKey: UUID(), walletId: "test-wallet", networkId: .taira,
            chainId: TairaDeploymentBinding.canonicalChainId, signingNetworkId: genesis, sender: receiver, receiver: receiver,
            assetDefinitionID: TairaClient.xorDefinition, amount: try PIQuantity("0.001"), fee: try PIQuantity("0.01"),
            createdAt: time, updatedAt: time, hash: String(repeating: "ab", count: 32), state: .submitted,
            terminalBlockHeight: nil, errorClass: nil, historyReconciledAt: nil)
    }

    /// The journal keeps sends to old addresses as they were signed. New ones take only addresses that work.
    func testTheJournalReadsOldAddressesAndWritesNone() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = try NexusPendingTransactionStore(baseURL: directory)
        let journal = directory.appendingPathComponent("SORA/PendingTransactions/nexus-v1.json")
        let old = try row(genesis: "hash:4978D0BD15FC32B834672B27BBD8A03653B1DF060A1EEE7E9374D29AF3886D91#6774", receiver: retired)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try DurableFileWriter.write(encoder.encode([old]), to: journal, fileManager: .default,
                                    protection: .completeUntilFirstUserAuthentication)
        let read = try await store.all()
        XCTAssertEqual(read, [old])
        XCTAssertTrue(old.isClosedTestnetHistory)
        try await store.requireCurrentChainMutationAdmission()
        do {
            _ = try await store.put(try row(genesis: TairaClient.networkLiteral, receiver: retired))
            XCTFail("A send to an address that no longer works was accepted")
        } catch { XCTAssertEqual((error as? IrohaAddressError)?.code, .invalidNormVersion) }
        let new = try await store.put(try row(genesis: TairaClient.networkLiteral, receiver: current))
        let rows = try await store.all()
        XCTAssertEqual(rows, [old, new])
    }

    /// Opt-in and read only: the wallet's own reads of live Taira, by the current address of each
    /// algorithm and by the faucet's, which always holds XOR.
    ///
    ///     TEST_RUNNER_SORA_LIVE_TAIRA_READS=1 xcodebuild test ... \
    ///         -only-testing:SoraPassportTests/TairaAddressFormatTests/testLiveTairaServesCurrentAddresses
    func testLiveTairaServesCurrentAddresses() async throws {
        guard ProcessInfo.processInfo.environment["SORA_LIVE_TAIRA_READS"] == "1" else { throw XCTSkip("Opt-in live reads") }
        let configuration = try XCTUnwrap(NexusNetworkConfiguration.configuration(for: .taira))
        let client = NexusToriiReadClient()
        func balance(_ address: String) async throws -> PIQuantity {
            let assets = try await client.accountAssets(account: address, configuration: configuration,
                                                        asset: TairaClient.xorDefinition, limit: 100, offset: 0)
            return try NexusBalanceValidator.xorBalance(in: assets, account: address, configuration: configuration,
                                                        assetDefinitionID: TairaClient.xorDefinition)
        }
        var addresses = [current]
        // Only the addresses of the public test phrase go out.
        let phrase = Array(repeating: "abandon", count: 11).joined(separator: " ") + " about"
        for algorithm in NexusKeyAlgorithm.allCases where algorithm != .ed25519 {
            var child = try NexusKeyDerivation.derive(mnemonic: phrase, profile: .taira, algorithm: algorithm)
            addresses.append(child.address)
            child.wipe()
        }
        for address in addresses {
            print("live Taira balance", address, try await balance(address).rawValue)
            let page = try await client.transferHistoryPage(account: address, configuration: configuration,
                                                            assetDefinitionID: TairaClient.xorDefinition, cursor: nil)
            print("live Taira history rows", page.items.count)
        }
        let held = try await balance(TairaFaucetClient.authority)
        print("live Taira faucet balance", held.rawValue)
        XCTAssertGreaterThan(try XCTUnwrap(Decimal(string: held.rawValue)), 0)
    }
}
