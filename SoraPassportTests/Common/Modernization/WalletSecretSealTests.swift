// Copyright (c) 2026, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import CryptoTokenKit
@testable import SoraPassport
import SoraKeystore
import XCTest

/// The wrapping key records kept in memory, as the Keychain items hold them:
/// `record` is generation 0, `generations` the later ones.
final class InMemoryWrappingKeyStore: WrappingKeyStoring {
    var record: Data?
    var generations: [Int: Data] = [:]
    var refusesAdd = false
    /// Set to make every read throw, as a locked Keychain would.
    var readFailure: OSStatus?
    private(set) var adds = 0

    func load() throws -> Data? { try load(generation: 0) }

    func add(_ record: Data) throws { try add(record, generation: 0) }

    func load(generation: Int) throws -> Data? {
        if let readFailure { throw KeychainSealError.wrappingKeyUnavailable(readFailure) }
        return generation == 0 ? record : generations[generation]
    }

    func add(_ record: Data, generation: Int) throws {
        guard !refusesAdd, try load(generation: generation) == nil else {
            throw KeychainSealError.wrappingKeyUnavailable(errSecDuplicateItem)
        }
        adds += 1
        if generation == 0 { self.record = record } else { generations[generation] = record }
    }
}

/// A second writer can win an add. Control the immediate read and the
/// subsequent inventory separately, without involving the device Keychain.
private final class CompetingWrappingStore: WrappingKeyStoring {
    var records: [Int: Data] = [:]
    var winner: (Int, Data) -> Data? = { _, candidate in candidate }
    var nextScan: (Int, Data) -> Data? = { _, visible in visible }
    private var awaitingRead: Int?
    private(set) var attempts: [Int] = []

    func load() throws -> Data? { try load(generation: 0) }
    func add(_ record: Data) throws { try add(record, generation: 0) }

    func load(generation: Int) throws -> Data? {
        let observed = records[generation]
        if awaitingRead == generation, let observed {
            awaitingRead = nil
            records[generation] = nextScan(generation, observed)
        }
        return observed
    }

    func add(_ record: Data, generation: Int) throws {
        attempts.append(generation)
        // Bound the test even for a resolver that never makes progress.
        guard attempts.count <= 20, records[generation] == nil else {
            throw KeychainSealError.wrappingKeyUnavailable(errSecNotAvailable)
        }
        records[generation] = winner(generation, record)
        awaitingRead = generation
        throw KeychainSealError.wrappingKeyUnavailable(errSecDuplicateItem)
    }
}

extension SecureEnclaveValueSeal {
    /// The app's coverage over a software key, as on a simulator.
    static func forTests(store: InMemoryWrappingKeyStore = InMemoryWrappingKeyStore(),
                         keys: SoftwareWrappingKeys = SoftwareWrappingKeys()) -> SecureEnclaveValueSeal {
        SecureEnclaveValueSeal(store: store, keys: keys, covers: WalletSecretSealPolicy.covers)
    }
}

final class WalletSecretSealTests: XCTestCase {
    private let address = "cnRuw2R6EVgQW3e6nAnoBKVnRA2bkfbQVHUyMnNdMhC8ALMeA"

    // MARK: Envelope

    func testAnEnvelopeOpensOnlyUnderItsOwnIdentifierAndBytes() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let recipient = key.publicKey.x963Representation
        let value = Data((0..<32).map { UInt8($0) })
        let envelope = try SealedEnvelope.make(value, identifier: "a-entropy", recipient: recipient)

        XCTAssertTrue(KeychainValueSeal.isSealed(envelope))
        XCTAssertEqual(envelope.count, KeychainValueSeal.minimumEnvelopeLength + value.count)
        XCTAssertNil(envelope.range(of: value), "The plain value is not in the stored bytes")
        let agreement = { (ephemeral: P256.KeyAgreement.PublicKey) in try key.sharedSecretFromKeyAgreement(with: ephemeral) }
        XCTAssertEqual(try SealedEnvelope.open(envelope, identifier: "a-entropy", recipient: recipient, agreement: agreement),
                       value)

