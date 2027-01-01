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

private struct RecipientSuggestions {
    typealias Entry = (address: String, name: String?)
    let entries: [Entry]
    private(set) var localNames: [String: String] = [:]

    init(_ contacts: [SearchData], sender: String?, limit: Int, collectNames: Bool) {
        var local: [Entry] = []
        var peers: [String] = []
        var localAddresses = Set<String>()
        for contact in contacts {
            let address = contact.firstName
            if Self.isOwnAccount(contact) {
                guard address != sender, Self.isUsable(address) else { continue }
                let name = contact.lastName.isEmpty ? nil : contact.lastName
                if collectNames, let name, localNames[address] == nil { localNames[address] = name }
                guard local.count < limit, localAddresses.insert(address).inserted else { continue }
                local.append((address, name))
                if local.count == limit && !collectNames { break }
            } else if peers.count < limit, address != sender, Self.isUsable(address), !peers.contains(address) {
                peers.append(address)
            }
        }

        // Each late local wallet can displace at most one of the first
        // distinct peers, and fills that slot itself.
        for address in peers where !localAddresses.contains(address) {
            guard local.count < limit else { break }
            local.append((address, nil))
        }
        entries = local
    }

    static func isUsable(_ address: String) -> Bool {
        !address.isEmpty && !address.contains(where: \.isWhitespace)
    }

    private static func isOwnAccount(_ contact: SearchData) -> Bool {
        // Older cached entries have no destination flag.
        guard let context = contact.context else { return !contact.lastName.isEmpty }
        return ContactContext(context: context).destination == .local
    }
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
    private let searchDebouncer = Debouncer(interval: Constants.inputSearchDelay)
    private var cachedParameters: (identifier: String, parameters: ContactModuleParameters)?
    var completion: ((ScanQRResult) -> Void)?

    /// The rows shown while nothing is typed: the user's other accounts, then recent recipients.
    var recentRows: [SendRecipientRow] = []
    private var localNames: [String: String] = [:]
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
        let suggestions = RecipientSuggestions(updatedContacts ?? [], sender: settingsManager.currentAccount?.address,
                                               limit: Self.maximumRecentRows, collectNames: true)
        localNames = suggestions.localNames
        recentRows = suggestions.entries.map(row)
        if searchPattern.isEmpty { show(recentRows) }
    }

    private func row(_ entry: RecipientSuggestions.Entry) -> SendRecipientRow {
        let address = entry.address
        return .choice(SendRecipientChoice(address: address, name: entry.name) { [weak self] in
            self?.choose(ScanQRResult(firstName: address))
        })
    }

    /// The one way a recipient leaves this form: never the wallet that sends.
    private func choose(_ result: ScanQRResult) {
        guard isCurrentWallet else { return }
        actions.cancelScan()
        guard RecipientSuggestions.isUsable(result.firstName) else {
            view?.show(error: R.string.localizable.addressNotFound1(preferredLanguages: .currentLocale))
            return
        }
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
        let filtered = RecipientSuggestions(foundData, sender: settingsManager.currentAccount?.address,
                                            limit: Self.maximumRecentRows, collectNames: false).entries

        if filtered.isEmpty {
            showNoResults()
            return
        }
        show(filtered.map(row))
    }

    private func cancelSearch() {
        searchRequestID = nil
        searchDebouncer.cancel()
        searchOperation?.cancel()
        searchOperation = nil
    }

    private func localSearchParameters() -> ContactModuleParameters {
        let identifier = settingsManager.currentAccount?.identifier ?? ""
        if let cachedParameters, cachedParameters.identifier == identifier { return cachedParameters.parameters }
        let accountId = try? SS58AddressFactory().accountId(from: identifier).toHex(includePrefix: true)
        let parameters = ContactModuleParameters(accountId: accountId ?? "", assetId: assetId)
        cachedParameters = (identifier, parameters)
        return parameters
    }

    private func scheduleSearch() {
        cancelSearch()
        if let localSearchResults = localSearchEngine?.search(query: searchPattern,
                                                              parameters: localSearchParameters(),
                                                              locale: Locale.current,
                                                              delegate: self) {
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
            show([.note(note)])
            return
        }

        let requestID = UUID()
        searchRequestID = requestID
        searchDebouncer.perform { [weak self] in
            self?.performSearch(requestID)
        }
    }

    private func performSearch(_ requestID: UUID) {
        guard isCurrentWallet, searchRequestID == requestID else { return }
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
        return localNames[address]
    }
}

extension ContactsViewModel: EventVisitorProtocol {
    func processSelectedAccountChanged(event _: SelectedAccountChanged) {
        guard !isCurrentWallet else { return }
        cancelSearch()
        actions.cancelScan()
        localNames = [:]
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
