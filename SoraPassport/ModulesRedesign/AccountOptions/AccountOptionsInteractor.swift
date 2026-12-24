// This file is part of the SORA network and Polkaswap app.

// Copyright (c) 2022, 2023, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import UIKit
import RobinHood
import SoraKeystore
import IrohaCrypto
import SSFCloudStorage

final class AccountOptionsInteractor {
    weak var presenter: AccountOptionsInteractorOutputProtocol!

    private(set) var keystore: KeystoreProtocol
    private(set) var settings: SettingsManagerProtocol
    private(set) var cacheFacade: CacheFacadeProtocol
    private(set) var userDataFacade: StorageFacadeProtocol
    private(set) var substrateDataFacade: StorageFacadeProtocol
    private let account: AccountItem
    private let accountRepository: AnyDataProviderRepository<AccountItem>
    private let operationManager: OperationManagerProtocol
    private let eventCenter: EventCenterProtocol
    private var chain: ChainModel
    private let mnemonicCreator: IRMnemonicCreatorProtocol
    private var cloudStorageService: CloudStorageServiceProtocol
    private let recoveryGate: WalletRecoveryCapabilityGate
    private let lifecycleCoordinator: WalletLifecycleCoordinator
    private let networkStore: () throws -> WalletNetworkStore
    private let selectedSettings: SelectedWalletSettingsProtocol
    private let pendingJournals: WalletPendingDeletionJournals
    private let removalCleanup: WalletRemovalCleanup
    private let stopWalletServices: () -> Void
    private let notificationCenter: NotificationCenter
    private let localSignerProbe: AccountOptionsLocalSignerProbe?
    private let backupAccountStore: WalletGoogleBackupAccountStore

    init(keystore: KeystoreProtocol,
         settings: SettingsManagerProtocol,
         chain: ChainModel,
         cacheFacade: CacheFacadeProtocol,
         substrateDataFacade: StorageFacadeProtocol,
         userDataFacade: StorageFacadeProtocol,
         account: AccountItem,
         accountRepository: AnyDataProviderRepository<AccountItem>,
         operationManager: OperationManagerProtocol,
         eventCenter: EventCenterProtocol,
         mnemonicCreator: IRMnemonicCreatorProtocol,
         cloudStorageService: CloudStorageServiceProtocol,
         recoveryGate: WalletRecoveryCapabilityGate = .shared,
         lifecycleCoordinator: WalletLifecycleCoordinator = .shared,
         networkStore: @escaping () throws -> WalletNetworkStore = { try WalletNetworkStore() },
         selectedSettings: SelectedWalletSettingsProtocol = SelectedWalletSettings.shared,
         pendingJournals: WalletPendingDeletionJournals = WalletPendingDeletionJournals(),
         removalCleanup: WalletRemovalCleanup = WalletRemovalCleanup(),
         stopWalletServices: @escaping () -> Void = { ServiceCoordinator.shared.throttle() },
         notificationCenter: NotificationCenter = .default,
         localSignerProbe: AccountOptionsLocalSignerProbe? = nil,
         backupAccountStore: WalletGoogleBackupAccountStore = .shared) {
        self.keystore = keystore
        self.settings = settings
        self.cacheFacade = cacheFacade
        self.substrateDataFacade = substrateDataFacade
        self.userDataFacade = userDataFacade
        self.account = account
        self.accountRepository = accountRepository
        self.operationManager = operationManager
        self.eventCenter = eventCenter
        self.chain = chain
        self.mnemonicCreator = mnemonicCreator
        self.cloudStorageService = cloudStorageService
        self.recoveryGate = recoveryGate
        self.lifecycleCoordinator = lifecycleCoordinator
        self.networkStore = networkStore
        self.selectedSettings = selectedSettings
        self.pendingJournals = pendingJournals
        self.removalCleanup = removalCleanup
        self.stopWalletServices = stopWalletServices
        self.notificationCenter = notificationCenter
        self.localSignerProbe = localSignerProbe
        self.backupAccountStore = backupAccountStore
        self.eventCenter.add(observer: self)
    }

    /// Admits one deletion of this wallet's Drive backup. Under the wallet
    /// lease: the owner's authorization still holds, the keys on this iPhone
    /// prove the wallet, the authorization is used, and the deletion is
    /// marked as running (`WalletCloudBackupDeletions`), so that removing the
    /// wallet, which takes the same lease, cannot erase the keys while the
    /// backup is being deleted. The lease is released before Google is
    /// contacted, as for a save. The caller ends the mark.
    private func admitBackupDeletion(authorization: AccountOptionsCloudBackupAuthorization) async throws {
        // A lapsed authorization waits for nothing and reads no key.
        try authorization.require(for: account.address)
        let lease: WalletLifecycleLease?
        if localSignerProbe == nil {
            do {
                lease = try await lifecycleCoordinator.acquireForMutableWalletAccessAsync()
            } catch {
                throw AccountOptionsCloudBackupError.localSignerUnavailable(.unavailable)
            }
        } else {
            lease = nil
        }
        defer { lease?.release() }
        // Waiting for the lease can outlast the authorization (the app may
        // have gone to the background). No key is read then.
        try authorization.require(for: account.address)
        let signer: WalletAccountCapability.State
        if let localSignerProbe {
            signer = await localSignerProbe(account)
        } else {
            let snapshot: WalletNetworkSnapshot?
            do {
                snapshot = try networkStore().load()
            } catch {
                throw AccountOptionsCloudBackupError.localSignerUnavailable(.unavailable)
            }
            // Loading the snapshot can wait for its lock, long enough for the
            // app to go to the background. The keys are read only while the
            // authorization still holds.
            try authorization.require(for: account.address)
            signer = WalletAccountCapability.evaluate(account: account, keystore: keystore, settings: settings,
                                                     recoveryGate: recoveryGate, activeSnapshot: snapshot)
        }
        guard signer == .signing else {
            throw AccountOptionsCloudBackupError.localSignerUnavailable(signer)
        }
        try recoveryGate.requireAuthorizedLifecycleContinuation()
        try authorization.redeem(for: account.address)
        WalletCloudBackupDeletions.begin(account.address)
    }
    
    private func loadPhrase() throws -> IRMnemonicProtocol? {
        var backup = try WalletBackupMaterial.load(for: account, keystore: keystore, recoveryGate: recoveryGate)
        defer { backup.wipe() }
        guard let entropy = backup.entropy else { return nil }
        let mnemonic = try mnemonicCreator.mnemonic(fromEntropy: entropy)
        return mnemonic
    }
}

extension AccountOptionsInteractor: AccountOptionsInteractorInputProtocol {

    var currentAccount: AccountItem {
        account
    }

    var accountHasEntropy: Bool {
        (try? loadPhrase()) != nil

    }

