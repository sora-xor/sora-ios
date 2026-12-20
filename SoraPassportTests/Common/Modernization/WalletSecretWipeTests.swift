// Copyright (c) 2026, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IrohaCrypto
import SoraKeystore
import XCTest
@testable import SoraPassport

#if DEBUG || WALLET_TESTING

/// Where a wipe's zeros land. `Data` is copy-on-write: zeroing a value whose
/// buffer another value holds zeroes a fresh copy and leaves the secret where
/// it was; so does, up to iOS 26, zeroing a value whose buffer came from
/// Objective-C (`WalletSecretWipe`).
final class WalletSecretWipeTests: XCTestCase {
    private static let secretBytes: [UInt8] = (0..<32).map { 0xA0 &+ UInt8($0) }
    private static let pin = "246810"

    /// What the seal's own wipes (the plain copy it makes to check an
    /// envelope) reported, through SoraKeystore's observer.
    private final class SealRecorder {
        private let lock = NSLock()
        private var recorded: [WalletSecretWipe.Event] = []
        var events: [WalletSecretWipe.Event] { lock.lock(); defer { lock.unlock() }; return recorded }
        func append(_ event: WalletSecretWipe.Event) { lock.lock(); recorded.append(event); lock.unlock() }
        func reset() { lock.lock(); recorded = []; lock.unlock() }
    }

    private let sealRecorder = SealRecorder()

    #if DEBUG
    /// SoraKeystore reports its own wipes (`KeychainSealWipe`) in Debug only.
    private static let sealObserved = true
    #else
    private static let sealObserved = false
    #endif

    /// Collects observer events; outlives any wipe still being reported.
    private final class Recorder {
        private let lock = NSLock()
        private var recorded: [WalletSecretWipe.Event] = []
        var events: [WalletSecretWipe.Event] {
            get { lock.lock(); defer { lock.unlock() }; return recorded }
            set { lock.lock(); recorded = newValue; lock.unlock() }
        }
        func append(_ event: WalletSecretWipe.Event) { lock.lock(); recorded.append(event); lock.unlock() }
    }

    private let recorder = Recorder()
    private var events: [WalletSecretWipe.Event] {
        get { recorder.events }
        set { recorder.events = newValue }
    }
    /// Lengths of the wipes that erased a secret in place.
    private var erasedInPlace: [Int] { events.filter { $0.inPlace && $0.erased }.map(\.count) }

    override func setUp() {
        super.setUp()
        events = []
        WalletSecretWipe.observer = { [recorder] in recorder.append($0) }
        sealRecorder.reset()
        #if DEBUG
        KeychainSealWipe.observer = { [sealRecorder] count, inPlace, erased in
            sealRecorder.append(.init(count: count, inPlace: inPlace, erased: erased))
        }
        #endif
    }

    override func tearDown() {
        WalletSecretWipe.observer = nil
        #if DEBUG
        KeychainSealWipe.observer = nil
        #endif
        super.tearDown()
    }

    /// Wipes that erased a secret but landed on a copy: the secret stayed.
    private var missed: [WalletSecretWipe.Event] { events.filter { $0.erased && !$0.inPlace } }

    /// Where the value's bytes are, as a number: compared, never dereferenced.
    private static func address(_ data: Data) -> UInt {
        data.withUnsafeBytes { UInt(bitPattern: $0.baseAddress) }
    }

    // MARK: - The primitive

    func testWipeZeroesTheOnlyHolderInPlace() {
        var secret = Data(Self.secretBytes)
        let before = Self.address(secret)
        WalletSecretWipe.wipe(&secret)
        XCTAssertEqual(Self.address(secret), before, "the same buffer")
        XCTAssertEqual(secret, Data(count: 32))
        XCTAssertEqual(events, [.init(count: 32, inPlace: true, erased: true)])

        var optional: Data? = Data(Self.secretBytes)
        let optionalBefore = optional.map(Self.address)
        WalletSecretWipe.wipe(&optional)
        XCTAssertEqual(optional.map(Self.address), optionalBefore, "the same buffer")
        XCTAssertEqual(optional, Data(count: 32))
        XCTAssertEqual(erasedInPlace, [32, 32])
    }

    /// A copy elsewhere keeps its bytes: a wipe can never change a key that
    /// another value (a keystore, a caller, a pending write) still reads.
    func testWipeNeverChangesBytesAnotherValueHolds() {
        let original = Data(Self.secretBytes)
        var alias = original
        XCTAssertEqual(Self.address(alias), Self.address(original), "one shared buffer")
        WalletSecretWipe.wipe(&alias)
        XCTAssertEqual(Array(original), Self.secretBytes)
        XCTAssertEqual(alias, Data(count: 32))
        XCTAssertEqual(events, [.init(count: 32, inPlace: false, erased: true)])
    }