        // Moved to another item: refused.
        XCTAssertThrowsError(try SealedEnvelope.open(envelope, identifier: "b-entropy", recipient: recipient,
                                                     agreement: agreement)) {
            XCTAssertEqual($0 as? KeychainSealError, .integrityCheckFailed)
        }
        // Any changed byte after the magic: refused, never a different value.
        for index in 4..<envelope.count {
            var changed = envelope
            changed[index] ^= 0x01
            XCTAssertThrowsError(try SealedEnvelope.open(changed, identifier: "a-entropy", recipient: recipient,
                                                         agreement: agreement), "byte \(index)")
        }
        // Another installation's key: refused before any agreement.
        let other = P256.KeyAgreement.PrivateKey()
        XCTAssertThrowsError(try SealedEnvelope.open(envelope, identifier: "a-entropy",
                                                     recipient: other.publicKey.x963Representation) {
            try other.sharedSecretFromKeyAgreement(with: $0)
        }) { XCTAssertEqual($0 as? KeychainSealError, .unknownWrappingKey) }
    }

    func testNoValueAnEarlierVersionWroteLooksSealed() throws {
        // Every raw secret is at most 64 bytes, shorter than any envelope,
        // even when it happens to begin with the magic bytes.
        for length in 0..<KeychainValueSeal.minimumEnvelopeLength {
            var value = try Data.generateRandomBytes(of: max(length, 1)).prefix(length)
            if length >= 4 { value.replaceSubrange(value.startIndex..<value.startIndex + 4, with: KeychainValueSeal.magic) }
            XCTAssertFalse(KeychainValueSeal.isSealed(Data(value)), "length \(length)")
        }
        XCTAssertFalse(KeychainValueSeal.isSealed(Data("123456".utf8)))
        XCTAssertFalse(KeychainValueSeal.isSealed(Data(String(repeating: "//soramitsu", count: 20).utf8)))
        XCTAssertFalse(KeychainValueSeal.isSealed(Data(("{" + String(repeating: " ", count: 200) + "}").utf8)))
    }

    // MARK: Coverage

    func testEveryWalletSecretAndPINRecordIsCoveredAndNothingElse() {
        let covered = [
            KeystoreTag.entropyTagForAddress(address), KeystoreTag.seedTagForAddress(address),
            KeystoreTag.secretKeyTagForAddress(address), KeystoreTag.deriviationTagForAddress(address),
            KeystoreTag.legacyEntropy.rawValue, "privateKey", KeystoreTag.pincode.rawValue,
            address + WalletOwnerPIN.bindingSuffix, WalletOwnerPIN.rotationTag, WalletOwnerPIN.rebindPrefix + address,
            WalletCredentialRepair.pendingTag, WalletCredentialRepair.quarantinePrefix + "id-secret",
            WalletCredentialRepair.receiptPrefix + "id", WalletRetainedPinGate.earlierInstallPinTagPrefix + address,
        ]
        // Copies the interim recovery build (internal 3.9.2) kept.
        let interim = [
            "retired.20261024T061500Z-0a1b2c3d.\(address)-entropy.retired",
            "retired.20261024T061500Z-0a1b2c3d.pincode.retired",
        ]
        for identifier in covered + interim {
            XCTAssertTrue(WalletSecretSealPolicy.covers(identifier), identifier)
            XCTAssertTrue(KeychainValueSeal.requiresSeal(identifier), identifier)
        }
        let plain = [
            "retired.20261024T061500Z-0a1b2c3d.pincodeAttempts.retired", "retired..retired", "retired.x.retired",
            KeystoreTag.legacyUsername.rawValue, address + WalletOwnerPIN.throttleSuffix,
            WalletOwnerPIN.appThrottleTag, WalletOwnerPIN.setupPrefix + address, "unrelated",
            WalletCredentialRepair.receiptPrefix, WalletOwnerPIN.rebindPrefix,
        ]
        for identifier in plain {
            XCTAssertFalse(WalletSecretSealPolicy.covers(identifier), identifier)
            XCTAssertFalse(KeychainValueSeal.requiresSeal(identifier), identifier)
        }
    }

    func testCoveredValuesAreStoredSealedAndReadBackPlain() throws {
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests())
        let entropy = try Data.generateRandomBytes(of: 16)
        try keystore.saveEntropy(entropy, address: address)
        try keystore.saveKey(Data("someone".utf8), with: KeystoreTag.legacyUsername.rawValue)

        let stored = try base.fetchKey(for: KeystoreTag.entropyTagForAddress(address))
        XCTAssertTrue(KeychainValueSeal.isSealed(stored))
        XCTAssertNil(stored.range(of: entropy))
        XCTAssertEqual(try keystore.loadIfKeyExists(KeystoreTag.entropyTagForAddress(address)), entropy)
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.legacyUsername.rawValue), Data("someone".utf8))
        // Identifiers are untouched, so every existence check works as before.
        XCTAssertTrue(try keystore.checkKey(for: KeystoreTag.entropyTagForAddress(address)))
        XCTAssertTrue(try keystore.hasRetainedWalletKeys())
    }

    func testASealedValueWithNoSealIsAnErrorNotABrokenSecret() throws {
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests())
        try keystore.saveSeed(Data(repeating: 7, count: 32), address: address)
        let stored = try base.fetchKey(for: KeystoreTag.seedTagForAddress(address))
        // The error an unreadable Keychain item has always raised: retried,
        // never read as a missing key or one that does not prove its account.
        XCTAssertThrowsError(try KeychainValueSeal.load(stored, identifier: KeystoreTag.seedTagForAddress(address),
                                                        sealing: nil)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
            XCTAssertFalse(LegacySoraIdentityValidator.isAccountIdentityFailure($0))
        }
        // The same for an envelope that fails its integrity check.
        var changed = stored
        changed[changed.count - 1] ^= 0x01
        try base.updateKey(changed, with: KeystoreTag.seedTagForAddress(address))
        XCTAssertThrowsError(try keystore.fetchSeedForAddress(address)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecDecode)
            XCTAssertFalse(LegacySoraIdentityValidator.isAccountIdentityFailure($0))
        }
    }

    #if targetEnvironment(simulator)
    /// With no seal installed (a device without a Secure Enclave) a covered
    /// value is stored as earlier versions stored it, but never over an
    /// envelope, and no raw bytes replace one. With the seal, a value is
    /// sealed and an envelope is replaced only by one that opens.
    func testSimulatorKeychainNeverPutsAClearValueOverAnEnvelope() throws {
        let keychain = Keychain()
        let tag = UUID().uuidString + "-secretKey"
        let value = Data(repeating: 7, count: 64)
        try KeychainValueSeal.withWriteLock {
            try XCTSkipIf(try keychain.checkKey(for: tag), "The synthetic test item already exists")
            let previous = KeychainValueSeal.installed
            var created = false
            defer {
                KeychainValueSeal.installed = previous
                if created { XCTAssertNoThrow(try keychain.deleteKey(for: tag)) }
            }

            KeychainValueSeal.installed = nil
            try keychain.addKey(value, with: tag)
            created = true
            XCTAssertEqual(try keychain.fetchStoredValue(for: tag), value, "No seal: stored as before")
            let seal = SecureEnclaveValueSeal.forTests()
            KeychainValueSeal.installed = seal
            try keychain.updateKey(value, with: tag)
            let box = try keychain.fetchStoredValue(for: tag)
            XCTAssertTrue(KeychainValueSeal.isSealed(box))
            XCTAssertEqual(try keychain.fetchKey(for: tag), value)

            KeychainValueSeal.installed = nil
            XCTAssertThrowsError(try keychain.updateKey(Data([8]), with: tag)) {
                XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
            }
            XCTAssertThrowsError(try keychain.replaceStoredValue(box, for: tag)) {
                XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
            }
            XCTAssertEqual(try keychain.fetchStoredValue(for: tag), box)
            KeychainValueSeal.installed = seal
            XCTAssertThrowsError(try keychain.replaceStoredValue(value, for: tag)) {
                XCTAssertTrue($0 is KeystoreSystemError)
            }
            XCTAssertEqual(try keychain.fetchStoredValue(for: tag), box)
            let next = Data(repeating: 8, count: 64)
            try keychain.updateKey(next, with: tag)
            XCTAssertEqual(try keychain.fetchKey(for: tag), next)
            try keychain.replaceStoredValue(box, for: tag)
            XCTAssertEqual(try keychain.fetchKey(for: tag), value)
        }
    }

    /// Two spellings of one tag that Swift calls equal are two Keychain items:
    /// both are listed, so a scan visits each.
    func testSimulatorKeychainListsCanonicallyEquivalentTagsSeparately() throws {
        let keychain = Keychain()
        let stem = UUID().uuidString
        let composed = stem + "-caf\u{E9}-seed"
        let decomposed = stem + "-cafe\u{301}-seed"
        XCTAssertEqual(composed, decomposed)
        XCTAssertNotEqual(Data(composed.utf8), Data(decomposed.utf8))
        try KeychainValueSeal.withWriteLock {
            let previous = KeychainValueSeal.installed
            KeychainValueSeal.installed = nil
            defer {
                KeychainValueSeal.installed = previous
                try? keychain.deleteKey(for: composed)
                try? keychain.deleteKey(for: decomposed)
            }
            try XCTSkipIf(try keychain.checkKey(for: composed) || keychain.checkKey(for: decomposed))
            try keychain.addKey(Data([1]), with: composed)
            try keychain.addKey(Data([2]), with: decomposed)
            let listed = try keychain.allKeyIdentifiers().filter { $0.hasPrefix(stem) }
            XCTAssertEqual(Set(listed.map { Data($0.utf8) }), [Data(composed.utf8), Data(decomposed.utf8)])
            XCTAssertEqual(try keychain.fetchKey(for: composed), Data([1]))
            XCTAssertEqual(try keychain.fetchKey(for: decomposed), Data([2]))
        }
        XCTAssertEqual(try Keychain.keyIdentifiers(fromKeychainAttributes: [
            [kSecAttrApplicationTag as String: Data(composed.utf8)],
            [kSecAttrApplicationTag as String: Data(decomposed.utf8)],
            [kSecAttrApplicationTag as String: Data(composed.utf8)],
        ]).map { Data($0.utf8) }.sorted { $0.lexicographicallyPrecedes($1) },
            [Data(composed.utf8), Data(decomposed.utf8)].sorted { $0.lexicographicallyPrecedes($1) })
    }
    #endif

    private final class PlaintextProvider: KeychainValueSealing {
        func storedValue(for value: Data, identifier: String) throws -> Data { value }
        func open(_ envelope: Data, identifier: String) throws -> Data { envelope }
    }

    func testUnsupportedProviderCannotWriteCoveredItemsEvenThroughRawReplacement() throws {
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: PlaintextProvider())
        let tag = KeystoreTag.pincode.rawValue
        let legacy = Data("123456".utf8)
        let next = Data("654321".utf8)
        XCTAssertThrowsError(try keystore.addKey(next, with: tag)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        XCTAssertFalse(try base.checkKey(for: tag))
        try base.addKey(legacy, with: tag)
        for write in [{ try keystore.updateKey(next, with: tag) },
                      { try keystore.replaceStoredValue(next, for: tag) }] {
            XCTAssertThrowsError(try write()) {
                XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
            }
            XCTAssertEqual(try base.fetchKey(for: tag), legacy)
        }
        let name = KeystoreTag.legacyUsername.rawValue
        try keystore.addKey(Data([1]), with: name)
        try keystore.replaceStoredValue(Data([2]), for: name)
        XCTAssertEqual(try base.fetchKey(for: name), Data([2]))
    }

    func testUnsupportedProviderCannotReadACoveredEnvelope() throws {
        // Sealed by the Secure Enclave seal, then read with a provider that
        // the write path refuses: the read is refused too, and the envelope
        // bytes never come back as the secret.
        let base = InMemoryKeychain()
        let tag = KeystoreTag.seedTagForAddress(address)
        let seed = Data(repeating: 7, count: 32)
        try SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests()).addKey(seed, with: tag)
        let envelope = try base.fetchKey(for: tag)
        XCTAssertTrue(KeychainValueSeal.isSealed(envelope))
        XCTAssertThrowsError(try SealingKeystore(base: base, sealing: PlaintextProvider()).fetchKey(for: tag)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        XCTAssertThrowsError(try KeychainValueSeal.load(envelope, identifier: tag, sealing: PlaintextProvider())) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        // An item outside the vendor policy is still the provider's to open.
        let name = KeystoreTag.legacyUsername.rawValue
        XCTAssertEqual(try KeychainValueSeal.load(envelope, identifier: name, sealing: PlaintextProvider()), envelope)
    }

    func testRawReplacementOnlyAcceptsAnEnvelopeThatOpensForThisItem() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: seal)
        let tag = KeystoreTag.seedTagForAddress(address)
        let old = Data(repeating: 1, count: 32)
        let next = Data(repeating: 2, count: 32)
        try keystore.addKey(old, with: tag)
        let original = try base.fetchKey(for: tag)
        let box = try seal.storedValue(for: next, identifier: tag)
        var damaged = box
        damaged[damaged.count - 1] ^= 1
        let moved = try seal.storedValue(for: next, identifier: "other-seed")
        let foreign = try SecureEnclaveValueSeal.forTests().storedValue(for: next, identifier: tag)
        for invalid in [next, damaged, moved, foreign] {
            XCTAssertThrowsError(try keystore.replaceStoredValue(invalid, for: tag)) {
                XCTAssertTrue($0 is KeystoreSystemError)
                XCTAssertNotEqual(($0 as? KeystoreSystemError)?.status, errSecItemNotFound)
            }
            XCTAssertEqual(try base.fetchKey(for: tag), original)
            XCTAssertEqual(try keystore.fetchKey(for: tag), old)
        }
        try keystore.replaceStoredValue(box, for: tag)
        XCTAssertEqual(try base.fetchKey(for: tag), box)
        XCTAssertEqual(try keystore.fetchKey(for: tag), next)
    }

    func testProviderWithEmptyCoverageStillSealsWalletSecretsOnAddAndUpdate() throws {
        let seal = SecureEnclaveValueSeal(store: InMemoryWrappingKeyStore(), keys: SoftwareWrappingKeys(),
                                          covers: { _ in false })
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: seal)
        let tag = KeystoreTag.entropyTagForAddress(address)
        let old = Data(repeating: 1, count: 16)
        let next = Data(repeating: 2, count: 16)
        try keystore.addKey(old, with: tag)
        XCTAssertTrue(KeychainValueSeal.isSealed(try base.fetchKey(for: tag)))
        XCTAssertEqual(try keystore.fetchKey(for: tag), old)
        try keystore.updateKey(next, with: tag)
        XCTAssertTrue(KeychainValueSeal.isSealed(try base.fetchKey(for: tag)))
        XCTAssertEqual(try keystore.fetchKey(for: tag), next)
    }

    // MARK: Ordinary writes at the envelope boundary

    private func framedBytes(count: Int) -> Data {
        KeychainValueSeal.magic + Data(repeating: 65, count: count - KeychainValueSeal.magic.count)
    }

    func testUnavailableKeyRefusesAnAmbiguousDerivationBeforeReplacingItsPath() throws {
        let keys = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let seal = SecureEnclaveValueSeal.forTests(keys: keys)
        let base = InMemoryKeychain()
        let wallet = SealingKeystore(base: base, sealing: seal)
        let tag = KeystoreTag.deriviationTagForAddress(address)
        let bytes = framedBytes(count: KeychainValueSeal.minimumEnvelopeLength)
        let path = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        try wallet.saveDeriviation("//original", address: address)
        XCTAssertThrowsError(try wallet.saveDeriviation(path, address: address)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecDecode)
        }
        XCTAssertEqual(try base.fetchKey(for: tag), Data("//original".utf8))
        XCTAssertEqual(try wallet.fetchDeriviationForAddress(address), "//original")
    }

    func testUnavailableKeyRejectsAnActualEnvelopeAsOrdinaryInputButKeepsRawArchiveBytes() throws {
        let tag = KeystoreTag.seedTagForAddress(address)
        let payload = try SecureEnclaveValueSeal.forTests().storedValue(for: Data([1]), identifier: tag)
        let keys = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let seal = SecureEnclaveValueSeal.forTests(keys: keys)
        let base = InMemoryKeychain()
        let wallet = SealingKeystore(base: base, sealing: seal)
        XCTAssertThrowsError(try wallet.addKey(payload, with: tag)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecDecode)
        }
        XCTAssertFalse(try base.checkKey(for: tag))
        let archive = "unreadable.123." + tag + ".kept"
        try wallet.addKey(payload, with: archive)
        XCTAssertEqual(try wallet.fetchStoredValue(for: archive), payload)
    }

    func testUnwrappedValuesJustOutsideTheEnvelopeFormatStillRoundTrip() throws {
        let keys = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let base = InMemoryKeychain()
        let wallet = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(keys: keys))
        let tag = KeystoreTag.deriviationTagForAddress(address)
        let short = framedBytes(count: KeychainValueSeal.minimumEnvelopeLength - 1)
        var other = framedBytes(count: KeychainValueSeal.minimumEnvelopeLength + 1)
        other[other.startIndex] = 1
        for bytes in [short, other] {
            try wallet.saveKey(bytes, with: tag)
            XCTAssertEqual(try base.fetchKey(for: tag), bytes)
            XCTAssertEqual(try wallet.fetchKey(for: tag), bytes)
        }
    }

    func testUsableKeyStillRoundTripsInputsThatLookLikeEnvelopes() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let base = InMemoryKeychain()
        let wallet = SealingKeystore(base: base, sealing: seal)
        let tag = KeystoreTag.deriviationTagForAddress(address)
        let box = try seal.storedValue(for: Data([1]), identifier: tag)
        for bytes in [framedBytes(count: KeychainValueSeal.minimumEnvelopeLength), box] {
            try wallet.saveKey(bytes, with: tag)
            XCTAssertNotEqual(try base.fetchKey(for: tag), bytes)
            XCTAssertEqual(try wallet.fetchKey(for: tag), bytes)
        }
    }

    #if targetEnvironment(simulator)
    func testSimulatorRejectsAmbiguousCoveredValuesWithoutAProvider() throws {
        let keychain = Keychain()
        let tag = UUID().uuidString + "-deriv"
        let value = framedBytes(count: KeychainValueSeal.minimumEnvelopeLength)
        try KeychainValueSeal.withWriteLock {
            try XCTSkipIf(try keychain.checkKey(for: tag), "The synthetic test item already exists")
            let previous = KeychainValueSeal.installed
            defer {
                KeychainValueSeal.installed = previous
                try? keychain.deleteKeyIfExists(for: tag)
            }
            KeychainValueSeal.installed = nil
            XCTAssertThrowsError(try keychain.addKey(value, with: tag)) {
                XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecDecode)
            }
            XCTAssertFalse(try keychain.checkKey(for: tag))
            let short = Data(value.dropLast())
            try keychain.saveKey(short, with: tag)
            XCTAssertThrowsError(try keychain.updateKey(value, with: tag)) {
                XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecDecode)
            }
            XCTAssertEqual(try keychain.fetchKey(for: tag), short)
        }
    }
    #endif

    // MARK: Wrapping key

    func testDisappearingWrappingRecordStopsBeforeUnwrappedFallback() throws {
        let store = CompetingWrappingStore()
        store.nextScan = { _, _ in nil }
        let keys = SoftwareWrappingKeys { _, _ in
            if !store.attempts.isEmpty { throw KeychainSealError.wrappingKeyUnavailable(errSecNotAvailable) }
        }
        let seal = SecureEnclaveValueSeal(store: store, keys: keys, covers: { _ in true })
        let base = InMemoryKeychain()
        let wallet = SealingKeystore(base: base, sealing: seal)
        try assertRefusedSeedWrite(wallet, base: base)
        XCTAssertEqual(store.attempts, [0])
        XCTAssertTrue(store.records.isEmpty)
    }

    func testChangedWrappingRecordStopsTheConflictingRequestAndAllowsFreshRetry() throws {
        let store = CompetingWrappingStore()
        let keys = SoftwareWrappingKeys()
        let other = try keys.makeKey(policy: .deviceOnly)
        let encoded = try JSONEncoder().encode(other)
        store.nextScan = { _, _ in encoded }
        let seal = SecureEnclaveValueSeal(store: store, keys: keys, covers: { _ in true })
        let base = InMemoryKeychain()
        let wallet = SealingKeystore(base: base, sealing: seal)
        try assertRefusedSeedWrite(wallet, base: base)
        let seed = Data(repeating: 3, count: 32)
        try wallet.saveSeed(seed, address: address)
        XCTAssertEqual(try wallet.fetchSeedForAddress(address), seed)
        let stored = try base.fetchKey(for: KeystoreTag.seedTagForAddress(address))
        XCTAssertEqual(try SealedEnvelope.keyID(of: stored), other.keyID)
        XCTAssertEqual(store.attempts, [0])
    }

    private func assertRefusedSeedWrite(_ wallet: SealingKeystore, base: InMemoryKeychain,
                                        file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertThrowsError(try wallet.saveSeed(Data(repeating: 4, count: 32), address: address),
                             file: file, line: line) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable, file: file, line: line)
        }
        XCTAssertFalse(try base.checkKey(for: KeystoreTag.seedTagForAddress(address)), file: file, line: line)
    }

    func testRepeatedlyMissingCompetingRecordNeverRetriesTheSameGeneration() throws {
        let store = CompetingWrappingStore()
        store.nextScan = { _, _ in nil }
        let seal = SecureEnclaveValueSeal(store: store, keys: SoftwareWrappingKeys(),
                                          covers: { _ in true }, hasSealedValues: { true })
        XCTAssertThrowsError(try seal.sealingState())
        XCTAssertEqual(store.attempts, [1])
    }

    func testCompetingAddCannotHideAnEarlierWrappingRecord() throws {
        let store = CompetingWrappingStore()
        store.records[4] = Data([0])
        store.nextScan = { [weak store] _, visible in
            store?.records[4] = nil
            return visible
        }
        let seal = SecureEnclaveValueSeal(store: store, keys: SoftwareWrappingKeys(), covers: { _ in true })
        XCTAssertThrowsError(try seal.sealingState()) {
            XCTAssertEqual($0 as? KeychainSealError, .wrappingKeyUnavailable(errSecNotAvailable))
        }
        XCTAssertEqual(store.attempts, [5])
    }

    func testVisibleCompetingWrappingRecordIsProvenBeforeUse() throws {
        for ownWrite in [true, false] {
            let store = CompetingWrappingStore()
            let keys = SoftwareWrappingKeys()
            let other = try JSONEncoder().encode(keys.makeKey(policy: .deviceOnly))
            if !ownWrite { store.winner = { _, _ in other } }
            let seal = SecureEnclaveValueSeal(store: store, keys: keys, covers: { _ in true })
            let selected = try XCTUnwrap(seal.wrappingKey())
            XCTAssertEqual(selected, try SecureEnclaveValueSeal.decode(XCTUnwrap(store.records[0])))
            XCTAssertEqual(keys.uses, 2)
            XCTAssertEqual(store.attempts, [0])
        }
    }

    func testCompetingAddsVisitEachWrappingSlotAtMostOnce() throws {
        let store = CompetingWrappingStore()
        store.winner = { generation, _ in Data([UInt8(generation)]) }
        let seal = SecureEnclaveValueSeal(store: store, keys: SoftwareWrappingKeys(), covers: { _ in true })
        XCTAssertEqual(try seal.keyState(), .unavailable(.malformedRecord))
        XCTAssertEqual(store.attempts, Array(0...16))
        for slot in 0...16 {
            XCTAssertEqual(store.records[slot], Data([UInt8(slot)]))
        }
    }

    func testOneWrappingKeyIsMadeProvenAndNeverReplaced() throws {
        let store = InMemoryWrappingKeyStore()
        let keys = SoftwareWrappingKeys()
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let first = try XCTUnwrap(seal.wrappingKey())
        XCTAssertEqual(first.policy, .deviceOnly)
        XCTAssertEqual(keys.uses, 1, "A new key is opened once through itself before it is kept")
        XCTAssertEqual(try seal.wrappingKey(), first)
        XCTAssertEqual(store.adds, 1)

        // Another process start reads the same record and proves it again
        // before sealing anything to it.
        let again = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        XCTAssertEqual(try again.wrappingKey(), first)
        XCTAssertEqual(keys.uses, 2)
        XCTAssertEqual(store.adds, 1)
    }

    /// A stored key that does not open while no new key opens either (the
    /// Enclave refuses just now): nothing new is sealed and nothing is written
    /// in the clear over its envelopes; covered writes and reads fail as
    /// Keychain errors, which every caller retries and none takes for a
    /// missing or mismatched key. Every record stays where it is.
    func testAStoredKeyThatDoesNotOpenWhileTheEnclaveRefusesChangesNothing() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let before = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try before.saveSeed(Data(repeating: 3, count: 32), address: address)
        let envelope = try base.fetchKey(for: KeystoreTag.seedTagForAddress(address))
        let record = store.record

        let refusing = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: refusing)
        XCTAssertEqual(try seal.keyState(), .unproven)
        let after = SealingKeystore(base: base, sealing: seal)
        for write in [{ try after.saveSeed(Data(repeating: 4, count: 32), address: self.address) },
                      { try after.saveSecretKey(Data(repeating: 5, count: 64), address: self.address) }] {
            XCTAssertThrowsError(try write()) {
                XCTAssertTrue($0 is KeystoreSystemError)
                XCTAssertFalse(LegacySoraIdentityValidator.isAccountIdentityFailure($0))
            }
        }
        XCTAssertThrowsError(try after.fetchSeedForAddress(address)) { XCTAssertTrue($0 is KeystoreSystemError) }
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.seedTagForAddress(address)), envelope)
        XCTAssertFalse(try base.checkKey(for: KeystoreTag.secretKeyTagForAddress(address)))
        XCTAssertEqual(store.record, record, "The record is never replaced")
        XCTAssertEqual(store.generations, [:], "No key is added while the Enclave refuses")
        // Values that are not covered are written as always.
        XCTAssertNoThrow(try after.saveKey(Data("name".utf8), with: KeystoreTag.legacyUsername.rawValue))

        let outcome = WalletSecretSealMigration.run(keystore: after, seal: seal, settings: InMemorySettingsManager(),
            lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertEqual(outcome.key, "unproven")
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.seedTagForAddress(address)), envelope)
    }

    /// An erased iPhone restored from its backup: the record comes back but
    /// its Enclave key is gone, while a new key works. A new generation is
    /// added beside the old record; new values are sealed to it; the old
    /// envelopes stay byte for byte, are never overwritten by an ordinary
    /// write, and are known to be unreadable for good.
    func testAKeyThatIsGoneWhileTheEnclaveWorksGetsANewGenerationBesideIt() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let seed = KeystoreTag.seedTagForAddress(address)
        let old = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try old.saveSeed(Data(repeating: 3, count: 32), address: address)
        let envelope = try base.fetchKey(for: seed)
        let first = try XCTUnwrap(store.record)
        let gone = try SecureEnclaveValueSeal.decode(first).keyData

        let keys = SoftwareWrappingKeys { record, _ in
            if record.keyData == gone { throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        guard case let .usable(current) = try seal.keyState() else { return XCTFail("Expected a new key") }
        XCTAssertNotEqual(current.publicKey, try SecureEnclaveValueSeal.decode(first).publicKey)
        XCTAssertEqual(store.record, first, "The old record is never replaced")
        XCTAssertEqual(Array(store.generations.keys), [1])

        let keystore = SealingKeystore(base: base, sealing: seal)
        let secret = KeystoreTag.secretKeyTagForAddress(address)
        try keystore.saveSecretKey(Data(repeating: 5, count: 64), address: address)
        XCTAssertEqual(try keystore.fetchKey(for: secret), Data(repeating: 5, count: 64))
        XCTAssertTrue(KeychainValueSeal.isSealed(try base.fetchKey(for: secret)))

        XCTAssertThrowsError(try keystore.fetchSeedForAddress(address)) { XCTAssertTrue($0 is KeystoreSystemError) }
        XCTAssertThrowsError(try keystore.updateKey(Data(repeating: 4, count: 32), with: seed)) {
            XCTAssertTrue($0 is KeystoreSystemError)
        }
        XCTAssertEqual(try base.fetchKey(for: seed), envelope)

        // A later launch reads both records and adds nothing more.
        let later = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        XCTAssertEqual(try later.keyState(), .usable(current))
        XCTAssertEqual(Array(store.generations.keys), [1])
    }

    /// Values sealed to an earlier generation keep opening with their own key
    /// when it works again.
    func testEnvelopesOfAnEarlierGenerationOpenWithTheirOwnKey() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let seed = KeystoreTag.seedTagForAddress(address)
        try SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
            .saveSeed(Data(repeating: 3, count: 32), address: address)
        let first = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        var refuseFirst = true
        let keys = SoftwareWrappingKeys { record, _ in
            if refuseFirst, record.keyData == first { throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        XCTAssertNotNil(try seal.wrappingKey())
        XCTAssertEqual(Array(store.generations.keys), [1])
        refuseFirst = false
        let keystore = SealingKeystore(base: base, sealing: seal)
        XCTAssertEqual(try keystore.fetchSeedForAddress(address), Data(repeating: 3, count: 32))
        try keystore.updateKey(Data(repeating: 6, count: 32), with: seed)
        XCTAssertEqual(try keystore.fetchSeedForAddress(address), Data(repeating: 6, count: 32))
    }

    func testAWrappingKeyRecordTheKeychainRefusesToStoreFailsTheWriteNotIntoTheClear() throws {
        let store = InMemoryWrappingKeyStore()
        store.refusesAdd = true
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        XCTAssertThrowsError(try keystore.saveSecretKey(Data(repeating: 1, count: 64), address: address)) {
            XCTAssertTrue($0 is KeystoreSystemError)
        }
        XCTAssertFalse(try base.checkKey(for: KeystoreTag.secretKeyTagForAddress(address)))
    }

    /// Envelopes exist but their record is gone. A new key is made in
    /// generation 1, never in the slot of the record they need, so new
    /// wallets are sealed and can still be created and restored. The orphan
    /// stays byte for byte: no ordinary write replaces it.
    func testEnvelopesWhoseRecordIsGoneDoNotStopNewSealedValues() throws {
        let tag = KeystoreTag.seedTagForAddress(address)
        let base = InMemoryKeychain()
        let prior = try SecureEnclaveValueSeal.forTests().storedValue(for: Data([4]), identifier: tag)
        try base.addKey(prior, with: tag)
        let store = InMemoryWrappingKeyStore()
        let seal = SecureEnclaveValueSeal(store: store, keys: SoftwareWrappingKeys(),
                                          covers: WalletSecretSealPolicy.covers,
                                          hasSealedValues: { try WalletSecretSealPolicy.hasSealedValues(in: base) })
        guard case .usable = try seal.keyState() else { return XCTFail("Expected a usable key") }
        XCTAssertNil(store.record)
        XCTAssertEqual(Array(store.generations.keys), [1])
        let keystore = SealingKeystore(base: base, sealing: seal)
        let other = "another" + KeystoreTag.seedTagForAddress(address)
        try keystore.addKey(Data([5]), with: other)
        XCTAssertTrue(KeychainValueSeal.isSealed(try base.fetchKey(for: other)))
        XCTAssertEqual(try keystore.fetchKey(for: other), Data([5]))
        XCTAssertThrowsError(try keystore.updateKey(Data([5]), with: tag)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        XCTAssertEqual(try base.fetchKey(for: tag), prior)
    }

    /// A scan that could not finish is not remembered, and it does not stop
    /// a key from being made: the first key then takes generation 1.
    func testAnUnfinishedEnvelopeScanIsNotRemembered() throws {
        var scans = 0
        let store = InMemoryWrappingKeyStore()
        let seal = SecureEnclaveValueSeal(store: store, keys: SoftwareWrappingKeys(),
                                          covers: WalletSecretSealPolicy.covers,
                                          hasSealedValues: {
                                              scans += 1
                                              throw KeystoreSystemError(status: errSecInteractionNotAllowed)
                                          })
        store.readFailure = errSecInteractionNotAllowed
        XCTAssertThrowsError(try seal.keyState()) {
            XCTAssertEqual($0 as? KeychainSealError, .wrappingKeyUnavailable(errSecInteractionNotAllowed))
        }
        XCTAssertEqual(scans, 0, "A record that could not be read is not taken for an absent one")
        store.readFailure = nil
        guard case .usable = try seal.keyState() else { return XCTFail("Expected a usable key") }
        XCTAssertEqual(scans, 1)
        XCTAssertNil(store.record)
        XCTAssertEqual(Array(store.generations.keys), [1])
    }

    /// A malformed record stays as it is, and a new key is added beside it.
    func testAMalformedWrappingRecordStaysAndANewKeyIsAddedBesideIt() throws {
        let store = InMemoryWrappingKeyStore()
        store.record = Data([0])
        let seal = SecureEnclaveValueSeal.forTests(store: store)
        guard case .usable = try seal.keyState() else { return XCTFail("Expected a usable key") }
        let box = try seal.storedValue(for: Data([1]), identifier: KeystoreTag.pincode.rawValue)
        XCTAssertTrue(KeychainValueSeal.isSealed(box))
        XCTAssertEqual(store.record, Data([0]))
        XCTAssertEqual(Array(store.generations.keys), [1])

        // When no key can be made either, the state says why and values are
        // stored as before.
        let broken = InMemoryWrappingKeyStore()
        broken.record = Data([0])
        let refusing = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let none = SecureEnclaveValueSeal.forTests(store: broken, keys: refusing)
        XCTAssertEqual(try none.keyState(), .unavailable(.malformedRecord))
        XCTAssertEqual(try none.storedValue(for: Data([1]), identifier: KeystoreTag.pincode.rawValue), Data([1]))
        XCTAssertEqual(broken.adds, 0)
    }

    /// An envelope sealed to the current key that does not open (damaged
    /// bytes) is reported and never rewritten or moved.
    func testADamagedEnvelopeOfTheCurrentKeyIsReportedNeverRewritten() throws {
        let base = InMemoryKeychain()
        let seal = SecureEnclaveValueSeal.forTests()
        let keystore = SealingKeystore(base: base, sealing: seal)
        let tag = KeystoreTag.entropyTagForAddress(address)
        try keystore.saveEntropy(Data(repeating: 9, count: 16), address: address)
        var damaged = try base.fetchKey(for: tag)
        damaged[damaged.count - 1] ^= 1
        try base.updateKey(damaged, with: tag)
        let outcome = WalletSecretSealMigration.run(keystore: keystore, seal: seal, settings: InMemorySettingsManager(),
            lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertEqual(outcome.unreadable, 1)
        XCTAssertEqual(outcome.sealed, 0)
        XCTAssertEqual(try base.fetchKey(for: tag), damaged)

        // Only the person's choice to set up this iPhone again moves it, kept
        // byte for byte, so a new wallet or a restore can use the tag.
        XCTAssertEqual(try WalletUnreadableSecrets.setAside(keystore: keystore, seal: seal), [tag])
        XCTAssertFalse(try base.checkKey(for: tag))
        let archive = try XCTUnwrap(try base.allKeyIdentifiers().first { WalletUnreadableSecrets.originalTag(of: $0) == tag })
        XCTAssertEqual(try base.fetchKey(for: archive), damaged)
        try keystore.saveEntropy(Data(repeating: 9, count: 16), address: address)
        XCTAssertEqual(try keystore.fetchEntropyForAddress(address), Data(repeating: 9, count: 16))
    }

    // MARK: A key this iPhone no longer has

    private func snapshot(_ keychain: InMemoryKeychain) throws -> [String: Data] {
        try Dictionary(uniqueKeysWithValues: keychain.allKeyIdentifiers().map { ($0, try keychain.fetchKey(for: $0)) })
    }

    /// An erased iPhone restored from its backup: every sealed item comes
    /// back, its key does not. Launches add a new key and change nothing
    /// else. When the person chooses to set up this iPhone again, each old
    /// envelope is kept aside exactly as stored (openable by its own key
    /// alone), and every restore, new wallet and new PIN works. Nothing is
    /// ever put back by itself, even once the old key works again.
    func testAnErasedAndRestoredIPhoneLosesNothingAndCanRestoreItsWallets() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let before = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        let other = "cnVkoGs3rEMqLqY27c2nNVXtHkYvn3eAU2bBF1ebCfwhv8Kf"
        try before.saveEntropy(Data(repeating: 1, count: 16), address: address)
        try before.saveSeed(Data(repeating: 2, count: 32), address: address)
        try before.saveSecretKey(Data(repeating: 3, count: 64), address: address)
        try before.saveDeriviation("//soramain", address: address)
        try before.saveSeed(Data(repeating: 4, count: 32), address: other)
        try WalletOwnerPIN.storeVerifier(try WalletPINVerifier(pin: "135790"), keystore: before, provenBy: "135790")
        try before.saveKey(JSONEncoder().encode(WalletOwnerPIN.Binding(pin: "135790")),
                           with: address + WalletOwnerPIN.bindingSuffix)
        try before.saveKey(Data("someone".utf8), with: KeystoreTag.legacyUsername.rawValue)
        let sealedTags = try base.allKeyIdentifiers().filter(WalletSecretSealPolicy.covers)
        XCTAssertEqual(sealedTags.count, 7)
        var original: [String: Data] = [:]
        for tag in sealedTags { original[tag] = try base.fetchKey(for: tag) }

        // The new Enclave: the stored key fails every use, a new one works.
        let gone = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        var erased = true
        let keys = SoftwareWrappingKeys { record, _ in
            if erased, record.keyData == gone { throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let keystore = SealingKeystore(base: base, sealing: seal)
        let settings = InMemorySettingsManager()
        let outcome = WalletSecretSealMigration.run(keystore: keystore, seal: seal, settings: settings,
            lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertEqual(outcome.key, "usable")
        for tag in sealedTags { XCTAssertEqual(try base.fetchKey(for: tag), original[tag], "Launches move nothing: \(tag)") }
        XCTAssertEqual(Array(store.generations.keys), [1])

        let moved = try WalletUnreadableSecrets.setAside(keystore: keystore, seal: seal)
        XCTAssertEqual(Set(moved), Set(sealedTags))
        for tag in sealedTags { XCTAssertFalse(try base.checkKey(for: tag), tag) }
        XCTAssertFalse(try keystore.hasRetainedWalletKeys())
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.legacyUsername.rawValue), Data("someone".utf8))
        let archives = try base.allKeyIdentifiers().filter { WalletUnreadableSecrets.originalTag(of: $0) != nil }
        XCTAssertEqual(archives.count, 7)
        for archive in archives {
            let tag = try XCTUnwrap(WalletUnreadableSecrets.originalTag(of: archive))
            XCTAssertFalse(WalletSecretSealPolicy.covers(archive), archive)
            XCTAssertFalse(KeychainValueSeal.requiresSeal(archive), archive)
            XCTAssertEqual(try base.fetchKey(for: archive), original[tag], "Kept exactly as stored: \(tag)")
        }

        // The wallet is restored with its phrase and a new PIN is set.
        try keystore.saveEntropy(Data(repeating: 1, count: 16), address: address)
        try WalletOwnerPIN.storeVerifier(try WalletPINVerifier(pin: "246800"), keystore: keystore, provenBy: "246800")
        XCTAssertEqual(try keystore.fetchEntropyForAddress(address), Data(repeating: 1, count: 16))
        XCTAssertTrue(keystore.storedPINOpens(with: "246800"))
        XCTAssertEqual(try WalletUnreadableSecrets.setAside(keystore: keystore, seal: seal), [])

        // Should the old key ever work again, nothing comes back by itself,
        // and what was kept still opens with that key alone.
        erased = false
        let revived = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        _ = WalletSecretSealMigration.run(keystore: SealingKeystore(base: base, sealing: revived), seal: revived,
            settings: settings, lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertFalse(try base.checkKey(for: KeystoreTag.seedTagForAddress(address)))
        XCTAssertTrue(keystore.storedPINOpens(with: "246800"))
        for archive in archives {
            let tag = try XCTUnwrap(WalletUnreadableSecrets.originalTag(of: archive))
            XCTAssertNoThrow(try revived.open(try base.fetchKey(for: archive), identifier: tag), tag)
        }
    }

    /// While any wallet's keys can be read (an item an earlier version never
    /// sealed), the PIN record and owner bindings stay even when they do not
    /// open: a new PIN can never claim that wallet.
    func testAReadableWalletKeepsThePINAndItsBindingSoANewPINCannotClaimIt() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let before = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try base.addKey(Data(repeating: 3, count: 64), with: KeystoreTag.secretKeyTagForAddress(address))
        let binding = address + WalletOwnerPIN.bindingSuffix
        try before.saveKey(JSONEncoder().encode(WalletOwnerPIN.Binding(pin: "135790")), with: binding)
        try WalletOwnerPIN.storeVerifier(try WalletPINVerifier(pin: "135790"), keystore: before, provenBy: "135790")
        try before.saveSeed(Data(repeating: 2, count: 32), address: address)
        let stored = try snapshot(base)

        let gone = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        let keys = SoftwareWrappingKeys { record, _ in
            if record.keyData == gone { throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let keystore = SealingKeystore(base: base, sealing: seal)
        XCTAssertEqual(try WalletUnreadableSecrets.setAside(keystore: keystore, seal: seal),
                       [KeystoreTag.seedTagForAddress(address)], "Only the unreadable key item")
        XCTAssertEqual(try base.fetchKey(for: binding), stored[binding])
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.pincode.rawValue), stored[KeystoreTag.pincode.rawValue])
    }

    /// A stored key that fails while a new one works: launches add the new
    /// key, seal new values to it and move nothing. The old key's envelopes
    /// open again as soon as it works.
    func testAKeyThatFailsMovesNothingAndItsEnvelopesOpenWhenItWorks() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let before = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try before.saveSeed(Data(repeating: 2, count: 32), address: address)
        let first = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        var failing = true
        let keys = SoftwareWrappingKeys { record, _ in
            if failing, record.keyData == first { throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let keystore = SealingKeystore(base: base, sealing: seal)
        let envelope = try base.fetchKey(for: KeystoreTag.seedTagForAddress(address))
        _ = WalletSecretSealMigration.run(keystore: keystore, seal: seal, settings: InMemorySettingsManager(),
            lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.seedTagForAddress(address)), envelope)
        try keystore.saveSecretKey(Data(repeating: 3, count: 64), address: address)
        failing = false
        XCTAssertEqual(try keystore.fetchSeedForAddress(address), Data(repeating: 2, count: 32))
        XCTAssertEqual(try keystore.fetchSecretKeyForAddress(address), Data(repeating: 3, count: 64))
    }

    /// With no key that works now (the Enclave refuses every key), choosing
    /// to set up again moves no Keychain item and says it could not.
    func testSettingUpAgainMovesNothingWhileNoKeyWorks() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let before = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try before.saveSeed(Data(repeating: 2, count: 32), address: address)
        let keys = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecInteractionNotAllowed) }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let stored = try snapshot(base)
        XCTAssertThrowsError(try WalletUnreadableSecrets.setAside(keystore: SealingKeystore(base: base, sealing: seal),
                                                                  seal: seal))
        XCTAssertEqual(try snapshot(base), stored)
    }

    /// An item's own key refuses once just now, while a newer key works and
    /// the item's key proves again when checked: the item is not lost, so
    /// nothing moves at all and the choice says it could not finish.
    func testSettingUpAgainMovesNothingWhenAnItemCouldNotBeCheckedNow() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let before = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try before.saveSeed(Data(repeating: 2, count: 32), address: address)
        try WalletOwnerPIN.storeVerifier(try WalletPINVerifier(pin: "135790"), keystore: before, provenBy: "135790")
        let first = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        var failing = true
        var refusals = 0
        let keys = SoftwareWrappingKeys { record, _ in
            guard record.keyData == first else { return }
            if failing { throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
            if refusals > 0 {
                refusals -= 1
                throw KeychainSealError.wrappingKeyUnavailable(errSecInteractionNotAllowed)
            }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        XCTAssertNotNil(try seal.wrappingKey())
        XCTAssertEqual(Array(store.generations.keys), [1])
        failing = false
        refusals = 1
        let stored = try snapshot(base)
        XCTAssertThrowsError(try WalletUnreadableSecrets.setAside(keystore: SealingKeystore(base: base, sealing: seal),
                                                                  seal: seal))
        XCTAssertEqual(try snapshot(base), stored)
    }

    /// Two items name the same old key. A newer generation already works.
    /// A refusal or contradictory evidence during preflight must leave both
    /// items under their original tags, regardless of enumeration order.
    private func expectRecoveryToWait(_ failure: @escaping (Int) -> Error?,
                                      file: StaticString = #filePath, line: UInt = #line) throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let initial = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try initial.saveSeed(Data(repeating: 2, count: 32), address: address)
        try initial.saveEntropy(Data(repeating: 3, count: 16), address: address)
        let stored = try snapshot(base)
        let first = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        var checking = false
        var count = 0
        let keys = SoftwareWrappingKeys { record, _ in
            guard record.keyData == first else { return }
            guard checking else { throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
            count += 1
            if let error = failure(count) { throw error }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let current = try XCTUnwrap(seal.wrappingKey())
        XCTAssertNotEqual(current.keyData, first, file: file, line: line)
        checking = true
        let keystore = SealingKeystore(base: base, sealing: seal)
        XCTAssertThrowsError(try WalletUnreadableSecrets.setAside(keystore: keystore, seal: seal),
                             file: file, line: line)
        XCTAssertGreaterThan(count, 0, file: file, line: line)
        XCTAssertTrue(try snapshot(base) == stored, "Recovery changed the active items", file: file, line: line)
    }

    func testRecoveryWaitsForUnavailableOlderKeyEvenWhenNewerKeyWorks() throws {
        for refusal: Error in [KeychainSealError.wrappingKeyUnavailable(errSecInteractionNotAllowed),
                               KeychainSealError.wrappingKeyUnavailable(errSecNotAvailable),
                               KeychainSealError.userPresenceRequired,
                               NSError(domain: NSOSStatusErrorDomain, code: Int(errSecUserCanceled))] {
            try expectRecoveryToWait { _ in refusal }
        }
    }

    func testRecoveryWaitsIfOneOfTheThreeOldKeyChecksWasInterrupted() throws {
        for interrupted in 2...4 {
            try expectRecoveryToWait { use in
                KeychainSealError.wrappingKeyUnavailable(use == interrupted ? errSecInteractionNotAllowed : errSecAuthFailed)
            }
        }
    }

    func testRecoveryWaitsWhenAnotherItemOpensUnderTheSameKey() throws {
        for opens in [1, 5] {
            try expectRecoveryToWait { use in
                use == opens ? nil : KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed)
            }
        }
    }

    func testRecoveryDoesNotReuseLossDecisionAfterAServiceFailure() throws {
        try expectRecoveryToWait { use in
            KeychainSealError.wrappingKeyUnavailable(use == 5 ? errSecNotAvailable : errSecAuthFailed)
        }
    }

    private func enclave(_ code: Int) -> NSError { NSError(domain: TKErrorDomain, code: code) }

    /// One sealed seed whose key answers `error` from now on, beside a newer
    /// key that works, as after an erase and restore.
    private func deviceWhoseOldKeyAnswers(_ error: Error) throws
        -> (base: InMemoryKeychain, keystore: SealingKeystore, seal: SecureEnclaveValueSeal) {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        try SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
            .saveSeed(Data(repeating: 2, count: 32), address: address)
        let gone = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: SoftwareWrappingKeys { record, _ in
            if record.keyData == gone { throw error }
        })
        return (base, SealingKeystore(base: base, sealing: seal), seal)
    }

    /// The Secure Enclave reports key data it did not make in CryptoTokenKit's
    /// own domain, not as a Keychain status.
    func testRecoveryKeepsAsideItemsWhoseKeyTheEnclaveItselfRejects() throws {
        XCTAssertEqual(TKErrorDomain, "CryptoTokenKit")
        XCTAssertEqual([TKError.Code.corruptedData.rawValue, TKError.Code.badParameter.rawValue], [-3, -8])
        let tag = KeystoreTag.seedTagForAddress(address)
        for code in [TKError.Code.corruptedData.rawValue, TKError.Code.badParameter.rawValue, -10] {
            let device = try deviceWhoseOldKeyAnswers(enclave(code))
            let original = try device.base.fetchKey(for: tag)
            XCTAssertEqual(try WalletUnreadableSecrets.setAside(keystore: device.keystore, seal: device.seal), [tag], "\(code)")
            let archive = try XCTUnwrap(device.base.allKeyIdentifiers()
                .first { WalletUnreadableSecrets.originalTag(of: $0) == tag })
            XCTAssertEqual(try device.base.fetchKey(for: archive), original, "Kept as stored: \(code)")
        }
    }

    /// Every other CryptoTokenKit answer may pass: communication, a user who
    /// cancelled, authentication, an absent token.
    func testRecoveryWaitsOnEveryOtherAnswerOfTheEnclave() throws {
        for code in [-1, -2, -4, -5, -6, -7, -9, -11, 0, 3] {
            let device = try deviceWhoseOldKeyAnswers(enclave(code))
            let stored = try snapshot(device.base)
            XCTAssertThrowsError(try WalletUnreadableSecrets.setAside(keystore: device.keystore, seal: device.seal), "\(code)")
            XCTAssertEqual(try snapshot(device.base), stored, "\(code)")
        }
        // The same numbers from another domain say nothing.
        XCTAssertFalse(SecureEnclaveValueSeal.warrantsKeyLossCheck(NSError(domain: "Other", code: -3)))
        XCTAssertFalse(SecureEnclaveValueSeal.warrantsKeyLossCheck(NSError(domain: NSOSStatusErrorDomain, code: -3)))
    }

    /// A locked iPhone can give the same code: one answer that opens, or one
    /// that is not a rejection, stops the check and nothing moves.
    func testAnEnclaveRejectionThatPassesMovesNothing() throws {
        for passes in 1...5 { try expectRecoveryToWait { $0 == passes ? nil : self.enclave(-3) } }
        for refused in 2...4 { try expectRecoveryToWait { self.enclave($0 == refused ? -2 : -3) } }
    }

    /// Nothing is sealed, so nothing can be unreadable: a phone without a
    /// working key still leaves the recovery screen.
    func testRecoveryNeedsNoKeyWhenNothingIsSealed() throws {
        let base = InMemoryKeychain()
        try base.addKey(Data(repeating: 2, count: 32), with: KeystoreTag.seedTagForAddress(address))
        let stored = try snapshot(base)
        let seal = SecureEnclaveValueSeal.forTests(keys: SoftwareWrappingKeys { _, _ in
            throw KeychainSealError.wrappingKeyUnavailable(errSecNotAvailable)
        })
        let keystore = SealingKeystore(base: base, sealing: seal)
        XCTAssertFalse(try WalletUnreadableSecrets.freeTagsForRecovery(keystore: keystore, seal: seal))
        XCTAssertFalse(try WalletUnreadableSecrets.freeTagsForRecovery(keystore: base, seal: nil))
        XCTAssertEqual(try snapshot(base), stored)
    }

    /// The Keychain refuses halfway: what moved is kept, the screen does not
    /// say that nothing changed, and the next try finishes.
    func testAnInterruptedRecoverySaysThatSomethingMovedAndContinues() throws {
        let store = InMemoryWrappingKeyStore()
        let base = InMemoryKeychain()
        let before = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store))
        try before.saveSeed(Data(repeating: 2, count: 32), address: address)
        try before.saveEntropy(Data(repeating: 3, count: 16), address: address)
        let stored = try snapshot(base)
        let gone = try SecureEnclaveValueSeal.decode(XCTUnwrap(store.record)).keyData
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: SoftwareWrappingKeys { record, _ in
            if record.keyData == gone { throw self.enclave(-3) }
        })
        let nothingChanged = WalletUX.text("Nothing was changed. Try again, or contact SORA support.")
        for allowed in 0...1 {
            let copy = InMemoryKeychain()
            for (tag, bytes) in stored { try copy.addKey(bytes, with: tag) }
            let keystore = RefusingDeletes(base: SealingKeystore(base: copy, sealing: seal), allowed: allowed)
            XCTAssertThrowsError(try WalletUnreadableSecrets.freeTagsForRecovery(keystore: keystore, seal: seal)) {
                XCTAssertEqual($0 is WalletUnreadableSecrets.Interrupted, allowed == 1)
                XCTAssertEqual(WalletRecoveryViewController.setUpAgainMessage(for: $0, movedKeychainItems: false)
                    == nothingChanged, allowed == 0)
            }
            XCTAssertNotEqual(WalletRecoveryViewController.setUpAgainMessage(for: CancellationError(), movedKeychainItems: true),
                              nothingChanged)
            let kept = Set(try snapshot(copy).values)
            XCTAssertTrue(Set(stored.values).isSubset(of: kept), "Every original is still stored")
            keystore.allowed = .max
            XCTAssertTrue(try WalletUnreadableSecrets.freeTagsForRecovery(keystore: keystore, seal: seal))
            for tag in stored.keys { XCTAssertFalse(try copy.checkKey(for: tag), tag) }
        }
    }

    /// A wallet left from an earlier install whose binding happens to use the
    /// PIN chosen in a change stays that PIN's, as when the PIN was stored.
    func testAPINChangeKeepsRetainedWalletsTheNewPINOpens() throws {
        let base = InMemoryKeychain()
        let seal = SecureEnclaveValueSeal.forTests()
        let keystore = SealingKeystore(base: base, sealing: seal)
        try base.addKey(Data("111111".utf8), with: KeystoreTag.pincode.rawValue)
        try base.addKey(JSONEncoder().encode(WalletOwnerPIN.Binding(pin: "222222")),
                        with: "retained" + WalletOwnerPIN.bindingSuffix)
        WalletSecretSealMigration.run(keystore: keystore, seal: seal, settings: InMemorySettingsManager(),
                                      lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        let owner = WalletOwnerPIN(keystore: keystore, settings: InMemorySettingsManager(), recoveryGate: isolatedGate())
        XCTAssertFalse(try owner.currentPINMayOwn(address: "retained"))
        let authorization = try owner.authenticateCurrent("111111", accounts: [])
        try owner.rotate(to: "222222", authorization: authorization, accounts: [])
        XCTAssertTrue(try owner.currentPINMayOwn(address: "retained"))
    }

    /// No key can be made (no working Enclave): values are stored as earlier
    /// versions stored them, so wallets can still be created and restored,
    /// but never over an envelope.
    func testWithNoKeyValuesAreStoredAsBeforeButNeverOverAnEnvelope() throws {
        let store = InMemoryWrappingKeyStore()
        let keys = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store, keys: keys))
        let tag = KeystoreTag.secretKeyTagForAddress(address)
        let seed = KeystoreTag.seedTagForAddress(address)
        let entropy = KeystoreTag.entropyTagForAddress(address)
        let legacy = Data(repeating: 1, count: 32)
        try base.addKey(legacy, with: seed)
        try keystore.addKey(Data(repeating: 2, count: 64), with: tag)
        XCTAssertEqual(try base.fetchKey(for: tag), Data(repeating: 2, count: 64))
        try keystore.updateKey(Data(repeating: 3, count: 32), with: seed)
        XCTAssertEqual(try keystore.fetchSeedForAddress(address), Data(repeating: 3, count: 32))
        let envelope = try SecureEnclaveValueSeal.forTests().storedValue(for: Data(repeating: 4, count: 16),
                                                                         identifier: entropy)
        try base.addKey(envelope, with: entropy)
        XCTAssertThrowsError(try keystore.updateKey(Data(repeating: 5, count: 16), with: entropy)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        XCTAssertEqual(try base.fetchKey(for: entropy), envelope)
        XCTAssertNil(store.record)
        XCTAssertEqual(store.generations, [:])
    }

    /// A refusal while making the first key is not remembered: the value of
    /// that moment is stored as before (and sealed at a later launch), and the
    /// next write makes the key.
    func testAPassingEnclaveFailureIsNotRemembered() throws {
        let store = InMemoryWrappingKeyStore()
        var failures = 1
        let keys = SoftwareWrappingKeys { _, _ in
            guard failures > 0 else { return }
            failures -= 1
            throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed)
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let identifier = KeystoreTag.seedTagForAddress(address)
        XCTAssertEqual(try seal.storedValue(for: Data([7]), identifier: identifier), Data([7]))
        XCTAssertNil(store.record)
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: seal)
        try keystore.addKey(Data([8]), with: identifier)
        let sealed = try base.fetchKey(for: identifier)
        XCTAssertTrue(KeychainValueSeal.isSealed(sealed))
        XCTAssertNotNil(store.record)
        XCTAssertEqual(try seal.open(sealed, identifier: identifier), Data([8]))
        if case .usable = try seal.keyState() {} else { XCTFail("Expected a usable key") }
    }

    func testAKeyThatDoesNotOpenItsOwnProbeIsNeverKept() throws {
        let store = InMemoryWrappingKeyStore()
        let keys = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        XCTAssertEqual(try seal.keyState(), .unavailable(.creationFailed))
        XCTAssertNil(store.record)
        XCTAssertEqual(try seal.storedValue(for: Data([7]), identifier: KeystoreTag.seedTagForAddress(address)),
                       Data([7]))
        XCTAssertNil(store.record)
    }

    /// A key proven earlier in this process is proven again before a value is
    /// sealed to it: a key that stopped opening, or whose record is gone, gets
    /// nothing new.
    func testAKeyIsProvenAgainBeforeEachSealedWrite() throws {
        let store = InMemoryWrappingKeyStore()
        var refuse = false
        let keys = SoftwareWrappingKeys { _, _ in
            if refuse { throw KeychainSealError.wrappingKeyUnavailable(errSecInteractionNotAllowed) }
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let identifier = KeystoreTag.seedTagForAddress(address)
        XCTAssertTrue(KeychainValueSeal.isSealed(try seal.storedValue(for: Data([1]), identifier: identifier)))
        refuse = true
        XCTAssertThrowsError(try seal.storedValue(for: Data([2]), identifier: identifier)) {
            XCTAssertEqual($0 as? KeychainSealError, .wrappingKeyUnavailable(errSecNotAvailable))
        }
        XCTAssertEqual(store.generations, [:])
        refuse = false
        let first = try XCTUnwrap(store.record)
        store.record = nil
        let box = try seal.storedValue(for: Data([3]), identifier: identifier)
        XCTAssertNotEqual(try SealedEnvelope.keyID(of: box),
                          try SecureEnclaveValueSeal.decode(first).keyID, "Never sealed to a record that is gone")
        XCTAssertEqual(try seal.open(box, identifier: identifier), Data([3]))
    }

    // MARK: PIN verifier

    func testThePINVerifierOpensOnlyWithThePINAndHoldsNoPIN() throws {
        let verifier = try WalletPINVerifier(pin: "135790")
        XCTAssertTrue(try verifier.matches("135790"))
        XCTAssertFalse(try verifier.matches("135791"))
        XCTAssertFalse(try verifier.matches("1357"))
        XCTAssertEqual(verifier.digits, 6)
        let bytes = try JSONEncoder().encode(verifier)
        XCTAssertNil(bytes.range(of: Data("135790".utf8)))
        XCTAssertEqual(try WalletPINRecord.decode(bytes), .verifier(verifier))
        XCTAssertEqual(WalletPINRecord.digits(ofStored: bytes), 6)
        XCTAssertEqual(WalletPINRecord.digits(ofStored: Data("2468".utf8)), 4)
        XCTAssertEqual(WalletPINRecord.digits(ofStored: nil), 0)
        // Its binding is a real owner binding for the same PIN.
        XCTAssertTrue(try verifier.binding.matches("135790"))
        XCTAssertTrue(verifier.owns(verifier.binding))
        XCTAssertNotEqual(try WalletPINVerifier(pin: "135790").fingerprint, verifier.fingerprint, "Salted")
    }

    func testAVerifierOwnsOnlyBindingsProvenWithItsPIN() throws {
        var verifier = try WalletPINVerifier(pin: "135790")
        let same = try WalletOwnerPIN.Binding(pin: "135790")
        let other = try WalletOwnerPIN.Binding(pin: "000000")
        XCTAssertFalse(verifier.owns(same), "Never assumed: a different salt is unknown until proven")
        verifier.recordOwnership(of: [same])
        XCTAssertTrue(verifier.owns(same))
        XCTAssertFalse(verifier.owns(other))
    }

    func testConversionReplacesTheStoredPINWithItsVerifier() throws {
        let base = InMemoryKeychain()
        let seal = SecureEnclaveValueSeal.forTests()
        let keystore = SealingKeystore(base: base, sealing: seal)
        let bound = try WalletOwnerPIN.Binding(pin: "246810")
        let foreign = try WalletOwnerPIN.Binding(pin: "999999")
        try base.addKey(Data("246810".utf8), with: KeystoreTag.pincode.rawValue)
        try base.addKey(JSONEncoder().encode(bound), with: address + WalletOwnerPIN.bindingSuffix)
        try base.addKey(JSONEncoder().encode(foreign), with: "other" + WalletOwnerPIN.bindingSuffix)

        let outcome = WalletSecretSealMigration.run(keystore: keystore, seal: seal, settings: InMemorySettingsManager(),
                                                    lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertTrue(outcome.pinConverted)
        XCTAssertEqual(outcome.failed, 0)
        guard case let .verifier(verifier)? = try WalletPINRecord.load(keystore) else {
            return XCTFail("The PIN is still stored as itself")
        }
        XCTAssertTrue(try verifier.matches("246810"))
        XCTAssertTrue(verifier.owns(bound))
        XCTAssertFalse(verifier.owns(foreign))
        for identifier in try base.allKeyIdentifiers() {
            XCTAssertNil(try base.fetchKey(for: identifier).range(of: Data("246810".utf8)), identifier)
            XCTAssertTrue(KeychainValueSeal.isSealed(try base.fetchKey(for: identifier)), identifier)
        }
        let owner = WalletOwnerPIN(keystore: keystore, settings: InMemorySettingsManager(), recoveryGate: isolatedGate())
        XCTAssertTrue(try owner.currentPINMayOwn(address: address))
        XCTAssertFalse(try owner.currentPINMayOwn(address: "other"))
        XCTAssertNoThrow(try owner.authenticateCurrent("246810", accounts: []))
        XCTAssertThrowsError(try owner.authenticateCurrent("246811", accounts: []))
    }

    func testThePINWaitsWhileAChangeOrARepairIsInProgress() throws {
        for tag in [WalletOwnerPIN.rotationTag, WalletCredentialRepair.pendingTag] {
            let base = InMemoryKeychain()
            let seal = SecureEnclaveValueSeal.forTests()
            let keystore = SealingKeystore(base: base, sealing: seal)
            try base.addKey(Data("246810".utf8), with: KeystoreTag.pincode.rawValue)
            try base.addKey(Data("{\"version\":1}".utf8), with: tag)
            let outcome = WalletSecretSealMigration.run(keystore: keystore, seal: seal,
                settings: InMemorySettingsManager(),
                lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
            XCTAssertTrue(outcome.pinDeferred, tag)
            XCTAssertEqual(try WalletPINRecord.load(keystore), .legacy("246810"), tag)
            // Still sealed at rest, both of them.
            XCTAssertTrue(KeychainValueSeal.isSealed(try base.fetchKey(for: KeystoreTag.pincode.rawValue)), tag)
            XCTAssertTrue(KeychainValueSeal.isSealed(try base.fetchKey(for: tag)), tag)
        }
    }

    /// A journal 3.9.4 left behind holds the new PIN itself; finishing it
    /// stores the verifier, never the PIN.
    func testAPINChangeJournalFromAnEarlierVersionFinishesAsAVerifier() throws {
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests())
        try base.addKey(Data("111111".utf8), with: KeystoreTag.pincode.rawValue)
        let binding = try WalletOwnerPIN.Binding(pin: "222222")
        let journal: [String: Any] = [
            "version": 1, "pin": Data("222222".utf8).base64EncodedString(),
            "bindings": [address: ["version": 1, "salt": binding.salt.base64EncodedString(),
                                   "verifier": binding.verifier.base64EncodedString()]],
            "finishSetup": false,
        ]
        try base.addKey(JSONSerialization.data(withJSONObject: journal), with: WalletOwnerPIN.rotationTag)

        let owner = WalletOwnerPIN(keystore: keystore, settings: InMemorySettingsManager(), recoveryGate: isolatedGate())
        try owner.recoverRotation()
        guard case let .verifier(verifier)? = try WalletPINRecord.load(keystore) else {
            return XCTFail("The finished change stored the PIN itself")
        }
        XCTAssertTrue(try verifier.matches("222222"))
        XCTAssertTrue(verifier.owns(binding))
        XCTAssertFalse(try keystore.checkKey(for: WalletOwnerPIN.rotationTag))
        XCTAssertTrue(try owner.currentPINMayOwn(address: address))
    }

    func testAPINChangeWritesNoPINAnywhere() throws {
        let base = InMemoryKeychain()
        let seal = SecureEnclaveValueSeal.forTests()
        let keystore = SealingKeystore(base: base, sealing: seal)
        try base.addKey(Data("864200".utf8), with: KeystoreTag.pincode.rawValue)
        WalletSecretSealMigration.run(keystore: keystore, seal: seal, settings: InMemorySettingsManager(),
                                      lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        let owner = WalletOwnerPIN(keystore: keystore, settings: InMemorySettingsManager(), recoveryGate: isolatedGate())
        guard case .verifier? = try WalletPINRecord.load(keystore) else { return XCTFail("PIN stored as itself") }
        let authorization = try owner.authenticateCurrent("864200", accounts: [])
        try owner.rotate(to: "975311", authorization: authorization, accounts: [])
        XCTAssertTrue(try XCTUnwrap(WalletPINRecord.load(keystore)).matches("975311"))
        XCTAssertFalse(try XCTUnwrap(WalletPINRecord.load(keystore)).matches("864200"))
        // A spent authorization for the old PIN does not change it again.
        XCTAssertThrowsError(try owner.rotate(to: "000000", authorization: authorization, accounts: []))
        for identifier in try base.allKeyIdentifiers() {
            let stored = try base.fetchKey(for: identifier)
            for pin in ["864200", "975311"] { XCTAssertNil(stored.range(of: Data(pin.utf8)), identifier) }
        }
    }

    func testExactUnicodeTagBindingIncludesLegacyAndScalarCoverageThroughRetiredCopies() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let standard = "wallet-secretKey"
        let equivalent = "wallet-secret\u{212A}ey"
        XCTAssertEqual(standard, equivalent) // Swift equality, different Keychain application tags.
        for tag in [equivalent, "wallet\u{0600}-seed", WalletCredentialRepair.receiptPrefix + "\u{301}item"] {
            for name in [tag, "retired.one.retired.two.\(tag).retired.retired"] {
                XCTAssertTrue(WalletSecretSealPolicy.covers(name), name)
                XCTAssertTrue(KeychainValueSeal.requiresSeal(name), name)
                let box = try seal.storedValue(for: Data([7]), identifier: name)
                XCTAssertTrue(KeychainValueSeal.isSealed(box))
                XCTAssertEqual(try seal.open(box, identifier: name), Data([7]))
            }
        }
        let box = try seal.storedValue(for: Data([7]), identifier: equivalent)
        XCTAssertThrowsError(try seal.open(box, identifier: standard)) {
            XCTAssertEqual($0 as? KeychainSealError, .integrityCheckFailed)
        }
    }

    // MARK: Interrupted conversion

    func testRejectedUpdatesLeaveTheOriginalAloneAndAnAppliedUpdateCanReportAnError() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let old = Data("246810".utf8)
        let tag = KeystoreTag.pincode.rawValue
        let box = try seal.storedValue(for: old, identifier: tag)
        for fault in [MigrationItem.Fault.ignored, .refused, .appliedThenThrew] {
            let item = MigrationItem(old, seal: seal, fault: fault)
            let success = WalletSecretSealMigration.replaceVerified(tag, current: old, with: box,
                                                                    plain: old, keystore: item, seal: seal)
            XCTAssertEqual(success, fault == .appliedThenThrew)
            XCTAssertEqual(item.requests, [box])
            XCTAssertEqual(item.stored, success ? box : old)
        }
    }

    /// The update took but could not be read back: the verified envelope
    /// stays (it opens to the same value) and nothing more is written.
    func testAnUnreadableReadBackLeavesTheVerifiedEnvelopeAlone() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let old = Data("246810".utf8)
        let tag = KeystoreTag.pincode.rawValue
        let box = try seal.storedValue(for: old, identifier: tag)
        let item = MigrationItem(old, seal: seal, fault: .rawReadFailed)
        XCTAssertFalse(WalletSecretSealMigration.replaceVerified(tag, current: old, with: box,
                                                                 plain: old, keystore: item, seal: seal))
        XCTAssertEqual(item.requests, [box])
        item.fault = .none
        XCTAssertEqual(item.stored, box)
        XCTAssertEqual(try WalletPINRecord.load(item), .legacy("246810"))
    }

    /// An interrupted PIN conversion leaves a record the PIN opens: the
    /// verified verifier when the read-back could not be made, or the exact
    /// prior record when the stored envelope did not read back as it should.
    func testInterruptedPINConversionLeavesARecordThePINOpens() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let pin = "246810"
        let tag = KeystoreTag.pincode.rawValue
        let old = Data(pin.utf8)
        let sealed = try seal.storedValue(for: old, identifier: tag)
        let cases: [(Data, MigrationItem.Fault)] = [
            (old, .rawReadFailed), (old, .appliedThenUnknown), (old, .openedMismatch), (sealed, .openedReadFailed),
        ]
        for (prior, fault) in cases {
            let item = MigrationItem(prior, seal: seal, fault: fault)
            var outcome = WalletSecretSealMigration.Outcome()
            XCTAssertThrowsError(try WalletSecretSealMigration.convertPIN(keystore: item, seal: seal, outcome: &outcome))
            let proposal = try XCTUnwrap(item.requests.first)
            XCTAssertTrue(KeychainValueSeal.isSealed(proposal))
            guard case let .verifier(verifier) = try WalletPINRecord.decode(seal.open(proposal, identifier: tag)) else {
                return XCTFail("Expected the new PIN verifier")
            }
            XCTAssertTrue(try verifier.matches(pin))
            item.fault = .none
            switch fault {
            case .rawReadFailed, .appliedThenUnknown:
                XCTAssertEqual(item.requests, [proposal], "\(fault)")
                XCTAssertEqual(item.stored, proposal)
                XCTAssertEqual(try WalletPINRecord.load(item), .verifier(verifier))
            default:
                XCTAssertEqual(item.requests, [proposal, prior], "\(fault): the exact prior bytes")
                XCTAssertEqual(item.stored, prior)
                XCTAssertEqual(try WalletPINRecord.load(item), .legacy(pin))
            }
            XCTAssertTrue(item.storedPINOpens(with: pin))
        }
    }

    func testStaleOrUnopenableValuesAbortBeforeAnyRawWrite() throws {
        let keys = SoftwareWrappingKeys()
        let seal = SecureEnclaveValueSeal.forTests(keys: keys)
        let tag = KeystoreTag.pincode.rawValue
        let old = Data("246810".utf8)
        let new = Data("135790".utf8)
        let box = try seal.storedValue(for: new, identifier: tag)
        var malformed = box
        malformed[malformed.count - 1] ^= 1
        XCTAssertTrue(KeychainValueSeal.isSealed(malformed))
        func assertAborted(stored: Data, expected: Data, proposal: Data) {
            let item = MigrationItem(stored, seal: seal, fault: .none)
            XCTAssertFalse(WalletSecretSealMigration.replaceVerified(tag, current: expected, with: proposal,
                                                                     plain: new, keystore: item, seal: seal))
            XCTAssertTrue(item.requests.isEmpty)
            XCTAssertEqual(item.stored, stored)
        }
        assertAborted(stored: new, expected: old, proposal: box)
        assertAborted(stored: old, expected: old, proposal: malformed)
        assertAborted(stored: malformed, expected: malformed, proposal: box)
        // The proposal opens, then the key refuses the read-back: the exact
        // original goes back over this conversion's own envelope.
        var attempts = 0
        keys.beforeUse = { _, _ in
            attempts += 1
            if attempts > 1 { throw KeychainSealError.wrappingKeyUnavailable(errSecInteractionNotAllowed) }
        }
        let item = MigrationItem(old, seal: seal, fault: .none)
        XCTAssertFalse(WalletSecretSealMigration.replaceVerified(tag, current: old, with: box,
                                                                 plain: new, keystore: item, seal: seal))
        XCTAssertEqual(item.requests, [box, old])
        XCTAssertEqual(item.stored, old)
        XCTAssertEqual(attempts, 2)
    }

    /// Another writer changed the item after this conversion's update: its
    /// value is never overwritten by a rollback.
    func testARollbackNeverOverwritesAnotherWritersValue() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let tag = KeystoreTag.pincode.rawValue
        let old = Data("246810".utf8)
        let box = try seal.storedValue(for: old, identifier: tag)
        let item = MigrationItem(old, seal: seal, fault: .openedMismatch)
        let newer = try seal.storedValue(for: Data("135790".utf8), identifier: tag)
        item.afterFirstRequest = { item.overwrite(newer) }
        XCTAssertFalse(WalletSecretSealMigration.replaceVerified(tag, current: old, with: box,
                                                                 plain: old, keystore: item, seal: seal))
        XCTAssertEqual(item.requests, [box])
        XCTAssertEqual(item.stored, newer)
    }

    /// One synthetic PIN item. Keep every attempted raw replacement, including refusals.
    private final class MigrationItem: KeystoreProtocol, KeystoreStoredValueAccess {
        enum Fault {
            case none, ignored, refused, appliedThenThrew, appliedThenUnknown
            case rawReadFailed, openedReadFailed, openedMismatch
        }
        private let tag = KeystoreTag.pincode.rawValue
        private let seal: SecureEnclaveValueSeal
        /// The fault stays until cleared: a test clears it to read the result.
        var fault: Fault
        private(set) var stored: Data
        private(set) var requests: [Data] = []
        /// Runs once, at the read-back after the first replacement: another
        /// writer storing its value between that read and any rollback.
        var afterFirstRequest: (() -> Void)?
        func overwrite(_ value: Data) { stored = value }

        init(_ stored: Data, seal: SecureEnclaveValueSeal, fault: Fault) {
            self.stored = stored
            self.seal = seal
            self.fault = fault
        }

        func checkKey(for identifier: String) -> Bool { identifier == tag }
        func allKeyIdentifiers() -> [String] { [tag] }
        func addKey(_ key: Data, with identifier: String) throws { throw KeystoreError.unexpectedFail }
        func updateKey(_ key: Data, with identifier: String) throws { throw KeystoreError.unexpectedFail }
        func deleteKey(for identifier: String) throws { throw KeystoreError.unexpectedFail }

        func fetchStoredValue(for identifier: String) throws -> Data {
            guard identifier == tag else { throw KeystoreError.noKeyFound }
            if requests.count == 1 && (fault == .rawReadFailed || fault == .appliedThenUnknown) {
                throw KeystoreError.unexpectedFail
            }
            return stored
        }

        func fetchKey(for identifier: String) throws -> Data {
            if requests.count == 1, let other = afterFirstRequest {
                afterFirstRequest = nil
                other()
            }
            if requests.count == 1 {
                if fault == .openedReadFailed { throw KeystoreError.unexpectedFail }
                if fault == .openedMismatch { return Data([0]) }
            }
            return try KeychainValueSeal.load(fetchStoredValue(for: identifier), identifier: identifier, sealing: seal)
        }

        func replaceStoredValue(_ value: Data, for identifier: String) throws {
            guard identifier == tag else { throw KeystoreError.noKeyFound }
            requests.append(value)
            if requests.count == 1 && fault == .ignored { return }
            if requests.count == 1 && fault == .refused { throw KeystoreError.unexpectedFail }
            stored = value
            if requests.count == 1 && (fault == .appliedThenThrew || fault == .appliedThenUnknown) {
                throw KeystoreError.unexpectedFail
            }
        }
    }

    // MARK: Helpers

    private func isolatedGate() -> WalletRecoveryCapabilityGate {
        WalletRecoveryCapabilityGate(settings: InMemorySettingsManager(), unresolvedMigrationJournal: { false },
                                     unresolvedWalletCommitJournal: { false })
    }
}