    func getMetadata() -> AccountCreationMetadata? {
        guard let mnemonic = try? loadPhrase() else { return nil }
        
        let metadata = AccountCreationMetadata(mnemonic: mnemonic.allWords(),
                                               availableNetworks: Chain.allCases,
                                               defaultNetwork: .sora,
                                               availableCryptoTypes: CryptoType.allCases,
                                               defaultCryptoType: account.cryptoType)
        return metadata
    }

    func updateUsername(_ username: String) {
        selectedSettings.performUpdateName(
            account: account,
            displayName: username
        ) { [weak self] result in
            guard case .success = result else {
                return
            }
            DispatchQueue.main.async {
                self?.eventCenter.notify(with: SelectedUsernameChanged())
            }
        }
    }

    func isLastAccountWithCustomNodes(completion: @escaping (Bool) -> Void) {
        getAccounts { [weak self] accounts in
            guard let self = self else { return }

            let customNodes = self.chain.customNodes ?? []
            completion(accounts.count == 1 && !(customNodes.isEmpty))
        }
    }
    
    func makeCloudBackupAuthorization() -> AccountOptionsCloudBackupAuthorization {
        AccountOptionsCloudBackupAuthorization(
            accountAddress: account.address,
            selectedAddress: { [selectedSettings] in selectedSettings.currentAccount?.address },
            eventCenter: eventCenter,
            notificationCenter: notificationCenter
        )
    }

    func deleteBackup(authorization: AccountOptionsCloudBackupAuthorization,
                      completion: @escaping (Error?) -> Void) {
        let account = OpenBackupAccount(address: currentAccount.address)
        Task { [weak self] in
            guard let self else {
                await MainActor.run { completion(CancellationError()) }
                return
            }
            do {
                try recoveryGate.requireAuthorizedLifecycleContinuation()
                // The Drive backup may be the only copy of this wallet's
                // keys. It is deleted only while the keys on this iPhone
                // prove the wallet, so the wallet stays recoverable from
                // here. A refusal leaves the authorization unused.
                try await admitBackupDeletion(authorization: authorization)
                let googleAccount: CloudStorageAccountIdentity?
                do {
                    googleAccount = try await cloudStorageService.deleteBackupNamingAccount(account: account)
                    WalletCloudBackupDeletions.end(account.address)
                } catch {
                    WalletCloudBackupDeletions.end(account.address)
                    throw error
                }
                // The Google account that served the deletion no longer
                // holds this wallet's backup.
                if let googleAccount {
                    backupAccountStore.remove(for: account.address, googleUserID: googleAccount.userID)
                }
                try recoveryGate.requireAuthorizedLifecycleContinuation()
                await MainActor.run {
                    let addresses = ApplicationConfig.shared.backupedAccountAddresses
                    ApplicationConfig.shared.backupedAccountAddresses = addresses.filter { $0 != account.address }
                    completion(nil)
                }
            } catch {
                await MainActor.run { completion(error) }
            }
        }
    }

    func signInToGoogleIfNeeded(authorization: AccountOptionsCloudBackupAuthorization,
                                completion: ((AccountOptionsCloudBackupPreparation) -> Void)?) {
        Task { [weak self] in
            guard let self else {
                await MainActor.run { completion?(.unavailable) }
                return
            }
            do {
                // A lapsed authorization does not even start Google sign-in.
                try authorization.require(for: account.address)
                guard try await cloudStorageService.signInIfNeeded() == .authorized else {
                    await MainActor.run { completion?(.unavailable) }
                    return
                }
                // Google sign-in can take the owner out of the app, and an
                // existing Google session is accepted without asking. The
                // phrase is read only while the wallet authorization holds.
                // The backup password screen reads the secret again to
                // encrypt it, under the rest of the same authorization.
                let passwordAuthorization = try authorization.redeemForBackupPassword(for: account.address)
                var material = try WalletBackupMaterial.load(
                    for: account, keystore: keystore, recoveryGate: recoveryGate
                )
                defer { material.wipe() }
                guard let entropy = material.entropy else {
                    await MainActor.run { completion?(.unavailable) }
                    return
                }
                let mnemonic = try mnemonicCreator.mnemonic(fromEntropy: entropy)
                let backup = OpenBackupAccount(
                    name: account.username,
                    address: account.address,
                    passphrase: mnemonic.allWords().joined(separator: " "),
                    cryptoType: account.cryptoType.typeString,
                    substrateDerivationPath: material.derivationPath ?? ""
                )
                try recoveryGate.requireAuthorizedLifecycleContinuation()
                await MainActor.run { completion?(.ready(backup, passwordAuthorization)) }
            } catch AccountOptionsCloudBackupError.authorizationRequired {
                await MainActor.run { completion?(.authorizationRequired) }
            } catch {
                await MainActor.run { completion?(.unavailable) }
            }
        }
    }

    func checkCurrentAccountBackedup() async -> Bool {
        do {
            let accounts = try await cloudStorageService.getBackupAccounts()
            let backupedAddresses = accounts.map { $0.address }
            
            let searchingResult = backupedAddresses.contains(currentAccount.address)
            return searchingResult
        } catch {
            return false
        }
    }

