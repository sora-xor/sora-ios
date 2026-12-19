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
import IrohaCrypto
import SoraUIKit

import RobinHood
import SoraFoundation
import sorawallet

protocol InputAssetAmountViewModelProtocol: InputAccessoryViewDelegate {
    var inputedFirstAmount: Decimal { get set }
    /// Where the form's recipient comes from.
    var recipientSearch: ContactsViewModelProtocol? { get }
    /// The model says what the form waits for (`SendStep`), not only whether it can be reviewed.
    var reportsSteps: Bool { get }
    func viewDidLoad()
    func choiceBaseAssetButtonTapped()
    func reviewButtonTapped()
    func clearRecipient()
    func retryChecks()
}

extension InputAssetAmountViewModelProtocol {
    var recipientSearch: ContactsViewModelProtocol? { nil }
    var reportsSteps: Bool { false }
    func clearRecipient() {}
    func retryChecks() {}
}

final class InputAssetAmountViewModel {
    
    weak var fiatService: FiatServiceProtocol?
    weak var view: InputAssetAmountViewProtocol?
    let assetManager: AssetManagerProtocol?
    let networkFacade: WalletNetworkOperationFactoryProtocol?
    var providerFactory: BalanceProviderFactory
    
    var firstAssetBalance: BalanceData = BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0)) {
        didSet {
            showFirstAssetBalance()
        }
    }

    /// The balance of the asset to send could not be read. While this is
    /// so, `firstAssetBalance` carries no information (it is a placeholder
    /// or the value of an earlier read): the screen says "Balance
    /// unavailable", nothing is checked against it and the amount cannot be
    /// reviewed.
    private(set) var firstAssetBalanceUnavailable = false
    
    var firstAssetId: String = "" {
        didSet {
            if firstAssetId != oldValue { invalidateExactFee() }
            guard let asset = assetManager?.assetInfo(for: firstAssetId) else {
                return
            }
            let image = WalletUX.amountFieldIcon(for: asset)
            view?.updateFirstAsset(symbol: asset.symbol, image: image)
            updateBalanceData()
            view?.set(firstAmountText: "0")
            inputedFirstAmount = 0
        }
    }
    
    var selectedAddress: String? {
        didSet {
            if selectedAddress != oldValue { invalidateExactFee() }
            view?.updateRecipientView(with: selectedAddress ?? "")
            refreshAmountValidation()
        }
    }

    // The balance provider and fee service belong to the wallet that
    // opened the draft, even if the selection changes before Review.
    private let draftAccount = SelectedWalletSettings.shared.currentAccount
    private var walletSelectionUnchanged: Bool {
        let current = SelectedWalletSettings.shared.currentAccount
        // An unbound form can still display balance updates. It cannot
        // adopt a wallet that appeared later or request a fee without one.
        guard let draftAccount else { return current == nil }
        guard draftAccount.isSelected, let current, current.isSelected else { return false }
        return WalletCredentialRepair.sameIdentity(current, draftAccount)
    }

    private var isReviewing = false
    private var isApplyingPresetAmount = false
    private var isMaximumPresetSelected = false
    
    var inputedFirstAmount: Decimal = 0 {
        didSet {
            if inputedFirstAmount != oldValue { invalidateExactFee() }
            if !isApplyingPresetAmount {
                isMaximumPresetSelected = false
            }
            if let fromAsset = assetManager?.assetInfo(for: firstAssetId), fromAsset.isFeeAsset {
                // A warning about a low balance needs a balance.
                warningViewModel?.isHidden = firstAssetBalanceUnavailable ||
                    firstAssetBalance.balance.decimalValue - inputedFirstAmount - fee > fee
            }
            
            refreshAmountValidation()
        }
    }
    
    private var warningViewModelFactory: WarningViewModelFactory
    private var warningViewModel: WarningViewModel? {
        didSet {
            guard let warningViewModel else { return }
            view?.updateWarinignView(model: warningViewModel)
        }
    }
    
    private let feeProvider: FeeProviderProtocol
    /// What a transfer costs before this one has an exact fee. Only shown, never checked against.
    private let feeEstimate: (() async -> Decimal)?
    private var estimatedFee: Decimal = 0
    private var fiatData: [PIExactFiatData] = []
    private var fee: Decimal = 0 {
        didSet {
            guard fee > 0 else {
                warningViewModel?.isHidden = true
                warningViewModel = nil
                showFee(estimatedFee)
                return
            }
            showFee(fee)
            let feeAssetSymbol = assetManager?.getAssetList()?.first { $0.isFeeAsset }?.symbol ?? ""
            warningViewModel = warningViewModelFactory.insufficientBalanceViewModel(feeAssetSymbol: feeAssetSymbol, feeAmount: fee)
            
            guard !checkXorBalance() else { return }
            
            refreshAmountValidation()
        }
    }
    private var selectedTokenId: String? = WalletAssetId.xor.rawValue
    private let wireframe: InputAssetAmountWireframeProtocol
    private var balances: [BalanceData] = []
    private weak var assetsProvider: AssetProviderProtocol?
    private var qrEncoder: WalletQREncoderProtocol
    private var sharingFactory: AccountShareFactoryProtocol
    private var marketCapService: MarketCapServiceProtocol
    private var pricesObservation: PIPricesObservation?
    init(
        selectedTokenId: String?,
        selectedAddress: String?,
        fiatService: FiatServiceProtocol?,
        assetManager: AssetManagerProtocol?,
        providerFactory: BalanceProviderFactory,
        networkFacade: WalletNetworkOperationFactoryProtocol?,
        wireframe: InputAssetAmountWireframeProtocol,
        assetsProvider: AssetProviderProtocol?,
        qrEncoder: WalletQREncoderProtocol,
        sharingFactory: AccountShareFactoryProtocol,
        warningViewModelFactory: WarningViewModelFactory = WarningViewModelFactory(),
        marketCapService: MarketCapServiceProtocol,
        feeEstimate: (() async -> Decimal)? = nil
    ) {
        self.feeEstimate = feeEstimate
        self.selectedAddress = selectedAddress
        self.fiatService = fiatService
        self.assetManager = assetManager
        self.providerFactory = providerFactory
        self.feeProvider = FeeProvider()
        self.networkFacade = networkFacade
        self.selectedTokenId = selectedTokenId
        self.wireframe = wireframe
        self.assetsProvider = assetsProvider
        self.qrEncoder = qrEncoder
        self.sharingFactory = sharingFactory
        self.marketCapService = marketCapService
        self.warningViewModelFactory = warningViewModelFactory
    }

    deinit {
        assetsProvider?.remove(observer: self)
    }

    /// An address of another network this wallet can send on: what the form can do about it.
    var otherNetworkNote: ((String) -> SendRecipientNote?)? {
        didSet { (recipientSearch as? ContactsViewModel)?.otherNetworkNote = otherNetworkNote }
    }

    private(set) lazy var recipientSearch: ContactsViewModelProtocol? = makeRecipientSearch()

    private func makeRecipientSearch() -> ContactsViewModelProtocol? {
        guard let networkFacade, let assetManager,
              let dataProvider = try? providerFactory.createContactsDataProvider() else { return nil }
        let search = wireframe.makeRecipientSearch(assetId: selectedTokenId ?? WalletAssetId.xor.rawValue,
                                                   dataProvider: dataProvider,
                                                   walletService: WalletService(operationFactory: networkFacade),
                                                   networkFacade: networkFacade,
                                                   assetManager: assetManager,
                                                   qrEncoder: qrEncoder,
                                                   sharingFactory: sharingFactory,
                                                   assetsProvider: assetsProvider,
                                                   providerFactory: providerFactory,
                                                   feeProvider: feeProvider,
                                                   marketCapService: marketCapService) { [weak self] result in
            self?.choose(result)
        }
        (search as? ContactsViewModel)?.otherNetworkNote = otherNetworkNote
        return search
    }

    /// A recipient was typed, pasted, scanned or picked. A payment request also names its token and amount.
    private func choose(_ result: ScanQRResult) {
        guard !isReviewing else { return }
        if let assetId = result.receiverInfo?.assetId, !assetId.isEmpty {
            firstAssetId = assetId
        }
        selectedAddress = result.firstName
        if let amount = result.receiverInfo?.amount?.decimalValue, !amount.isNaN, amount > 0 {
            set(amount: amount)
        } else {
            view?.focusFirstField()
        }
    }

    /// An amount that comes with the form: from a payment request, or kept from the other network's form.
    func set(amount: Decimal) {
        inputedFirstAmount = amount
        view?.set(firstAmountText: amount.transactionInputText)
    }

    private func loadFeeEstimate() {
        guard let feeEstimate else { return }
        Task { @MainActor [weak self] in
            let estimate = await feeEstimate()
            guard let self else { return }
            self.estimatedFee = estimate
            if self.fee == 0 { self.showFee(estimate) }
        }
    }

    // The previous review's fee must not block a different draft from asking for its own quote.
    private func invalidateExactFee() {
        if fee != 0 { fee = 0 }
    }

    private func showFee(_ fee: Decimal) {
        guard fee > 0, let symbol = assetManager?.getAssetList()?.first(where: { $0.isFeeAsset })?.symbol else {
            view?.show(fee: nil)
            return
        }
        view?.show(fee: "\(fee.transactionAmountText) \(symbol)")
    }
}