    func testWipeOfASliceZeroesOnlyItsOwnRange() {
        var slice = Data((0..<64).map { UInt8($0) | 0x80 })[32..<64]
        XCTAssertEqual(slice.startIndex, 32)
        WalletSecretWipe.wipe(&slice)
        XCTAssertEqual(slice.startIndex, 32)
        XCTAssertEqual(Array(slice), [UInt8](repeating: 0, count: 32))
        var empty = Data()
        WalletSecretWipe.wipe(&empty)
        var absent: Data?
        WalletSecretWipe.wipe(&absent)
        XCTAssertEqual(events.count, 1)
    }

    /// Bytes bridged from Objective-C, with no other Swift holder. Up to
    /// iOS 26 the wipe zeroes a copy and the Objective-C object keeps the
    /// secret. From iOS 27 the zeros land in the Objective-C object's own
    /// buffer, which every other holder of that object reads too. Either way
    /// the observer says which: `inPlace` is true exactly when the object's
    /// bytes are gone. So an owner wipes bridged bytes only when nothing that
    /// is still used holds the same Objective-C object, and the app keeps its
    /// own secrets in buffers Swift allocated (Keychain reads, decoded
    /// journals, opened envelopes).
    func testBridgedObjectiveCBytesAreZeroedInTheObjectOrInACopyNeverBoth() {
        let object = NSData(bytes: Self.secretBytes, length: Self.secretBytes.count)
        var bridged = object as Data
        WalletSecretWipe.wipe(&bridged)
        XCTAssertEqual(bridged, Data(count: 32))
        let objectBytes = [UInt8](unsafeUninitializedCapacity: object.length) { buffer, count in
            object.getBytes(buffer.baseAddress!, length: object.length)
            count = object.length
        }
        let objectWasZeroed = objectBytes == [UInt8](repeating: 0, count: 32)
        XCTAssertTrue(objectWasZeroed || objectBytes == Self.secretBytes)
        XCTAssertEqual(events, [.init(count: 32, inPlace: objectWasZeroed, erased: true)])
        if #available(iOS 27, *) {} else { XCTAssertFalse(objectWasZeroed, "iOS 26 and earlier copy") }
    }

    /// A new wallet's phrase stays on screen while its keys are saved and
    /// wiped. Whatever a wipe does to bridged bytes on this iOS, the phrase
    /// object the owner is reading keeps its words and its entropy, and
    /// gives the same wallet again.
    func testSavingANewWalletLeavesThePhraseOnScreenIntact() throws {
        let keys = CopyingKeychain(), gate = Self.gate()
        let onScreen = try IRMnemonicCreator(language: .english).randomMnemonic(.entropy128)
        let words = onScreen.toString(), entropy = Array(onScreen.entropy())
        XCTAssertTrue(entropy.contains { $0 != 0 })
        let prepared = try Self.prepare(keys: keys, gate: gate, type: .sr25519, path: "", mnemonic: onScreen)
        try AccountOperationFactory(keystore: keys, recoveryGate: gate).persistPreparedAccount(prepared)
        XCTAssertFalse(events.isEmpty)
        XCTAssertEqual(onScreen.toString(), words)
        XCTAssertEqual(Array(onScreen.entropy()), entropy)
        XCTAssertEqual(Array(try keys.fetchKey(for: KeystoreTag.entropyTagForAddress(prepared.account.address))),
                       entropy)
        let again = try Self.prepare(keys: CopyingKeychain(), gate: gate, type: .sr25519, path: "", mnemonic: onScreen)
        XCTAssertEqual(again.account.address, prepared.account.address)
        again.discard()
        XCTAssertEqual(Array(onScreen.entropy()), entropy)
    }

    /// A key read back from the Keychain is the Keychain's copy, never an
    /// alias of the Objective-C key object the bytes first came from: wiping
    /// the read leaves that object, and the stored item, as they were.
    func testAKeychainReadIsNeverAnAliasOfTheKeyObjectItCameFrom() throws {
        let keypair = try SNKeyFactory().createKeypair(fromSeed: Data(Self.secretBytes))
        let expected = Array(keypair.privateKey().rawData())
        XCTAssertEqual(expected.count, 64)
        let keychain = Keychain()
        let tag = "wallet-secret-wipe-alias-\(UUID().uuidString)"
        try keychain.addKey(keypair.privateKey().rawData(), with: tag)
        defer { XCTAssertNoThrow(try keychain.deleteKey(for: tag)) }
        var read = try keychain.fetchKey(for: tag)
        WalletSecretWipe.wipe(&read)
        XCTAssertEqual(events, [.init(count: 64, inPlace: true, erased: true)])
        XCTAssertEqual(Array(keypair.privateKey().rawData()), expected)
        XCTAssertEqual(Array(try keychain.fetchKey(for: tag)), expected)
    }

    // MARK: - Keychain reads