    func logoutAndClean() {
        let lifecycleOperation =
            lifecycleCoordinator.makeAcquireOperation()
        let idToRemove = self.account.identifier
        let pendingTransactionPreflight =
            WalletPendingDeletionPreflightOperation(
                lifecycleOperation: lifecycleOperation,
                walletId: idToRemove,
                soraAddress: account.address,
                recoveryGate: recoveryGate,
                journals: pendingJournals
            )
        pendingTransactionPreflight.addDependency(lifecycleOperation)
        let inventoryOperation = accountRepository.fetchAllOperation(
            with: RepositoryFetchOptions()
        )
        inventoryOperation.addDependency(lifecycleOperation)
        let identityPreflightOperation: BaseOperation<WalletExplicitRemovalPlan> =
            ClosureOperation {
                _ = try lifecycleOperation
                    .extractNoCancellableResultData()
                _ = try pendingTransactionPreflight
                    .extractNoCancellableResultData()
                try self.recoveryGate
                    .requireAuthorizedLifecycleContinuation()
                // Checked under the lease the backup deletion marks itself
                // under: while this wallet's Drive backup is being deleted,
                // its keys stay on this iPhone.
                guard !WalletCloudBackupDeletions.isRunning(for: self.account.address) else {
                    throw WalletPendingDeletionPreflightError.cloudBackupDeletionRunning
                }
                let accounts = try inventoryOperation
                    .extractNoCancellableResultData()
                return try self.verifyExplicitRemovalIdentity(
                    accounts: accounts,
                    walletId: idToRemove
                )
            }
        identityPreflightOperation.addDependency(inventoryOperation)
        identityPreflightOperation.addDependency(
            pendingTransactionPreflight
        )
        let recordRemovalOperation: BaseOperation<WalletNetworkSnapshot> =
            ClosureOperation {
                _ = try lifecycleOperation
                    .extractNoCancellableResultData()
                _ = try pendingTransactionPreflight
                    .extractNoCancellableResultData()
                _ = try identityPreflightOperation
                    .extractNoCancellableResultData()
                try self.recoveryGate
                    .requireAuthorizedLifecycleContinuation()
                let accounts = try inventoryOperation
                    .extractNoCancellableResultData()
                let walletIds = accounts.map(\.identifier)
                guard
                    Set(walletIds).count == walletIds.count,
                    walletIds.filter({ $0 == idToRemove }).count == 1
                else {
                    throw WalletNetworkMigrationError
                        .explicitRemovalInventoryMismatch
                }
                let legacySelectedAddress = self.settings.value(
                    of: AccountItem.self,
                    for: SettingsKey.selectedAccount.rawValue
                )?.identifier
                let selectedAccount = try SelectedWalletSettings
                    .resolveSelection(
                        accounts: accounts,
                        legacySelectedAddress: legacySelectedAddress
                    )
                guard let selectedAccount else {
                    throw WalletNetworkMigrationError
                        .explicitRemovalSelectionMismatch
                }
                return try self.networkStore().recordExplicitRemoval(
                    walletId: idToRemove,
                    expectedWalletIds: walletIds,
                    selectedWalletId: selectedAccount.identifier
                )
            }
        recordRemovalOperation.addDependency(inventoryOperation)
        recordRemovalOperation.addDependency(pendingTransactionPreflight)
        recordRemovalOperation.addDependency(identityPreflightOperation)

        let forgetOperation = accountRepository.saveOperation {
            try self.recoveryGate
                .requireAuthorizedLifecycleContinuation()
            let accounts = try inventoryOperation
                .extractNoCancellableResultData()
            let networkSnapshot = try recordRemovalOperation
                .extractNoCancellableResultData()
            guard try self.networkStore().load() == networkSnapshot else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            let remainingAccounts = accounts.filter {
                $0.identifier != idToRemove
            }
            guard
                Set(remainingAccounts.map(\.identifier)) ==
                    Set(networkSnapshot.wallets.map(\.id))
            else {
                throw WalletNetworkMigrationError
                    .explicitRemovalInventoryMismatch
            }
            return remainingAccounts.compactMap { account in
                let shouldBeSelected =
                    account.identifier ==
                    networkSnapshot.selectedWalletId
                guard account.isSelected != shouldBeSelected else {
                    return nil
                }
                return AccountItem(
                    address: account.address,
                    cryptoType: account.cryptoType,
                    networkType: account.networkType,
                    username: account.username,
                    publicKeyData: account.publicKeyData,
                    settings: account.settings,
                    order: account.order,
                    isSelected: shouldBeSelected
                )
            }
        } _: {
            try self.recoveryGate
                .requireAuthorizedLifecycleContinuation()
            let networkSnapshot = try recordRemovalOperation
                .extractNoCancellableResultData()
            guard try self.networkStore().load() == networkSnapshot else {
                throw WalletNetworkMigrationError
                    .snapshotVerificationFailed
            }
            return [idToRemove]
        }
        forgetOperation.addDependency(recordRemovalOperation)

        let countOperation = accountRepository.fetchAllOperation(
            with: RepositoryFetchOptions()
        )
        countOperation.completionBlock = { [weak self] in
            let lifecycleLease: WalletLifecycleLease
            do {
                lifecycleLease = try lifecycleOperation
                    .extractNoCancellableResultData()
            } catch {
                self?.enterDeletionRecovery(error)
                return
            }
            guard let self else {
                lifecycleLease.release()
                return
            }
            do {
                try self.recoveryGate
                    .requireAuthorizedLifecycleContinuation()
                let networkSnapshot = try recordRemovalOperation
                    .extractNoCancellableResultData()
                let removalPlan =
                    try identityPreflightOperation
                        .extractNoCancellableResultData()
                _ = try forgetOperation.extractNoCancellableResultData()
                let accounts = try countOperation
                    .extractNoCancellableResultData()
                let selectedAccount = try self
                    .verifyAndCommitExplicitRemovalMetadata(
                        accounts: accounts,
                        networkSnapshot: networkSnapshot,
                        removedWalletId: idToRemove
                    )
                guard let selectedAccount else {
                    self.finishExplicitRemoval(
                        accounts: accounts,
                        lifecycleLease: lifecycleLease,
                        plan: removalPlan
                    )
                    return
                }
                self.selectedSettings.performSelectAfterRemoval(
                    value: selectedAccount,
                    lifecycleLease: lifecycleLease
                ) { [weak self] result in
                    guard let self else {
                        lifecycleLease.release()
                        return
                    }
                    do {
                        _ = try result.get()
                        try self.verifyExplicitRemovalState(
                            accounts: accounts,
                            removedWalletId: idToRemove,
                            selectedWalletId:
                                selectedAccount.identifier
                        )
                        self.finishExplicitRemoval(
                            accounts: accounts,
                            lifecycleLease: lifecycleLease,
                            plan: removalPlan
                        )
                    } catch {
                        self.enterDeletionRecovery(
                            error,
                            lifecycleLease: lifecycleLease
                        )
                    }
                }
            } catch let error as WalletPendingDeletionPreflightError {
                lifecycleLease.release()
                DispatchQueue.main.async { [weak self] in
                    self?.presenter.accountDeletionBlocked(
                        message: error.localizedDescription
                    )
                }
            } catch {
                self.enterDeletionRecovery(
                    error,
                    lifecycleLease: lifecycleLease
                )
            }
        }

        countOperation.addDependency(forgetOperation)

        lifecycleCoordinator.enqueueOwnedAcquireOperation(
            lifecycleOperation
        )
        operationManager.enqueue(
            operations: [
                pendingTransactionPreflight,
                inventoryOperation,
                identityPreflightOperation,
                recordRemovalOperation,
                forgetOperation,
                countOperation
            ],
            in: .transient
        )
    }

}

/// A wallet authorization (PIN or biometrics) that has just succeeded for
/// one Google Drive backup operation of Account Options: reading the
/// account's recovery phrase for a new backup, or deleting its backup.
/// Google sign-in and the backup password never stand in for it.
///
/// It holds only for the account it was given for, while the wallet selected
/// then stays selected and the app stays in the foreground. Once the app
/// goes to the background or the selected wallet changes, it has lapsed and
/// the owner must authorize again. It allows one operation only.
final class AccountOptionsCloudBackupAuthorization {
    let accountAddress: String
    private let selectedAddressWhenGiven: String?
    private let selectedAddress: () -> String?
    private let eventCenter: EventCenterProtocol
    private let notificationCenter: NotificationCenter
    private let lock = NSLock()
    private var hasLapsed = false
    private var backgroundObserver: NSObjectProtocol?

    convenience init(accountAddress: String,
                     selectedAddress: @escaping () -> String?,
                     eventCenter: EventCenterProtocol,
                     notificationCenter: NotificationCenter = .default) {
        self.init(accountAddress: accountAddress,
                  selectedAddressWhenGiven: selectedAddress(),
                  selectedAddress: selectedAddress,
                  eventCenter: eventCenter,
                  notificationCenter: notificationCenter)
    }

