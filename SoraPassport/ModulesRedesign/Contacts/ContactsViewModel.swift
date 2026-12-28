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
import IrohaCrypto
import RobinHood
import SoraFoundation
import SoraUIKit

public protocol ContactViewModelDelegate: AnyObject {
    func didSelect(contact: ContactViewModelProtocol)
}

public protocol ContactViewModelProtocol: WalletViewModelProtocol {
    var firstName: String { get }
    var lastName: String { get }
    var accountId: String { get }
    var image: UIImage? { get }
    var name: String { get }
}

public struct ContactModuleParameters {
    public let accountId: String
    public let assetId: String
}

final class ContactsViewModel: NSObject {
    
    private struct Constants {
        static let inputSearchDelay: Double = 0.5
    }
    
    weak var view: ContactsViewProtocol?

    var setupItems: (([SendRecipientRow]) -> Void)?
    /// An address of another network the wallet can send on: what the form can do about it.
    var otherNetworkNote: ((String) -> SendRecipientNote?)?

    private let wireframe: ContactsWireframeProtocol
    private let networkFacade: WalletNetworkOperationFactoryProtocol
    private let assetManager: AssetManagerProtocol
    private let dataProvider: SingleValueProvider<[SearchData]>
    private let walletService: WalletServiceProtocol
    private let localSearchEngine: ContactsLocalSearchEngineProtocol?
    private let settingsManager: SelectedWalletSettingsProtocol
    private let ownerAddress: String?
    private let actions = SendRecipientActions()
    private let qrEncoder: WalletQREncoderProtocol
    private let sharingFactory: AccountShareFactoryProtocol
    private let assetsProvider: AssetProviderProtocol?
    private let providerFactory: BalanceProviderFactory
    private let feeProvider: FeeProviderProtocol
    private var marketCapService: MarketCapServiceProtocol
    private let assetId: String

    private var searchPattern = ""

    private var searchRequestID: UUID?
    private var searchOperation: CancellableCall?
    private var isWaitingSearch: Bool = false
    var completion: ((ScanQRResult) -> Void)?

    /// The rows shown while nothing is typed: the user's other accounts, then recent recipients.
    var recentRows: [SendRecipientRow] = []
    /// The wallet's own accounts and the addresses it has sent to.
    private var contacts: [SearchData]?
    static let maximumRecentRows = 5
    
    deinit {
        cancelSearch()
    }

    init(dataProvider: SingleValueProvider<[SearchData]>,
         walletService: WalletServiceProtocol,
         assetId: String,
         localSearchEngine: ContactsLocalSearchEngineProtocol?,
         wireframe: ContactsWireframeProtocol,
         networkFacade: WalletNetworkOperationFactoryProtocol,
         assetManager: AssetManagerProtocol,
         settingsManager: SelectedWalletSettingsProtocol,
         qrEncoder: WalletQREncoderProtocol,
         sharingFactory: AccountShareFactoryProtocol,
         assetsProvider: AssetProviderProtocol?,
         providerFactory: BalanceProviderFactory,
         feeProvider: FeeProviderProtocol,
         marketCapService: MarketCapServiceProtocol
    ) {
        self.dataProvider = dataProvider
        self.walletService = walletService
        self.assetId = assetId
        self.localSearchEngine = localSearchEngine
        self.wireframe = wireframe
        self.networkFacade = networkFacade
        self.assetManager = assetManager
        self.settingsManager = settingsManager
        self.ownerAddress = settingsManager.currentAccount?.address
        self.qrEncoder = qrEncoder
        self.sharingFactory = sharingFactory
        self.assetsProvider = assetsProvider
        self.providerFactory = providerFactory
        self.feeProvider = feeProvider
        self.marketCapService = marketCapService
    }
    

    // Both the contact provider and the search service belong to the wallet
    // that opened this form. A wallet change can precede the tab rebuild.
    private var isCurrentWallet: Bool {
        ownerAddress == nil || ownerAddress == settingsManager.currentAccount?.address
    }

    private func show(_ rows: [SendRecipientRow]) {
        let bound = actions.bind(isCurrentWallet ? rows : []) { [weak self] in
            self?.isCurrentWallet == true
        }
        setupItems?(bound)
    }

