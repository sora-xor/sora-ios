// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import IrohaCrypto
import SoraKeystore

/// The wallet's Ethereum account: m/44'/60'/0'/0/0 of the wallet's own
/// recovery phrase (the account MetaMask opens for the same phrase).
///
/// The private key exists only inside `sign`: the phrase is read through
/// the same proven-backup path as SORA signing (`WalletBackupMaterial`,
/// under the wallet lifecycle lease and the recovery gate), the key is
/// derived, used once and wiped before `sign` returns. Only the address is
/// kept, per SORA account. A wallet without a phrase (raw seed or JSON
/// import) has no Ethereum account.
///
/// Wipes follow `WalletSecretWipe`: each secret is wiped by its one owner,
/// after every alias is gone and the autorelease pool of the work that read it
/// has drained. What this class reads from the Keychain (the entropy, the
/// stored seed) is in buffers Swift allocated and is zeroed in place. The key
/// is derived from the entropy in buffers of its own (`HashiBridgeOwnedKeys`:
/// the phrase as bytes, never a String; the seed; every BIP32 step) and signs
/// through libsecp256k1 directly, so no Objective-C object holds a copy.
final class HashiBridgeEthereumKeys {
    enum Failure: Error, Equatable {
        case noPhrase
        case walletUnavailable
        case signerMismatch
        /// The wallet's SORA key is derived with a password (`///password` in its derivation path).
        case passwordProtected
    }

    private let keystore: KeystoreProtocol
    private let settings: SettingsManagerProtocol
    private let lifecycleCoordinator: WalletLifecycleCoordinator
    private let recoveryGate: WalletRecoveryCapabilityGate
    private let selectedAccount: () -> AccountItem?
    private let isWatchOnly: (String) -> Bool
    /// Test seam: the proven phrase for an account, or nil without one.
    private let phraseOverride: ((AccountItem) throws -> String?)?
    /// Test seam, with `phraseOverride`: the account's derivation path.
    private let derivationPathOverride: ((AccountItem) -> String?)?

    init(keystore: KeystoreProtocol = Keychain(),
         settings: SettingsManagerProtocol = SettingsManager.shared,
         lifecycleCoordinator: WalletLifecycleCoordinator = .shared,
         recoveryGate: WalletRecoveryCapabilityGate = .shared,
         selectedAccount: @escaping () -> AccountItem? = { SelectedWalletSettings.shared.currentAccount },
         isWatchOnly: @escaping (String) -> Bool = { SettingsManager.shared.bool(for: "wallet.watchOnly.\($0)") == true },
         phraseOverride: ((AccountItem) throws -> String?)? = nil,
         derivationPathOverride: ((AccountItem) -> String?)? = nil) {
        self.keystore = keystore
        self.settings = settings
        self.lifecycleCoordinator = lifecycleCoordinator
        self.recoveryGate = recoveryGate
        self.selectedAccount = selectedAccount
        self.isWatchOnly = isWatchOnly
        self.phraseOverride = phraseOverride
        self.derivationPathOverride = derivationPathOverride
    }

    /// A derivation path that ends in a password (`//hard/soft///password`). The password is part of what
    /// protects such a wallet's SORA key: whoever has only the words cannot spend from it. The Ethereum key
    /// (m/44'/60'/0'/0/0 of the words, with no passphrase) would have no such protection, and every wallet made
    /// from the same words with another password would share it. So a password wallet gets no Ethereum
    /// account here, and the bridge is off for it.
    static func hasPassword(derivationPath: String?) -> Bool {
        derivationPath?.contains("///") ?? false
    }

    static func cacheKey(for soraAddress: String) -> String { "hashi.ethereumAccount.\(soraAddress)" }

    func cachedAddress(for account: AccountItem) -> EthereumAddress? {
        settings.string(for: Self.cacheKey(for: account.address)).flatMap { try? EthereumAddress(string: $0) }
    }

    /// The account's Ethereum address, from the cache or derived once.
    /// Nil when the wallet has no recovery phrase. Call off the main thread.
    ///
    /// The cache is filled only by a derivation that passed every check (a phrase proven for this wallet, no
    /// password in its path), and `derivedAddress`, which every look at the bridge screen and every start
    /// calls, removes it when one of them no longer holds. Nothing is signed on the cache's word: `sign`
    /// derives again.
    func address(for account: AccountItem) throws -> EthereumAddress? {
        if let cached = cachedAddress(for: account) { return cached }
        // Only the address leaves the closure; the key is wiped inside it.
        guard let address = try withDerivedKey(account: account, forSigning: false, { $0.address }) else { return nil }
        settings.set(value: address.checksummed, for: Self.cacheKey(for: account.address))
        return address
    }