    private init(accountAddress: String,
                 selectedAddressWhenGiven: String?,
                 selectedAddress: @escaping () -> String?,
                 eventCenter: EventCenterProtocol,
                 notificationCenter: NotificationCenter) {
        self.accountAddress = accountAddress
        self.selectedAddress = selectedAddress
        self.selectedAddressWhenGiven = selectedAddressWhenGiven
        self.eventCenter = eventCenter
        self.notificationCenter = notificationCenter
        // Not `willResignActive`: Face ID and system alerts resign the app
        // without leaving it.
        backgroundObserver = notificationCenter.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.lapse()
        }
        eventCenter.add(observer: self)
    }

    deinit {
        if let backgroundObserver {
            notificationCenter.removeObserver(backgroundObserver)
        }
    }

    func lapse() {
        lock.lock()
        hasLapsed = true
        lock.unlock()
    }

    /// Throws `AccountOptionsCloudBackupError.authorizationRequired` unless
    /// the authorization still holds for `accountAddress`.
    func require(for accountAddress: String) throws {
        try admit(accountAddress, redeeming: false)
    }

    /// Like `require(for:)`, and uses the authorization up.
    func redeem(for accountAddress: String) throws {
        try admit(accountAddress, redeeming: true)
    }

    /// Like `redeem(for:)`, and returns the authorization for the rest of the
    /// same backup: the backup password screen reads the wallet secret once
    /// more to encrypt it. The returned authorization holds under this one's
    /// conditions (this account, the wallet selected when this one was given,
    /// the same foreground session) and also allows one operation.
    func redeemForBackupPassword(for accountAddress: String) throws -> AccountOptionsCloudBackupAuthorization {
        // Bound before this one is used up, so a background or selection
        // change that arrives in between lapses at least one of the two.
        let next = AccountOptionsCloudBackupAuthorization(
            accountAddress: self.accountAddress,
            selectedAddressWhenGiven: selectedAddressWhenGiven,
            selectedAddress: selectedAddress,
            eventCenter: eventCenter,
            notificationCenter: notificationCenter
        )
        try redeem(for: accountAddress)
        return next
    }

    private func admit(_ accountAddress: String, redeeming: Bool) throws {
        let currentSelection = self.selectedAddress()
        lock.lock()
        defer { lock.unlock() }
        guard !hasLapsed,
              accountAddress == self.accountAddress,
              currentSelection == selectedAddressWhenGiven
        else {
            throw AccountOptionsCloudBackupError.authorizationRequired
        }
        if redeeming {
            hasLapsed = true
        }
    }
}

extension AccountOptionsCloudBackupAuthorization: EventVisitorProtocol {
    // Any change counts, even one that later selects the same wallet again.
    func processSelectedAccountChanged(event _: SelectedAccountChanged) {
        lapse()
    }
}

enum AccountOptionsCloudBackupError: Error, Equatable {
    /// The operation needs a new wallet authorization: the one given for it
    /// lapsed, was already used, or was given for another account. Nothing
    /// was read from the Keychain and nothing was changed in the cloud.
    case authorizationRequired
    /// The Drive backup was not deleted because the keys on this iPhone do
    /// not prove the wallet (they are missing, unverified, watch-only, being
    /// repaired, or could not be checked). The backup may be their only
    /// copy. Nothing was changed in the cloud and the authorization was not
    /// used.
    case localSignerUnavailable(WalletAccountCapability.State)
}

extension AccountOptionsCloudBackupError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .authorizationRequired:
            return nil
        case .localSignerUnavailable(.unavailable), .localSignerUnavailable(.checking):
            return WalletUX.text("This wallet’s keys could not be checked, so its Google Drive backup was kept. Unlock this iPhone and try again.")
        case .localSignerUnavailable:
            return WalletUX.text("This iPhone has no usable keys for this wallet, so its Google Drive backup may be the only copy. The backup was kept. Restore the wallet’s keys first.")
        }
    }
}

/// Reports whether an account can sign with the keys on this device.
typealias AccountOptionsLocalSignerProbe = (AccountItem) async -> WalletAccountCapability.State

/// The wallets whose Google Drive backup is being deleted right now. A
/// deletion is admitted only while the keys on this iPhone prove the wallet;
/// removing the wallet waits until the deletion has ended, so the two can
/// never leave the wallet with neither its keys nor its backup. In memory
/// only: a deletion does not outlive the process.
enum WalletCloudBackupDeletions {
    private static let lock = NSLock()
    private static var running: [String: Int] = [:]

    static func begin(_ address: String) {
        lock.lock(); defer { lock.unlock() }
        running[address, default: 0] += 1
    }

    static func end(_ address: String) {
        lock.lock(); defer { lock.unlock() }
        guard let count = running[address] else { return }
        running[address] = count > 1 ? count - 1 : nil
    }

    static func isRunning(for address: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return running[address] != nil
    }
}

/// What the Google Drive backup flow has for the backup password screen
/// once Google sign-in is done.
enum AccountOptionsCloudBackupPreparation {
    /// The verified backup of the account, and the authorization the backup
    /// password screen needs to read the wallet secret for it.
    case ready(OpenBackupAccount, AccountOptionsCloudBackupAuthorization)
    /// No backup can be made now: Google sign-in was refused or failed, or
    /// the account has no verified recovery phrase.
    case unavailable
    /// The wallet authorization lapsed before the recovery phrase was read,
    /// so it was not read. The owner has to authorize again.
    case authorizationRequired
}

/// Asks the owner for the wallet authorization again and completes with a
/// new one for the same account, or with nil when it is refused.
typealias AccountOptionsCloudBackupReauthorization =
    (@escaping (AccountOptionsCloudBackupAuthorization?) -> Void) -> Void

enum WalletPendingDeletionPreflightError: LocalizedError, Equatable {
    case nexusJournalUnavailable
    case polkamarktJournalUnavailable
    case sora2JournalUnavailable
    case unresolvedNexusTransaction
    case unresolvedPolkamarktTransaction
    case unresolvedSora2Submission
    /// A HASHI bridge transfer of this account is not finished: its next
    /// step (the claim on Ethereum, a deposit under way) needs this
    /// wallet's key.
    case unfinishedBridgeTransfer
    case bridgeJournalUnavailable
    /// The wallet's Google Drive backup is being deleted; its keys stay
    /// until that has ended.
    case cloudBackupDeletionRunning

