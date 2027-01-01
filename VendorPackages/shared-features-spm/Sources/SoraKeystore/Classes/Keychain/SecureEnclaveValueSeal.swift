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

/// Where the wrapping key records live. Generation 0 is the installation's
/// first record. A later generation is added only when no stored key can
/// seal (`SecureEnclaveValueSeal.keyState`). No record is ever replaced or
/// removed: every envelope names its key, so each keeps the record it needs.
public protocol WrappingKeyStoring: AnyObject {
    /// Generation 0.
    func load() throws -> Data?
    /// Adds generation 0. Fails when one already exists.
    func add(_ record: Data) throws
    /// Generation 1 or later.
    func load(generation: Int) throws -> Data?
    /// Adds generation 1 or later. Fails when that generation already exists.
    func add(_ record: Data, generation: Int) throws
}

/// Device-only generic-password items: outside the `kSecClassKey` items the
/// wallet scans count, and in no backup that can reach another device.
public final class KeychainWrappingKeyStore: WrappingKeyStoring {
    public static let service = "co.jp.soramitsu.sora.wallet-seal"
    public static let account = "wrapping-key-v1"

    public init() {}

    /// `wrapping-key-v1`, then `wrapping-key-v1.1`, `wrapping-key-v1.2`, ...
    public static func account(generation: Int) -> String {
        generation == 0 ? account : account + "." + String(generation)
    }