extension InputAssetAmountViewModel: InputAssetAmountViewModelProtocol {
    var reportsSteps: Bool { true }

    func clearRecipient() {
        guard !isReviewing else { return }
        selectedAddress = nil
    }
    
    func didSelect(variant: Decimal) {
        // A share of a balance that could not be read is not an amount.
        guard variant > 0, variant <= 1 else { return }
        updateBalanceData()
        guard !firstAssetBalanceUnavailable,
              let asset = assetManager?.assetInfo(for: firstAssetId) else { return }
        let isFeeAsset = asset.isFeeAsset
        // A percentage can produce a fraction of the smallest transferable unit.
        let value = (firstAssetBalance.balance.decimalValue * variant).rounded(with: Int(asset.precision), mode: .down)
        // A valid shortcut replaces the previous amount even when no whole units remain.
        guard value > (isFeeAsset ? fee : 0) else {
            inputedFirstAmount = 0
            view?.set(firstAmountText: "0")
            return
        }
        isMaximumPresetSelected = variant == 1
        isApplyingPresetAmount = true
        inputedFirstAmount = isFeeAsset ? value - fee : value
        isApplyingPresetAmount = false
        view?.set(firstAmountText: inputedFirstAmount.transactionInputText)
    }
    
    func viewDidLoad() {
        updateBalanceData()
        
        view?.updateRecipientView(with: selectedAddress ?? "")

        firstAssetId = selectedTokenId ?? WalletAssetId.xor.rawValue
        view?.setupButton(isEnabled: false)
        assetsProvider?.add(observer: self)
        
        loadFiat()
        loadFeeEstimate()
        // The first answer can be the catalog of an earlier day, served at
        // once while PI is read. Ask again when that read ends, so the
        // fiat value under the amount is not left at yesterday's price for
        // as long as the screen is open.
        pricesObservation = PIPricesObservation { [weak self] in
            self?.loadFiat()
        }
    }