extension KeystoreProtocol {
    /// The app PIN as stored opens with `pin`: the PIN itself up to 3.9.4, its
    /// salted verifier after. Never true for another PIN.
    func storedPINOpens(with pin: String) -> Bool {
        (try? WalletPINRecord.load(self)?.matches(pin)) == true
    }

    /// The app PIN is stored as itself (a version up to 3.9.4 wrote it and
    /// nothing has converted it yet).
    func storesPINInTheClear() -> Bool {
        if case .legacy? = try? WalletPINRecord.load(self) { return true }
        return false
    }
}

/// A Keychain that refuses to remove an item once `allowed` removals are done.
private final class RefusingDeletes: KeystoreProtocol, KeystoreStoredValueAccess {
    private let base: SealingKeystore
    var allowed: Int

    init(base: SealingKeystore, allowed: Int) {
        self.base = base
        self.allowed = allowed
    }

    func deleteKey(for identifier: String) throws {
        guard allowed > 0 else { throw KeystoreSystemError(status: errSecInteractionNotAllowed) }
        allowed -= 1
        try base.deleteKey(for: identifier)
    }

    func addKey(_ key: Data, with identifier: String) throws { try base.addKey(key, with: identifier) }
    func updateKey(_ key: Data, with identifier: String) throws { try base.updateKey(key, with: identifier) }
    func fetchKey(for identifier: String) throws -> Data { try base.fetchKey(for: identifier) }
    func checkKey(for identifier: String) throws -> Bool { try base.checkKey(for: identifier) }
    func allKeyIdentifiers() throws -> [String] { try base.allKeyIdentifiers() }
    func fetchStoredValue(for identifier: String) throws -> Data { try base.fetchStoredValue(for: identifier) }
    func replaceStoredValue(_ value: Data, for identifier: String) throws {
        try base.replaceStoredValue(value, for: identifier)
    }
}