    var errorDescription: String? {
        switch self {
        case .cloudBackupDeletionRunning:
            return WalletUX.text(
                "This account’s Google Drive backup is being deleted. Wait until that has finished, then try again. Nothing was removed."
            )
        case .unfinishedBridgeTransfer, .bridgeJournalUnavailable:
            return WalletUX.text(
                "This account has a HASHI bridge transfer that isn't finished. Removing the account would remove the key that finishes it. Finish the transfer first, then try again. Nothing was removed."
            )
        case .nexusJournalUnavailable:
            return "Account deletion is paused because the protected Nexus pending-transaction journal could not be verified. Recover the journal and try again. No wallet data was removed."
        case .polkamarktJournalUnavailable:
            return "Account deletion is paused because the protected Polkamarkt pending-transaction journal could not be verified. Recover the journal and try again. No wallet data was removed."
        case .sora2JournalUnavailable:
            return WalletUX.text(
                "The app could not read its list of recently sent transactions, so it can't tell whether one from this account is still being confirmed. Please try again in an hour. Nothing was removed."
            )
        case .unresolvedNexusTransaction:
            return "Account deletion is paused while a Minamoto or Taira transaction is unresolved. Wait for its final status and history reconciliation, then try again. No wallet data was removed."
        case .unresolvedPolkamarktTransaction:
            return "Account deletion is paused while a Polkamarkt transaction is unresolved. Wait for its final status, then try again. No wallet data was removed."
        case .unresolvedSora2Submission:
            return WalletUX.text(
                "A transaction from this account was sent a moment ago and is still being confirmed. This usually takes less than a minute and never more than an hour. Please try again shortly. Nothing was removed."
            )
        }
    }
}

enum WalletPendingDeletionPolicy {
    static func validate(
        nexusTransactions: [NexusPendingTransaction],
        polkamarktTransactions: [PolkamarktPendingMutation],
        sora2Submissions: [Sora2PendingSubmission] = [],
        bridgeTransfers: [HashiBridgeTransfer] = [],
        walletId: String,
        soraAddress: String,
        now: Date = Date()
    ) throws {
        // A withdrawal waiting for its claim, or a deposit under way, can
        // exist in the bridge's own journal alone (its SORA submission is
        // long final). The key being removed is the one that finishes it.
        // An Ethereum → SORA transfer still waiting for its owner to sign
        // its next step has nothing on its way (no deposit was signed):
        // it does not hold the account back.
        guard !bridgeTransfers.contains(where: {
            $0.soraAccount == soraAddress && !$0.state.isTerminal
                && !($0.direction == .incoming
                     && $0.state == .approveSubmitted
                     && $0.activeSend == nil)
        }) else {
            throw WalletPendingDeletionPreflightError
                .unfinishedBridgeTransfer
        }

        guard !nexusTransactions.contains(where: { blocksRemoval($0, walletId: walletId) }) else {
            throw WalletPendingDeletionPreflightError
                .unresolvedNexusTransaction
        }

        guard !polkamarktTransactions.contains(where: {
            $0.account == soraAddress && !$0.state.isTerminal
        }) else {
            throw WalletPendingDeletionPreflightError
                .unresolvedPolkamarktTransaction
        }

        // Removal waits only while a transaction of this account may still
        // be entering the network. An entry that is resolved, found in a
        // finalized block, or older than its mortal era by a wide margin no
        // longer stands in the way, whether or not its result could be read.
        guard !sora2Submissions.contains(where: {
            $0.account == soraAddress &&
                $0.mayStillEnterChain(now: now)
        }) else {
            throw WalletPendingDeletionPreflightError
                .unresolvedSora2Submission
        }
    }

    static func blocksRemoval(_ transaction: NexusPendingTransaction, walletId: String) -> Bool {
        guard transaction.walletId == walletId, !transaction.isClosedTestnetHistory else {
            return false
        }
        if transaction.state == .committed {
            return transaction.historyReconciledAt == nil
        }
        return !transaction.state.isTerminal
    }
}

struct WalletPendingDeletionJournals {
    var nexus: () async throws -> [NexusPendingTransaction] = {
        try await NexusPendingTransactionStore().all()
    }
    var polkamarkt: () async throws -> [PolkamarktPendingMutation] = {
        try await PolkamarktPendingStore().all()
    }
    var sora2: () throws -> [Sora2PendingSubmission] = {
        try Sora2PendingSubmissionStore().all()
    }
    var sora2PredatesSubmissionWindow: () -> Bool = {
        Sora2PendingSubmissionStore.journalPredatesSubmissionWindow(now: Date())
    }
    /// The HASHI bridge transfers this iPhone remembers for a SORA account.
    /// Fails on a history that cannot be read in full (it is not set
    /// aside or passed over here): an unreadable row may be the claim.
    var hashiBridge: (String) throws -> [HashiBridgeTransfer] = { account in
        try HashiBridgeStore().everyTransfer(account: account)
    }
}

/// What else is stored about a removed account, outside its keys, settings and unfinished work.
/// Runs under the removal's lease, once the account is out of the inventory, and never stops it.
struct WalletRemovalCleanup {
    var history: (String) -> Void = { address in
        Task { await PIValidatedHistoryCache.shared.remove(address: address) }
    }
    var savedPools: (_ accountId: String) -> Void = { AccountPoolsService.forgetSavedPools(accountId: $0) }
    var finishedBridgeTransfers: (_ account: String, _ othersRemain: Bool) throws -> Void = {
        try HashiBridgeStore().removeFinished(account: $0, othersRemain: $1)
    }
}

private final class WalletPendingDeletionPreflightOperation:
    PIAsyncOperation<Void>,
    @unchecked Sendable
{
    private let lifecycleOperation: BaseOperation<WalletLifecycleLease>
    private let walletId: String
    private let soraAddress: String
    private let recoveryGate: WalletRecoveryCapabilityGate
    private let journals: WalletPendingDeletionJournals

    init(
        lifecycleOperation: BaseOperation<WalletLifecycleLease>,
        walletId: String,
        soraAddress: String,
        recoveryGate: WalletRecoveryCapabilityGate,
        journals: WalletPendingDeletionJournals
    ) {
        self.lifecycleOperation = lifecycleOperation
        self.walletId = walletId
        self.soraAddress = soraAddress
        self.recoveryGate = recoveryGate
        self.journals = journals
    }

    override func execute() async throws {
        _ = try lifecycleOperation.extractNoCancellableResultData()
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()

        let nexusTransactions: [NexusPendingTransaction]
        do {
            nexusTransactions = try await journals.nexus()
        } catch {
            throw WalletPendingDeletionPreflightError
                .nexusJournalUnavailable
        }

        let polkamarktTransactions: [PolkamarktPendingMutation]
        do {
            polkamarktTransactions = try await journals.polkamarkt()
        } catch {
            throw WalletPendingDeletionPreflightError
                .polkamarktJournalUnavailable
        }

        let sora2Submissions: [Sora2PendingSubmission]
        do {
            sora2Submissions = try journals.sora2()
        } catch {
            // Removal waits only for a transaction that may still be
            // entering the network, and such an entry was written within
            // the submission window. A journal that cannot be read and was
            // last written before that holds none, so it does not block
            // removal for good.
            guard journals.sora2PredatesSubmissionWindow()
            else {
                throw WalletPendingDeletionPreflightError
                    .sora2JournalUnavailable
            }
            sora2Submissions = []
        }

        let bridgeTransfers: [HashiBridgeTransfer]
        do {
            bridgeTransfers = try journals.hashiBridge(soraAddress)
        } catch {
            throw WalletPendingDeletionPreflightError
                .bridgeJournalUnavailable
        }

        try WalletPendingDeletionPolicy.validate(
            nexusTransactions: nexusTransactions,
            polkamarktTransactions: polkamarktTransactions,
            sora2Submissions: sora2Submissions,
            bridgeTransfers: bridgeTransfers,
            walletId: walletId,
            soraAddress: soraAddress
        )
    }
}