    private func loadFiat() {
        Task { @MainActor [weak self] in
            let fiatData = await self?.fiatService?.getFiat() ?? []
            self?.apply(fiatData: fiatData)
        }
    }

    /// Takes new prices and writes the two texts that depend on them again:
    /// the balance and the value of the amount entered. Nothing else on the
    /// screen changes; the amount, the recipient and the button stay.
    private func apply(fiatData: [PIExactFiatData]) {
        guard fiatData != self.fiatData else { return }
        self.fiatData = fiatData
        showFirstAssetBalance()
        refreshAmountValidation()
    }
    
    func choiceBaseAssetButtonTapped() {
        guard
            let assetManager = assetManager,
            let fiatService = fiatService,
            let assets = assetManager.getAssetList() else {
            return
        }
        
        let factory = AssetViewModelFactory(walletAssets: assets,
                                            assetManager: assetManager,
                                            fiatService: fiatService,
                                            selectedAssetId: firstAssetId)
        
        wireframe.showChoiceBaseAsset(on: view?.controller,
                                      assetManager: assetManager,
                                      fiatService: fiatService,
                                      assetViewModelFactory: factory,
                                      assetsProvider: assetsProvider,
                                      assetIds: assets.map { $0.identifier },
                                      marketCapService: marketCapService) { [weak self] assetId in
            self?.firstAssetId = assetId
        }
    }
    
