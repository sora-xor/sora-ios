// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import SoraKeystore
import SSFCrypto
import XCTest
@testable import SoraPassport

#if DEBUG || WALLET_TESTING

/// The bridge's Ethereum key path under the wallet's wipe rules (`WalletSecretWipe`): what it reads from the
/// Keychain is zeroed in place by its one owner; the phrase, the BIP39 seed and every BIP32 step live in
/// buffers of their own (`HashiBridgeOwnedKeys`), and no wipe ever goes through an Objective-C object's
/// bytes. Derivation results and signatures are byte for byte those of the IrohaCrypto path the app used
/// before (`Reference` below, kept here only to prove it).
final class HashiBridgeKeyWipeTests: XCTestCase {
    /// A BIP-39 test vector with non-zero entropy (0x7f…), so every wipe of it erases something.
    private static let phrase = "legal winner thank year wave sausage worth useful legal winner thank yellow"

    private final class Recorder {
        private let lock = NSLock()
        private var recorded: [WalletSecretWipe.Event] = []
        var events: [WalletSecretWipe.Event] {
            get { lock.lock(); defer { lock.unlock() }; return recorded }
            set { lock.lock(); recorded = newValue; lock.unlock() }
        }
        func append(_ event: WalletSecretWipe.Event) { lock.lock(); recorded.append(event); lock.unlock() }
    }

    /// Stores and returns copies, as the real Keychain does.
    private final class CopyingKeychain: KeystoreProtocol {
        private var items: [String: [UInt8]] = [:]
        func addKey(_ key: Data, with identifier: String) throws { items[identifier] = Array(key) }
        func updateKey(_ key: Data, with identifier: String) throws { items[identifier] = Array(key) }
        func fetchKey(for identifier: String) throws -> Data {
            guard let bytes = items[identifier] else { throw KeystoreError.noKeyFound }
            return Data(bytes)
        }
        func checkKey(for identifier: String) throws -> Bool { items[identifier] != nil }
        func allKeyIdentifiers() throws -> [String] { items.keys.sorted() }
        func deleteKey(for identifier: String) throws {
            guard items.removeValue(forKey: identifier) != nil else { throw KeystoreError.noKeyFound }
        }
    }

    /// Wipes of the derivation's own buffers, by label.
    private final class OwnedRecorder {
        private let lock = NSLock()
        private var recorded: [(label: String, count: Int, erased: Bool)] = []
        var events: [(label: String, count: Int, erased: Bool)] {
            get { lock.lock(); defer { lock.unlock() }; return recorded }
            set { lock.lock(); recorded = newValue; lock.unlock() }
        }
        func append(_ event: (label: String, count: Int, erased: Bool)) { lock.lock(); recorded.append(event); lock.unlock() }
    }

    private let recorder = Recorder()
    private let ownedWipes = OwnedRecorder()

    override func setUp() {
        super.setUp()
        recorder.events = []
        ownedWipes.events = []
        WalletSecretWipe.observer = { [recorder] in recorder.append($0) }
        HashiBridgeSecretBytes.observer = { [ownedWipes] label, count, erased in
            ownedWipes.append((label: label, count: count, erased: erased))
        }
    }

    override func tearDown() {
        WalletSecretWipe.observer = nil
        HashiBridgeSecretBytes.observer = nil
        super.tearDown()
    }

    /// The derivation and signing the app used before: IrohaCrypto's BIP39 seed, the vendored BIP32 factory and
    /// IrohaCrypto's secp256k1 signer.
    private enum Reference {
        static func key(entropy: Data) throws -> (seed: Data, privateKey: Data, compressed: Data) {
            let phrase = try IRMnemonicCreator(language: .english).mnemonic(fromEntropy: entropy).toString()
            let seed = try IRBIP39SeedCreator().deriveSeed(from: phrase, passphrase: "")
            let keypair = try BIP32KeypairFactory().createKeypairFromSeed(seed, chaincodeList: EthereumKeyDerivation.chaincodes)
            return (seed, keypair.privateKey().rawData(), keypair.publicKey().rawData())
        }

        static func signature(_ transaction: EthereumEIP1559Transaction, privateKey: Data) throws -> Data {
            try SECSigner(privateKey: try SECPrivateKey(rawData: privateKey)).sign(try transaction.signingHash()).rawData()
        }
    }

