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

import Foundation
import UIKit
import SoraKeystore
import RobinHood
import SSFUtils
import UIKit

final class ChangeAccountPresenter {
    typealias RetainedRestore = (UIViewController, WalletRetainedPinGate.Scope,
                                @escaping (Bool) -> Void,
                                @escaping (WalletRetainedWalletRestoreFlow.Outcome) -> Void) -> Void
    private let retainedRestore: RetainedRestore
    weak var view: ChangeAccountViewProtocol?
    
    var wireframe: ChangeAccountWireframeProtocol!
    var endUpdatingBlock: (() -> Void)?

    private let capabilityProbe: (AccountItem, @escaping (WalletAccountCapability.State) -> Void) -> Void
    private let retainedWallets: (Set<String>) -> [RetainedKeychainWallet]
    private let settingsManager: SelectedWalletSettingsProtocol
    private let eventCenter: EventCenterProtocol
    private var mode: ChangeAccountViewController.Mode = .view
    private var accounts: [AccountItem] = []
    private var accountViewModels: [AccountMenuItem] = []
    private var capabilities: [String: WalletAccountCapability.State] = [:]
    private var capabilityGeneration = UUID()
    private var accountLoadGeneration = UUID()
    private var isSwitchingAccount = false
    private let accountRepository: AnyDataProviderRepository<AccountItem>
    private let operationManager: OperationManagerProtocol
    private let iconGenerator = PolkadotIconGenerator()
    private let serviceCoordinator: ServiceCoordinatorProtocol

    init(settingsManager: SelectedWalletSettingsProtocol,
         eventCenter: EventCenterProtocol,
         accountRepository: AnyDataProviderRepository<AccountItem>,
         operationManager: OperationManagerProtocol,
         serviceCoordinator: ServiceCoordinatorProtocol,
         capabilityProbe: @escaping (AccountItem, @escaping (WalletAccountCapability.State) -> Void) -> Void = WalletAccountCapability.probe,
         retainedWallets: @escaping (Set<String>) -> [RetainedKeychainWallet] = {
             WalletRecoveryStateProbe.retainedWalletsAfterSetup(keystore: Keychain(), existingAddresses: $0)
         },
         retainedRestore: @escaping RetainedRestore = WalletRetainedWalletRestoreFlow.run) {
        self.retainedRestore = retainedRestore
        self.capabilityProbe = capabilityProbe
        self.retainedWallets = retainedWallets
        self.accountRepository = accountRepository
        self.operationManager = operationManager
        self.settingsManager = settingsManager
        self.eventCenter = eventCenter
        self.serviceCoordinator = serviceCoordinator
    }
    
    private func getAccounts() {
        let generation = UUID()
        accountLoadGeneration = generation
        let persistentOperation = accountRepository.fetchAllOperation(with: RepositoryFetchOptions())
        
        persistentOperation.completionBlock = { [weak self] in
            guard let accounts = try? persistentOperation.extractNoCancellableResultData() else {
                return
            }
            
            DispatchQueue.main.async {
                guard let self, self.accountLoadGeneration == generation else { return }
                self.handle(accounts: accounts)
            }
        }
        OperationQueue().addOperation(persistentOperation)
    }
    
    private func handle(accounts: [AccountItem]) {
        self.accounts = accounts

        let address = settingsManager.currentAccount?.address ?? ""

        accountViewModels = makeModels(from: accounts, selectedAccountAddress: address)
        let generation = UUID()
        capabilityGeneration = generation
        capabilities = [:]
        accountViewModels.forEach { $0.capabilityBadge = WalletAccountCapability.State.checking.badge }
        
        view?.update(with: accountViewModels)
        for (index, account) in accounts.enumerated() {
            capabilityProbe(account) { [weak self] state in
                guard let self, self.capabilityGeneration == generation,
                      self.accountViewModels.indices.contains(index) else { return }
                self.capabilities[account.address] = state
                self.accountViewModels[index].capabilityBadge = state.badge
                self.view?.update(with: self.accountViewModels)
            }
        }
    }
    