    func reviewButtonTapped() {
        guard let fiatService = fiatService,
              let assetManager = assetManager,
              let networkFacade = networkFacade else {
            return
        }

        guard !isReviewing else { return }
        // A provider may have changed since its last observer notification.
        updateBalanceData()
        guard walletSelectionUnchanged, !neededBalanceUnavailable,
              let reviewedPrecision = exactInputPrecision,
              checkBalances(), checkXorBalance(),
              let reviewedRecipient = selectedAddress, !reviewedRecipient.isEmpty else {
            view?.setupButton(isEnabled: false)
            return
        }

        // Bind Review to the draft at the tap, before the main actor yields.
        let controller = view?.controller
        let navigation = controller?.navigationController
        let hadNavigation = navigation != nil
        let wasVisible = controller?.viewIfLoaded?.window != nil
        let account = draftAccount
        let reviewedAssetId = firstAssetId
        let reviewedAmount = inputedFirstAmount
        let reviewedBalance = firstAssetBalance
        let reviewedMaximumPreset = isMaximumPresetSelected
        isReviewing = true
        view?.setupButton(isEnabled: false)
        view?.show(step: .reviewing)
        Task { @MainActor [weak self, weak controller, weak navigation] in
            guard let self else { return }
            @MainActor func formIsCurrent() -> Bool {
                guard let controller, self.view?.controller === controller,
                      !controller.isLeavingWithItsCard, !controller.isMovingFromParent,
                      !wasVisible || controller.viewIfLoaded?.window != nil else { return false }
                return !hadNavigation || navigation?.topViewController === controller
            }
            defer {
                self.isReviewing = false
                self.updateButtonState()
            }
            do {
                guard let reviewedAccount = account, reviewedAccount.isSelected,
                      reviewedBalance.identifier == reviewedAssetId else {
                    throw WalletNetworkOperationFactoryError.invalidContext
                }
                @MainActor func requireCurrentDraft() throws {
                    try Task.checkCancellation()
                    guard formIsCurrent() else { throw CancellationError() }
                    self.updateBalanceData()
                    guard !self.neededBalanceUnavailable,
                          self.firstAssetId == reviewedAssetId,
                          self.exactInputPrecision == reviewedPrecision,
                          self.selectedAddress == reviewedRecipient,
                          self.inputedFirstAmount == reviewedAmount,
                          self.firstAssetBalance == reviewedBalance,
                          self.isMaximumPresetSelected == reviewedMaximumPreset,
                          let current = SelectedWalletSettings.shared.currentAccount,
                          current.isSelected,
                          WalletCredentialRepair.sameIdentity(current, reviewedAccount) else {
                        throw WalletNetworkOperationFactoryError.invalidContext
                    }
                }
                try requireCurrentDraft()
                let info = try self.makeExactTransferFeeInfo(
                    selectedAccount: reviewedAccount,
                    recipientAddress: reviewedRecipient,
                    assetId: reviewedAssetId,
                    precision: reviewedPrecision,
                    amount: reviewedAmount
                )
                var exactFee = try await networkFacade.estimateTransferFee(
                    for: info
                )
                try requireCurrentDraft()
                guard exactFee > 0 else {
                    throw WalletNetworkOperationFactoryError.invalidFee
                }

                var transferAmount = reviewedAmount
                let isFeeAsset = assetManager.assetInfo(
                    for: reviewedAssetId
                )?.isFeeAsset ?? false
                if reviewedMaximumPreset, isFeeAsset {
                    for _ in 0..<3 {
                        transferAmount = try Sora2TransferFeeQualification
                            .maximumTransferAmount(
                                assetBalance: reviewedBalance.balance
                                    .decimalValue,
                                exactFee: exactFee
                            )
                        let adjustedInfo = try self.makeExactTransferFeeInfo(
                            selectedAccount: reviewedAccount,
                            recipientAddress: reviewedRecipient,
                            assetId: reviewedAssetId,
                            precision: reviewedPrecision,
                            amount: transferAmount
                        )
                        let adjustedFee = try await networkFacade
                            .estimateTransferFee(for: adjustedInfo)
                        try requireCurrentDraft()
                        guard adjustedFee > 0 else {
                            throw WalletNetworkOperationFactoryError.invalidFee
                        }
                        if adjustedFee == exactFee {
                            break
                        }
                        exactFee = adjustedFee
                    }
                    try Sora2TransferFeeQualification
                        .requireMaximumTransferAmount(
                            amount: transferAmount,
                            assetBalance: reviewedBalance.balance.decimalValue,
                            exactFee: exactFee
                        )
                }

                try Sora2TransferFeeQualification.requireSufficientBalances(
                    amount: transferAmount,
                    assetId: reviewedAssetId,
                    exactFee: exactFee,
                    balances: self.transferBalances(for: reviewedAssetId)
                )
                if transferAmount != reviewedAmount {
                    self.isApplyingPresetAmount = true
                    self.inputedFirstAmount = transferAmount
                    self.isApplyingPresetAmount = false
                    self.view?.set(firstAmountText: transferAmount.transactionInputText)
                }
                self.fee = exactFee
                self.wireframe.showConfirmSendingAsset(
                    on: self.view?.controller.navigationController,
                    assetId: reviewedAssetId,
                    walletService: WalletService(
                        operationFactory: networkFacade
                    ),
                    assetManager: assetManager,
                    fiatService: fiatService,
                    recipientAddress: reviewedRecipient,
                    recipientName: self.recipientSearch?.name(for: reviewedRecipient),
                    firstAssetAmount: transferAmount,
                    reviewedPrecision: reviewedPrecision,
                    fee: exactFee,
                    assetsProvider: self.assetsProvider
                )
            } catch {
                guard formIsCurrent() else { return }
                let message: String
                if let runtimeMessage = ExtrinsicServiceError
                    .runtimeUserMessage(for: error) {
                    message = runtimeMessage
                } else if let walletError = error as? WalletNetworkOperationFactoryError,
                   case .insufficientBalance = walletError {
                    message = R.string.localizable.commonNotEnoughBalance(
                        preferredLanguages: .currentLocale
                    )
                } else {
                    message = R.string.localizable.commonErrorRetry(
                        preferredLanguages: .currentLocale
                    )
                }
                self.wireframe.present(
                    message: message,
                    title: nil,
                    closeAction: R.string.localizable.commonOk(
                        preferredLanguages: .currentLocale
                    ),
                    from: self.view
                )
            }
        }
    }
    
}

