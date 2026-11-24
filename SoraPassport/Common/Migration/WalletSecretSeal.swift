// Copyright (c) 2026, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation
import IrohaCrypto
import SoraKeystore

/// Which Keychain items are sealed with the installation's Secure Enclave key
/// (design: sora_wallet/se-wrap-2026-11-23/DESIGN.md). Every wallet secret,
/// every record that holds one, the PIN verifier and the owner-PIN records.
/// Throttle counters, setup claims and the legacy user name are not secret.
enum WalletSecretSealPolicy {
    static let sealedSuffixes = ["-entropy", "-seed", "-secretKey", "-deriv", WalletOwnerPIN.bindingSuffix]
    static let sealedIdentifiers: Set<String> = [
        KeystoreTag.legacyEntropy.rawValue,
        "privateKey",
        KeystoreTag.pincode.rawValue,
        WalletOwnerPIN.rotationTag,
        WalletCredentialRepair.pendingTag,
    ]
    static let sealedPrefixes = [
        WalletCredentialRepair.quarantinePrefix,
        WalletCredentialRepair.receiptPrefix,
        WalletOwnerPIN.rebindPrefix,
        WalletRetainedPinGate.earlierInstallPinTagPrefix,
    ]

    static func covers(_ identifier: String) -> Bool {
        if let inner = interimRetiredCopy(of: identifier) { return covers(inner) }
        return sealedIdentifiers.contains(identifier) ||
            sealedSuffixes.contains { identifier.hasSuffix($0) } ||
            sealedPrefixes.contains { identifier.hasPrefix($0) && identifier.count > $0.count }
    }

    /// The interim recovery build (internal 3.9.2, 2026102401) kept verified
    /// copies of live items as `retired.<archive>.<tag>.retired`. They hold
    /// the same secrets, so they are sealed like the item they copy.
    static func interimRetiredCopy(of identifier: String) -> String? {
        let prefix = "retired.", suffix = ".retired"
        guard identifier.hasPrefix(prefix), identifier.hasSuffix(suffix),
              identifier.count > prefix.count + suffix.count else { return nil }
        let middle = identifier.dropFirst(prefix.count).dropLast(suffix.count)
        guard let dot = middle.firstIndex(of: "."), middle.index(after: dot) < middle.endIndex else { return nil }
        return String(middle[middle.index(after: dot)...])
    }

    /// The seal for this process: the Secure Enclave on a device, a software
    /// key on a simulator, none on a device without an Enclave (every iPhone
    /// and iPad that runs iOS 16 has one).
    static func makeSeal(store: WrappingKeyStoring = KeychainWrappingKeyStore()) -> SecureEnclaveValueSeal? {
        #if targetEnvironment(simulator)
        let keys: WrappingKeyProviding = SoftwareWrappingKeys()
        #else
        guard SecureEnclaveWrappingKeys.isAvailable else { return nil }
        let keys: WrappingKeyProviding = SecureEnclaveWrappingKeys()
        #endif
        return SecureEnclaveValueSeal(store: store, keys: keys, covers: covers,
                                      hasSealedValues: { hasSealedValues(in: Keychain()) })
    }

    /// True when any covered item is already an envelope. Read errors count
    /// as true: a new key is made only when it surely orphans nothing.
    static func hasSealedValues(in keystore: KeystoreProtocol & KeystoreStoredValueAccess) -> Bool {
        do {
            return try keystore.allKeyIdentifiers().filter(covers).contains {
                KeychainValueSeal.isSealed(try keystore.fetchStoredValue(for: $0))
            }
        } catch {
            return true
        }
    }

    /// Called once at launch, before the first Keychain access.
    static func install() {
        guard KeychainValueSeal.installed == nil, let seal = makeSeal() else { return }
        KeychainValueSeal.installed = seal
    }
}

/// The app PIN as stored under `pincode`: the PIN itself (every version up to
/// 3.9.4) or a salted scrypt verifier (`WalletPINVerifier`).
enum WalletPINRecord: Equatable {
    case legacy(String)
    case verifier(WalletPINVerifier)

    static func load(_ keystore: KeystoreProtocol) throws -> WalletPINRecord? {
        guard var bytes = try keystore.loadIfKeyExists(KeystoreTag.pincode.rawValue) else { return nil }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        return try decode(bytes)
    }