    /// Entropy that is not all one byte, the same on every run.
    private static func entropy(_ length: Int, seed: UInt8) -> Data {
        var state = UInt32(seed) &* 2_654_435_761 &+ UInt32(length)
        return Data((0 ..< length).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        })
    }

    private static let transaction = EthereumEIP1559Transaction(
        chainId: 1, nonce: 7, maxPriorityFeePerGas: 1_000_000_000, maxFeePerGas: 21_000_000_000, gasLimit: 120_000,
        to: HashiBridgeContract.bridge, value: 0, data: Data([0x09, 0x5E, 0xA7, 0xB3]))

    /// What the phrase gives, derived directly: the address and the signature every path must produce.
    private static func expected() throws -> (address: EthereumAddress, signed: EthereumSignedTransaction) {
        var key = try EthereumKeyDerivation.derive(mnemonic: phrase)
        defer { key.wipe() }
        return (key.address, try EthereumTransactionSigner.sign(transaction, privateKey: key.privateKey, expectedSigner: key.address))
    }

    /// A wallet made from the phrase and saved the app's way, with its bridge keys over the same keystore.
    private func wallet() throws -> (keys: HashiBridgeEthereumKeys, account: AccountItem, keystore: KeystoreProtocol) {
        let keystore = CopyingKeychain()
        let gate = WalletRecoveryCapabilityGate(settings: InMemorySettingsManager(), unresolvedMigrationJournal: { false },
                                                unresolvedWalletCommitJournal: { false }, credentialRepairPending: { false })
        let mnemonic = try IRMnemonicCreator(language: .english).mnemonic(fromList: Self.phrase)
        let factory = AccountOperationFactory(keystore: keystore, recoveryGate: gate)
        let operation = factory.prepareAccountOperation(
            request: AccountCreationRequest(username: "Bridge wipe", type: .sora, derivationPath: "", cryptoType: .sr25519),
            mnemonic: mnemonic)
        operation.start()
        let prepared = try XCTUnwrap(operation.result).get()
        try factory.persistPreparedAccount(prepared)
        let account = prepared.account.replacingSelection(true)
        let keys = HashiBridgeEthereumKeys(
            keystore: keystore, settings: InMemorySettingsManager(), lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: gate),
            recoveryGate: gate, selectedAccount: { account }, isWatchOnly: { _ in false })
        return (keys, account, keystore)
    }

    /// Signing through the wallet's own path (the phrase read from the Keychain under the lifecycle lease):
    /// the signature is the phrase's, byte for byte; the entropy and the stored seed that were read are
    /// zeroed in place; the BIP39 seed and the key are wiped by their owner once nothing uses them.
    func testSigningFromTheWalletsPhraseZeroesWhatItReadAndSignsTheSame() throws {
        let expected = try Self.expected()
        let wallet = try wallet()
        let entropyBefore = try XCTUnwrap(try wallet.keystore.fetchEntropyForAddress(wallet.account.address))

        recorder.events = []
        ownedWipes.events = []
        let signed = try wallet.keys.sign(Self.transaction, account: wallet.account, expectedSigner: expected.address)
        let events = recorder.events
        // Every buffer of the derivation is zeroed while it still held something, each by name: entropy ‖ checksum
        // (16 + 32), the phrase bytes (12 words × 9), the seed, the BIP32 node and HMAC result (64 each), the BIP32
        // input (37) and the key (32).
        let erased = ownedWipes.events.filter(\.erased)
        let buffers: [String: Int] = ["entropy+checksum": 48, "phrase": 108, "seed": 64, "node": 64, "hmac": 64,
                                      "bip32-input": 37, "key": 32]
        for (label, count) in buffers {
            XCTAssertTrue(erased.contains { $0.label == label && $0.count == count }, "\(label) wiped: \(ownedWipes.events)")
        }
        XCTAssertEqual(signed, expected.signed, "The same raw bytes, hash and signature as the phrase gives directly")
        XCTAssertFalse(signed.signature.rValue.allSatisfy { $0 == 0 }, "The signature kept is never wiped")
        XCTAssertFalse(signed.signature.sValue.allSatisfy { $0 == 0 })

        let inPlace = events.filter { $0.inPlace && $0.erased }.map(\.count)
        XCTAssertTrue(inPlace.contains(16), "The entropy read from the Keychain is zeroed where it was read: \(events)")
        XCTAssertTrue(inPlace.contains(32), "So is the stored seed: \(events)")
        XCTAssertEqual(events.filter { $0.count == 32 && $0.erased && $0.inPlace }.count, 2,
                       "The stored seed and the derived key, each in place: \(events)")
        XCTAssertFalse(events.contains { $0.count == 64 }, "The BIP39 seed is never in a Data: its own buffer is zeroed: \(events)")
        // Nothing bridged from an Objective-C object is wiped, on any iOS: every wipe lands where the value was.
        XCTAssertTrue(events.filter { $0.erased && !$0.inPlace }.isEmpty, "\(events)")

        // Nothing a later use needs was touched: the keystore's entropy, the next signature, the address.
        XCTAssertEqual(try wallet.keystore.fetchEntropyForAddress(wallet.account.address), entropyBefore)
        XCTAssertEqual(try wallet.keys.sign(Self.transaction, account: wallet.account, expectedSigner: expected.address), expected.signed)
        XCTAssertEqual(try wallet.keys.derivedAddress(for: wallet.account), expected.address)
        XCTAssertEqual(try wallet.keys.address(for: wallet.account), expected.address)
    }

    /// The address alone needs the phrase too: reading it wipes the same way and leaves the wallet as it was.
    func testReadingTheAddressZeroesWhatItRead() throws {
        let expected = try Self.expected()
        let wallet = try wallet()
        recorder.events = []
        XCTAssertEqual(try wallet.keys.derivedAddress(for: wallet.account), expected.address)
        let events = recorder.events
        XCTAssertTrue(events.contains { $0.count == 16 && $0.inPlace && $0.erased }, "\(events)")
        XCTAssertFalse(events.contains { $0.count == 16 && !$0.inPlace }, "\(events)")
        XCTAssertEqual(try wallet.keys.sign(Self.transaction, account: wallet.account, expectedSigner: expected.address), expected.signed)
    }

    /// For every entropy length IrohaCrypto takes (128 to 320 bits), the owned-buffer path gives the very seed,
    /// key, public key, address and signature the IrohaCrypto path gives; other lengths are refused by both.
    func testOwnedBuffersDeriveAndSignExactlyAsIrohaCryptoDid() throws {
        for length in stride(from: 16, through: 40, by: 4) {
            for round in UInt8(0) ..< 3 {
                let entropy = Self.entropy(length, seed: round)
                let reference = try Reference.key(entropy: entropy)
                let seed = try HashiBridgeOwnedKeys.seed(entropy: entropy)
                XCTAssertEqual(seed.data(0 ..< 64), reference.seed, "seed, \(length) bytes, round \(round)")
                var key = try EthereumKeyDerivation.derive(entropy: entropy)
                defer { key.wipe() }
                XCTAssertEqual(key.privateKey, reference.privateKey, "key, \(length) bytes, round \(round)")
                XCTAssertEqual(key.compressedPublicKey, reference.compressed)
                XCTAssertEqual(key.address.data, try reference.compressed.ethereumAddressFromPublicKey())
                let signed = try EthereumTransactionSigner.sign(Self.transaction, privateKey: key.privateKey, expectedSigner: key.address)
                let referenceSignature = try Reference.signature(Self.transaction, privateKey: reference.privateKey)
                XCTAssertEqual(signed.signature.rValue + signed.signature.sValue + Data([signed.signature.yParity]), referenceSignature)
            }
        }
        for length in [0, 4, 8, 12, 15, 17, 44] {
            XCTAssertThrowsError(try HashiBridgeOwnedKeys.seed(entropy: Self.entropy(length, seed: 9)), "\(length) bytes")
            XCTAssertThrowsError(try IRMnemonicCreator(language: .english).mnemonic(fromEntropy: Self.entropy(length, seed: 9)))
        }
    }

    /// A secret buffer is zeroed by `wipe()`, and what it hands out is a copy of its own.
    func testASecretBufferZeroesItselfAndHandsOutCopies() throws {
        let buffer = HashiBridgeSecretBytes(count: 8)
        let bytes: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        bytes.withUnsafeBytes { buffer.copy(from: $0.baseAddress!, length: 8) }
        var copy = buffer.data(2 ..< 6)
        XCTAssertEqual(Array(copy), [3, 4, 5, 6])
        buffer.wipe()
        XCTAssertEqual((0 ..< 8).map { buffer[$0] }, [UInt8](repeating: 0, count: 8))
        XCTAssertEqual(Array(copy), [3, 4, 5, 6], "The copy is not the buffer")
        recorder.events = []
        WalletSecretWipe.wipe(&copy)
        XCTAssertEqual(recorder.events, [WalletSecretWipe.Event(count: 4, inPlace: true, erased: true)], "The copy is wiped where it is")
    }

    /// Wiping one derivation's key never changes another derivation or a signature already made.
    func testWipesNeverReachAnotherDerivationOrASignature() throws {
        let expected = try Self.expected()
        var first = try EthereumKeyDerivation.derive(mnemonic: Self.phrase)
        let firstKey = Array(first.privateKey)
        var second = try EthereumKeyDerivation.derive(mnemonic: Self.phrase)
        first.wipe()
        XCTAssertEqual(Array(second.privateKey), firstKey, "The other derivation keeps its key")
        let signed = try EthereumTransactionSigner.sign(Self.transaction, privateKey: second.privateKey, expectedSigner: second.address)
        second.wipe()
        XCTAssertEqual(signed, expected.signed, "A signature made before the wipe keeps its bytes")
        XCTAssertEqual(Array(second.privateKey), [UInt8](repeating: 0, count: 32))

        let viaClosure = try EthereumKeyDerivation.withKey(mnemonic: Self.phrase) { key in
            try EthereumTransactionSigner.sign(Self.transaction, privateKey: key.privateKey, expectedSigner: key.address)
        }
        XCTAssertEqual(viaClosure, expected.signed)
        XCTAssertEqual(try EthereumKeyDerivation.withKey(mnemonic: Self.phrase) { $0.address }, expected.address)

        // The phrase-only seam used by tests and the Debug fixture takes the same path.
        let keys = HashiBridgeEthereumKeys(settings: InMemorySettingsManager(), phraseOverride: { _ in Self.phrase })
        let account = HashiBridgeTestWorld.account
        XCTAssertEqual(try keys.sign(Self.transaction, account: account, expectedSigner: expected.address), expected.signed)
        XCTAssertEqual(try keys.sign(Self.transaction, account: account, expectedSigner: expected.address), expected.signed)
    }
}

#endif