extension InputAssetAmountViewModel: AssetProviderObserverProtocol {
    /// The provider calls this on its own queue. Everything this screen
    /// keeps and shows is changed on the main thread.
    func processBalance(data: [BalanceData]) {
        DispatchQueue.main.async { [weak self] in
            self?.updateBalanceData()
        }
    }
}

extension InputAssetAmountViewModel {
    private func makeExactTransferFeeInfo(
        selectedAccount: AccountItem,
        recipientAddress: String,
        assetId: String,
        precision: Int16,
        amount: Decimal
    ) throws -> TransferInfo {
        guard selectedAccount.isSelected,
              !recipientAddress.isEmpty,
              !assetId.isEmpty,
              amount.exactTransferUnits(precision: precision) != nil else {
            throw WalletNetworkOperationFactoryError.invalidContext
        }
        let addressFactory = SS58AddressFactory()
        let accountId = try addressFactory.accountId(
            fromAddress: selectedAccount.address,
            type: selectedAccount.addressType
        ).toHex()
        let destination = try addressFactory.accountId(
            fromAddress: recipientAddress,
            type: selectedAccount.addressType
        ).toHex()
        return TransferInfo(
            source: accountId,
            destination: destination,
            amount: AmountDecimal(value: amount),
            asset: assetId,
            details: "",
            fees: [],
            context: [
                TransactionContextKeys.sourcePrecision: String(precision),
                TransactionContextKeys.transactionType:
                    TransactionType.outgoing.rawValue
            ]
        )
    }