    private func itemQuery(generation: Int) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account(generation: generation),
        ]
    }

    public func load() throws -> Data? { try load(generation: 0) }

    public func add(_ record: Data) throws { try add(record, generation: 0) }

    public func load(generation: Int) throws -> Data? {
        var query = itemQuery(generation: generation)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainSealError.wrappingKeyUnavailable(status) }
        // A failed record read says nothing about the envelope being opened.
        guard let data = item as? Data else { throw KeychainSealError.wrappingKeyUnavailable(errSecInternalComponent) }
        return Data(data)
    }

    public func add(_ record: Data, generation: Int) throws {
        var item = itemQuery(generation: generation)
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

/// The seal the app installs. New values are sealed to the newest stored
/// key that opens its proof. A key is made on the first write that needs
/// one; another is added beside the earlier ones only when none of them can
/// seal (`keyState`). Envelopes open with the record their key id names.
public final class SecureEnclaveValueSeal: KeychainValueSealing {
    /// What this process knows about the key new values are sealed to.
    public enum KeyState: Equatable {
        /// Stored and proven this process: one value sealed to it opened
        /// through the key itself.
        case usable(WrappingKeyRecord)
        /// No stored key can seal and none could be made now: the Enclave
        /// refused, or the newest record is malformed. Covered values are
        /// written as earlier versions wrote them, never over an envelope
        /// (`KeychainValueSeal.checkUpdate`), and sealed at a later
        /// launch.
        case unavailable(Reason)
        /// The newest stored key did not open its proof, and a new key did
        /// not open one either: the Enclave or the Keychain refused just now.
        /// Covered writes fail as a Keychain error and are retried.
        case unproven

        public enum Reason: String, Equatable {
            case creationFailed, malformedRecord
        }
    }

    /// Generations past this are never made: the state stays as it is.
    public static let maximumGeneration = 16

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
    private let hasSealedValues: () throws -> Bool
    private let lock = NSRecursiveLock()
    /// The key new values are sealed to, proven this process.
    private var current: (generation: Int, record: WrappingKeyRecord)?
    /// Every record read so far, by key id.
    private var known: [Data: WrappingKeyRecord] = [:]

    /// - Parameter hasSealedValues: true when the Keychain already holds an
    ///   envelope. Asked only when no record is stored at all: a first key
    ///   then takes generation 1, never the slot of the record those
    ///   envelopes need. An error counts as true and is not remembered.
    public init(store: WrappingKeyStoring, keys: WrappingKeyProviding,
                covers: @escaping (String) -> Bool, hasSealedValues: @escaping () throws -> Bool = { false }) {
        self.store = store
        self.keys = keys
        self.coverage = covers
        self.hasSealedValues = hasSealedValues
    }

    public func covers(identifier: String) -> Bool {
        KeychainValueSeal.requiresSeal(identifier) || coverage(identifier)
    }

    public func storedValue(for value: Data, identifier: String) throws -> Data {
        guard covers(identifier: identifier) else { return value }
        switch try sealingState() {
        case let .usable(record):
            return try SealedEnvelope.make(value, identifier: identifier, recipient: record.publicKey)
        case .unavailable:
            // Preserve the legacy format only when load can read it as such.
            // The Keychain also checks that it never replaces an envelope.
            return try KeychainValueSeal.unwrappedValue(value)
        case .unproven:
            // A stored key did not open just now: the write fails and is
            // retried, as when the Keychain refuses one.
            throw KeychainSealError.wrappingKeyUnavailable(errSecNotAvailable)
        }
    }

    public func open(_ envelope: Data, identifier: String) throws -> Data {
        let record = try record(forKeyID: SealedEnvelope.keyID(of: envelope))
        return try SealedEnvelope.open(envelope, identifier: identifier, recipient: record.publicKey) {
            try keys.sharedSecret(of: record, with: $0, context: authenticationContext())
        }
    }

    /// The record whose key `keyID` names: the current one, one read
    /// earlier, or one read from the store now.
    private func record(forKeyID keyID: Data) throws -> WrappingKeyRecord {
        lock.lock()
        defer { lock.unlock() }
        if let current, current.record.keyID == keyID { return current.record }
        if let record = known[keyID] { return record }
        for (_, data) in try storedRecords() {
            guard let record = try? Self.decode(data) else { continue }
            known[record.keyID] = record
        }
        guard let record = known[keyID] else { throw KeychainSealError.unknownWrappingKey }
        return record
    }

    /// Every stored record, oldest generation first. Each slot is read on its
    /// own, so a missing one hides none after it. Throws when one could not
    /// be read just now.
    private func storedRecords() throws -> [(generation: Int, data: Data)] {
        try (0 ... Self.maximumGeneration).compactMap { generation in
            try load(generation: generation).map { (generation, $0) }
        }
    }

    private func load(generation: Int) throws -> Data? {
        generation == 0 ? try store.load() : try store.load(generation: generation)
    }

    private func add(_ record: Data, generation: Int) throws {
        generation == 0 ? try store.add(record) : try store.add(record, generation: generation)
    }

    /// The key state for a write. A key proven earlier in this process is
    /// read and proven again first, so nothing is sealed to a key that no
    /// longer opens or is no longer stored.
    public func sealingState() throws -> KeyState {
        lock.lock()
        defer { lock.unlock() }
        if let current {
            let stored = try load(generation: current.generation)
            if let stored, (try? Self.decode(stored)) == current.record,
               (try? proveRoundTrip(current.record)) != nil {
                return .usable(current.record)
            }
            self.current = nil
        }
        return try keyState()
    }

    /// The key new values are sealed to. A read, write or inconsistent
    /// inventory failure stops provisioning until the next request.
    ///
    /// - The newest stored record that opens its proof: that one. Records are
    ///   tried newest first; envelopes of every record keep opening with
    ///   their own key (`open` picks it by the envelope's key id).
    /// - None opens: a new key is made and proven. When it opens its proof,
    ///   the Enclave works and every stored key is gone or broken (an erased
    ///   iPhone restored from its backup has a new Enclave): the new key is
    ///   added after the newest slot, and every earlier record stays as it
    ///   is. When it does not, the Enclave refused just now: `.unproven` (or
    ///   `.unavailable(.malformedRecord)` when no record is well formed), and
    ///   nothing changes.
    /// - None is stored: a first key is made, in generation 0 unless
    ///   envelopes exist (or the scan could not finish).
    ///
    /// Nothing here moves, removes or rewrites a sealed value: envelopes of a
    /// key that no longer works stay where they are until the person chooses
    /// to set up this iPhone again (`WalletUnreadableSecrets` in the app).
    public func keyState() throws -> KeyState {
        lock.lock()
        defer { lock.unlock() }
        if let current { return .usable(current.record) }
        var records = try storedRecords()
        while true {
            let generation: Int
            let fallback: KeyState
            if let newest = records.last {
                var wellFormed = false
                for stored in records.reversed() {
                    guard let record = try? Self.decode(stored.data) else { continue }
                    wellFormed = true
                    known[record.keyID] = record
                    if (try? proveRoundTrip(record)) != nil {
                        current = (stored.generation, record)
                        return .usable(record)
                    }
                }
                generation = newest.generation + 1
                fallback = wellFormed ? .unproven : .unavailable(.malformedRecord)
            } else {
                let orphans = (try? hasSealedValues()) ?? true
                generation = orphans ? 1 : 0
                fallback = .unavailable(.creationFailed)
            }

            switch try makeKey(generation: generation, otherwise: fallback) {
            case let .resolved(state):
                return state
            case let .competing(visible):
                // Slots are add-only. The next inventory must retain every
                // earlier record and the one just seen after the failed add.
                // Each retry therefore advances to a strictly higher slot.
                let next = try storedRecords()
                let expected = records + [(generation: generation, data: visible)]
                guard expected.allSatisfy({ old in
                    next.contains { $0.generation == old.generation && $0.data == old.data }
                }) else {
                    throw KeychainSealError.wrappingKeyUnavailable(errSecNotAvailable)
                }
                records = next
            }
        }
    }

    private enum CreationResult {
        case resolved(KeyState)
        case competing(Data)
    }

    private func makeKey(generation: Int, otherwise fallback: KeyState) throws -> CreationResult {
        guard generation <= Self.maximumGeneration else { return .resolved(fallback) }
        let record: WrappingKeyRecord
        do {
            record = try keys.makeKey(policy: .deviceOnly)
            try proveRoundTrip(record)
        } catch {
            // Not remembered: it may have been a passing refusal, and the
            // next covered write tries again.
            return .resolved(fallback)
        }
        let encoded = try JSONEncoder().encode(record)
        do {
            try add(encoded, generation: generation)
        } catch {
            // An add may commit before reporting an error. Resolve any
            // visible record through a fresh inventory and proof of use.
            guard let visible = try load(generation: generation) else { throw error }
            return .competing(visible)
        }
        guard let stored = try load(generation: generation), try Self.decode(stored) == record else {
            throw KeychainSealError.integrityCheckFailed
        }
        known[record.keyID] = record
        current = (generation, record)
        return .resolved(.usable(record))
    }

    /// `TKErrorDomain` and the codes with which the Secure Enclave rejects key
    /// data it did not make: corrupted data, a bad parameter and, from iOS 27,
    /// an invalidated device key. CryptoKit passes these on unchanged. The
    /// first can also mean a locked device, so it only starts the check below,
    /// which a locked device cannot pass.
    static let enclaveErrorDomain = "CryptoTokenKit"
    static let enclaveRejections = [-3, -8, -10]

    /// An absent or mismatched key, or a device-only key rejected after an
    /// erase, warrants a separate check. A busy service, locked device, user
    /// cancellation or unrecognized error must leave the item in place.
    public static func warrantsKeyLossCheck(_ error: Error) -> Bool {
        if let sealError = error as? KeychainSealError {
            switch sealError {
            case .unknownWrappingKey: return true
            case let .wrappingKeyUnavailable(status): return status == errSecAuthFailed || status == errSecDecode
            default: return false
            }
        }
        let status = error as NSError
        if status.domain == enclaveErrorDomain { return enclaveRejections.contains(status.code) }
        return status.domain == NSOSStatusErrorDomain &&
            (status.code == Int(errSecAuthFailed) || status.code == Int(errSecDecode))
    }

    /// Explicit recovery only. Require a missing record or three consistent
    /// failures of a device-only key, with the same different working key
    /// before and after. A temporary refusal interrupts the entire check.
    public func isGone(keyID: Data) -> Bool {
        guard case let .usable(current)? = try? sealingState(), current.keyID != keyID else { return false }
        do {
            let record = try self.record(forKeyID: keyID)
            guard record.policy == .deviceOnly else { return false }
            for attempt in 0 ..< 3 {
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.1) }
                do {
                    try proveRoundTrip(record)
                    return false
                } catch {
                    guard Self.warrantsKeyLossCheck(error) else { return false }
                }
            }
        } catch KeychainSealError.unknownWrappingKey {
            // A complete inventory had no record for this key.
        } catch {
            return false
        }
        guard case let .usable(after)? = try? sealingState(), after.keyID == current.keyID else { return false }
        return true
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