    /// `Keychain.fetchKey` hands back a buffer Swift owns, so the reader's
    /// wipe zeroes the bytes it read; the Keychain item is unchanged.
    func testKeychainReadIsZeroedInPlaceAndTheItemIsUnchanged() throws {
        let keychain = Keychain()
        let tag = "wallet-secret-wipe-test-\(UUID().uuidString)"
        try keychain.addKey(Data(Self.secretBytes), with: tag)
        defer { XCTAssertNoThrow(try keychain.deleteKey(for: tag)) }
        var read = try keychain.fetchKey(for: tag)
        XCTAssertEqual(Array(read), Self.secretBytes)
        let before = Self.address(read)
        WalletSecretWipe.wipe(&read)
        XCTAssertEqual(Self.address(read), before, "the same buffer")
        XCTAssertEqual(read, Data(count: 32))
        XCTAssertEqual(events, [.init(count: 32, inPlace: true, erased: true)])
        XCTAssertEqual(Array(try keychain.fetchKey(for: tag)), Self.secretBytes)
    }

    func testKeychainReadReturnsExactlyTheStoredBytes() throws {
        let keychain = Keychain()
        for length in [1, 4, 6, 14, 15, 16, 32, 64, 96, 4096] {
            let tag = "wallet-secret-wipe-length-\(length)-\(UUID().uuidString)"
            let value = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
            try keychain.addKey(value, with: tag)
            defer { XCTAssertNoThrow(try keychain.deleteKey(for: tag)) }
            XCTAssertEqual(try keychain.fetchKey(for: tag), value, "\(length) bytes")
            XCTAssertEqual(try keychain.loadIfKeyExists(tag), value, "\(length) bytes")
        }
        // An empty item, where the Keychain accepts one, reads back empty.
        let emptyTag = "wallet-secret-wipe-empty-\(UUID().uuidString)"
        if (try? keychain.addKey(Data(), with: emptyTag)) != nil {
            defer { XCTAssertNoThrow(try keychain.deleteKey(for: emptyTag)) }
            XCTAssertEqual(try keychain.fetchKey(for: emptyTag), Data())
        }
        XCTAssertThrowsError(try keychain.fetchKey(for: "wallet-secret-wipe-absent-\(UUID().uuidString)"))
    }

    // MARK: - Credential repair

    func testRepairZeroesItsDecodedJournalKeysInPlace() throws {
        let fixture = RepairFixture(keys: CopyingKeychain())
        try assertRepairZeroesItsKeysInPlace(fixture, account: try fixture.account())
    }

    /// The same over the simulator's real Keychain, as on a phone.
    func testRepairOverTheRealKeychainZeroesItsKeysInPlace() throws {
        let keys = RealKeychainProbe()
        defer { XCTAssertEqual(keys.removeCreated(), []) }
        let fixture = RepairFixture(keys: keys)
        let account = try fixture.account()
        try keys.skipUnlessAbsent(RepairFixture.tags(for: account) + [
            KeystoreTag.pincode.rawValue, WalletCredentialRepair.pendingTag, WalletOwnerPIN.rotationTag,
            WalletOwnerPIN.appThrottleTag, WalletOwnerPIN.setupPrefix + account.address,
            account.address + WalletOwnerPIN.throttleSuffix
        ])
        try assertRepairZeroesItsKeysInPlace(fixture, account: account)
    }

    /// The same with every item sealed and the PIN stored as its verifier,
    /// as an installation is after the seal conversion: the journal is then a
    /// version 2 intent, and every key the repair reads is an opened envelope.
    func testRepairOfSealedKeysZeroesItsDecodedJournalKeysInPlace() throws {
        let fixture = RepairFixture(keys: SealingKeystore(base: CopyingKeychain(), sealing: SecureEnclaveValueSeal.forTests()),
                                    pinIsVerifier: true)
        try assertRepairZeroesItsKeysInPlace(fixture, account: try fixture.account())
        if Self.sealObserved {
            XCTAssertFalse(sealRecorder.events.isEmpty)
            XCTAssertFalse(sealRecorder.events.contains { !$0.inPlace }, "\(sealRecorder.events)")
        }
    }