    static func decode(_ bytes: Data) throws -> WalletPINRecord {
        if bytes.first == UInt8(ascii: "{") {
            guard bytes.count < 1024 * 1024,
                  let verifier = try? JSONDecoder().decode(WalletPINVerifier.self, from: bytes),
                  verifier.isWellFormed else { throw WalletOwnerPIN.Failure.invalidRecord }
            return .verifier(verifier)
        }
        guard let pin = String(data: bytes, encoding: .utf8) else { throw WalletOwnerPIN.Failure.invalidRecord }
        return .legacy(pin)
    }

    /// The PIN pad's length for a value read from `pincode`; 0 when none or unreadable.
    static func digits(ofStored secret: SecretDataRepresentable?) -> Int {
        guard var bytes = secret?.asSecretData() else { return 0 }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        return (try? decode(bytes))?.digits ?? 0
    }

    /// 4 or 6, for the PIN pad. 0 when the record is unreadable.
    var digits: Int {
        switch self {
        case let .legacy(pin): return pin.utf8.count
        case let .verifier(verifier): return verifier.digits
        }
    }

    func matches(_ pin: String) throws -> Bool {
        switch self {
        case let .legacy(stored):
            var entered = Data(pin.utf8), saved = Data(stored.utf8)
            defer { entered.resetBytes(in: 0..<entered.count); saved.resetBytes(in: 0..<saved.count) }
            return LegacySoraIdentityValidator.constantTimeEqual(entered, saved)
        case let .verifier(verifier):
            return try verifier.matches(pin)
        }
    }

    /// Identifies this PIN record without revealing the PIN. An authorization
    /// minted for one generation is no good after the PIN changes.
    var generation: Data {
        switch self {
        case let .legacy(pin): return Data(SHA256.hash(data: Data("legacy-pin".utf8) + Data(pin.utf8)))
        case let .verifier(verifier): return verifier.fingerprint
        }
    }

    /// True when this PIN opens `binding`. A verifier answers from what it
    /// recorded when the PIN was last typed or converted; it never guesses.
    func owns(_ binding: WalletOwnerPIN.Binding) throws -> Bool {
        switch self {
        case let .legacy(pin): return try binding.matches(pin)
        case let .verifier(verifier): return verifier.owns(binding)
        }
    }
}

/// The app PIN's verifier: scrypt N=32768, r=8, p=1, 16-byte salt, 32 bytes,
/// the derivation `WalletOwnerPIN.Binding` uses. `owned` lists the owner
/// bindings this PIN was proven to open (by its typed entry or by the stored
/// PIN it replaced), so the startup repair can still tell which wallets the
/// installation's PIN owns without the PIN itself.
struct WalletPINVerifier: Codable, Equatable {
    static let currentVersion = 2

    let version: Int
    let digits: Int
    let salt: Data
    let verifier: Data
    var owned: [Data]

    init(pin: String) throws {
        let binding = try WalletOwnerPIN.Binding(pin: pin)
        version = Self.currentVersion
        digits = pin.utf8.count
        salt = binding.salt
        verifier = binding.verifier
        owned = []
    }

    var isWellFormed: Bool {
        version == Self.currentVersion && [4, 6].contains(digits) && salt.count == 16 && verifier.count == 32 &&
            owned.count <= 4096 && owned.allSatisfy { $0.count == 32 }
    }

    /// An owner binding that the same PIN opens. Wallets bound while this
    /// verifier is current get exactly this binding.
    var binding: WalletOwnerPIN.Binding { WalletOwnerPIN.Binding(salt: salt, verifier: verifier) }

    var fingerprint: Data { Self.fingerprint(of: binding) }

    static func fingerprint(of binding: WalletOwnerPIN.Binding) -> Data {
        Data(SHA256.hash(data: Data("owner-binding-v1".utf8) + binding.salt + binding.verifier))
    }

    func matches(_ pin: String) throws -> Bool {
        guard isWellFormed, pin.utf8.count == digits else { return false }
        return try binding.matches(pin)
    }

    func owns(_ binding: WalletOwnerPIN.Binding) -> Bool {
        let candidate = Self.fingerprint(of: binding)
        return candidate == fingerprint || owned.contains(candidate)
    }

    /// Records that this PIN opens `bindings`. Only call with bindings that
    /// were just checked against the PIN itself.
    mutating func recordOwnership(of bindings: [WalletOwnerPIN.Binding]) {
        for binding in bindings {
            let candidate = Self.fingerprint(of: binding)
            if candidate != fingerprint, !owned.contains(candidate) { owned.append(candidate) }
        }
        owned.sort { $0.lexicographicallyPrecedes($1) }
    }
}