    private func makeModels(from accounts: [AccountItem], selectedAccountAddress: String) -> [AccountMenuItem] {
        return accounts.map { account -> AccountMenuItem in
            
            let icon = try? self.iconGenerator.generateFromAddress(account.address)
                .imageWithFillColor(UIColor.white,
                                    size: CGSize(width: 40.0, height: 40.0),
                                    contentScale: UIScreen.main.scale)
            
            return AccountMenuItem(title: account.username.isEmpty ? account.address : account.username,
                                   image: icon,
                                   isSelected: account.address == selectedAccountAddress,
                                   isMultiselectionMode: self.mode == .edit,
                                   onTap: { [weak self] in
                                       guard let self, let currentIndex = self.accounts.firstIndex(where: { $0.address == account.address }) else { return }
                                       self.selectItem(at: currentIndex)
                                   },
                                   onMore: { [weak self] in
                                       guard let self, let currentIndex = self.accounts.firstIndex(where: { $0.address == account.address }) else { return }
                                       self.editItem(at: currentIndex)
                                   })
        }
    }
    
    
}

extension ChangeAccountPresenter: ChangeAccountPresenterProtocol {

    func onAction() {
        guard !isSwitchingAccount else { return }
        switch mode {
        case .view:
            addOrCreateAccount()
        case .edit:
            exportAccounts()
        }
    }
    func set(mode: ChangeAccountViewController.Mode) {
        guard !isSwitchingAccount else { return }
        self.mode = mode

        switch mode {
        case .view:
            getAccounts()
        case .edit:
            for currentIndex in accountViewModels.indices {
                accountViewModels[currentIndex].isSelected = false
            }
            _ = accountViewModels.map { $0.isMultiselectionMode = true }
            view?.update(with: accountViewModels)
        }
    }

    func reload() {
        getAccounts()
    }
    
    func selectItem(at index: Int) {
        guard !isSwitchingAccount, accounts.indices.contains(index),
              accountViewModels.indices.contains(index) else { return }

        switch mode {
        case .view:
            guard settingsManager.currentAccount?.address != accounts[index].address else {
                return
            }

            isSwitchingAccount = true
            view?.setSwitchingAccount(true)
            for currentIndex in accountViewModels.indices {
                accountViewModels[currentIndex].isSelected = currentIndex == index
            }
            view?.update(with: accountViewModels)

            let accountItem = accounts[index]
            let selectionEventCenter = eventCenter
            settingsManager.performSave(
                value: accountItem
            ) { [weak self] result in
                DispatchQueue.main.async {
                    switch result {
                    case .success:
                        // Keep the account picker over the old controller
                        // graph until MainTabBar has consumed the durable
                        // selection and atomically rebound every account-
                        // scoped provider/context (or installed recovery).
                        selectionEventCenter.notify(
                            with: SelectedAccountChanged(),
                            completionOnMain: { [weak self] in
                                guard let self else { return }
                                self.view?.controller.dismiss(animated: true) { [weak self] in
                                    self?.isSwitchingAccount = false
                                    self?.view?.setSwitchingAccount(false)
                                }
                            }
                        )
                    case .failure:
                        // The lifecycle coordinator and network-model
                        // migration failed closed. Restore the durable
                        // selection instead of leaving the optimistic
                        // checkmark visible.
                        guard let self else { return }
                        self.isSwitchingAccount = false
                        self.view?.setSwitchingAccount(false)
                        self.accountViewModels = self.makeModels(
                            from: self.accounts,
                            selectedAccountAddress: self.settingsManager.currentAccount?.address ?? ""
                        )
                        self.view?.update(with: self.accountViewModels)
                        self.view?.showAccountSwitchError()
                    }
                }
            }

        case .edit:
            guard accountViewModels.indices.contains(index) else { return }
            accountViewModels[index].isSelected.toggle()
            view?.update(with: accountViewModels)
        }
    }

    func editItem(at index: Int) {
        guard !isSwitchingAccount, accounts.indices.contains(index) else { return }
        guard let view = view?.controller else {
            return
        }

        let accountItem = accounts[index]
        wireframe.showEdit(account: accountItem, from: view)
    }