    /// The journal holds each item's original and replacement; `originals`
    /// holds what was read. Both are zeroed in place (16-byte entropy,
    /// 32-byte seed, 64-byte secret), and so is the journal's own text, which
    /// holds all of them once more: as encoded, as read back after each
    /// write, and as read to resume. The prepared account's own sr25519 key
    /// and entropy come from IrohaCrypto: up to iOS 26 their wipes can only
    /// zero copies.
    private func assertRepairZeroesItsKeysInPlace(_ fixture: RepairFixture, account: AccountItem,
                                                  file: StaticString = #filePath, line: UInt = #line) throws {
        try fixture.breakAccount(account)
        events = []
        XCTAssertEqual(try fixture.repair(account), .repaired, file: file, line: line)
        try fixture.assertWorking(account, file: file, line: line)
        let erased = erasedInPlace
        XCTAssertGreaterThanOrEqual(erased.filter { $0 == 16 }.count, 3, "\(events)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(erased.filter { $0 == 32 }.count, 3, "\(events)", file: file, line: line)
        XCTAssertGreaterThanOrEqual(erased.filter { $0 == 64 }.count, 1, "\(events)", file: file, line: line)
        // Nothing else in a repair is as long as its journal.
        let journal = try XCTUnwrap(events.map(\.count).max(), file: file, line: line)
        XCTAssertGreaterThan(journal, 500, file: file, line: line)
        XCTAssertGreaterThanOrEqual(erased.filter { $0 == journal }.count, 4, "\(events)", file: file, line: line)
        XCTAssertFalse(missed.contains { $0.count == journal }, "\(events)", file: file, line: line)
    }

    /// A keystore that keeps the very buffers it was given (as the in-memory
    /// one does) keeps them intact: the repair's wipes zero copies instead.
    func testRepairNeverZeroesBuffersAKeystoreStillHolds() throws {
        let fixture = RepairFixture(keys: InMemoryKeychain())
        let account = try fixture.account()
        try fixture.breakAccount(account)
        XCTAssertEqual(try fixture.repair(account), .repaired)
        try fixture.assertWorking(account)
        XCTAssertTrue(events.contains { $0.count == 64 && $0.erased && !$0.inPlace }, "\(events)")
    }

    // MARK: - New wallets, signing, export

    private static func gate() -> WalletRecoveryCapabilityGate {
        WalletRecoveryCapabilityGate(settings: InMemorySettingsManager(), unresolvedMigrationJournal: { false },
            unresolvedWalletCommitJournal: { false }, credentialRepairPending: { false })
    }

    private static func prepare(keys: KeystoreProtocol, gate: WalletRecoveryCapabilityGate,
                                type: CryptoType, path: String,
                                mnemonic supplied: IRMnemonicProtocol? = nil) throws -> PreparedAccount {
        let mnemonic = try supplied ?? IRMnemonicCreator(language: .english).mnemonic(fromList:
            "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about")
        let operation = AccountOperationFactory(keystore: keys, recoveryGate: gate).prepareAccountOperation(
            request: AccountCreationRequest(username: "Wipe fixture", type: .sora, derivationPath: path,
                                            cryptoType: type), mnemonic: mnemonic)
        operation.start()
        return try XCTUnwrap(operation.result).get()
    }

    /// The seed is the one Swift-allocated buffer a new wallet holds (its
    /// sr25519 key and entropy come from IrohaCrypto, see above).
    func testSavingANewWalletZeroesItsSeedInPlace() throws {
        let keys = CopyingKeychain(), gate = Self.gate()
        let prepared = try Self.prepare(keys: keys, gate: gate, type: .sr25519, path: "//wipe")
        try AccountOperationFactory(keystore: keys, recoveryGate: gate).persistPreparedAccount(prepared)
        XCTAssertTrue(erasedInPlace.contains(32), "\(events)")
        XCTAssertNotNil(try LegacySoraSecretResolver.resolve(account: prepared.account, keystore: keys,
                                                             recoveryGate: gate))
        XCTAssertEqual(try keys.fetchSeedForAddress(prepared.account.address)?.count, 32)
    }

    func testSigningZeroesTheReadSecretInPlace() throws {
        try assertSavingAndSigningZeroTheirKeysInPlace(keys: CopyingKeychain())
    }

    /// With the key sealed, each read is an opened envelope: a plain copy of
    /// its own, zeroed in place like any other read.
    func testSigningWithASealedKeyZeroesEachOpenedCopyInPlace() throws {
        try assertSavingAndSigningZeroTheirKeysInPlace(
            keys: SealingKeystore(base: CopyingKeychain(), sealing: SecureEnclaveValueSeal.forTests()))
        if Self.sealObserved {
            XCTAssertTrue(sealRecorder.events.contains { $0.count == 64 && $0.erased }, "\(sealRecorder.events)")
            XCTAssertFalse(sealRecorder.events.contains { !$0.inPlace }, "\(sealRecorder.events)")
        }
    }

    /// The same with the envelopes in the simulator's real Keychain.
    func testSigningWithASealedKeyInTheRealKeychainZeroesEachOpenedCopyInPlace() throws {
        let probe = RealKeychainProbe()
        defer { XCTAssertEqual(probe.removeCreated(), []) }
        try assertSavingAndSigningZeroTheirKeysInPlace(
            keys: SealingKeystore(base: probe, sealing: SecureEnclaveValueSeal.forTests()), probe: probe)
        if Self.sealObserved {
            XCTAssertFalse(sealRecorder.events.contains { !$0.inPlace }, "\(sealRecorder.events)")
        }
    }

    /// The same over the simulator's real Keychain, as on a phone.
    func testSigningOverTheRealKeychainZeroesTheReadSecretInPlace() throws {
        let keys = RealKeychainProbe()
        defer { XCTAssertEqual(keys.removeCreated(), []) }
        try assertSavingAndSigningZeroTheirKeysInPlace(keys: keys)
    }

    /// Saving erases the seed in place; each signature erases both key reads
    /// (the identity check's and the signing one) in place.
    private func assertSavingAndSigningZeroTheirKeysInPlace(keys: KeystoreProtocol,
                                                            probe: RealKeychainProbe? = nil) throws {
        let gate = Self.gate()
        let prepared = try Self.prepare(keys: keys, gate: gate, type: .sr25519, path: "")
        try (probe ?? (keys as? RealKeychainProbe))?.skipUnlessAbsent(RepairFixture.tags(for: prepared.account))
        events = []
        try AccountOperationFactory(keystore: keys, recoveryGate: gate).persistPreparedAccount(prepared)
        XCTAssertTrue(erasedInPlace.contains(32), "saving: \(events)")
        let account = prepared.account.replacingSelection(true)
        let snapshot = WalletNetworkSnapshot(schemaVersion: 1, selectedWalletId: account.address,
            wallets: [.init(id: account.address, displayName: "Fixture", existingSoraAddress: account.address,
                            secretSource: .mnemonicEntropy)],
            accounts: [.init(walletId: account.address, networkId: .sora2, derivationVersion: 0,
                             publicKey: account.publicKeyData, address: account.address)],
            createdAt: Date(timeIntervalSince1970: 1))
        let signer = SigningWrapper(keystore: keys, account: account,
            lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: gate), recoveryGate: gate,
            selectedAccount: { account }, networkSnapshot: { snapshot }, isWatchOnly: { _ in false })
        events = []
        let message = Data("secret wipe".utf8)
        let signature = try signer.sign(message)
        XCTAssertEqual(erasedInPlace.filter { $0 == 64 }.count, 2, "signing: \(events)")
        XCTAssertFalse(events.contains { $0.erased && !$0.inPlace }, "signing: \(events)")
        let secret = try XCTUnwrap(LegacySoraSecretResolver.resolve(account: account, keystore: keys,
                                                                    recoveryGate: gate))
        XCTAssertNoThrow(try Sora2SignatureVerifier.verify(signature: signature, originalData: message,
                                                           secretKey: secret, account: account))
    }

