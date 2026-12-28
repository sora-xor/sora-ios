// Copyright (c) 2026, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import Darwin
import CryptoKit
import IrohaCrypto
import SoraKeystore

/// Ownership survives uninstall, independently of this installation's app PIN.
/// Every write is a device-only Keychain item. Call expensive methods off main.
final class WalletOwnerPIN {
    static let bindingSuffix = "-ownerPin"
    static let throttleSuffix = "-ownerPinThrottle"
    static let appThrottleTag = "wallet-app-pin-throttle-v1"
    static let rotationTag = "wallet-owner-pin-rotation-v1"
    static let rebindPrefix = "wallet-owner-pin-rebind-v1-"
    static let setupPrefix = "wallet-owner-pin-setup-v1-"
    private static let lock = NSRecursiveLock()
    private static let processBootFallback = UUID().uuidString

    enum Failure: LocalizedError, Equatable {
        case invalidRecord, authenticationRequired, persistenceFailed, invalidPIN
        /// A PIN change whose journal is saved but could not be finished yet.
        /// The next unlock finishes it first, so the new PIN is the one to use.
        case newPINPending
        var errorDescription: String? {
            switch self {
            case .authenticationRequired:
                return WalletUX.text("Enter the current app PIN to authorize this change.")
            case .invalidPIN:
                return WalletUX.text("Enter a valid PIN.")
            case .invalidRecord, .persistenceFailed:
                return WalletUX.text("The PIN update could not be completed. Try again. Your wallet keys are unchanged.")
            case .newPINPending:
                return WalletUX.text("Your new PIN was saved. Use it the next time you unlock the app. Your wallet keys are unchanged.")
            }
        }
    }

    struct Binding: Codable, Equatable {
        let version: Int
        let salt: Data
        let verifier: Data

        init(pin: String) throws {
            version = 1
            salt = try Data.generateRandomBytes(of: 16)
            verifier = try Self.derive(pin, salt: salt)
        }

        /// The binding a PIN verifier already holds (`WalletPINVerifier.binding`).
        init(salt: Data, verifier: Data) {
            version = 1
            self.salt = salt
            self.verifier = verifier
        }

        func matches(_ pin: String) throws -> Bool {
            guard version == 1, salt.count == 16, verifier.count == 32 else {
                throw Failure.invalidRecord
            }
            var candidate = try Self.derive(pin, salt: salt)
            defer { candidate.resetBytes(in: 0..<candidate.count) }
            return LegacySoraIdentityValidator.constantTimeEqual(candidate, verifier)
        }

        private static func derive(_ pin: String, salt: Data) throws -> Data {
            var input = Data(pin.utf8)
            defer { input.resetBytes(in: 0..<input.count) }
            return try IRScryptKeyDeriviation().deriveKey(
                from: input, salt: salt, scryptN: 32768, scryptP: 1, scryptR: 8, length: 32)
        }
    }

    struct Throttle: Codable, Equatable {
        /// Seconds since the device started, counting the time it sleeps, as the
        /// countdown on screen does. Setting the date does not move it.
        static let continuousClock = "continuous"

        var failures: Int
        var wait: TimeInterval
        var uptime: TimeInterval
        var boot: String
        /// Missing in a record written up to 3.9.6. That clock stopped while the
        /// iPhone slept, so a wait the screen had counted down was refused again
        /// with most of it left. Such a record is still read on its own clock.
        var clock: String? = nil

        /// Seconds of the wait still to go. After a restart (or a start later
        /// than now) the step begins again: that never shortens a wait.
        mutating func remaining(at time: Time) -> (left: TimeInterval, restarted: Bool) {
            guard wait > 0 else { return (0, false) }
            let current = clock == Self.continuousClock ? time.uptime : time.awake
            guard boot == time.boot, current >= uptime else {
                begin(at: time)
                return (wait, true)
            }
            return (wait - (current - uptime), false)
        }

        mutating func begin(at time: Time) {
            uptime = time.uptime
            boot = time.boot
            clock = Self.continuousClock
        }

        struct Time {
            let uptime: TimeInterval
            /// The earlier clock, which stops while the device sleeps.
            let awake: TimeInterval
            let boot: String
        }
    }

    /// Version 1 (up to 3.9.4) carried the new PIN itself; version 2 carries
    /// only its verifier. Both finish; only version 2 is written.
    private struct Rotation: Codable {
        let version: Int
        var pin: Data? = nil
        var pinVerifier: WalletPINVerifier? = nil
        let bindings: [String: Binding]
        let finishSetup: Bool
        var setupIntents: [String: UUID]? = nil
    }