    /// The address derived from the wallet's phrase now, bypassing the cache, which it
    /// refreshes (or clears when the wallet has no phrase any more). Call off the main thread.
    func derivedAddress(for account: AccountItem) throws -> EthereumAddress? {
        let address: EthereumAddress?
        do {
            address = try withDerivedKey(account: account, forSigning: false, { $0.address })
        } catch Failure.passwordProtected {
            // An address cached by an earlier build is not offered again.
            settings.removeValue(for: Self.cacheKey(for: account.address))
            throw Failure.passwordProtected
        }
        if let address {
            settings.set(value: address.checksummed, for: Self.cacheKey(for: account.address))
        } else {
            settings.removeValue(for: Self.cacheKey(for: account.address))
        }
        return address
    }

    /// Signs `transaction` with the key derived now; the key is wiped before
    /// this returns. The derived address must be `expectedSigner`, the
    /// address the owner reviewed.
    func sign(_ transaction: EthereumEIP1559Transaction, account: AccountItem,
              expectedSigner: EthereumAddress) throws -> EthereumSignedTransaction {
        let signed = try withDerivedKey(account: account, forSigning: true) { key -> EthereumSignedTransaction in
            guard key.address == expectedSigner else { throw Failure.signerMismatch }
            return try EthereumTransactionSigner.sign(transaction, privateKey: key.privateKey, expectedSigner: expectedSigner)
        }
        guard let signed else { throw Failure.noPhrase }
        return signed
    }

    private func withDerivedKey<T>(account: AccountItem, forSigning: Bool,
                                   _ body: (EthereumKeyDerivation.DerivedKey) throws -> T) throws -> T? {
        if let phraseOverride {
            guard var phrase = try phraseOverride(account) else { return nil }
            defer { phrase.removeAll(keepingCapacity: false) }
            guard !Self.hasPassword(derivationPath: derivationPathOverride?(account)) else { throw Failure.passwordProtected }
            return try EthereumKeyDerivation.withKey(mnemonic: phrase, body)
        }
        guard let lease = try lifecycleCoordinator.tryAcquireForMutableWalletAccess() else {
            throw WalletNetworkMigrationError.lifecycleMutationBusy
        }
        defer { lease.release() }
        return try lifecycleCoordinator.withExclusiveAccess(using: lease) { () throws -> T? in
            if forSigning {
                try recoveryGate.requireMutableWalletAccess()
            } else {
                try recoveryGate.requireAuthorizedLifecycleContinuation()
            }
            guard let selected = selectedAccount(), selected.address == account.address,
                  selected.publicKeyData == account.publicKeyData, !isWatchOnly(account.address) else {
                throw Failure.walletUnavailable
            }
            // The backup is proven with Objective-C objects of its own. Their pool drains here, so
            // `backup` is the only holder of the bytes it read from the Keychain.
            var backup = try autoreleasepool {
                try WalletBackupMaterial.load(for: account, keystore: keystore, recoveryGate: recoveryGate)
            }
            // `backup` owns what was read. The work below keeps no alias of it and runs in its own
            // pool, so these wipes zero the read bytes themselves, not a copy.
            defer {
                WalletSecretWipe.wipe(&backup.entropy)
                WalletSecretWipe.wipe(&backup.seed)
                backup.wipe()
            }
            guard backup.phraseStatus == .matching, backup.entropy != nil else {
                if backup.phraseStatus == .absent { return nil }
                throw backup.firstReadError ?? Failure.walletUnavailable
            }
            // Never for a wallet whose SORA key needs a password as well as the words (`hasPassword`).
            guard !Self.hasPassword(derivationPath: backup.derivationPath) else { throw Failure.passwordProtected }
            // Straight from the entropy: the phrase is built as bytes in a buffer of its own, never
            // as a String, and every step of the derivation is zeroed (`HashiBridgeOwnedKeys`).
            return try EthereumKeyDerivation.withKey(entropy: backup.entropy ?? Data(), body)
        }
    }
}