    private func setupDataProvider() {
        let changesBlock = { [weak self] (changes: [DataProviderChange<[SearchData]>]) -> Void in
            if let change = changes.first {
                switch change {
                case .insert(let items), .update(let items):
                    self?.handleContacts(with: items)
                case .delete:
                    self?.handleContacts(with: [])
                }
            } else {
                self?.handleContacts(with: nil)
            }
        }
        
        dataProvider.addObserver(self,
                                 deliverOn: .main,
                                 executing: changesBlock,
                                 failing: { [weak self] _ in
                                     guard let self, isCurrentWallet, recentRows.isEmpty else { return }
                                     recentRows = [.note(SendRecipientNote(text: WalletUX.text("Recent recipients unavailable")))]
                                     if searchPattern.isEmpty { show(recentRows) }
                                 },
                                 options: DataProviderObserverOptions(alwaysNotifyOnRefresh: true))
    }

    private func handleContacts(with updatedContacts: [SearchData]?) {
        guard isCurrentWallet else { return }
        // The provider can deliver an empty change set on its first refresh.
        // A later no-change notification must retain the last known recipients.
        guard updatedContacts != nil || recentRows.isEmpty else { return }
        let contacts = updatedContacts ?? []
        if updatedContacts != nil { self.contacts = contacts }
        recentRows = rows(for: contacts)
        if searchPattern.isEmpty { show(recentRows) }
    }

    /// Older cached entries have no destination flag. Only those entries
    /// need the original name-based fallback.
    private static func isOwnAccount(_ contact: SearchData) -> Bool {
        guard let context = contact.context else { return !contact.lastName.isEmpty }
        return ContactContext(context: context).destination == .local
    }

    private func rows(for contacts: [SearchData]) -> [SendRecipientRow] {
        let own = contacts.filter(Self.isOwnAccount)
        let recent = contacts.filter { !Self.isOwnAccount($0) }
        let sender = settingsManager.currentAccount?.address
        var seen = Set<String>()
        var rows: [SendRecipientRow] = []
        for contact in own + recent {
            let address = contact.firstName
            guard address != sender, !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(address).inserted else { continue }
            rows.append(row(for: contact))
            if rows.count == Self.maximumRecentRows { break }
        }
        return rows
    }

    private func row(for contact: SearchData) -> SendRecipientRow {
        let name = Self.isOwnAccount(contact) && !contact.lastName.isEmpty ? contact.lastName : nil
        return .choice(SendRecipientChoice(address: contact.firstName, name: name) { [weak self] in
            self?.choose(ScanQRResult(firstName: contact.firstName))
        })
    }

    /// The one way a recipient leaves this form: never the wallet that sends.
    private func choose(_ result: ScanQRResult) {
        guard isCurrentWallet else { return }
        actions.cancelScan()
        guard result.firstName != settingsManager.currentAccount?.address else {
            view?.show(error: R.string.localizable.invoiceScanErrorMatch(preferredLanguages: .currentLocale))
            return
        }
        cancelSearch()
        searchPattern = ""
        show(recentRows)
        completion?(result)
    }

    private func handleSearch(with foundData: [SearchData]) {
        let filtered = rows(for: foundData)

        if filtered.isEmpty {
            showNoResults()
            return
        }
        show(filtered)
    }

    private func cancelSearch() {
        searchRequestID = nil
        if isWaitingSearch {

            NSObject.cancelPreviousPerformRequests(withTarget: self,
                                                   selector: #selector(performSearch),
                                                   object: nil)
            isWaitingSearch = false
        }

        searchOperation?.cancel()
        searchOperation = nil
    }
    
