/**
 * Copyright Soramitsu Co., Ltd. All Rights Reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// The key every sealed value is encrypted to. For `.secureEnclave` its
/// private half never leaves the Secure Enclave: `keyData` is the Enclave's
/// own encrypted blob, usable only by this iPhone's Enclave. The public half
/// is kept beside it, so sealing needs no Enclave call.
public struct WrappingKeyRecord: Codable, Equatable {
    public enum Kind: String, Codable {
        /// A non-exportable P-256 key inside the Secure Enclave.
        case secureEnclave
        /// A plain P-256 key kept in the Keychain. Simulators and tests only.
        case software
    }

    public enum Policy: String, Codable {
        /// Only this iPhone's Enclave, while the iPhone is unlocked. No prompt.
        case deviceOnly
        /// Also Face ID, Touch ID or the iPhone passcode on every use. Not made
        /// by this version: see the app's seal design note for what must
        /// change before it can be.
        case userPresence
    }

    public let version: Int
    public let kind: Kind
    public let policy: Policy
    public let keyData: Data
    public let publicKey: Data

    public init(version: Int = 1, kind: Kind, policy: Policy, keyData: Data, publicKey: Data) {
        self.version = version
        self.kind = kind
        self.policy = policy
        self.keyData = keyData
        self.publicKey = publicKey
    }

    /// The first 8 bytes of SHA-256 of the public key, written in every envelope.
    public var keyID: Data { Data(SHA256.hash(data: publicKey).prefix(8)) }
}

/// Where the wrapping key record lives.
public protocol WrappingKeyStoring: AnyObject {
    func load() throws -> Data?
    /// Adds the record. Fails when one already exists: a record is never
    /// replaced, because every sealed value depends on it.
    func add(_ record: Data) throws
}

/// A device-only generic-password item: outside the `kSecClassKey` items the
/// wallet scans count, and in no backup that can reach another device.
public final class KeychainWrappingKeyStore: WrappingKeyStoring {
    public static let service = "co.jp.soramitsu.sora.wallet-seal"
    public static let account = "wrapping-key-v1"

    public init() {}

    private var itemQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
        ]
    }

    public func load() throws -> Data? {
        var query = itemQuery
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainSealError.wrappingKeyUnavailable(status) }
        guard let data = item as? Data else { throw KeychainSealError.malformedEnvelope }
        return Data(data)
    }

    public func add(_ record: Data) throws {
        var item = itemQuery
        item[kSecValueData as String] = record
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainSealError.wrappingKeyUnavailable(status) }
    }
}

/// Makes and uses wrapping keys: the Secure Enclave on a device, a software
/// stand-in on simulators and in tests.
public protocol WrappingKeyProviding: AnyObject {
    var kind: WrappingKeyRecord.Kind { get }
    func makeKey(policy: WrappingKeyRecord.Policy) throws -> WrappingKeyRecord
    /// ECDH between the record's private key and `publicKey`.
    func sharedSecret(
        of record: WrappingKeyRecord,
        with publicKey: P256.KeyAgreement.PublicKey,
        context: LAContext?
    ) throws -> SharedSecret
}

public final class SecureEnclaveWrappingKeys: WrappingKeyProviding {
    private let lock = NSLock()
    private var loaded: (keyData: Data, key: SecureEnclave.P256.KeyAgreement.PrivateKey)?

    public init() {}

    public static var isAvailable: Bool { SecureEnclave.isAvailable }

    public var kind: WrappingKeyRecord.Kind { .secureEnclave }

    public func makeKey(policy: WrappingKeyRecord.Policy) throws -> WrappingKeyRecord {
        let flags: SecAccessControlCreateFlags = policy == .userPresence
            ? [.privateKeyUsage, .userPresence]
            : [.privateKeyUsage]
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error
        ) else {
            error?.release()
            throw KeychainSealError.wrappingKeyUnavailable(errSecParam)
        }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        return WrappingKeyRecord(
            kind: .secureEnclave,
            policy: policy,
            keyData: key.dataRepresentation,
            publicKey: key.publicKey.x963Representation
        )
    }

    public func sharedSecret(
        of record: WrappingKeyRecord,
        with publicKey: P256.KeyAgreement.PublicKey,
        context: LAContext?
    ) throws -> SharedSecret {
        guard record.kind == .secureEnclave else { throw KeychainSealError.unknownWrappingKey }
        let key: SecureEnclave.P256.KeyAgreement.PrivateKey
        if record.policy == .deviceOnly {
            // One Enclave load per process for the key that needs no prompt.
            lock.lock()
            defer { lock.unlock() }
            if let loaded, loaded.keyData == record.keyData {
                key = loaded.key
            } else {
                key = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                    dataRepresentation: record.keyData, authenticationContext: context
                )
                loaded = (record.keyData, key)
            }
        } else {
            key = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                dataRepresentation: record.keyData, authenticationContext: context
            )
        }
        guard key.publicKey.x963Representation == record.publicKey else {
            throw KeychainSealError.unknownWrappingKey
        }
        return try key.sharedSecretFromKeyAgreement(with: publicKey)
    }
}

/// Simulators and tests only. A key kept next to the values it seals
/// protects nothing; the app never uses this on a device.
public final class SoftwareWrappingKeys: WrappingKeyProviding {
    /// Runs before every use of the private key; tests make it throw to
    /// stand in for a refused Enclave.
    public var beforeUse: (WrappingKeyRecord, LAContext?) throws -> Void
    public private(set) var uses = 0

    public init(beforeUse: @escaping (WrappingKeyRecord, LAContext?) throws -> Void = { _, _ in }) {
        self.beforeUse = beforeUse
    }

    public var kind: WrappingKeyRecord.Kind { .software }

    public func makeKey(policy: WrappingKeyRecord.Policy) throws -> WrappingKeyRecord {
        let key = P256.KeyAgreement.PrivateKey()
        return WrappingKeyRecord(
            kind: .software,
            policy: policy,
            keyData: key.rawRepresentation,
            publicKey: key.publicKey.x963Representation
        )
    }

    public func sharedSecret(
        of record: WrappingKeyRecord,
        with publicKey: P256.KeyAgreement.PublicKey,
        context: LAContext?
    ) throws -> SharedSecret {
        guard record.kind == .software else { throw KeychainSealError.unknownWrappingKey }
        try beforeUse(record, context)
        uses += 1
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: record.keyData)
            .sharedSecretFromKeyAgreement(with: publicKey)
    }
}

/// Envelope v1:
/// `magic(4) | keyID(8) | ephemeralPublicKey(65, X9.63) | nonce(12) | ciphertext | tag(16)`.
/// AES-256-GCM under HKDF-SHA256 of ECDH(ephemeral, wrapping key), with both
/// public keys in the HKDF info. The header and the Keychain identifier are
/// authenticated data: an envelope moved to another identifier, or changed in
/// any byte, does not open.
public enum SealedEnvelope {
    static let salt = Data("SORA wallet seal v1".utf8)
    static let headerLength = 4 + 8 + 65

    public static func keyID(ofPublicKey publicKey: Data) -> Data {
        Data(SHA256.hash(data: publicKey).prefix(8))
    }

    /// Seals `value` to `recipient`. Before returning, the sender's side of
    /// the same agreement opens the result, so the bytes handed back decode to
    /// exactly `value` under `identifier`.
    public static func make(_ value: Data, identifier: String, recipient: Data) throws -> Data {
        let recipientKey: P256.KeyAgreement.PublicKey
        do {
            recipientKey = try P256.KeyAgreement.PublicKey(x963Representation: recipient)
        } catch {
            throw KeychainSealError.unknownWrappingKey
        }
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let ephemeralPublic = ephemeral.publicKey.x963Representation
        let header = KeychainValueSeal.magic + keyID(ofPublicKey: recipient) + ephemeralPublic
        let key = symmetricKey(
            try ephemeral.sharedSecretFromKeyAgreement(with: recipientKey),
            ephemeral: ephemeralPublic,
            recipient: recipient
        )
        let aad = header + Data(identifier.utf8)
        guard let combined = try AES.GCM.seal(value, using: key, authenticating: aad).combined else {
            throw KeychainSealError.malformedEnvelope
        }
        // A second plain copy of the secret, made only for this comparison:
        // this function is its sole holder, so the wipe zeroes it in place.
        var check = try AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: key, authenticating: aad)
        defer { KeychainSealWipe.wipe(&check) }
        guard check == value else { throw KeychainSealError.integrityCheckFailed }
        return header + combined
    }

    public static func keyID(of envelope: Data) throws -> Data {
        guard KeychainValueSeal.isSealed(envelope) else { throw KeychainSealError.malformedEnvelope }
        let start = envelope.startIndex
        return Data(envelope[(start + 4) ..< (start + 12)])
    }

    /// Opens an envelope sealed to `recipient`; `agreement` is the recipient's
    /// ECDH with the envelope's ephemeral key.
    public static func open(
        _ envelope: Data,
        identifier: String,
        recipient: Data,
        agreement: (P256.KeyAgreement.PublicKey) throws -> SharedSecret
    ) throws -> Data {
        guard try keyID(of: envelope) == keyID(ofPublicKey: recipient) else {
            throw KeychainSealError.unknownWrappingKey
        }
        let start = envelope.startIndex
        let header = Data(envelope[start ..< (start + headerLength)])
        let ephemeralPublic = Data(envelope[(start + 12) ..< (start + headerLength)])
        let ephemeral: P256.KeyAgreement.PublicKey
        do {
            ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: ephemeralPublic)
        } catch {
            throw KeychainSealError.malformedEnvelope
        }
        let key = symmetricKey(try agreement(ephemeral), ephemeral: ephemeralPublic, recipient: recipient)
        do {
            let box = try AES.GCM.SealedBox(combined: Data(envelope[(start + headerLength)...]))
            return try AES.GCM.open(box, using: key, authenticating: header + Data(identifier.utf8))
        } catch {
            throw KeychainSealError.integrityCheckFailed
        }
    }

    static func symmetricKey(_ shared: SharedSecret, ephemeral: Data, recipient: Data) -> SymmetricKey {
        shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: salt,
            sharedInfo: ephemeral + recipient,
            outputByteCount: 32
        )
    }
}

/// The seal the app installs: one wrapping key per installation, made on the
/// first write that needs it and never replaced.
public final class SecureEnclaveValueSeal: KeychainValueSealing {
    /// What this process knows about the wrapping key.
    public enum KeyState: Equatable {
        /// Loaded or made, and proven this process: one value sealed to it
        /// opened through the key itself.
        case usable(WrappingKeyRecord)
        /// None exists and none may be made: making one failed, or sealed
        /// values already exist whose key is gone (a new key would never open
        /// them and would hide that). Values are written as before.
        case unavailable(Reason)
        /// A record exists but did not open its proof value this time. Writes
        /// of covered values fail (as a Keychain error) rather than store
        /// anything in the clear over what may be ciphertext.
        case unproven

        public enum Reason: String, Equatable {
            case creationFailed, orphanedEnvelopes, malformedRecord
        }
    }

    public let store: WrappingKeyStoring
    public let keys: WrappingKeyProviding
    /// The context passed to the key for each use. `.deviceOnly` keys never
    /// ask; the default context forbids any prompt all the same.
    public var authenticationContext: () -> LAContext? = {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    private let coverage: (String) -> Bool
    private let hasSealedValues: () -> Bool
    private let lock = NSRecursiveLock()
    private var proven: WrappingKeyRecord?
    private var refused: KeyState.Reason?

    /// - Parameter hasSealedValues: true when the Keychain already holds an
    ///   envelope; checked only before a new key would be made.
    public init(store: WrappingKeyStoring, keys: WrappingKeyProviding,
                covers: @escaping (String) -> Bool, hasSealedValues: @escaping () -> Bool = { false }) {
        self.store = store
        self.keys = keys
        self.coverage = covers
        self.hasSealedValues = hasSealedValues
    }

    public func covers(identifier: String) -> Bool { coverage(identifier) }

    public func storedValue(for value: Data, identifier: String) throws -> Data {
        guard coverage(identifier) else { return value }
        switch try keyState() {
        case let .usable(record):
            return try SealedEnvelope.make(value, identifier: identifier, recipient: record.publicKey)
        case .unavailable:
            // No key exists and none may be made: written as earlier versions
            // wrote it, so wallets can still be created and restored.
            return value
        case .unproven:
            // A key exists but did not open just now: an envelope could not be
            // checked and plain bytes might replace ciphertext. The write
            // fails and is retried, as when the Keychain refuses one.
            throw KeychainSealError.wrappingKeyUnavailable(errSecNotAvailable)
        }
    }

    public func open(_ envelope: Data, identifier: String) throws -> Data {
        lock.lock()
        let cached = proven
        lock.unlock()
        let record: WrappingKeyRecord
        if let cached {
            record = cached
        } else {
            guard let data = try store.load() else { throw KeychainSealError.unknownWrappingKey }
            record = try Self.decode(data)
        }
        return try SealedEnvelope.open(envelope, identifier: identifier, recipient: record.publicKey) {
            try keys.sharedSecret(of: record, with: $0, context: authenticationContext())
        }
    }

    /// The installation's wrapping key, made if none exists and none is
    /// missing. Throws only when the record could not be read just now.
    public func keyState() throws -> KeyState {
        lock.lock()
        defer { lock.unlock() }
        if let proven { return .usable(proven) }
        if let data = try store.load() {
            guard let record = try? Self.decode(data) else { return .unavailable(.malformedRecord) }
            do {
                try proveRoundTrip(record)
            } catch {
                return .unproven
            }
            proven = record
            return .usable(record)
        }
        if let refused { return .unavailable(refused) }
        if hasSealedValues() {
            refused = .orphanedEnvelopes
            return .unavailable(.orphanedEnvelopes)
        }
        let record: WrappingKeyRecord
        do {
            record = try keys.makeKey(policy: .deviceOnly)
            try proveRoundTrip(record)
        } catch {
            // The Enclave did not make or prove a key this time: this value
            // is written as before. The failure is not remembered: it may
            // have been a passing one, and the next covered write tries
            // again, so one bad moment does not leave every later wallet of
            // this run unsealed.
            return .unavailable(.creationFailed)
        }
        do {
            try store.add(JSONEncoder().encode(record))
        } catch {
            // Another process may have stored one first: use it if it proves.
            // Otherwise the Keychain refused just now: the write is retried.
            if try store.load() != nil { return try keyState() }
            throw error
        }
        guard let stored = try store.load(), try Self.decode(stored) == record else {
            throw KeychainSealError.integrityCheckFailed
        }
        proven = record
        return .usable(record)
    }

    /// The proven key, or nil.
    public func wrappingKey() throws -> WrappingKeyRecord? {
        if case let .usable(record) = try keyState() { return record }
        return nil
    }

    /// Seals a probe to `record` and opens it through the key itself.
    public func proveRoundTrip(_ record: WrappingKeyRecord) throws {
        let probe = Data("SORA seal round trip".utf8)
        let identifier = "seal-round-trip"
        let envelope = try SealedEnvelope.make(probe, identifier: identifier, recipient: record.publicKey)
        let opened = try SealedEnvelope.open(envelope, identifier: identifier, recipient: record.publicKey) {
            try keys.sharedSecret(of: record, with: $0, context: authenticationContext())
        }
        guard opened == probe else { throw KeychainSealError.integrityCheckFailed }
    }

    public static func decode(_ data: Data) throws -> WrappingKeyRecord {
        guard let record = try? JSONDecoder().decode(WrappingKeyRecord.self, from: data),
              record.version == 1,
              (try? P256.KeyAgreement.PublicKey(x963Representation: record.publicKey)) != nil
        else { throw KeychainSealError.malformedEnvelope }
        return record
    }
}