/// What an explicit, confirmed account removal may delete from the Keychain.
struct WalletExplicitRemovalPlan: Equatable {
    /// The account's own `<address>-*` items proved its address (or it is an
    /// explicit watch-only account without any). Only then are they removed
    /// with it. Otherwise the account is read-only here, and removing it
    /// removes only its account row and network entries; its items stay in
    /// the Keychain untouched.
    let removesOwnKeyMaterial: Bool
    /// The unsuffixed 1.x `seedEntropy` (with `userName`) derives exactly
    /// this account: sr25519, default path, no `-deriv` item, address and
    /// signature proven. Only that account can resolve through it, so only
    /// then is it removed with it.
    let removesRetainedLegacyEntropy: Bool

    static let keepKeychain = WalletExplicitRemovalPlan(
        removesOwnKeyMaterial: false, removesRetainedLegacyEntropy: false)
}

/// Pure identity/material policy used by the lifecycle-gated account deletion
/// flow and its retained-wallet regression tests. It performs no writes.
enum WalletExplicitRemovalIdentityPolicy {
    /// Whether removal also removes the global 1.x entropy (see
    /// `WalletExplicitRemovalPlan.removesRetainedLegacyEntropy`).
    static func verify(
        accounts: [AccountItem],
        expectedAccount: AccountItem,
        walletId: String,
        snapshot: WalletNetworkSnapshot,
        keystore: KeystoreProtocol,
        settings: SettingsManagerProtocol,
        recoveryGate: WalletRecoveryCapabilityGate = .shared
    ) throws -> Bool {
        try plan(accounts: accounts, expectedAccount: expectedAccount, walletId: walletId,
                 snapshot: snapshot, keystore: keystore, settings: settings,
                 recoveryGate: recoveryGate).removesRetainedLegacyEntropy
    }

    static func plan(
        accounts: [AccountItem],
        expectedAccount: AccountItem,
        walletId: String,
        snapshot: WalletNetworkSnapshot,
        keystore: KeystoreProtocol,
        settings: SettingsManagerProtocol,
        recoveryGate: WalletRecoveryCapabilityGate = .shared
    ) throws -> WalletExplicitRemovalPlan {
        let matchingAccounts = accounts.filter {
            $0.identifier == walletId
        }
        guard
            matchingAccounts.count == 1,
            let target = matchingAccounts.first,
            target.address == expectedAccount.address,
            target.publicKeyData == expectedAccount.publicKeyData,
            target.cryptoType == expectedAccount.cryptoType,
            target.networkType == expectedAccount.networkType,
            snapshot.schemaVersion == WalletNetworkSnapshot
                .currentSchemaVersion
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalInventoryMismatch
        }