    private func exportAccounts() {
        guard let view = view?.controller else { return }
        let accountItemsToExport: [AccountItem] = accountViewModels
            .enumerated()
            .filter { $1.isSelected }
            .compactMap { index, _ in
                if accounts.indices.contains(index) {
                    return accounts[index]
                } else {
                    return nil
                }
            }

        guard !accountItemsToExport.isEmpty else {
            explain(R.string.localizable.selectAccountImport(preferredLanguages: .currentLocale), from: view)
            return
        }
        // One account without keys would fail the whole file. It is named with its reason and its
        // checkmark goes, so the next tap exports exactly the accounts still marked.
        let withoutKeys = accountItemsToExport.filter { Self.hasNoKeysToExport(capabilities[$0.address]) }
        guard withoutKeys.isEmpty else {
            let addresses = Set(withoutKeys.map(\.address))
            for (index, account) in accounts.enumerated() where addresses.contains(account.address) {
                accountViewModels[index].isSelected = false
            }
            self.view?.update(with: accountViewModels)
            explain(R.string.localizable.exportProtectionJsonTitle(preferredLanguages: .currentLocale),
                    message: withoutKeys.map { account in
                        [account.username.isEmpty ? account.address : account.username,
                         capabilities[account.address]?.reason].compactMap { $0 }.joined(separator: "\n")
                    }.joined(separator: "\n\n"),
                    from: view)
            return
        }

        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showExportAccounts(accounts: accountItemsToExport, from: view)
        }
    }

    private func explain(_ title: String, message: String? = nil, from controller: UIViewController) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: WalletUX.text("OK"), style: .default))
        controller.present(alert, animated: true)
    }

    /// Only a finished check that found no usable keys counts. While it runs, or could not run,
    /// the export itself decides and reports.
    static func hasNoKeysToExport(_ state: WalletAccountCapability.State?) -> Bool {
        switch state {
        case .watchOnly, .missingKeys, .invalidKeys: return true
        case .checking, .signing, .repairPending, .unavailable, nil: return false
        }
    }

    private func addOrCreateAccount() {
        guard let controller = view?.controller else {
            return
        }
        let existing = Set(accounts.map(\.address))
        // Wallets an earlier install left in the Keychain stay restorable
        // after setup with that install's PIN (see `WalletRetainedPinGate`).
        let discoverRetainedWallets = retainedWallets
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let retained = discoverRetainedWallets(existing)
            DispatchQueue.main.async {
                guard let self, !self.isSwitchingAccount else { return }
                guard !retained.isEmpty else {
                    self.showAddAccountStart(from: controller)
                    return
                }
                let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
                sheet.addAction(UIAlertAction(title: WalletUX.text("Restore wallets found on this iPhone"),
                                              style: .default) { [weak self] _ in
                    self?.restoreRetainedWallets(from: controller)
                })
                sheet.addAction(UIAlertAction(title: WalletUX.text("Create or import an account"),
                                              style: .default) { [weak self] _ in
                    self?.showAddAccountStart(from: controller)
                })
                sheet.addAction(UIAlertAction(title: WalletUX.text("Cancel"), style: .cancel))
                if let popover = sheet.popoverPresentationController {
                    popover.sourceView = controller.view
                    popover.sourceRect = CGRect(x: controller.view.bounds.midX, y: controller.view.bounds.maxY,
                                                width: 0, height: 0)
                }
                controller.present(sheet, animated: true)
            }
        }
    }

    private func showAddAccountStart(from controller: UIViewController) {
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showStart(from: controller) { [weak self] in
                self?.getAccounts()
                self?.serviceCoordinator.checkMigration()
            }
        }
    }

    private func restoreRetainedWallets(from controller: UIViewController) {
        let eventCenter = self.eventCenter
        retainedRestore(controller, .afterSetup, { busy in
            controller.view.isUserInteractionEnabled = !busy
        }) { [weak self] outcome in
            switch outcome {
            case let .restored(count, failed):
                let finish = { [weak self] in
                    eventCenter.notify(with: SelectedAccountChanged())
                    self?.getAccounts()
                }
                if failed == 0 {
                    finish()
                } else {
                    controller.present(WalletRetainedWalletRestoreFlow.partialAlert(
                        restored: count, failed: failed, onOK: finish), animated: true)
                }
            case let .setupRequired(_, message), let .nothingRestored(message):
                let alert = UIAlertController(title: WalletUX.text("Wallet restore"), message: message,
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: WalletUX.text("OK"), style: .default))
                controller.present(alert, animated: true)
            }
        }
    }
    
    private func createAccount() {
        guard let view = view?.controller else {
            return
        }

        wireframe?.showSignUp(from: view) { [weak self] in
            self?.getAccounts()
        }
    }

    private func importAccount() {
        guard let view = view?.controller else {
            return
        }

        wireframe?.showAccountRestore(from: view, completion: { [weak self] in
            self?.getAccounts()
        })
    }
    
    func endUpdating() {
        endUpdatingBlock?()
    }
}