    private func scheduleSearch() {
        cancelSearch()
        searchRequestID = UUID()

        let accountId = try? SS58AddressFactory().accountId(from: settingsManager.currentAccount?.identifier ?? "").toHex(includePrefix: true)
        let parameters = ContactModuleParameters(accountId: accountId ?? "",
                                                 assetId: assetId)

        if let localSearchResults = localSearchEngine?.search(query: searchPattern,
                                                              parameters: parameters,
                                                              locale: Locale.current,
                                                              delegate: self) {
            if isWaitingSearch {
                cancelSearch()
            }

            // A whole valid address is the recipient: there is nothing to pick. An empty answer is this
            // wallet's own address.
            guard let found = localSearchResults.first else {
                show([])
                view?.show(error: R.string.localizable.invoiceScanErrorMatch(preferredLanguages: .currentLocale))
                return
            }
            choose(ScanQRResult(firstName: found.firstName))
            return
        }

        if let note = otherNetworkNote?(searchPattern) {
            cancelSearch()
            show([.note(note)])
            return
        }

        if !isWaitingSearch {

            isWaitingSearch = true

            self.perform(#selector(performSearch), with: nil, afterDelay: Constants.inputSearchDelay)
        }
    }
    
    @objc private func performSearch() {
        isWaitingSearch = false
        guard isCurrentWallet, let requestID = searchRequestID else { return }
        let pattern = searchPattern
        searchOperation = walletService.search(for: pattern, runCompletionIn: .main) { [weak self] result in
            // A service can complete synchronously or from a background queue.
            // Queue delivery so installing the cancellable always finishes first.
            DispatchQueue.main.async { [weak self] in
                guard let self, searchRequestID == requestID, searchPattern == pattern else { return }
                searchRequestID = nil
                searchOperation = nil
                guard isCurrentWallet else { return }
                guard let result else { showSearchUnavailable(); return }
                switch result {
                case .success(let contacts): handleSearch(with: contacts ?? [])
                case .failure: showSearchUnavailable()
                }
            }
        }
    }

    private func showNoResults() {
        show([.note(SendRecipientNote(
            text: R.string.localizable.addressNotFound1(preferredLanguages: .currentLocale), isError: true))])
    }

    private func showSearchUnavailable() {
        let query = searchPattern
        show([.note(SendRecipientNote(
            text: WalletUX.text("Search unavailable"), isError: true,
            actionTitle: R.string.localizable.commonRetry(preferredLanguages: .currentLocale)) { [weak self] in
                guard let self, searchPattern == query else { return }
                search(query)
            })])
    }
}


extension ContactsViewModel: ContactsViewModelProtocol {
    
    func viewDidLoad() {
        EventCenter.shared.add(observer: self, dispatchIn: .main)
        setupDataProvider()
    }
    
    func search(_ pattern: String) {
        actions.cancelScan()
        guard isCurrentWallet else {
            cancelSearch()
            show([])
            return
        }
        searchPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        
        guard !searchPattern.isEmpty else {
            cancelSearch()
            show(recentRows)
            return
        }

        show([])
        scheduleSearch()
    }
    
    func openQR() {
        guard isCurrentWallet else { return }
        wireframe.showScanQR(on: view?.controller,
                             networkFacade: networkFacade,
                             assetManager: assetManager,
                             qrEncoder: qrEncoder,
                             sharingFactory: sharingFactory,
                             assetsProvider: assetsProvider,
                             providerFactory: providerFactory,
                             feeProvider: feeProvider,
                             marketCapService: marketCapService,
                             completion: actions.scan { [weak self] result in
            self?.choose(result)
        })
    }

    func name(for address: String) -> String? {
        guard isCurrentWallet else { return nil }
        return contacts?.first { $0.firstName == address && Self.isOwnAccount($0) && !$0.lastName.isEmpty }?.lastName
    }
}

extension ContactsViewModel: EventVisitorProtocol {
    func processSelectedAccountChanged(event _: SelectedAccountChanged) {
        guard !isCurrentWallet else { return }
        cancelSearch()
        actions.cancelScan()
        contacts = nil
        recentRows = []
        show([])
    }
}

extension ContactsViewModel: ContactViewModelDelegate {
    
    func didSelect(contact: ContactViewModelProtocol) {
        let receiveInfo = ReceiveInfo(accountId: contact.accountId,
                                      assetId: assetId,
                                      amount: nil,
                                      details: nil)

        let payload = TransferPayload(receiveInfo: receiveInfo,
                                      receiverName: contact.name)

    }
    
}