    struct SetupIntent: Codable {
        let version: Int
        let operationID: UUID
        let account: AccountItem

        func matches(_ other: AccountItem) -> Bool {
            account.address == other.address && account.publicKeyData == other.publicKeyData &&
                account.cryptoType == other.cryptoType && account.networkType == other.networkType
        }
    }

    /// Only a successful owner-PIN check creates this address-scoped import grant.
    final class RetainedAuthorization {
        let addresses: Set<String>
        fileprivate init(addresses: Set<String>) { self.addresses = addresses }
    }

    private struct Rebinding: Codable {
        let version: Int
        let address: String
        let binding: Binding
        var consumedSetupIntent: UUID? = nil
    }

    /// Only minted after a submitted PIN matches this install's PIN. A stored
    /// PIN or biometric success never mints an authorization.
    final class Authorization {
        /// `WalletPINRecord.generation` of the PIN it was minted for.
        fileprivate let generation: Data
        fileprivate let addresses: Set<String>
        fileprivate var consumed = false
        fileprivate init(generation: Data, addresses: Set<String>) {
            self.generation = generation
            self.addresses = addresses
        }
    }

    private let keystore: KeystoreProtocol
    private let settings: SettingsManagerProtocol
    private let recoveryGate: WalletRecoveryCapabilityGate
    private let now: () -> Date
    private let uptime: () -> TimeInterval
    private let awakeUptime: () -> TimeInterval
    private let boot: () -> String

    init(keystore: KeystoreProtocol, settings: SettingsManagerProtocol,
         recoveryGate: WalletRecoveryCapabilityGate = .shared,
         now: @escaping () -> Date = Date.init,
         uptime: @escaping () -> TimeInterval = SecurityLayerInteractor.continuousUptime,
         awakeUptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         boot: @escaping () -> String = WalletOwnerPIN.bootIdentifier) {
        self.keystore = keystore
        self.settings = settings
        self.recoveryGate = recoveryGate
        self.now = now
        self.uptime = uptime
        self.awakeUptime = awakeUptime
        self.boot = boot
    }

