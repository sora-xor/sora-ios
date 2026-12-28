/**
 * Copyright Soramitsu Co., Ltd. All Rights Reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation
import Security

/// Retains only the Security status, never a key identifier or value.
public struct KeystoreSystemError: Error {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }
}

public class Keychain: KeystoreProtocol, KeystoreStoredValueAccess {
    /// Production wallet items have always used this non-migrating protection
    /// class. Keep it as the single typed source used by both the Security
    /// query and upgrade-safety tests; unsigned simulator test hosts cannot
    /// reliably exercise the device Keychain entitlement at runtime.
    public static let accessibility =
        kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String

    public init() {}

    /// Writes `key`, sealed when the installed seal covers `identifier`.
    public func addKey(_ key: Data, with identifier: String) throws {
        try KeychainValueSeal.withWriteLock {
            try addStoredValue(
                KeychainValueSeal.store(key, identifier: identifier, sealing: KeychainValueSeal.installed),
                with: identifier
            )
        }
    }

    private func addStoredValue(_ key: Data, with identifier: String) throws {
        guard let applicationTag = identifier.data(using: String.Encoding.utf8) else {
            throw KeystoreError.invalidIdentifierFormat
        }

        let attributes: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
            kSecAttrAccessible as String: Self.accessibility,
            kSecValueData as String: key,
        ]

        let status = SecItemAdd(attributes as CFDictionary, nil)

        let optionalError = keystoreError(for: status)
        guard optionalError == nil else { throw optionalError! }
    }

    /// Replaces the value, sealed when the installed seal covers `identifier`.
    /// A covered item's envelope is replaced only when it opens, and never by
    /// a value that cannot be sealed now (`KeychainValueSeal.checkUpdate`).
    public func updateKey(_ key: Data, with identifier: String) throws {
        try KeychainValueSeal.withWriteLock {
            let sealing = KeychainValueSeal.installed
            let stored = try KeychainValueSeal.store(key, identifier: identifier, sealing: sealing)
            try KeychainValueSeal.checkUpdate(stored, identifier: identifier, sealing: sealing) {
                try fetchStoredValue(for: identifier)
            }
            try updateStoredValue(stored, for: identifier)
        }
    }

    /// Replaces the stored bytes exactly as given. One Security update, so a
    /// reader sees either the old bytes or the new ones.
    public func replaceStoredValue(_ key: Data, for identifier: String) throws {
        try KeychainValueSeal.withWriteLock {
            try KeychainValueSeal.checkReplacement(key, identifier: identifier, sealing: KeychainValueSeal.installed)
            try updateStoredValue(key, for: identifier)
        }
    }

    /// Undoes this process's own `replaceStoredValue(replaced, ...)`: puts
    /// back the exact `original` bytes (which may be a value stored unsealed
    /// by an earlier version) only while `replaced` is what is stored.
    public func restoreStoredValue(_ original: Data, replacing replaced: Data, for identifier: String) throws -> Bool {
        try KeychainValueSeal.withWriteLock {
            var stored = try fetchStoredValue(for: identifier)
            defer { KeychainSealWipe.wipe(&stored) }
            guard stored == replaced else { return false }
            try updateStoredValue(original, for: identifier)
            var after = try fetchStoredValue(for: identifier)
            defer { KeychainSealWipe.wipe(&after) }
            return after == original
        }
    }

    private func updateStoredValue(_ key: Data, for identifier: String) throws {
        guard let applicationTag = identifier.data(using: String.Encoding.utf8) else {
            throw KeystoreError.invalidIdentifierFormat
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: key,
        ]

        let status = SecItemUpdate(query as CFDictionary, attributesToUpdate as CFDictionary)

        let optionalError = keystoreError(for: status)
        guard optionalError == nil else { throw optionalError! }
    }

    /// The value, opened when it is stored sealed.
    public func fetchKey(for identifier: String) throws -> Data {
        try KeychainValueSeal.load(
            fetchStoredValue(for: identifier),
            identifier: identifier,
            sealing: KeychainValueSeal.installed
        )
    }

    /// The stored bytes as they are, sealed or not.
    public func fetchStoredValue(for identifier: String) throws -> Data {
        guard let applicationTag = identifier.data(using: String.Encoding.utf8) else {
            throw KeystoreError.invalidIdentifierFormat
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
            kSecReturnData as String: kCFBooleanTrue as Any,
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        let optionalError = keystoreError(for: status)
        guard optionalError == nil else { throw optionalError! }

        guard let object = item as? NSData else { throw KeystoreError.unexpectedFail }

        // The same bytes, in a buffer Swift owns. A `Data` bridged from the
        // returned object copies itself on any change, so a caller's wipe of
        // a key read here would zero only that copy, never these bytes.
        guard object.length > 0 else { return Data() }
        return Data(bytes: object.bytes, count: object.length)
    }

    public func checkKey(for identifier: String) throws -> Bool {
        guard let applicationTag = identifier.data(using: String.Encoding.utf8) else {
            throw KeystoreError.invalidIdentifierFormat
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
            kSecReturnData as String: kCFBooleanFalse as Any,
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)

        let optionalError = keystoreError(for: status)

        if status == errSecItemNotFound { return false }

        guard optionalError == nil else { throw optionalError! }

        return true
    }

    public func allKeyIdentifiers() throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecReturnAttributes as String: kCFBooleanTrue as Any,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw KeystoreSystemError(status: status)
        }

        return try Self.keyIdentifiers(fromKeychainAttributes: result)
    }

    /// Decode the attributes returned by the identifier-only Security query.
    /// The same access group can contain framework keys without a SORA UTF-8
    /// application tag. They are not identifier-based wallet records and must
    /// not make otherwise readable wallet keys unavailable during an upgrade.
    public static func keyIdentifiers(fromKeychainAttributes result: Any?) throws -> [String] {
        let attributes: [[String: Any]]
        if let values = result as? [[String: Any]] {
            attributes = values
        } else if let value = result as? [String: Any] {
            attributes = [value]
        } else {
            throw KeystoreError.unexpectedFail
        }

        let identifiers = attributes.compactMap { item -> String? in
            let value = item[kSecAttrApplicationTag as String]
            if let identifier = value as? String, !identifier.isEmpty {
                return identifier
            }
            if
                let data = value as? Data,
                let identifier = String(data: data, encoding: .utf8),
                !identifier.isEmpty
            {
                return identifier
            }
            return nil
        }
        // One entry per stored tag. Tags are compared by their UTF-8 bytes,
        // as the Keychain compares them: two canonically equivalent spellings
        // are two items, and `Set<String>` would keep only one of them.
        var seen = Set<Data>()
        return identifiers
            .filter { seen.insert(Data($0.utf8)).inserted }
            .sorted { Data($0.utf8).lexicographicallyPrecedes(Data($1.utf8)) }
    }

    public func deleteKey(for identifier: String) throws {
        KeychainValueSeal.writeLock.lock()
        defer { KeychainValueSeal.writeLock.unlock() }
        guard let applicationTag = identifier.data(using: String.Encoding.utf8) else {
            throw KeystoreError.invalidIdentifierFormat
        }

        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: applicationTag,
        ]

        let status = SecItemDelete(query as CFDictionary)

        let optionalError = keystoreError(for: status)
        guard optionalError == nil else { throw optionalError! }
    }

    private func keystoreError(for status: OSStatus) -> Error? {
        guard status != errSecDuplicateItem else { return KeystoreError.duplicatedItem }
        guard status != errSecItemNotFound else { return KeystoreError.noKeyFound }
        guard status == errSecSuccess else { return KeystoreSystemError(status: status) }

        return nil
    }
}