    func testEd25519ExportZeroesTheReadSecretInPlace() throws {
        let keys = CopyingKeychain(), gate = Self.gate()
        let prepared = try Self.prepare(keys: keys, gate: gate, type: .ed25519, path: "")
        try AccountOperationFactory(keystore: keys, recoveryGate: gate).persistPreparedAccount(prepared)
        let stored = try XCTUnwrap(keys.fetchSecretKeyForAddress(prepared.account.address))
        events = []
        let exported = try KeystoreExportWrapper(keystore: keys).export(accounts: [prepared.account], password: nil)
        XCTAssertFalse(exported.isEmpty)
        XCTAssertTrue(erasedInPlace.contains(stored.count), "\(events)")
        XCTAssertEqual(try keys.fetchSecretKeyForAddress(prepared.account.address), stored)
    }

    // MARK: - Sealed values (Secure Enclave seal)

    private static func patterned(_ length: Int) -> Data {
        Data((0..<length).map { UInt8(truncatingIfNeeded: $0) | 0x80 })
    }

    /// Sealing a value opens the new envelope once to check it. That second
    /// plain copy of the secret is zeroed in place before the write returns.
    func testSealingAValueLeavesNoPlainCopyBehind() throws {
        guard Self.sealObserved else { throw XCTSkip("SoraKeystore reports its wipes in Debug only") }
        let seal = SecureEnclaveValueSeal.forTests()
        let keys = SealingKeystore(base: CopyingKeychain(), sealing: seal)
        // Makes and proves the wrapping key; its probe value is no secret.
        XCTAssertNotNil(try seal.wrappingKey())
        sealRecorder.reset()
        for length in [16, 32, 64, 700] {
            let tag = "wipe-\(length)-secretKey"
            try keys.addKey(Self.patterned(length), with: tag)
            // Each write proves the key again first: its 20-byte probe is no
            // secret, and is wiped all the same.
            let probe = Data("SORA seal round trip".utf8).count
            XCTAssertEqual(sealRecorder.events.filter { $0.count != probe },
                           [.init(count: length, inPlace: true, erased: true)], "\(length) bytes")
            XCTAssertTrue(sealRecorder.events.allSatisfy { $0.inPlace && $0.erased }, "\(length) bytes")
            sealRecorder.reset()
            XCTAssertTrue(KeychainValueSeal.isSealed(try keys.fetchStoredValue(for: tag)))
            XCTAssertEqual(try keys.fetchKey(for: tag), Self.patterned(length))
        }
        // Nothing is sealed, so nothing is opened, for an item outside the seal.
        try keys.addKey(Self.patterned(32), with: "wipe-not-covered")
        XCTAssertEqual(sealRecorder.events, [])
    }

    /// An opened envelope is a plain copy of its own, in a buffer Swift
    /// allocated: its reader's wipe zeroes it in place and the item still opens.
    func testAnOpenedSealedValueIsZeroedInPlaceByItsReader() throws {
        try assertAnOpenedSealedValueIsZeroedInPlace(base: CopyingKeychain())
    }

    /// The same with the envelope in the simulator's real Keychain.
    func testAnOpenedSealedValueFromTheRealKeychainIsZeroedInPlaceByItsReader() throws {
        let probe = RealKeychainProbe()
        defer { XCTAssertEqual(probe.removeCreated(), []) }
        try assertAnOpenedSealedValueIsZeroedInPlace(base: probe)
    }