/// Converts what earlier versions stored in the clear, in place, at startup.
/// Restartable item by item; never stops a launch: whatever is not converted
/// stays readable as it is and is tried again on the next launch.
enum WalletSecretSealMigration {
    struct Outcome: Equatable {
        var sealed = 0
        var alreadySealed = 0
        var failed = 0
        /// Envelopes that did not open: reported, never rewritten.
        var unreadable = 0
        var pinConverted = false
        var pinDeferred = false
        var key = "none"
    }

    static let diagnosticKey = "wallet.secretSeal.v1"

    /// Runs under the lifecycle lease. Each item is sealed, the new envelope
    /// is opened through the wrapping key itself (the Secure Enclave on a
    /// device) and compared with the plain value, and only then is the plain
    /// value replaced, in one Keychain update, under the Keychain write lock
    /// so no other write lands in between. The result is read back raw and
    /// opened; any mismatch or failed read puts the plain value back.
    @discardableResult
    static func run(
        keystore: KeystoreProtocol & KeystoreStoredValueAccess,
        seal: SecureEnclaveValueSeal,
        settings: SettingsManagerProtocol,
        lifecycleCoordinator: WalletLifecycleCoordinator = .shared
    ) -> Outcome {
        let lease = lifecycleCoordinator.acquire()
        defer { lease.release() }
        var outcome = Outcome()
        // A key that does not prove (`.unproven`) changes nothing here: every
        // record stays where it is. An erased iPhone restored from its backup
        // has a new Enclave, so its envelopes stay unreadable until an
        // explicit restore proves the phrase or backup (see DESIGN.md).
        let state: SecureEnclaveValueSeal.KeyState
        do {
            state = try seal.keyState()
        } catch {
            outcome.key = "unreadable"
            record(outcome, settings: settings)
            return outcome
        }
        switch state {
        case .usable: outcome.key = "usable"
        case .unproven: outcome.key = "unproven"
        case let .unavailable(reason): outcome.key = reason.rawValue
        }
        guard case .usable = state else {
            record(outcome, settings: settings)
            return outcome
        }
        do {
            outcome.pinConverted = try convertPIN(keystore: keystore, seal: seal, outcome: &outcome)
        } catch {
            outcome.pinDeferred = true
        }
        let identifiers: [String]
        do {
            identifiers = try keystore.allKeyIdentifiers().filter(seal.covers)
        } catch {
            outcome.failed += 1
            record(outcome, settings: settings)
            return outcome
        }
        for identifier in identifiers {
            switch sealInPlace(identifier, keystore: keystore, seal: seal) {
            case .sealed: outcome.sealed += 1
            case .alreadySealed: outcome.alreadySealed += 1
            case .unreadable: outcome.unreadable += 1
            case .failed: outcome.failed += 1
            }
        }
        record(outcome, settings: settings)
        return outcome
    }

    enum ItemResult { case sealed, alreadySealed, unreadable, failed }

    static func sealInPlace(
        _ identifier: String,
        keystore: KeystoreProtocol & KeystoreStoredValueAccess,
        seal: SecureEnclaveValueSeal
    ) -> ItemResult {
        do {
            var plain = try keystore.fetchStoredValue(for: identifier)
            defer { plain.resetBytes(in: 0..<plain.count) }
            if KeychainValueSeal.isSealed(plain) {
                guard var opened = try? seal.open(plain, identifier: identifier) else { return .unreadable }
                opened.resetBytes(in: 0..<opened.count)
                return .alreadySealed
            }
            let envelope = try seal.storedValue(for: plain, identifier: identifier)
            guard KeychainValueSeal.isSealed(envelope) else { return .failed }
            return replaceVerified(identifier, current: plain, with: envelope, plain: plain,
                                   keystore: keystore, seal: seal) ? .sealed : .failed
        } catch {
            return .failed
        }
    }