        let matchingWallets = snapshot.wallets.filter {
            $0.id == walletId
        }
        let matchingSoraAccounts = snapshot.accounts.filter {
            $0.walletId == walletId && $0.networkId == .sora2
        }
        guard
            matchingWallets.count == 1,
            let wallet = matchingWallets.first,
            wallet.existingSoraAddress == target.address,
            matchingSoraAccounts.count == 1,
            let soraAccount = matchingSoraAccounts.first,
            soraAccount.derivationVersion == 0,
            soraAccount.address == target.address,
            soraAccount.publicKey == target.publicKeyData
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalInventoryMismatch
        }

        let watchOnlyKey = "wallet.watchOnly.\(target.address)"
        guard
            !settings.allKeys().contains(watchOnlyKey) ||
                settings.anyValue(for: watchOnlyKey) is Bool
        else {
            throw WalletNetworkMigrationError
                .legacyIdentityMismatch(target.address)
        }
        let isExplicitWatchOnly =
            settings.bool(for: watchOnlyKey) == true

        var secret = try keystore.fetchSecretKeyForAddress(
            target.address
        )
        var entropy: Data?
        do {
            entropy = try keystore.fetchEntropyForAddress(
                target.address,
                activeSnapshot: snapshot,
                recoveryGate: recoveryGate
            )
        } catch where LegacySoraIdentityValidator.isAccountIdentityFailure(error) {
            // Retained global entropy that does not prove this account is not
            // its secret; it is never removed with it.
            entropy = nil
        }
        var rawSeed = try keystore.fetchSeedForAddress(
            target.address
        )
        let derivationPath = try keystore.fetchDeriviationForAddress(
            target.address
        )
        defer {
            if let count = secret?.count {
                secret?.resetBytes(in: 0 ..< count)
            }
            if let count = entropy?.count {
                entropy?.resetBytes(in: 0 ..< count)
            }
            if let count = rawSeed?.count {
                rawSeed?.resetBytes(in: 0 ..< count)
            }
            secret = nil
            entropy = nil
            rawSeed = nil
        }

        if wallet.secretSource == .watchOnly {
            guard
                isExplicitWatchOnly,
                secret == nil,
                entropy == nil,
                rawSeed == nil
            else {
                throw WalletNetworkMigrationError
                    .legacyIdentityMismatch(target.address)
            }
            try LegacySoraIdentityValidator.validate(
                address: target.address,
                publicKey: target.publicKeyData,
                cryptoType: target.cryptoType,
                networkType: target.networkType,
                derivationPath: derivationPath,
                entropy: nil,
                rawSeed: nil,
                secret: nil,
                recoveryGate: recoveryGate
            )
            return WalletExplicitRemovalPlan(removesOwnKeyMaterial: true, removesRetainedLegacyEntropy: false)
        }
        guard !isExplicitWatchOnly else {
            throw WalletNetworkMigrationError
                .legacyIdentityMismatch(target.address)
        }
        do {
            try Self.requireProvenSource(
                wallet.secretSource,
                target: target,
                entropy: entropy,
                rawSeed: rawSeed,
                secret: secret,
                derivationPath: derivationPath,
                recoveryGate: recoveryGate
            )
        } catch where LegacySoraIdentityValidator.isAccountIdentityFailure(error) {
            // A read-only account (keys missing or not matching) can still
            // be removed on the user's confirmed request. Material that does
            // not prove it is quarantined: it stays in the Keychain, as do
            // the PIN and the global 1.x items.
            return .keepKeychain
        }
        return WalletExplicitRemovalPlan(
            removesOwnKeyMaterial: true,
            removesRetainedLegacyEntropy: try globalEntropyBelongsOnly(
                to: target,
                walletId: walletId,
                accounts: accounts,
                derivationPath: derivationPath,
                keystore: keystore,
                recoveryGate: recoveryGate
            )
        )
    }

    /// The global `seedEntropy` derives exactly one address: sr25519 with the
    /// default path. It belongs to `target` only when that address is the
    /// target's, proven with a signature. Equal bytes under another path or
    /// crypto type (the same phrase imported again) are not ownership.
    private static func globalEntropyBelongsOnly(
        to target: AccountItem,
        walletId: String,
        accounts: [AccountItem],
        derivationPath: String?,
        keystore: KeystoreProtocol,
        recoveryGate: WalletRecoveryCapabilityGate
    ) throws -> Bool {
        guard
            target.cryptoType == .sr25519,
            target.networkType == SNAddressType(chain: .sora),
            (derivationPath ?? "").isEmpty,
            try !keystore.checkKey(for: KeystoreTag.deriviationTagForAddress(target.address)),
            try keystore.checkKey(for: KeystoreTag.legacyEntropy.rawValue)
        else {
            return false
        }
        var global = try keystore.fetchKey(for: KeystoreTag.legacyEntropy.rawValue)
        defer { global.resetBytes(in: global.startIndex ..< global.endIndex) }
        guard WalletMnemonicWordPolicy.isDerivableEntropy(global) else { return false }
        do {
            try LegacySoraIdentityValidator.validate(
                address: target.address,
                publicKey: target.publicKeyData,
                cryptoType: .sr25519,
                networkType: target.networkType,
                derivationPath: nil,
                entropy: global,
                rawSeed: nil,
                secret: nil,
                recoveryGate: recoveryGate
            )
        } catch where LegacySoraIdentityValidator.isAccountIdentityFailure(error) {
            return false
        }
        // No remaining account may resolve through it. It derives only the
        // target's address, and addresses are unique, so this holds; it is
        // checked anyway.
        return !accounts.contains { $0.identifier != walletId && $0.address == target.address }
    }

    /// The Keychain part of a confirmed removal, as `plan` allows: the
    /// account's own items only when they proved it; the PIN only with the
    /// last account and only when that account's keys proved it (as before
    /// this release); the global `seedEntropy` and `userName` only when they
    /// derive exactly this account. Everything else is left untouched.
    static func removeKeychainItems(
        plan: WalletExplicitRemovalPlan,
        address: String,
        isLastAccount: Bool,
        keystore: KeystoreProtocol,
        settings: SettingsManagerProtocol
    ) throws {
        // Explicit removal revokes this wallet's PIN ownership even when
        // unverified signing bytes must be preserved for later repair.
        try keystore.deleteKeysIfExist(for: [address + WalletOwnerPIN.bindingSuffix,
            address + WalletOwnerPIN.throttleSuffix, WalletOwnerPIN.rebindPrefix + address, WalletOwnerPIN.setupPrefix + address])
        if plan.removesOwnKeyMaterial {
            try keystore.deleteWalletMaterial(for: address)
            if isLastAccount {
                try keystore.deleteKeysIfExist(for: [KeystoreTag.pincode.rawValue])
            }
        }
        if plan.removesRetainedLegacyEntropy {
            try keystore.deleteKeysIfExist(
                for: [
                    KeystoreTag.legacyEntropy.rawValue,
                    KeystoreTag.legacyUsername.rawValue,
                ]
            )
            settings.removeValue(
                for: KeystoreTag.legacyUsername.rawValue
            )
            guard
                settings.anyValue(
                    for: KeystoreTag.legacyUsername.rawValue
                ) == nil
            else {
                throw WalletNetworkMigrationError
                    .explicitRemovalInventoryMismatch
            }
        }
    }

    private static func requireProvenSource(
        _ source: WalletSecretSource,
        target: AccountItem,
        entropy: Data?,
        rawSeed: Data?,
        secret: Data?,
        derivationPath: String?,
        recoveryGate: WalletRecoveryCapabilityGate
    ) throws {
        switch source {
        case .watchOnly, .signingUnavailable:
            throw WalletNetworkMigrationError.legacyIdentityMismatch(target.address)
        case .mnemonicEntropy, .legacyMnemonicEntropy:
            guard let entropy else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(target.address)
            }
            let wordCount = try IRMnemonicCreator(language: .english)
                .mnemonic(fromEntropy: entropy)
                .allWords()
                .count
            guard WalletMnemonicWordPolicy.retainedSecretSource(forWordCount: wordCount) == source else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(target.address)
            }
        case .rawSeed:
            guard rawSeed != nil, entropy.map({ !WalletMnemonicWordPolicy.isDerivableEntropy($0) }) ?? true else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(target.address)
            }
        case .legacySecret:
            guard rawSeed == nil, secret != nil, entropy.map({ !WalletMnemonicWordPolicy.isDerivableEntropy($0) }) ?? true else {
                throw WalletNetworkMigrationError.legacyIdentityMismatch(target.address)
            }
        }
        try LegacySoraIdentityValidator.validate(
            address: target.address,
            publicKey: target.publicKeyData,
            cryptoType: target.cryptoType,
            networkType: target.networkType,
            derivationPath: derivationPath,
            entropy: entropy,
            rawSeed: rawSeed,
            secret: secret,
            recoveryGate: recoveryGate
        )
    }
}

extension AccountOptionsInteractor: EventVisitorProtocol {}

private extension AccountOptionsInteractor {

    /// Decides what the confirmed removal may delete. Only material that
    /// proves the installed SORA2 identity is removed with the account. For a
    /// read-only account (keys missing or not matching) only the account row
    /// and its network entries are removed; its Keychain items, the PIN and
    /// the global 1.x items stay. Unreadable material (a Keychain error)
    /// throws, and nothing is removed.
    ///
    /// The unsuffixed `seedEntropy` is removed only when it derives exactly
    /// this account, after this proof and the explicit-removal journal commit.
    func verifyExplicitRemovalIdentity(
        accounts: [AccountItem],
        walletId: String
    ) throws -> WalletExplicitRemovalPlan {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        guard let snapshot = try networkStore().load() else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let plan = try WalletExplicitRemovalIdentityPolicy.plan(
            accounts: accounts,
            expectedAccount: account,
            walletId: walletId,
            snapshot: snapshot,
            keystore: keystore,
            settings: settings,
            recoveryGate: recoveryGate
        )
        _ = try MigrationAccountCompletionStore.contains(
            accountAddress: account.address,
            settings: settings
        )
        return plan
    }