    private func assertAnOpenedSealedValueIsZeroedInPlace(base: KeystoreProtocol) throws {
        let keys = SealingKeystore(base: base, sealing: SecureEnclaveValueSeal.forTests())
        for length in [16, 32, 64, 96, 700] {
            let tag = "wipe-\(UUID().uuidString)-secretKey"
            try keys.addKey(Self.patterned(length), with: tag)
            XCTAssertTrue(KeychainValueSeal.isSealed(try keys.fetchStoredValue(for: tag)))
            events = []
            var read = try keys.fetchKey(for: tag)
            XCTAssertEqual(read, Self.patterned(length))
            WalletSecretWipe.wipe(&read)
            XCTAssertEqual(events, [.init(count: length, inPlace: true, erased: true)], "\(length) bytes")
            XCTAssertEqual(try keys.fetchKey(for: tag), Self.patterned(length))
        }
    }

    /// The startup conversion of what an earlier version stored in the clear.
    func testTheSealConversionZeroesEveryPlainCopyItReads() throws {
        try assertTheSealConversionZeroesEveryPlainCopy(base: CopyingKeychain(), probe: nil)
    }

    /// The same over the simulator's real Keychain, as on a phone.
    func testTheSealConversionOverTheRealKeychainZeroesEveryPlainCopyItReads() throws {
        let probe = RealKeychainProbe()
        defer { XCTAssertEqual(probe.removeCreated(), []) }
        try probe.skipUnlessAbsent([KeystoreTag.pincode.rawValue, WalletCredentialRepair.pendingTag,
                                    WalletOwnerPIN.rotationTag])
        try assertTheSealConversionZeroesEveryPlainCopy(base: probe, probe: probe)
    }

    /// Each plain item is read (`plain`), opened from its new envelope before
    /// the replacement, re-read under the write lock and read back opened:
    /// four plain copies, each zeroed in place, plus the copy the envelope's
    /// own check makes. The stored PIN is replaced by its verifier the same
    /// way. On the next launch every envelope is opened once, and that copy
    /// is zeroed in place too.
    private func assertTheSealConversionZeroesEveryPlainCopy(base: KeystoreProtocol,
                                                             probe: RealKeychainProbe?) throws {
        let address = "wipe" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let items: [(tag: String, value: Data)] = [
            (KeystoreTag.entropyTagForAddress(address), Self.patterned(16)),
            (KeystoreTag.seedTagForAddress(address), Self.patterned(32)),
            (KeystoreTag.secretKeyTagForAddress(address), Self.patterned(64)),
            (KeystoreTag.deriviationTagForAddress(address), Data("//a-derivation-path///with-a-password-in-it".utf8)),
        ]
        try probe?.skipUnlessAbsent(items.map(\.tag))
        for item in items { try base.addKey(item.value, with: item.tag) }
        try base.addKey(Data(Self.pin.utf8), with: KeystoreTag.pincode.rawValue)
        let seal = SecureEnclaveValueSeal.forTests()
        let keys = SealingKeystore(base: base, sealing: seal)
        let gate = Self.gate()
        XCTAssertNotNil(try seal.wrappingKey())
        events = []
        sealRecorder.reset()

        let first = WalletSecretSealMigration.run(keystore: keys, seal: seal, settings: InMemorySettingsManager(),
                                                  lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: gate))
        XCTAssertEqual(first.sealed, items.count)
        XCTAssertEqual(first.failed + first.unreadable, 0)
        XCTAssertTrue(first.pinConverted)
        XCTAssertEqual(missed, [], "a plain copy was left behind: \(events)")
        for item in items {
            XCTAssertGreaterThanOrEqual(erasedInPlace.filter { $0 == item.value.count }.count, 4,
                                        "\(item.value.count) bytes: \(events)")
            if Self.sealObserved {
                XCTAssertTrue(sealRecorder.events.contains(.init(count: item.value.count, inPlace: true, erased: true)),
                              "\(item.value.count) bytes: \(sealRecorder.events)")
            }
            XCTAssertTrue(KeychainValueSeal.isSealed(try keys.fetchStoredValue(for: item.tag)))
            XCTAssertEqual(try keys.fetchKey(for: item.tag), item.value)
        }
        if Self.sealObserved {
            XCTAssertFalse(sealRecorder.events.contains { !$0.inPlace }, "\(sealRecorder.events)")
        }
        // The stored PIN (6 bytes) and its verifier's text (the only value
        // here longer than 80 bytes: encoded, opened, read back).
        XCTAssertTrue(erasedInPlace.contains(Self.pin.utf8.count), "\(events)")
        XCTAssertGreaterThanOrEqual(erasedInPlace.filter { $0 > 80 }.count, 3, "\(events)")
        guard case let .verifier(verifier)? = try WalletPINRecord.load(keys) else {
            return XCTFail("The PIN is still stored as itself")
        }
        XCTAssertTrue(try verifier.matches(Self.pin))