    private func transferBalances(for assetId: String) -> [BalanceData] {
        var assetIds = [assetId]
        if assetId != WalletAssetId.xor.rawValue {
            assetIds.append(WalletAssetId.xor.rawValue)
        }
        return assetIds.compactMap { currentAssetId in
            if !firstAssetBalanceUnavailable,
               firstAssetBalance.identifier == currentAssetId {
                return firstAssetBalance
            }
            return assetsProvider?.availableBalance(for: currentAssetId)
        }
    }

    func updateBalanceData() {
        guard !firstAssetId.isEmpty else { return }
        if let balance = assetsProvider?.availableBalance(for: firstAssetId) {
            if balance != firstAssetBalance { invalidateExactFee() }
            firstAssetBalanceUnavailable = false
            firstAssetBalance = balance
        } else {
            invalidateExactFee()
            firstAssetBalanceUnavailable = true
            firstAssetBalance = BalanceData(identifier: firstAssetId, balance: AmountDecimal(value: 0))
        }
        refreshAmountValidation()
    }

    /// Missing when the XOR balance used for fees could not be read.
    private var feeBalance: BalanceData? {
        assetsProvider?.availableBalance(for: WalletAssetId.xor.rawValue)
    }

    /// A balance this send is checked against could not be read: the
    /// asset's own, or XOR for the fee.
    private var neededBalanceUnavailable: Bool {
        firstAssetBalanceUnavailable || feeBalance == nil
    }

