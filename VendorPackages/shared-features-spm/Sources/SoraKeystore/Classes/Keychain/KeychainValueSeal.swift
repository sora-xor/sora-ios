/**
 * Copyright Soramitsu Co., Ltd. All Rights Reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import Security

/// Encrypts chosen Keychain values at rest. `Keychain` seals a value when it
/// writes it and opens a sealed value when it reads it, so callers keep using
/// plain bytes. Unsealed values written by earlier versions still read as
/// they are; the app converts them in place (see the app's seal migration).
public protocol KeychainValueSealing: AnyObject {
    /// The bytes to store for `value` under `identifier`: an envelope when the
    /// identifier is covered and a wrapping key is usable, `value` itself when
    /// it is outside coverage or no key can be made. Throws when a stored key
    /// could not be used or read just now: the write then fails and is
    /// retried. A covered value returned unsealed is never written over an
    /// envelope (`KeychainValueSeal.checkUpdate`).
    func storedValue(for value: Data, identifier: String) throws -> Data
    /// The plain value of an envelope stored under `identifier`.
    func open(_ envelope: Data, identifier: String) throws -> Data
}

public enum KeychainSealError: Error, Equatable {
    /// A sealed value was read while no seal is installed, or a covered write
    /// went to a seal of a kind the app does not install.
    case noSealInstalled
    /// The envelope is not one this format describes.
    case malformedEnvelope
    /// The envelope names a wrapping key this installation does not hold.
    case unknownWrappingKey
    /// The envelope does not decrypt under its identifier: wrong key, wrong
    /// identifier or changed bytes.
    case integrityCheckFailed
    /// The wrapping key could not be used now: the owner cancelled Face ID or
    /// the passcode, or no prompt may be shown here. Nothing was changed.
    case userPresenceRequired
    /// The Secure Enclave or the Keychain refused the wrapping key.
    case wrappingKeyUnavailable(OSStatus)
}

/// Raw access to the stored bytes, for the code that converts old values in
/// place and for tests. A replacement of a covered item must be an envelope
/// that opens for that item.
public protocol KeystoreStoredValueAccess: AnyObject {
    func fetchStoredValue(for identifier: String) throws -> Data
    func replaceStoredValue(_ value: Data, for identifier: String) throws
    /// Puts back `original`, the exact bytes this item held before the
    /// caller's own `replaceStoredValue(replaced, ...)`, and only while
    /// `replaced` is still what is stored: a value another writer stored
    /// since is never overwritten. False when nothing was put back.
    func restoreStoredValue(_ original: Data, replacing replaced: Data, for identifier: String) throws -> Bool
}

public extension KeystoreStoredValueAccess {
    func restoreStoredValue(_ original: Data, replacing replaced: Data, for identifier: String) throws -> Bool {
        try KeychainValueSeal.withWriteLock {
            guard try fetchStoredValue(for: identifier) == replaced else { return false }
            try replaceStoredValue(original, for: identifier)
            return try fetchStoredValue(for: identifier) == original
        }
    }
}

/// The process-wide seal and the envelope check shared by every keystore.
public enum KeychainValueSeal {
    /// First bytes of every envelope: NUL, "SS", format version 1. No value
    /// in the legacy wallet format should have both this prefix and a full
    /// header. Short secrets can start with any bytes.
    public static let magic = Data([0x00, 0x53, 0x53, 0x01])
    /// The shortest frame includes magic, key ID, ephemeral public key, nonce and tag.
    public static let minimumEnvelopeLength = 4 + 8 + 65 + 12 + 16

    private static let lock = NSLock()
    private static var current: KeychainValueSealing?

    /// Held by every Keychain write and by the startup conversion across its
    /// read, compare, replace and read-back, so no write lands in between.
    public static let writeLock = NSRecursiveLock()

    public static func withWriteLock<T>(_ body: () throws -> T) rethrows -> T {
        writeLock.lock()
        defer { writeLock.unlock() }
        return try body()
    }

    /// Installed once at launch, before the first Keychain write.
    public static var installed: KeychainValueSealing? {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }

    public static func isSealed(_ stored: Data) -> Bool {
        stored.count >= minimumEnvelopeLength && stored.starts(with: magic)
    }

    // This rule applies before a provider is installed, including while
    // restoring a wallet. Every retired copy inherits its inner policy.
    private static let protectedNames: Set<String> = [
        "seedEntropy", "privateKey", "pincode", "wallet-owner-pin-rotation-v1",
        "wallet-credential-repair-pending-v1",
    ]
    private static let protectedSuffixes = ["-entropy", "-seed", "-secretKey", "-deriv", "-ownerPin"]
    private static let protectedPrefixes = [
        "wallet-credential-quarantine-v1-", "wallet-credential-repair-receipt-v1-",
        "wallet-owner-pin-rebind-v1-", "earlierInstallPin-",
    ]

    public static func requiresSeal(_ identifier: String) -> Bool {
        legacyCoverage(identifier) || scalarCoverage(identifier)
    }

    // Preserve historical Swift comparisons including canonical equivalence.
    private static func legacyCoverage(_ identifier: String) -> Bool {
        let start = "retired.", end = ".retired"
        var id = identifier
        while id.hasPrefix(start), id.hasSuffix(end), id.count > start.count + end.count {
            let middle = id.dropFirst(start.count).dropLast(end.count)
            guard let dot = middle.firstIndex(of: "."), middle.index(after: dot) < middle.endIndex else { break }
            id = String(middle[middle.index(after: dot)...])
        }
        return protectedNames.contains(id) ||
            protectedSuffixes.contains { id.hasSuffix($0) } ||
            protectedPrefixes.contains { id.hasPrefix($0) && id.count > $0.count }
    }

    // Keychain tags use the exact UTF-8 bytes. Grapheme boundaries can
    // absorb the first character of a fixed suffix or the dot of a prefix.
    private static func scalarCoverage(_ identifier: String) -> Bool {
        let start = "retired.".unicodeScalars, end = ".retired".unicodeScalars
        var id = identifier.unicodeScalars[...]
        while id.starts(with: start), id.suffix(end.count).elementsEqual(end),
              id.count > start.count + end.count {
            let middle = id.dropFirst(start.count).dropLast(end.count)
            guard let dot = middle.firstIndex(of: "."), middle.index(after: dot) < middle.endIndex else { break }
            id = middle[middle.index(after: dot)...]
        }
        return protectedNames.contains { id.elementsEqual($0.unicodeScalars) } ||
            protectedSuffixes.contains { id.suffix($0.unicodeScalars.count).elementsEqual($0.unicodeScalars) } ||
            protectedPrefixes.contains { id.starts(with: $0.unicodeScalars) && id.count > $0.unicodeScalars.count }
    }

    /// Covered by the vendor policy or by the installed provider's own.
    static func isCovered(_ identifier: String, sealing: KeychainValueSealing?) -> Bool {
        requiresSeal(identifier) || (sealing as? SecureEnclaveValueSeal)?.covers(identifier: identifier) == true
    }

    // A raw replacement bypasses store(). Require a successful open for
    // the actual identifier. A header check alone would allow clear bytes.
    static func checkReplacement(_ value: Data, identifier: String, sealing: KeychainValueSealing?) throws {
        guard isCovered(identifier, sealing: sealing) else { return }
        do {
            guard let provider = sealing as? SecureEnclaveValueSeal else { throw KeychainSealError.noSealInstalled }
            var opened = try provider.open(value, identifier: identifier)
            KeychainSealWipe.wipe(&opened)
        } catch {
            throw KeystoreSystemError(status: status(for: error))
        }
    }

    /// A covered value in the legacy format must read back as itself.
    /// A reserved header would instead make load try to open an envelope.
    static func unwrappedValue(_ value: Data) throws -> Data {
        guard !isSealed(value) else { throw KeychainSealError.malformedEnvelope }
        return value
    }

    /// The bytes to store. With no seal installed (a device without a Secure
    /// Enclave) a value is stored as earlier versions stored it. A covered
    /// value never goes to a seal of another kind. A failure is a
    /// `KeystoreSystemError`, as when the Keychain itself refuses a write.
    static func store(_ value: Data, identifier: String, sealing: KeychainValueSealing?) throws -> Data {
        do {
            guard let sealing else {
                return requiresSeal(identifier) ? try unwrappedValue(value) : value
            }
            if requiresSeal(identifier), !(sealing is SecureEnclaveValueSeal) {
                throw KeychainSealError.noSealInstalled
            }
            return try sealing.storedValue(for: value, identifier: identifier)
        } catch {
            throw KeystoreSystemError(status: status(for: error))
        }
    }

    /// Before an update of a covered item stores `stored`, the envelope it
    /// replaces must open: one that does not (its key is gone, or its bytes
    /// are damaged) is never overwritten by an ordinary write, only set aside
    /// by an explicit restore. And a value about to be stored unsealed (no
    /// key can be made) never replaces an envelope, which would put a secret
    /// in the clear where ciphertext was. `current` reads the bytes stored
    /// now; a missing item is left for the update to report.
    static func checkUpdate(_ stored: Data, identifier: String, sealing: KeychainValueSealing?,
                            current: () throws -> Data) throws {
        guard isCovered(identifier, sealing: sealing) else { return }
        var existing: Data
        do {
            existing = try current()
        } catch KeystoreError.noKeyFound {
            return
        }
        defer { KeychainSealWipe.wipe(&existing) }
        guard isSealed(existing) else { return }
        guard isSealed(stored), let sealing else { throw KeystoreSystemError(status: errSecNotAvailable) }
        do {
            var opened = try sealing.open(existing, identifier: identifier)
            KeychainSealWipe.wipe(&opened)
        } catch {
            throw KeystoreSystemError(status: status(for: error))
        }
    }

    /// The plain value. Every failure to open is a `KeystoreSystemError`, the
    /// error an unreadable Keychain item has always raised: callers retry it
    /// and never take it to mean a missing key or one that does not prove its
    /// account.
    public static func load(_ stored: Data, identifier: String, sealing: KeychainValueSealing?) throws -> Data {
        guard isSealed(stored) else { return stored }
        do {
            guard let sealing else { throw KeychainSealError.noSealInstalled }
            // The same rule as store(): an item every build seals opens only
            // under the Secure Enclave seal, never under a provider that
            // could not have written it.
            if requiresSeal(identifier), !(sealing is SecureEnclaveValueSeal) {
                throw KeychainSealError.noSealInstalled
            }
            return try sealing.open(stored, identifier: identifier)
        } catch {
            throw KeystoreSystemError(status: status(for: error))
        }
    }

    /// The Security status reported for a seal failure.
    public static func status(for error: Error) -> OSStatus {
        switch error {
        case let error as KeychainSealError:
            switch error {
            case .noSealInstalled, .unknownWrappingKey: return errSecNotAvailable
            case .malformedEnvelope, .integrityCheckFailed: return errSecDecode
            case .userPresenceRequired: return errSecInteractionNotAllowed
            case let .wrappingKeyUnavailable(status): return status == errSecItemNotFound ? errSecNotAvailable : status
            }
        case let error as KeystoreSystemError:
            return error.status == errSecItemNotFound ? errSecNotAvailable : error.status
        default:
            let system = error as NSError
            if system.domain == NSOSStatusErrorDomain, system.code != Int(errSecItemNotFound),
               let status = OSStatus(exactly: system.code), status != errSecSuccess {
                return status
            }
            return errSecInternalComponent
        }
    }
}

/// Zeroes a plain copy of a secret that the seal made for itself. `Data`
/// is copy-on-write: `resetBytes` zeroes the buffer a value reads from only
/// when that value is its sole holder, which holds for what is wiped here.
/// A plain value handed back to a caller (an opened envelope) is the
/// caller's to wipe.
public enum KeychainSealWipe {
    #if DEBUG
    private static let observerLock = NSLock()
    private static var installedObserver: ((_ count: Int, _ inPlace: Bool, _ erased: Bool) -> Void)?
    /// Tests only: told about each wipe of a non-empty value, whether the
    /// zeros landed on the buffer it held and whether it held a non-zero byte.
    public static var observer: ((_ count: Int, _ inPlace: Bool, _ erased: Bool) -> Void)? {
        get { observerLock.lock(); defer { observerLock.unlock() }; return installedObserver }
        set { observerLock.lock(); installedObserver = newValue; observerLock.unlock() }
    }
    #endif

    static func wipe(_ data: inout Data) {
        guard !data.isEmpty else { return }
        #if DEBUG
        let before = data.withUnsafeBytes { UInt(bitPattern: $0.baseAddress) }
        let erased = data.contains { $0 != 0 }
        #endif
        data.resetBytes(in: data.startIndex ..< data.endIndex)
        #if DEBUG
        let after = data.withUnsafeBytes { UInt(bitPattern: $0.baseAddress) }
        let notify = observer
        notify?(data.count, before == after, erased)
        #endif
    }
}

/// Applies a seal over any keystore. The app's `Keychain` applies the
/// installed seal itself; tests wrap an in-memory keystore with this.
public final class SealingKeystore: KeystoreProtocol, KeystoreStoredValueAccess {
    public let base: KeystoreProtocol
    public let sealing: KeychainValueSealing

    public init(base: KeystoreProtocol, sealing: KeychainValueSealing) {
        self.base = base
        self.sealing = sealing
    }

    public func addKey(_ key: Data, with identifier: String) throws {
        try KeychainValueSeal.withWriteLock {
            try base.addKey(KeychainValueSeal.store(key, identifier: identifier, sealing: sealing), with: identifier)
        }
    }

    public func updateKey(_ key: Data, with identifier: String) throws {
        try KeychainValueSeal.withWriteLock {
            let stored = try KeychainValueSeal.store(key, identifier: identifier, sealing: sealing)
            try KeychainValueSeal.checkUpdate(stored, identifier: identifier, sealing: sealing) {
                try fetchStoredValue(for: identifier)
            }
            try base.updateKey(stored, with: identifier)
        }
    }

    public func fetchKey(for identifier: String) throws -> Data {
        try KeychainValueSeal.load(base.fetchKey(for: identifier), identifier: identifier, sealing: sealing)
    }

    public func checkKey(for identifier: String) throws -> Bool { try base.checkKey(for: identifier) }

    public func allKeyIdentifiers() throws -> [String] { try base.allKeyIdentifiers() }

    public func deleteKey(for identifier: String) throws {
        try KeychainValueSeal.withWriteLock { try base.deleteKey(for: identifier) }
    }

    public func fetchStoredValue(for identifier: String) throws -> Data {
        if let raw = base as? KeystoreStoredValueAccess { return try raw.fetchStoredValue(for: identifier) }
        return try base.fetchKey(for: identifier)
    }

    public func replaceStoredValue(_ value: Data, for identifier: String) throws {
        try KeychainValueSeal.withWriteLock {
            try KeychainValueSeal.checkReplacement(value, identifier: identifier, sealing: sealing)
            if let raw = base as? KeystoreStoredValueAccess { return try raw.replaceStoredValue(value, for: identifier) }
            try base.updateKey(value, with: identifier)
        }
    }

    public func restoreStoredValue(_ original: Data, replacing replaced: Data, for identifier: String) throws -> Bool {
        try KeychainValueSeal.withWriteLock {
            if let raw = base as? KeystoreStoredValueAccess {
                return try raw.restoreStoredValue(original, replacing: replaced, for: identifier)
            }
            guard try base.fetchKey(for: identifier) == replaced else { return false }
            try base.updateKey(original, with: identifier)
            return try base.fetchKey(for: identifier) == original
        }
    }
}

extension InMemoryKeychain: KeystoreStoredValueAccess {
    public func fetchStoredValue(for identifier: String) throws -> Data { try fetchKey(for: identifier) }

    public func replaceStoredValue(_ value: Data, for identifier: String) throws {
        guard try checkKey(for: identifier) else { throw KeystoreError.noKeyFound }
        try updateKey(value, with: identifier)
    }
}