        events = []
        let second = WalletSecretSealMigration.run(keystore: keys, seal: seal, settings: InMemorySettingsManager(),
                                                   lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: gate))
        XCTAssertEqual(second.sealed, 0)
        XCTAssertEqual(second.alreadySealed, items.count + 1)
        XCTAssertEqual(second.failed + second.unreadable, 0)
        XCTAssertEqual(missed, [], "\(events)")
        for item in items {
            XCTAssertTrue(erasedInPlace.contains(item.value.count), "\(item.value.count) bytes: \(events)")
            XCTAssertEqual(try keys.fetchKey(for: item.tag), item.value)
        }
    }

    /// Before this installation's first wrapping key is made, the seal checks
    /// that no item is an envelope already. On an installation that stored
    /// everything in the clear that check reads every secret: each read is
    /// zeroed in place, and nothing stored changes.
    func testTheFirstKeyCheckZeroesEveryPlainValueItReads() throws {
        let address = "wipe" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let items: [(tag: String, value: Data)] = [
            (KeystoreTag.entropyTagForAddress(address), Self.patterned(16)),
            (KeystoreTag.seedTagForAddress(address), Self.patterned(32)),
            (KeystoreTag.secretKeyTagForAddress(address), Self.patterned(64)),
        ]
        let base = CopyingKeychain()
        for item in items { try base.addKey(item.value, with: item.tag) }
        var keys: SealingKeystore?
        let seal = SecureEnclaveValueSeal(store: InMemoryWrappingKeyStore(), keys: SoftwareWrappingKeys(),
                                          covers: WalletSecretSealPolicy.covers,
                                          hasSealedValues: { try keys.map { try WalletSecretSealPolicy.hasSealedValues(in: $0) } ?? true })
        keys = SealingKeystore(base: base, sealing: seal)
        events = []
        XCTAssertNotNil(try seal.wrappingKey(), "no envelope yet, so a key is made")
        XCTAssertEqual(missed, [], "\(events)")
        for item in items {
            XCTAssertTrue(erasedInPlace.contains(item.value.count), "\(item.value.count) bytes: \(events)")
            XCTAssertEqual(try base.fetchKey(for: item.tag), item.value)
        }
    }

    /// The PIN screen reads the PIN record before any input: what it read
    /// (the opened verifier record) is zeroed in place.
    func testReadingThePINRecordZeroesTheOpenedRecordInPlace() throws {
        let keys = SealingKeystore(base: CopyingKeychain(), sealing: SecureEnclaveValueSeal.forTests())
        try WalletOwnerPIN.storeVerifier(try WalletPINVerifier(pin: Self.pin), keystore: keys, provenBy: Self.pin)
        XCTAssertTrue(KeychainValueSeal.isSealed(try keys.fetchStoredValue(for: KeystoreTag.pincode.rawValue)))
        events = []
        guard case let .verifier(verifier)? = try WalletPINRecord.load(keys) else {
            return XCTFail("No verifier was stored")
        }
        XCTAssertEqual(verifier.digits, 6)
        XCTAssertEqual(events.count, 1, "\(events)")
        XCTAssertEqual(missed, [])
        XCTAssertEqual(erasedInPlace.count, 1)
        XCTAssertTrue(try verifier.matches(Self.pin))
    }
}

/// The simulator's real Keychain. It only ever changes or removes items it
/// created itself, and lists only those.
private final class RealKeychainProbe: KeystoreProtocol, KeystoreStoredValueAccess {
    private struct NotCreatedHere: Error { let tag: String }
    private let keychain = Keychain()
    private var created: [String] = []

    // Raw legacy and already-sealed fixtures use isolated physical tags.
    // SealingKeystore still sees the logical wallet tags and enforces their policy.
    private let namespace = UUID().uuidString
    private func physical(_ tag: String) -> String {
        namespace + "." + Data(tag.utf8).base64EncodedString()
    }