    /// The one place the balance text is written from: "Balance
    /// unavailable" while the balance could not be read, the balance and
    /// its value otherwise. Always on the main thread, whichever queue the
    /// balance or the prices arrived on.
    private func showFirstAssetBalance() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // What is shown is what holds when this runs, not what held
            // when it was queued.
            self.view?.updateFirstAsset(
                balance: self.firstAssetBalanceUnavailable
                    ? WalletUX.balanceUnavailableText
                    : self.fullBalanceText(from: self.firstAssetBalance)
            )
        }
    }

    /// Writes the line under the amount, its colours and the button again.
    private func refreshAmountValidation() {
        let fiatText = setupInputedFiatText(from: inputedFirstAmount, assetId: firstAssetId)
        let enoughAsset = checkBalances()
        let enoughFee = checkXorBalance()
        let hint = precisionHint
        let isEnough = enoughAsset && enoughFee && hint == nil
        let text = hint ?? validationText(with: fiatText, isEnoghtAssetBalance: enoughAsset, isEnoghtXorBalance: enoughFee)
        view?.updateFirstAsset(state: isEnough ? .focused : .fail,
                               amountColor: isEnough ? .fgPrimary : .statusError,
                               fiatColor: isEnough ? .fgSecondary : .statusError)
        view?.updateFirstAsset(fiatText: text)
        updateButtonState()
    }

    private func fullBalanceText(from balanceData: BalanceData) -> String {
        var text = ""
        setupFullBalanceText(from: balanceData) { text = $0 }
        return text
    }
    
    func setupFullBalanceText(from balanceData: BalanceData, complention: @escaping (String) -> Void) {
        let price = fiatData.first(where: { $0.id == balanceData.identifier })?.priceUsd?.decimalValue
        complention(WalletUX.heldBalanceText(balanceData.balance.decimalValue, price: price))
    }
    
    func setupInputedFiatText(from inputedAmount: Decimal, assetId: String) -> String {
        guard !inputedAmount.isNaN, inputedAmount > 0, let asset = assetManager?.assetInfo(for: assetId) else { return "" }
        let price = fiatData.first { $0.id == asset.assetId }?.priceUsd?.decimalValue
        return WalletUX.balanceFiatText(amount: inputedAmount, price: price)
    }
    
    func checkBalances() -> Bool {
        // A balance that could not be read is not "not enough": no warning
        // is derived from its placeholder. The button stays off (see
        // `updateButtonState`) and the balance line says why.
        if firstAssetBalanceUnavailable {
            return true
        }

        // check if balance is enough
        if inputedFirstAmount > firstAssetBalance.balance.decimalValue {
            view?.setupButton(isEnabled: false)
            return false
        }

        // check if exchanging from XOR, and have not enough XOR to pay the fee
        if let fromAsset = assetManager?.assetInfo(for: firstAssetId),
           fromAsset.isFeeAsset,
           inputedFirstAmount + fee > firstAssetBalance.balance.decimalValue {
            view?.setupButton(isEnabled: false)
            return false
        }

        return true
    }
    
    func checkXorBalance() -> Bool {
        // The same for the XOR that pays the fee.
        guard let xorBalance = feeBalance else { return true }

        // check have enough XOR to pay the fee
        if fee > xorBalance.balance.decimalValue {
            view?.setupButton(isEnabled: false)
            return false
        }

        return true
    }
    
    func validationText(with text: String, isEnoghtAssetBalance: Bool, isEnoghtXorBalance: Bool) -> String {
        if !isEnoghtXorBalance {
            return R.string.localizable.errorTransactionFeeTitle(preferredLanguages: .currentLocale)
        }
        
        if !isEnoghtAssetBalance {
            return R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale)
        }

        return text
    }
    
    /// What the form waits for now. The order is the one a person fills it in.
    private var step: SendStep {
        if isReviewing { return .reviewing }
        if selectedAddress?.isEmpty ?? true { return .needsRecipient }
        if !walletSelectionUnchanged || neededBalanceUnavailable || firstAssetId.isEmpty { return .balanceUnavailable }
        if inputedFirstAmount.isNaN || inputedFirstAmount <= 0 { return .needsAmount }
        if !isExactPositiveAmount { return .invalidPrecision }
        if !checkBalances() { return .notEnough(assetManager?.assetInfo(for: firstAssetId)?.symbol ?? "") }
        if !checkXorBalance() { return .notEnough(assetManager?.assetInfo(for: WalletAssetId.xor.rawValue)?.symbol ?? "XOR") }
        return .ready
    }

    private var precisionHint: String? {
        guard !inputedFirstAmount.isNaN, inputedFirstAmount > 0,
              let asset = assetManager?.assetInfo(for: firstAssetId), !isExactPositiveAmount else { return nil }
        return WalletUX.decimalLimit(Int(asset.precision))
    }

    private var isExactPositiveAmount: Bool { exactInputPrecision != nil }

    private var exactInputPrecision: Int16? {
        guard let asset = assetManager?.assetInfo(for: firstAssetId),
              asset.assetId == firstAssetId,
              let precision = Int16(exactly: asset.precision),
              inputedFirstAmount.exactTransferUnits(precision: precision) != nil else { return nil }
        return precision
    }

    private func updateButtonState() {
        let next = step
        view?.setupButton(isEnabled: next == .ready)
        view?.show(step: next)
    }
}
