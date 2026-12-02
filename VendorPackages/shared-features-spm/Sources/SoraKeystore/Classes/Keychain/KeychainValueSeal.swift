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
    /// identifier is covered and the wrapping key is usable, `value` itself
    /// when it is not covered or no usable key exists. Throws when the key
    /// could not be read just now: the write then fails and is retried, and
    /// nothing is written in the clear over what is stored.
    func storedValue(for value: Data, identifier: String) throws -> Data
    /// The plain value of an envelope stored under `identifier`.
    func open(_ envelope: Data, identifier: String) throws -> Data
}

public enum KeychainSealError: Error, Equatable {
    /// A sealed value was read while no seal is installed.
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
/// place and for tests. Never returns or writes through the seal.
public protocol KeystoreStoredValueAccess: AnyObject {
    func fetchStoredValue(for identifier: String) throws -> Data
    func replaceStoredValue(_ value: Data, for identifier: String) throws
}

/// The process-wide seal and the envelope check shared by every keystore.
public enum KeychainValueSeal {
    /// First bytes of every envelope: NUL, "SS", format version 1. No value
    /// written by an earlier version starts with NUL: secrets are at most 64
    /// bytes, paths are text and every record is JSON.
    public static let magic = Data([0x00, 0x53, 0x53, 0x01])
    /// Magic, key id, ephemeral public key, nonce and tag; ciphertext follows.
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

    /// The bytes to store. A failure is a `KeystoreSystemError`, as when the
    /// Keychain itself refuses a write.
    static func store(_ value: Data, identifier: String, sealing: KeychainValueSealing?) throws -> Data {
        guard let sealing else { return value }
        do {
            return try sealing.storedValue(for: value, identifier: identifier)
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
            try base.updateKey(KeychainValueSeal.store(key, identifier: identifier, sealing: sealing), with: identifier)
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
            if let raw = base as? KeystoreStoredValueAccess { return try raw.replaceStoredValue(value, for: identifier) }
            try base.updateKey(value, with: identifier)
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