    static func bootIdentifier() -> String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0,
              size > 1, size < 256 else { return processBootFallback }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0) == 0 else {
            return processBootFallback
        }
        return String(cString: bytes)
    }

    static func boundAddresses(keystore: KeystoreProtocol) throws -> Set<String> {
        try synchronized {
            Set(try keystore.allKeyIdentifiers().filter { $0.hasSuffix(bindingSuffix) }
                .map { String($0.dropLast(bindingSuffix.count)) })
        }
    }

    private static func synchronized<T>(_ action: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try action()
    }

    /// What `read` and `recoverRotation` accept; `save` and `saveRotation`
    /// refuse to write anything beyond it.
    private static let maximumRecordBytes = 1024 * 1024
    private static let maximumRotationBindings = 4096

    /// The encoded record and its read-back are zeroed once compared: a
    /// rotation journal can hold a PIN, and every record holds verifiers.
    /// A record its reader would refuse is never written.
    private func save<T: Codable>(_ value: T, tag: String) throws {
        var bytes = try JSONEncoder().encode(value)
        defer { WalletSecretWipe.wipe(&bytes) }
        guard bytes.count < Self.maximumRecordBytes else { throw Failure.invalidRecord }
        try keystore.saveKey(bytes, with: tag)
        var readBack = try keystore.fetchKey(for: tag)
        defer { WalletSecretWipe.wipe(&readBack) }
        guard readBack == bytes else { throw Failure.persistenceFailed }
    }

    /// A journal `recoverRotation` would refuse is never written: it would
    /// stop every later PIN check.
    private func saveRotation(_ transaction: Rotation) throws {
        guard transaction.bindings.count <= Self.maximumRotationBindings else { throw Failure.invalidRecord }
        try save(transaction, tag: Self.rotationTag)
    }

    /// The bytes read are zeroed once decoded.
    private func read<T: Decodable>(_ type: T.Type, tag: String) throws -> T? {
        guard var data = try keystore.loadIfKeyExists(tag) else { return nil }
        defer { WalletSecretWipe.wipe(&data) }
        guard data.count < Self.maximumRecordBytes else { throw Failure.invalidRecord }
        return try JSONDecoder().decode(type, from: data)
    }

    /// Run before any PIN read or biometric authorization. A durable, previously
    /// authorized transaction always completes before another auth can start.
    func recoverRotation() throws {
        try Self.synchronized {
            guard let transaction = try read(Rotation.self, tag: Self.rotationTag) else { return }
            guard transaction.bindings.count <= Self.maximumRotationBindings else { throw Failure.invalidRecord }
            // Version 1 names the PIN; version 2 its verifier, whose own binding
            // is the one every wallet in the transaction gets.
            let pin: String?
            var verifier: WalletPINVerifier
            switch transaction.version {
            case 1:
                guard let bytes = transaction.pin, let value = String(data: bytes, encoding: .utf8),
                      Self.validPIN(value) else { throw Failure.invalidRecord }
                pin = value
                verifier = try WalletPINVerifier(pin: value)
            case 2:
                guard let recorded = transaction.pinVerifier, recorded.isWellFormed else {
                    throw Failure.invalidRecord
                }
                pin = nil
                verifier = recorded
            default:
                throw Failure.invalidRecord
            }
            for (address, operationID) in transaction.setupIntents ?? [:] {
                if let intent = try read(SetupIntent.self, tag: Self.setupPrefix + address) {
                    guard intent.version == 1, intent.operationID == operationID,
                          intent.account.address == address else { throw Failure.invalidRecord }
                }
            }
            for (address, binding) in transaction.bindings.sorted(by: { $0.key < $1.key }) {
                if let pin {
                    guard try binding.matches(pin) else { throw Failure.invalidRecord }
                } else {
                    guard verifier.owns(binding) else { throw Failure.invalidRecord }
                }
                try save(binding, tag: address + Self.bindingSuffix)
            }
            if let pin {
                // A journal from 3.9.4 or earlier: its PIN is stored as a
                // verifier, never as itself.
                verifier.recordOwnership(of: try Self.bindingsOpened(by: pin, keystore: keystore))
            }
            try Self.storeVerifier(verifier, keystore: keystore, provenBy: pin)
            if transaction.finishSetup {
                // The durable intent, not a preferences hint, grants initial setup.
                // A retry may find an already consumed intent; it must never consume
                // a newer import operation for the same address.
                for (address, operationID) in transaction.setupIntents ?? [:] {
                    let tag = Self.setupPrefix + address
                    if let intent = try read(SetupIntent.self, tag: tag) {
                        guard intent.version == 1, intent.operationID == operationID,
                              intent.account.address == address else { throw Failure.invalidRecord }
                        try keystore.deleteKey(for: tag)
                        guard try !keystore.checkKey(for: tag) else { throw Failure.persistenceFailed }
                    }
                }
                WalletPendingPinSetup.finish(settings)
            }
            try keystore.deleteKey(for: Self.rotationTag)
        }
    }

    private static func validPIN(_ pin: String) -> Bool {
        [4, 6].contains(pin.utf8.count) && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// Writes the PIN verifier and reads it back. With `pin`, the verifier
    /// must open with it before anything is written.
    static func storeVerifier(_ verifier: WalletPINVerifier, keystore: KeystoreProtocol,
                              provenBy pin: String?) throws {
        guard verifier.isWellFormed else { throw Failure.invalidRecord }
        if let pin { guard try verifier.matches(pin) else { throw Failure.invalidRecord } }
        var json = try JSONEncoder().encode(verifier)
        defer { WalletSecretWipe.wipe(&json) }
        try keystore.saveKey(json, with: KeystoreTag.pincode.rawValue)
        guard try WalletPINRecord.load(keystore) == .verifier(verifier) else { throw Failure.persistenceFailed }
    }

    /// Every owner binding, settled or waiting to settle, that `pin` opens.
    /// A malformed record opens nothing; a derivation or read failure throws,
    /// so a transient error never becomes a binding left out for good.
    static func bindingsOpened(by pin: String, keystore: KeystoreProtocol) throws -> [Binding] {
        var result: [Binding] = []
        for tag in try keystore.allKeyIdentifiers().sorted() {
            let binding: Binding?
            if tag.hasSuffix(bindingSuffix) {
                binding = try keystore.loadIfKeyExists(tag).flatMap { try? JSONDecoder().decode(Binding.self, from: $0) }
            } else if tag.hasPrefix(rebindPrefix) {
                binding = try keystore.loadIfKeyExists(tag)
                    .flatMap { try? JSONDecoder().decode(Rebinding.self, from: $0) }?.binding
            } else { continue }
            guard let binding, binding.version == 1, binding.salt.count == 16, binding.verifier.count == 32 else {
                continue
            }
            if try binding.matches(pin) { result.append(binding) }
        }
        return result
    }

    private func proven(_ accounts: [AccountItem]) throws -> [AccountItem] {
        try recoveryGate.requireAuthorizedLifecycleContinuation()
        return try accounts.filter { account in
            guard settings.bool(for: "wallet.watchOnly.\(account.address)") != true else { return false }
            do {
                guard var key = try LegacySoraSecretResolver.resolve(account: account, keystore: keystore,
                                                                    recoveryGate: recoveryGate) else { return false }
                defer { key.resetBytes(in: 0..<key.count) }
                return true
            } catch where LegacySoraIdentityValidator.isAccountIdentityFailure(error) { return false }
        }
    }

    /// Manual normal PIN entry is the sole reconciliation path after 3.8.6
    /// changes the app PIN. Only rows actually present in this install qualify.
    func authenticateCurrent(_ pin: String, accounts: [AccountItem]) throws -> Authorization {
        try Self.synchronized {
            try recoverRotation()
            try WalletCredentialRepair.requireNoPendingRepair(keystore: keystore)
            guard try pendingSetupIntents(accounts: accounts).isEmpty, Self.validPIN(pin) else {
                throw Failure.authenticationRequired
            }
            // Read before the attempt is counted: a record that cannot be
            // read now is not a wrong PIN and must not add a wait.
            guard let record = try WalletPINRecord.load(keystore) else { throw KeystoreError.noKeyFound }
            try reserveCurrentPINAttempt()
            guard try record.matches(pin) else {
                throw WalletRetainedPinGate.Failure.incorrectPin(attemptsBeforeWait: 0)
            }
            try keystore.deleteKey(for: Self.appThrottleTag)
            let recorded: WalletPINVerifier?
            if case let .verifier(current) = record { recorded = current } else { recorded = nil }
            // An unavailable wallet stays unbound, but does not prevent access
            // to the authenticated recovery UI. Reconciliation never guesses.
            let accounts = (try? proven(accounts)) ?? []
            var unbound: [String] = []
            var opened: [Binding] = []
            for account in accounts {
                if let existing = try read(Binding.self, tag: account.address + Self.bindingSuffix),
                   try recorded?.owns(existing) == true || existing.matches(pin) {
                    opened.append(existing)
                    continue
                }
                unbound.append(account.address)
            }
            // Bindings to write: a PIN stored by 3.9.4 or earlier is replaced by
            // its verifier in the same journal, with the bindings it opens
            // recorded as its own (otherwise the launch conversion does it).
            var verifier = recorded
            if verifier == nil, !unbound.isEmpty {
                var converted = try WalletPINVerifier(pin: pin)
                converted.recordOwnership(of: try Self.bindingsOpened(by: pin, keystore: keystore))
                verifier = converted
            }
            if var verifier {
                verifier.recordOwnership(of: opened)
                // The journal's reader rejects what it would not accept.
                guard verifier.isWellFormed else { throw Failure.invalidRecord }
                let updates = Dictionary(uniqueKeysWithValues: unbound.map { ($0, verifier.binding) })
                if !updates.isEmpty || verifier != recorded {
                    try saveRotation(Rotation(version: 2, pinVerifier: verifier, bindings: updates, finishSetup: false))
                    try recoverRotation()
                }
                return Authorization(generation: WalletPINRecord.verifier(verifier).generation,
                                     addresses: Set(accounts.map(\.address)))
            }
            return Authorization(generation: record.generation, addresses: Set(accounts.map(\.address)))
        }
    }

    private func reserveCurrentPINAttempt() throws {
        let time = currentTime()
        var value = try read(Throttle.self, tag: Self.appThrottleTag) ?? Throttle(
            failures: 0, wait: 0, uptime: time.uptime, boot: time.boot)
        guard value.failures >= 0, value.failures < Int.max, value.wait >= 0, value.wait <= 1800,
              value.uptime.isFinite, value.uptime >= 0 else { throw Failure.invalidRecord }
        let (remaining, restarted) = value.remaining(at: time)
        if restarted { try save(value, tag: Self.appThrottleTag) }
        if remaining > 0 { throw WalletRetainedPinGate.Failure.locked(until: now().addingTimeInterval(remaining)) }
        value.failures += 1
        value.wait = WalletRetainedPinGate.cooldown(afterFailures: value.failures)
        value.begin(at: time)
        try save(value, tag: Self.appThrottleTag)
    }

    private func currentTime() -> Throttle.Time {
        Throttle.Time(uptime: uptime(), awake: awakeUptime(), boot: boot())
    }

    /// A setup claim is created only by a journaled insert with supplied-material
    /// proof or an owner-PIN grant, before it writes keys or commits a row. The
    /// operation ID binds consumption to that exact insert; unrelated claims left
    /// after uninstall cannot authorize a different account identity.
    func prepareInitialSetup(account: AccountItem, operationID: UUID) throws {
        try Self.synchronized {
            try recoverRotation()
            try save(SetupIntent(version: 1, operationID: operationID, account: account),
                     tag: Self.setupPrefix + account.address)
        }
    }

    private func pendingSetupIntents(accounts: [AccountItem]) throws -> [String: SetupIntent] {
        var result: [String: SetupIntent] = [:]
        for account in accounts {
            if let intent = try read(SetupIntent.self, tag: Self.setupPrefix + account.address) {
                guard intent.version == 1, intent.matches(account) else { throw Failure.invalidRecord }
                result[account.address] = intent
            }
        }
        return result
    }

    func requiresInitialSetup(accounts: [AccountItem]) throws -> Bool {
        try Self.synchronized { try !pendingSetupIntents(accounts: accounts).isEmpty }
    }

    /// Read-only. Biometry never binds; a typed PIN binds every proven account
    /// (authenticateCurrent). False while one has no binding record at all.
    /// Any record counts: a malformed one is authenticateCurrent's to reject,
    /// and a typed PIN cannot replace it. Unproven rows never count; Keychain
    /// read errors are thrown.
    func hasBindings(accounts: [AccountItem]) throws -> Bool {
        try Self.synchronized {
            let unbound = try accounts.filter { try !keystore.checkKey(for: $0.address + Self.bindingSuffix) }
            guard !unbound.isEmpty else { return true }
            return try proven(unbound).isEmpty
        }
    }

    /// Routing-only preflight. A missing app PIN does not prove ownership of
    /// retained signing rows. The writer repeats these checks under its lease.
    func validateInitialSetupEligibility(accounts: [AccountItem]) throws {
        try Self.synchronized {
            guard !accounts.isEmpty else { throw Failure.authenticationRequired }
            let intents = try pendingSetupIntents(accounts: accounts)
            if !intents.isEmpty {
                // Every row that can sign needs a claim. A row with no keys
                // on this iPhone has no signing authority to claim.
                guard try Set(intents.keys) == Set(proven(accounts).map(\.address)) else {
                    throw Failure.authenticationRequired
                }
            } else if try !keystore.checkKey(for: KeystoreTag.pincode.rawValue) {
                guard try proven(accounts).isEmpty else { throw Failure.authenticationRequired }
            }
        }
    }

    /// Wallets already in this installation's database whose PIN was never
    /// saved: App Store 3.8.6 opened PIN setup for them, and an update must do
    /// the same instead of stopping. A reinstall cannot reach this state: it
    /// keeps the PIN item, and its database has no rows for retained wallets.
    /// A wallet with an owner record stays with that record: only its own PIN
    /// may claim it, so nothing is authorized while one exists.
    func authorizeInitialSetupWithoutPIN(accounts: [AccountItem]) throws {
        try Self.synchronized {
            guard try !keystore.checkKey(for: KeystoreTag.pincode.rawValue) else { return }
            let signing = try proven(accounts)
            guard try signing.allSatisfy({ try !keystore.checkKey(for: $0.address + Self.bindingSuffix) }) else {
                return
            }
            for account in signing where try !keystore.checkKey(for: Self.setupPrefix + account.address) {
                try prepareInitialSetup(account: account, operationID: UUID())
            }
        }
    }

    /// False when this wallet has an owner record that the installation's
    /// current PIN does not open (or a record that cannot be read). The
    /// automatic database repair then leaves that wallet to its owner PIN.
    func currentPINMayOwn(address: String) throws -> Bool {
        try Self.synchronized {
            let tag = address + Self.bindingSuffix
            guard try keystore.checkKey(for: tag) else { return true }
            let binding: Binding?
            do { binding = try read(Binding.self, tag: tag) } catch is DecodingError { return false }
            guard let binding, let record = try WalletPINRecord.load(keystore) else { return false }
            return (try? record.owns(binding)) == true
        }
    }

    /// Reconciliation and the actual row read share one lifecycle lease. A reset
    /// cannot substitute a different generation between proof and authentication.
    func authenticateCurrent(_ pin: String, currentAccounts: () throws -> [AccountItem]) throws -> Authorization {
        let lease = WalletLifecycleCoordinator.shared.acquire()
        defer { lease.release() }
        let accounts = try currentAccounts()
        try prepareAuthenticationWhileLeased(accounts: accounts)
        return try authenticateCurrent(pin, accounts: accounts)
    }

    private func prepareAuthenticationWhileLeased(accounts: [AccountItem]) throws {
        try Self.synchronized {
            try recoverRotation()
            try WalletCredentialRepair(keystore: keystore, settings: settings, recoveryGate: recoveryGate)
                .resumePending(accounts: accounts)
            if try keystore.allKeyIdentifiers().contains(where: { $0.hasPrefix(Self.rebindPrefix) }) {
                try recoveryGate.requireAuthorizedLifecycleContinuation()
                try settleRebindings(currentAddresses: Set(accounts.map(\.address)))
            }
            guard try pendingSetupIntents(accounts: accounts).isEmpty else {
                throw Failure.authenticationRequired
            }
        }
    }

    func prepareRetainedAuthentication(currentAccounts: () throws -> [AccountItem]) throws -> [AccountItem] {
        let lease = WalletLifecycleCoordinator.shared.acquire()
        defer { lease.release() }
        let accounts = try currentAccounts()
        try Self.synchronized {
            try recoverRotation()
            try WalletCredentialRepair(keystore: keystore, settings: settings, recoveryGate: recoveryGate)
                .resumePending(accounts: accounts)
            try settleRebindings(currentAddresses: Set(accounts.map(\.address)))
        }
        return accounts
    }

    func prepareAuthentication(currentAccounts: () throws -> [AccountItem]) throws {
        let lease = WalletLifecycleCoordinator.shared.acquire()
        defer { lease.release() }
        try prepareAuthenticationWhileLeased(accounts: currentAccounts())
    }

    func setInitialPIN(_ pin: String, accounts: [AccountItem]) throws {
        try Self.synchronized {
            try recoverRotation()
            try WalletCredentialRepair.requireNoPendingRepair(keystore: keystore)
            guard !accounts.isEmpty else { throw Failure.authenticationRequired }
            let intents = try pendingSetupIntents(accounts: accounts)
            if intents.isEmpty {
                if try keystore.checkKey(for: KeystoreTag.pincode.rawValue) {
                    // A completed save can be retried, but a stale defaults flag
                    // must never permit replacing the already established PIN.
                    _ = try authenticateCurrent(pin, accounts: accounts)
                    WalletPendingPinSetup.finish(settings)
                    return
                }
                // A new iPhone may restore read-only database rows without any
                // device-only keys. Its app PIN grants no retained-key ownership.
                guard try proven(accounts).isEmpty else { throw Failure.authenticationRequired }
                try writeRotation(pin, accounts: [], finishSetup: true)
                return
            }
            let verified = try proven(accounts)
            guard Set(intents.keys) == Set(verified.map(\.address)) else {
                throw Failure.authenticationRequired
            }
            try writeRotation(pin, accounts: verified, finishSetup: true,
                              setupIntents: intents.mapValues(\.operationID))
        }
    }

    func rotate(to pin: String, authorization: Authorization, accounts: [AccountItem]) throws {
        try Self.synchronized {
            try recoverRotation()
            try WalletCredentialRepair.requireNoPendingRepair(keystore: keystore)
            guard let stored = try WalletPINRecord.load(keystore) else { throw KeystoreError.noKeyFound }
            let accounts = try proven(accounts)
            if authorization.consumed, try stored.matches(pin),
               Set(accounts.map(\.address)).isSubset(of: authorization.addresses) {
                _ = try authenticateCurrent(pin, accounts: accounts)
                return
            }
            guard !authorization.consumed,
                  authorization.generation == stored.generation,
                  Set(accounts.map(\.address)).isSubset(of: authorization.addresses) else {
                throw Failure.authenticationRequired
            }
            authorization.consumed = true
            do { try writeRotation(pin, accounts: accounts, finishSetup: false) }
            catch {
                let writeError = error
                switch try? keystore.checkKey(for: Self.rotationTag) {
                case false?:
                    authorization.consumed = false
                    throw writeError
                case nil:
                    throw writeError
                case true?:
                    // The saved journal is the change: the next unlock finishes
                    // it before checking any PIN. Finish it now if possible;
                    // otherwise say so, never that the old PIN still applies.
                    do {
                        try recoverRotation()
                    } catch is DecodingError {
                        throw writeError
                    } catch Failure.invalidRecord {
                        throw writeError
                    } catch {
                        throw Failure.newPINPending
                    }
                }
            }
        }
    }

    private func writeRotation(_ pin: String, accounts: [AccountItem], finishSetup: Bool,
                               setupIntents: [String: UUID] = [:]) throws {
        guard Self.validPIN(pin) else { throw Failure.invalidPIN }
        var verifier = try WalletPINVerifier(pin: pin)
        // Wallets outside this change (retained, unproven) whose binding the
        // new PIN also opens stay this PIN's, as when the PIN itself was kept.
        verifier.recordOwnership(of: try Self.bindingsOpened(by: pin, keystore: keystore))
        guard verifier.isWellFormed else { throw Failure.invalidRecord }
        var bindings: [String: Binding] = [:]
        for account in accounts { bindings[account.address] = verifier.binding }
        try saveRotation(Rotation(version: 2, pinVerifier: verifier, bindings: bindings, finishSetup: finishSetup,
                                  setupIntents: setupIntents))
        try recoverRotation()
    }

    func authorizeRetained(_ pin: String, addresses: Set<String>) throws -> RetainedAuthorization {
        RetainedAuthorization(addresses: try verifyRetained(pin, addresses: addresses))
    }

    /// Returning a preserved database must not let this install's PIN claim
    /// another wallet. All retained material named by its rows needs an owner
    /// grant before those rows can become ordinary authenticated accounts.
    func requirePreservedOwners(accounts: [AccountItem], authorizations: [RetainedAuthorization]) throws {
        let granted = authorizations.reduce(into: Set<String>()) { $0.formUnion($1.addresses) }
        for account in accounts {
            let tags = [KeystoreTag.secretKeyTagForAddress(account.address),
                        KeystoreTag.entropyTagForAddress(account.address),
                        KeystoreTag.seedTagForAddress(account.address)]
            let hasScoped = try tags.contains { try keystore.checkKey(for: $0) }
            let hasLegacy = try keystore.checkKey(for: KeystoreTag.legacyEntropy.rawValue)
            guard !(hasScoped || hasLegacy) || granted.contains(account.address) else {
                throw Failure.authenticationRequired
            }
        }
    }

    /// Explicitly chosen protection for a returned file set. The caller holds
    /// the lifecycle lease and has proved the live wallet is empty. Rotation
    /// remains durable even if the process stops before the first file moves.
    func setPINForPreservedRestore(_ pin: String, accounts: [AccountItem],
                                   authorizations: [RetainedAuthorization]) throws {
        try Self.synchronized {
            try recoverRotation()
            try WalletCredentialRepair.requireNoPendingRepair(keystore: keystore)
            try requirePreservedOwners(accounts: accounts, authorizations: authorizations)
            guard Self.validPIN(pin) else { throw Failure.invalidPIN }
            let verified = try proven(accounts)
            if let stored = try WalletPINRecord.load(keystore), try stored.matches(pin),
               try verified.allSatisfy({ account in
                   try read(Binding.self, tag: account.address + Self.bindingSuffix)?.matches(pin) == true
               }) { return }
            try writeRotation(pin, accounts: verified, finishSetup: true)
        }
    }

    /// Returns only the wallets this PIN owns. A success never resets another
    /// wallet's counter. Reserve each attempt durably before computing its KDF.
    func verifyRetained(_ pin: String, addresses: Set<String>) throws -> Set<String> {
        try Self.synchronized {
            try recoverRotation()
            guard try !keystore.allKeyIdentifiers().contains(where: { $0.hasPrefix(Self.rebindPrefix) }) else {
                throw Failure.authenticationRequired
            }
            let candidates = try addresses.intersection(Self.boundAddresses(keystore: keystore)).sorted()
            guard !candidates.isEmpty else { throw WalletRetainedPinGate.Failure.noRetainedPin }
            var matched = Set<String>()
            var waits: [Date] = []
            var attemptsRemaining = WalletRetainedPinGate.failuresBeforeWait
            for address in candidates {
                let tag = address + Self.throttleSuffix
                guard let binding = try read(Binding.self, tag: address + Self.bindingSuffix) else { continue }
                let time = currentTime()
                var throttle = try read(Throttle.self, tag: tag) ?? Throttle(
                    failures: 0, wait: 0, uptime: time.uptime, boot: time.boot)
                guard throttle.failures >= 0, throttle.failures < Int.max,
                      throttle.wait >= 0, throttle.wait <= 1800,
                      throttle.uptime.isFinite, throttle.uptime >= 0 else { throw Failure.invalidRecord }
                // A reboot (or unavailable boot ID across process restarts)
                // restarts the full remaining step; wall time grants no guesses.
                let (remaining, restarted) = throttle.remaining(at: time)
                if restarted { try save(throttle, tag: tag) }
                if remaining > 0 { waits.append(now().addingTimeInterval(remaining)); continue }
                throttle.failures += 1
                throttle.wait = WalletRetainedPinGate.cooldown(afterFailures: throttle.failures)
                throttle.begin(at: time)
                try save(throttle, tag: tag)
                if !pin.isEmpty, try binding.matches(pin) {
                    matched.insert(address)
                    try keystore.deleteKey(for: tag)
                } else if throttle.wait > 0 {
                    waits.append(now().addingTimeInterval(throttle.wait))
                } else {
                    attemptsRemaining = min(attemptsRemaining,
                                            WalletRetainedPinGate.failuresBeforeWait - throttle.failures)
                }
            }
            if !matched.isEmpty { return matched }
            if let until = waits.min() { throw WalletRetainedPinGate.Failure.locked(until: until) }
            throw WalletRetainedPinGate.Failure.incorrectPin(attemptsBeforeWait: attemptsRemaining)
        }
    }

    /// Call only after proof of supplied import material, or after the owner PIN
    /// matched this address and the user explicitly accepted the new protection.
    /// The binding is published only if the row commits; an interrupted insert
    /// is settled from the account database before another authentication.
    func prepareRebinding(address: String, to pin: String, consumeSetupIntent: Bool = false) throws {
        try Self.synchronized {
            try recoverRotation()
            guard Self.validPIN(pin) else { throw Failure.invalidPIN }
            let setup = try read(SetupIntent.self, tag: Self.setupPrefix + address)
            var binding: Binding?
            if consumeSetupIntent || setup == nil {
                guard let stored = try WalletPINRecord.load(keystore) else { throw KeystoreError.noKeyFound }
                guard try stored.matches(pin) else { throw Failure.authenticationRequired }
                if case let .verifier(verifier) = stored { binding = verifier.binding }
            }
            try writeRebinding(address: address, binding: binding ?? Binding(pin: pin),
                               consumedSetupIntent: consumeSetupIntent ? setup?.operationID : nil)
        }
    }

    /// The account just inserted gets the installation's current PIN, read
    /// from its record: the PIN itself up to 3.9.4, the verifier's own
    /// binding after. Nothing happens while no PIN is set.
    func prepareRebindingToCurrentPIN(address: String, consumeSetupIntent: Bool) throws {
        try Self.synchronized {
            // A pending PIN change finishes first, so the binding is the new PIN's.
            try recoverRotation()
            switch try WalletPINRecord.load(keystore) {
            case nil:
                return
            case let .legacy(pin)?:
                try prepareRebinding(address: address, to: pin, consumeSetupIntent: consumeSetupIntent)
            case let .verifier(verifier)?:
                guard verifier.isWellFormed else { throw Failure.invalidPIN }
                let setup = try read(SetupIntent.self, tag: Self.setupPrefix + address)
                try writeRebinding(address: address, binding: verifier.binding,
                                   consumedSetupIntent: consumeSetupIntent ? setup?.operationID : nil)
            }
        }
    }

    private func writeRebinding(address: String, binding: Binding, consumedSetupIntent: UUID?) throws {
        let tag = Self.rebindPrefix + address
        guard try !keystore.checkKey(for: tag) else { throw Failure.persistenceFailed }
        try save(Rebinding(version: 1, address: address, binding: binding,
                           consumedSetupIntent: consumedSetupIntent), tag: tag)
    }

    func settleRebindings(currentAddresses: Set<String>) throws {
        try Self.synchronized {
            try recoverRotation()
            for tag in try keystore.allKeyIdentifiers().filter({ $0.hasPrefix(Self.rebindPrefix) }).sorted() {
                guard let pending = try read(Rebinding.self, tag: tag), pending.version == 1,
                      tag == Self.rebindPrefix + pending.address,
                      pending.binding.version == 1, pending.binding.salt.count == 16,
                      pending.binding.verifier.count == 32 else { throw Failure.invalidRecord }
                if currentAddresses.contains(pending.address) {
                    let setupTag = Self.setupPrefix + pending.address
                    if let expected = pending.consumedSetupIntent,
                       let setup = try read(SetupIntent.self, tag: setupTag) {
                        guard setup.version == 1, setup.operationID == expected,
                              setup.account.address == pending.address else { throw Failure.invalidRecord }
                    }
                    try save(pending.binding, tag: pending.address + Self.bindingSuffix)
                    if pending.consumedSetupIntent != nil {
                        try keystore.deleteKeyIfExists(for: setupTag)
                        guard try !keystore.checkKey(for: setupTag) else { throw Failure.persistenceFailed }
                    }
                }
                try keystore.deleteKey(for: tag)
            }
        }
    }
}