    /// Replaces `current` with `envelope` only after the envelope opens to
    /// `plain` through the wrapping key, and only if `current` is still what
    /// is stored. Puts `current` back on any mismatch or failed read-back.
    static func replaceVerified(
        _ identifier: String,
        current: Data,
        with envelope: Data,
        plain: Data,
        keystore: KeystoreProtocol & KeystoreStoredValueAccess,
        seal: SecureEnclaveValueSeal
    ) -> Bool {
        guard var opened = try? seal.open(envelope, identifier: identifier) else { return false }
        defer { opened.resetBytes(in: 0..<opened.count) }
        guard LegacySoraIdentityValidator.constantTimeEqual(opened, plain) else { return false }
        return KeychainValueSeal.withWriteLock {
            guard var stored = try? keystore.fetchStoredValue(for: identifier) else { return false }
            defer { stored.resetBytes(in: 0..<stored.count) }
            guard LegacySoraIdentityValidator.constantTimeEqual(stored, current) else { return false }
            do {
                try keystore.replaceStoredValue(envelope, for: identifier)
            } catch {
                // One Security update: it either happened or it did not.
                if (try? keystore.fetchStoredValue(for: identifier)) == envelope,
                   (try? seal.open(envelope, identifier: identifier)).map({
                       LegacySoraIdentityValidator.constantTimeEqual($0, plain) }) == true {
                    return true
                }
                try? keystore.replaceStoredValue(current, for: identifier)
                return false
            }
            let rawMatches = (try? keystore.fetchStoredValue(for: identifier)) == envelope
            guard rawMatches, var readBack = try? keystore.fetchKey(for: identifier) else {
                try? keystore.replaceStoredValue(current, for: identifier)
                return false
            }
            defer { readBack.resetBytes(in: 0..<readBack.count) }
            guard LegacySoraIdentityValidator.constantTimeEqual(readBack, plain) else {
                try? keystore.replaceStoredValue(current, for: identifier)
                return false
            }
            return true
        }
    }

    /// Replaces the stored PIN with its verifier, sealed. Deferred (left as
    /// it is) while a PIN change or a credential repair is in progress: both
    /// finish at the PIN screen with the PIN they recorded, and the next launch
    /// converts it. The verifier is proven before anything is replaced: it is
    /// sealed, opened through the wrapping key, decoded and checked against
    /// the stored PIN; every binding it claims was checked against that PIN.
    static func convertPIN(
        keystore: KeystoreProtocol & KeystoreStoredValueAccess,
        seal: SecureEnclaveValueSeal,
        outcome: inout Outcome
    ) throws -> Bool {
        guard try keystore.checkKey(for: KeystoreTag.pincode.rawValue) else { return false }
        var stored = try keystore.fetchStoredValue(for: KeystoreTag.pincode.rawValue)
        defer { stored.resetBytes(in: 0..<stored.count) }
        var plain = try KeychainValueSeal.isSealed(stored)
            ? seal.open(stored, identifier: KeystoreTag.pincode.rawValue) : stored
        defer { plain.resetBytes(in: 0..<plain.count) }
        guard case let .legacy(pin) = try WalletPINRecord.decode(plain) else { return false }
        guard try !keystore.checkKey(for: WalletOwnerPIN.rotationTag),
              try !keystore.checkKey(for: WalletCredentialRepair.pendingTag),
              [4, 6].contains(pin.utf8.count), pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            outcome.pinDeferred = true
            return false
        }
        var verifier = try WalletPINVerifier(pin: pin)
        verifier.recordOwnership(of: try WalletOwnerPIN.bindingsOpened(by: pin, keystore: keystore))
        var json = try JSONEncoder().encode(verifier)
        defer { json.resetBytes(in: 0..<json.count) }
        guard try WalletPINRecord.decode(json) == .verifier(verifier), try verifier.matches(pin) else {
            throw WalletOwnerPIN.Failure.invalidRecord
        }
        let envelope = try seal.storedValue(for: json, identifier: KeystoreTag.pincode.rawValue)
        guard KeychainValueSeal.isSealed(envelope),
              replaceVerified(KeystoreTag.pincode.rawValue, current: stored, with: envelope, plain: json,
                              keystore: keystore, seal: seal) else {
            throw WalletOwnerPIN.Failure.persistenceFailed
        }
        return true
    }

    private static func record(_ outcome: Outcome, settings: SettingsManagerProtocol) {
        // Counts only: identifiers contain wallet addresses.
        let pin = outcome.pinConverted ? "converted" : outcome.pinDeferred ? "deferred" : "unchanged"
        var value = "key=\(outcome.key) sealed=\(outcome.sealed) already=\(outcome.alreadySealed) " +
            "failed=\(outcome.failed) pin=\(pin)"
        if outcome.unreadable > 0 { value += " unreadable=\(outcome.unreadable)" }
        settings.set(value: value, for: diagnosticKey)
        if outcome.failed + outcome.unreadable > 0 {
            Logger.shared.warning("Wallet seal: \(outcome.failed + outcome.unreadable) item(s) left as they were")
        }
    }
}