    func verifyAndCommitExplicitRemovalMetadata(
        accounts: [AccountItem],
        networkSnapshot: WalletNetworkSnapshot,
        removedWalletId: String
    ) throws -> AccountItem? {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        guard try networkStore().load() == networkSnapshot else {
            throw WalletNetworkMigrationError.snapshotVerificationFailed
        }
        let selectedAccount = try verifyExplicitRemovalState(
            accounts: accounts,
            removedWalletId: removedWalletId,
            selectedWalletId: networkSnapshot.selectedWalletId
        )
        let selectedAccountKey = SettingsKey.selectedAccount.rawValue
        if let selectedAccount {
            let encodedSelectedAccount = try JSONEncoder().encode(
                selectedAccount
            )
            settings.set(
                value: encodedSelectedAccount,
                for: selectedAccountKey
            )
            guard
                settings.data(for: selectedAccountKey) ==
                    encodedSelectedAccount
            else {
                throw WalletNetworkMigrationError
                    .explicitRemovalSelectionMismatch
            }
        } else {
            settings.removeValue(for: selectedAccountKey)
            guard settings.anyValue(for: selectedAccountKey) == nil else {
                throw WalletNetworkMigrationError
                    .explicitRemovalSelectionMismatch
            }
        }
        return selectedAccount
    }

    @discardableResult
    func verifyExplicitRemovalState(
        accounts: [AccountItem],
        removedWalletId: String,
        selectedWalletId: String?
    ) throws -> AccountItem? {
        let accountIds = accounts.map(\.identifier)
        guard
            Set(accountIds).count == accountIds.count,
            !accountIds.contains(removedWalletId),
            let activeSnapshot = try networkStore().load(),
            !activeSnapshot.wallets.contains(where: {
                $0.id == removedWalletId
            }),
            !activeSnapshot.accounts.contains(where: {
                $0.walletId == removedWalletId
            }),
            Set(activeSnapshot.wallets.map(\.id)) == Set(accountIds),
            activeSnapshot.selectedWalletId == selectedWalletId
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalInventoryMismatch
        }
        let selectedAccounts = accounts.filter(\.isSelected)
        if accounts.isEmpty {
            guard
                selectedWalletId == nil,
                selectedAccounts.isEmpty
            else {
                throw WalletNetworkMigrationError
                    .explicitRemovalSelectionMismatch
            }
            return nil
        }
        guard
            selectedAccounts.count == 1,
            let selectedAccount = selectedAccounts.first,
            selectedAccount.identifier == selectedWalletId
        else {
            throw WalletNetworkMigrationError
                .explicitRemovalSelectionMismatch
        }
        return selectedAccount
    }

    func finishExplicitRemoval(
        accounts: [AccountItem],
        lifecycleLease: WalletLifecycleLease,
        plan: WalletExplicitRemovalPlan
    ) {
        do {
            try recoveryGate
                .requireAuthorizedLifecycleContinuation()
        } catch {
            enterDeletionRecovery(
                error,
                lifecycleLease: lifecycleLease
            )
            return
        }
        ApplicationConfig.shared.forget(address: account.address)
        removalCleanup.history(account.address)
        if let accountId = account.address.accountId { removalCleanup.savedPools(accountId.toHex()) }
        do {
            try removalCleanup.finishedBridgeTransfers(account.address, !accounts.isEmpty)
        } catch {
            // A file that cannot be read in full stays. The account is already removed.
        }
        // The record of which Google accounts hold its backup goes with the
        // wallet. The backups themselves stay in Drive.
        backupAccountStore.remove(for: account.address)

        guard !accounts.isEmpty else {
            cleanData(lifecycleLease: lifecycleLease, plan: plan)
            return
        }
        do {
            try cleanKeystore(
                leavingPin: true,
                plan: plan
            )
        } catch {
            enterDeletionRecovery(
                error,
                lifecycleLease: lifecycleLease
            )
            return
        }
        lifecycleLease.release()
        let selectionEventCenter = eventCenter
        DispatchQueue.main.async { [weak self] in
            selectionEventCenter.notify(
                with: SelectedAccountChanged(),
                completionOnMain: { [weak self] in
                    self?.presenter.close()
                }
            )
        }
    }

    func enterDeletionRecovery(
        _ error: Error,
        lifecycleLease: WalletLifecycleLease? = nil
    ) {
        settings.setWalletMigrationRecovery(
            reason: UserStorageMigrationError.privacySafeRecoveryDescription(for: error)
        )
        lifecycleLease?.release()
        DispatchQueue.main.async { [weak self] in
            self?.presenter?.restart()
        }
    }

    /// Removes what `plan` allows. The account's own items go only when they
    /// proved it; the global `seedEntropy` and `userName` only when they
    /// derive exactly this account; the PIN only with the last account, and
    /// only when that account's keys proved it (as before this release).
    /// Unproven material is left in the Keychain untouched.
    func cleanKeystore(
        leavingPin: Bool = true,
        plan: WalletExplicitRemovalPlan
    ) throws {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        let address = account.address
        try WalletExplicitRemovalIdentityPolicy.removeKeychainItems(
            plan: plan,
            address: address,
            isLastAccount: !leavingPin,
            keystore: keystore,
            settings: settings
        )
        if leavingPin {
            try MigrationAccountCompletionStore.remove(
                accountAddress: address,
                settings: settings
            )
            // The Ethereum address the bridge kept for this account goes with it.
            settings.removeValue(for: HashiBridgeEthereumKeys.cacheKey(for: address))
            let watchOnlyKey = "wallet.watchOnly.\(address)"
            settings.removeValue(for: watchOnlyKey)
            guard settings.anyValue(for: watchOnlyKey) == nil else {
                throw WalletNetworkMigrationError
                    .explicitRemovalInventoryMismatch
            }
        }
    }

    func stopServices() {
        stopWalletServices()
    }

    func cleanSettings() throws {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        settings.removeAll()
    }

    func cleanCoreData() throws {
        try recoveryGate
            .requireAuthorizedLifecycleContinuation()
        try? cacheFacade.databaseService.close()
        try? cacheFacade.databaseService.drop()

        try? substrateDataFacade.databaseService.close()
        try? substrateDataFacade.databaseService.drop()

        try? userDataFacade.databaseService.close()
        try? userDataFacade.databaseService.drop()
    }

    func cleanData(lifecycleLease: WalletLifecycleLease, plan: WalletExplicitRemovalPlan) {
        // The user explicitly confirmed deletion of the final account. Its
        // proven keys and the PIN go with it; anything not proven to belong
        // to it stays in the Keychain (the next launch offers Welcome back).
        do {
            try cleanKeystore(leavingPin: false, plan: plan)
            try cleanSettings()
            try cleanCoreData()
        } catch {
            enterDeletionRecovery(
                error,
                lifecycleLease: lifecycleLease
            )
            return
        }
        stopServices()
        lifecycleLease.release()
        DispatchQueue.main.async {
            self.presenter?.restart()
        }
    }

    func getAccounts(with completion: @escaping ([AccountItem]) -> Void) {
        let persistentOperation = accountRepository.fetchAllOperation(with: .none)

        persistentOperation.completionBlock = {
            let accounts = (try? persistentOperation.extractNoCancellableResultData()) ?? []
            DispatchQueue.main.async { completion(accounts) }
        }

        operationManager.enqueue(operations: [persistentOperation], in: .transient)
    }
}
