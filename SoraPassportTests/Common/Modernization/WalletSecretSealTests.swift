// Copyright (c) 2026, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
@testable import SoraPassport
import SoraKeystore
import XCTest

/// The wrapping key record kept in memory, as the Keychain item holds it.
final class InMemoryWrappingKeyStore: WrappingKeyStoring {
    var record: Data?
    var refusesAdd = false
    private(set) var adds = 0

    func load() throws -> Data? { record }

    func add(_ record: Data) throws {
        guard !refusesAdd, self.record == nil else {
            throw KeychainSealError.wrappingKeyUnavailable(errSecDuplicateItem)
        }
        adds += 1
        self.record = record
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
    func testSimulatorKeychainRequiresAnInstalledSealForCoveredWrites() throws {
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
            func add() throws {
                try keychain.addKey(value, with: tag)
                created = true
            }

            KeychainValueSeal.installed = nil
            XCTAssertThrowsError(try add()) {
                XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
            }
            XCTAssertFalse(try keychain.checkKey(for: tag))
            guard !created else { return }
            let seal = SecureEnclaveValueSeal.forTests()
            KeychainValueSeal.installed = seal
            try add()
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

    // MARK: Wrapping key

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

    /// A stored key that does not open (an erased iPhone restored from its
    /// backup has a new Enclave, or a passing Enclave refusal): nothing new is
    /// sealed to it and nothing is written in the clear over its envelopes;
    /// covered writes and reads fail as Keychain errors, which every caller
    /// retries and none takes for a missing or mismatched key. Every record
    /// stays where it is.
    func testAStoredKeyThatDoesNotOpenChangesNothingAndFailsAsTheKeychainWould() throws {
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
        // Values that are not covered are written as always.
        XCTAssertNoThrow(try after.saveKey(Data("name".utf8), with: KeystoreTag.legacyUsername.rawValue))

        let outcome = WalletSecretSealMigration.run(keystore: after, seal: seal, settings: InMemorySettingsManager(),
            lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertEqual(outcome.key, "unproven")
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.seedTagForAddress(address)), envelope)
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

    /// Envelopes exist but their record is gone: no new key is made, because
    /// it would never open them and would hide that they are unreadable.
    func testNoNewKeyIsMadeOverEnvelopesWhoseKeyIsGone() throws {
        let tag = KeystoreTag.seedTagForAddress(address)
        let base = InMemoryKeychain()
        let original = SecureEnclaveValueSeal.forTests()
        let prior = try original.storedValue(for: Data([4]), identifier: tag)
        try base.addKey(prior, with: tag)
        let store = InMemoryWrappingKeyStore()
        let seal = SecureEnclaveValueSeal(store: store, keys: SoftwareWrappingKeys(),
                                          covers: WalletSecretSealPolicy.covers,
                                          hasSealedValues: { WalletSecretSealPolicy.hasSealedValues(in: base) })
        XCTAssertEqual(try seal.keyState(), .unavailable(.orphanedEnvelopes))
        XCTAssertNil(store.record)
        XCTAssertThrowsError(try seal.storedValue(for: Data([1, 2, 3]), identifier: tag)) {
            XCTAssertEqual($0 as? KeychainSealError, .wrappingKeyUnavailable(errSecNotAvailable))
        }
        let keystore = SealingKeystore(base: base, sealing: seal)
        XCTAssertThrowsError(try keystore.updateKey(Data([5]), with: tag)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        XCTAssertEqual(try base.fetchKey(for: tag), prior)
        XCTAssertNil(store.record)
    }

    func testMalformedWrappingRecordRefusesToStoreSecretsAndRemainsIntact() throws {
        let store = InMemoryWrappingKeyStore()
        store.record = Data([0])
        let seal = SecureEnclaveValueSeal.forTests(store: store)
        XCTAssertEqual(try seal.keyState(), .unavailable(.malformedRecord))
        XCTAssertThrowsError(try seal.storedValue(for: Data([1]), identifier: KeystoreTag.pincode.rawValue)) {
            XCTAssertEqual($0 as? KeychainSealError, .wrappingKeyUnavailable(errSecNotAvailable))
        }
        XCTAssertEqual(store.record, Data([0]))
        XCTAssertEqual(store.adds, 0)
    }

    func testAnEnvelopeThatDoesNotOpenIsReportedNeverRewritten() throws {
        let base = InMemoryKeychain()
        let other = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests())
        try other.saveEntropy(Data(repeating: 9, count: 16), address: address)
        let foreign = try base.fetchKey(for: KeystoreTag.entropyTagForAddress(address))
        let seal = SecureEnclaveValueSeal.forTests()
        let outcome = WalletSecretSealMigration.run(keystore: SealingKeystore(base: base, sealing: seal), seal: seal,
            settings: InMemorySettingsManager(),
            lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: isolatedGate()))
        XCTAssertEqual(outcome.unreadable, 1)
        XCTAssertEqual(outcome.sealed, 0)
        XCTAssertEqual(try base.fetchKey(for: KeystoreTag.entropyTagForAddress(address)), foreign)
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

    func testFailedCreationRefusesNewSecretsAndPreservesReadableLegacyValues() throws {
        let store = InMemoryWrappingKeyStore()
        let keys = SoftwareWrappingKeys { _, _ in throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed) }
        let base = InMemoryKeychain()
        let keystore = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests(store: store, keys: keys))
        let tag = KeystoreTag.secretKeyTagForAddress(address)
        let seed = KeystoreTag.seedTagForAddress(address)
        let legacy = Data(repeating: 1, count: 32)
        try base.addKey(legacy, with: seed)
        XCTAssertThrowsError(try keystore.addKey(Data(repeating: 2, count: 64), with: tag)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        XCTAssertFalse(try base.checkKey(for: tag))
        XCTAssertThrowsError(try keystore.updateKey(Data(repeating: 3, count: 32), with: seed)) {
            XCTAssertEqual(($0 as? KeystoreSystemError)?.status, errSecNotAvailable)
        }
        XCTAssertEqual(try base.fetchKey(for: seed), legacy)
        XCTAssertEqual(try keystore.fetchSeedForAddress(address), legacy)
        let name = KeystoreTag.legacyUsername.rawValue
        try keystore.addKey(Data([4]), with: name)
        XCTAssertEqual(try base.fetchKey(for: name), Data([4]))
        XCTAssertNil(store.record)
    }

    func testAPassingEnclaveFailureDoesNotLeaveLaterValuesUnsealed() throws {
        let store = InMemoryWrappingKeyStore()
        var failures = 1
        let keys = SoftwareWrappingKeys { _, _ in
            guard failures > 0 else { return }
            failures -= 1
            throw KeychainSealError.wrappingKeyUnavailable(errSecAuthFailed)
        }
        let seal = SecureEnclaveValueSeal.forTests(store: store, keys: keys)
        let identifier = KeystoreTag.seedTagForAddress(address)
        XCTAssertThrowsError(try seal.storedValue(for: Data([7]), identifier: identifier)) {
            XCTAssertEqual($0 as? KeychainSealError, .wrappingKeyUnavailable(errSecNotAvailable))
        }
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
        XCTAssertThrowsError(try seal.storedValue(for: Data([7]), identifier: KeystoreTag.seedTagForAddress(address))) {
            XCTAssertEqual($0 as? KeychainSealError, .wrappingKeyUnavailable(errSecNotAvailable))
        }
        XCTAssertNil(store.record)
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

    func testSameValueRollbackReusesTheVerifiedEnvelope() throws {
        let seal = SecureEnclaveValueSeal.forTests()
        let old = Data("246810".utf8)
        let tag = KeystoreTag.pincode.rawValue
        let box = try seal.storedValue(for: old, identifier: tag)
        let item = MigrationItem(old, seal: seal, fault: .rawReadFailed)
        XCTAssertFalse(WalletSecretSealMigration.replaceVerified(tag, current: old, with: box,
                                                                 plain: old, keystore: item, seal: seal))
        XCTAssertEqual(item.requests, [box, box])
        XCTAssertEqual(try WalletPINRecord.load(item), .legacy("246810"))
    }

    func testInterruptedPINConversionRestoresThePriorPINUnderASeal() throws {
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
            XCTAssertEqual(item.requests.count, 2)
            XCTAssertTrue(item.requests.allSatisfy(KeychainValueSeal.isSealed))
            let proposed = try seal.open(XCTUnwrap(item.requests.first), identifier: tag)
            guard case let .verifier(verifier) = try WalletPINRecord.decode(proposed) else {
                return XCTFail("Expected the new PIN verifier")
            }
            XCTAssertTrue(try verifier.matches(pin))
            XCTAssertEqual(item.stored, try XCTUnwrap(item.requests.last))
            if prior == sealed { XCTAssertEqual(item.stored, sealed) }
            XCTAssertEqual(try WalletPINRecord.load(item), .legacy(pin))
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
        // The proposal opens. The software provider refuses the recovery-envelope check.
        var attempts = 0
        keys.beforeUse = { _, _ in
            attempts += 1
            if attempts > 1 { throw KeychainSealError.wrappingKeyUnavailable(errSecInteractionNotAllowed) }
        }
        assertAborted(stored: old, expected: old, proposal: box)
        XCTAssertEqual(attempts, 2)
    }

    /// One synthetic PIN item. Keep every attempted raw replacement, including refusals.
    private final class MigrationItem: KeystoreProtocol, KeystoreStoredValueAccess {
        enum Fault {
            case none, ignored, refused, appliedThenThrew, appliedThenUnknown
            case rawReadFailed, openedReadFailed, openedMismatch
        }
        private let tag = KeystoreTag.pincode.rawValue
        private let seal: SecureEnclaveValueSeal
        private let fault: Fault
        private(set) var stored: Data
        private(set) var requests: [Data] = []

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