    /// Skip if any physical test tag already exists.
    func skipUnlessAbsent(_ tags: [String]) throws {
        for tag in tags where try keychain.checkKey(for: physical(tag)) {
            throw XCTSkip("The host Keychain already holds \(tag)")
        }
    }
    func addKey(_ key: Data, with identifier: String) throws {
        let existed = try keychain.checkKey(for: physical(identifier))
        try keychain.addKey(key, with: physical(identifier))
        if !existed { created.append(identifier) }
    }
    func updateKey(_ key: Data, with identifier: String) throws {
        guard created.contains(identifier) else { throw NotCreatedHere(tag: identifier) }
        try keychain.updateKey(key, with: physical(identifier))
    }
    /// The stored bytes as they are: no seal is installed in unit tests, and
    /// a test that seals wraps this probe in a `SealingKeystore`.
    func fetchKey(for identifier: String) throws -> Data { try keychain.fetchStoredValue(for: physical(identifier)) }
    func fetchStoredValue(for identifier: String) throws -> Data { try keychain.fetchStoredValue(for: physical(identifier)) }
    func replaceStoredValue(_ value: Data, for identifier: String) throws {
        guard created.contains(identifier) else { throw NotCreatedHere(tag: identifier) }
        try keychain.replaceStoredValue(value, for: physical(identifier))
    }
    func checkKey(for identifier: String) throws -> Bool { try keychain.checkKey(for: physical(identifier)) }
    func allKeyIdentifiers() throws -> [String] {
        let stored = Set(try keychain.allKeyIdentifiers())
        return created.filter { stored.contains(physical($0)) }
    }
    func deleteKey(for identifier: String) throws {
        guard created.contains(identifier) else { throw NotCreatedHere(tag: identifier) }
        try keychain.deleteKey(for: physical(identifier))
        created.removeAll { $0 == identifier }
    }
    /// Removes what this probe created; returns the tags it could not remove.
    func removeCreated() -> [String] {
        let failed = created.filter { (try? keychain.deleteKey(for: physical($0))) == nil }
        created = []
        return failed
    }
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

/// A wallet whose direct key no longer proves its address, repaired from its
/// phrase (as in WalletCredentialRepairTests).
private final class RepairFixture {
    let keys: KeystoreProtocol
    let settings = InMemorySettingsManager()
    lazy var gate = WalletRecoveryCapabilityGate(settings: settings,
        unresolvedMigrationJournal: { false }, unresolvedWalletCommitJournal: { false },
        credentialRepairPending: { [keys] in try keys.checkKey(for: WalletCredentialRepair.pendingTag) })
    lazy var service = WalletCredentialRepair(keystore: keys, settings: settings, recoveryGate: gate,
        lifecycleCoordinator: WalletLifecycleCoordinator(recoveryGate: gate), activeSnapshot: { nil })
    /// A BIP-39 test vector with non-zero entropy (0x7f…), so every wipe of
    /// it erases something.
    private let phrase = "legal winner thank year wave sausage worth useful legal winner thank yellow"

    /// The PIN stored as its verifier (after the seal conversion) instead of
    /// as itself (App Store 3.9.4 and earlier).
    private let pinIsVerifier: Bool

    init(keys: KeystoreProtocol, pinIsVerifier: Bool = false) {
        self.keys = keys
        self.pinIsVerifier = pinIsVerifier
    }

    static func tags(for account: AccountItem) -> [String] {
        [KeystoreTag.secretKeyTagForAddress(account.address), KeystoreTag.entropyTagForAddress(account.address),
         KeystoreTag.seedTagForAddress(account.address), KeystoreTag.deriviationTagForAddress(account.address),
         account.address + WalletOwnerPIN.bindingSuffix]
    }

    /// The account the phrase derives; nothing is written.
    func account() throws -> AccountItem {
        let mnemonic = try IRMnemonicCreator(language: .english).mnemonic(fromList: phrase)
        let operation = AccountOperationFactory(keystore: keys, recoveryGate: gate)
            .prepareAccountOperation(request: AccountCreationRequest(username: "Wipe fixture", type: .sora,
                derivationPath: "//repair", cryptoType: .sr25519), mnemonic: mnemonic)
        operation.start()
        return try XCTUnwrap(operation.result).get().account
    }

    func breakAccount(_ account: AccountItem) throws {
        if pinIsVerifier {
            try WalletOwnerPIN.storeVerifier(try WalletPINVerifier(pin: "246810"), keystore: keys, provenBy: "246810")
        } else {
            try keys.saveKey(Data("246810".utf8), with: KeystoreTag.pincode.rawValue)
        }
        try keys.saveKey(Data([0xff]), with: KeystoreTag.secretKeyTagForAddress(account.address))
        try keys.saveKey(Data(repeating: 0x25, count: 16), with: KeystoreTag.entropyTagForAddress(account.address))
        try keys.saveKey(Data(repeating: 0x33, count: 32), with: KeystoreTag.seedTagForAddress(account.address))
        try keys.saveKey(Data("//old".utf8), with: KeystoreTag.deriviationTagForAddress(account.address))
        try keys.saveKey(try JSONEncoder().encode(WalletOwnerPIN.Binding(pin: "135790")),
                         with: account.address + WalletOwnerPIN.bindingSuffix)
    }

    func repair(_ account: AccountItem) throws -> WalletCredentialRepair.Result {
        let prepared = try service.prepare(account: account, source: .phrase, text: phrase,
                                           derivationPath: "//repair", backupPassword: "")
        return try service.repair(prepared: prepared, currentAccounts: { [account] },
                                  pin: "246810", explicitlyConfirmed: true)
    }

    func assertWorking(_ account: AccountItem, file: StaticString = #filePath, line: UInt = #line) throws {
        let secret = try XCTUnwrap(keys.fetchSecretKeyForAddress(account.address), file: file, line: line)
        XCTAssertEqual(secret.count, 64, file: file, line: line)
        XCTAssertNoThrow(try LegacySoraIdentityValidator.validateSigningSecret(address: account.address,
            publicKey: account.publicKeyData, cryptoType: account.cryptoType,
            networkType: account.networkType, secret: secret, recoveryGate: gate), file: file, line: line)
        XCTAssertFalse(try service.hasPendingRepair(), file: file, line: line)
        let owner = WalletOwnerPIN(keystore: keys, settings: settings, recoveryGate: gate)
        XCTAssertEqual(try owner.verifyRetained("246810", addresses: [account.address]), [account.address],
                       file: file, line: line)
    }
}

#endif
