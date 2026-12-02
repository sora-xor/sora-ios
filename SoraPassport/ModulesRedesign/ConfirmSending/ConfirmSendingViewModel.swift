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

enum ConfirmationState: Equatable {
    case notEnoughtBalance(String)
    case unavailable(String)
    case readyToSubmit

    var textColor: SoramitsuColor {
        switch self {
        case .readyToSubmit:
            return .bgSurface
        case .notEnoughtBalance, .unavailable:
            return .fgSecondary
        }
    }
}

protocol ConfirmSendingViewModelProtocol: AnyObject {
    func networkFeeInfoButtonTapped()
}

/// Revoked by navigation before a queued ordinary transfer can reach secret
/// use. The network layer also binds the signer to the same selected account.
final class Sora2TransferSigningAuthorization: @unchecked Sendable {
    private let lock = NSLock()
    private var isAuthorized = true

    func requireAuthorized() throws {
        lock.lock()
        defer { lock.unlock() }
        guard isAuthorized else {
            throw CancellationError()
        }
    }

    func revoke() {
        lock.lock()
        isAuthorized = false
        lock.unlock()
    }
}

struct Sora2ConfirmSendingResultProjection {
    let status: TransactionBase.Status
    let transactionHash: String

    static func make(
        from result: Result<Data, Swift.Error>
    ) -> Sora2ConfirmSendingResultProjection {
        do {
            // A typed post-handoff ambiguity opens the exact staged hash as
            // pending. Every pre-transport or unrelated failure still opens as
            // failed and cannot borrow a hash from another submission.
            let hash = try Sora2LegacySubmissionProjection
                .transactionHash(from: result)
            return Sora2ConfirmSendingResultProjection(
                status: .pending,
                transactionHash: hash.toHex(includePrefix: true)
            )
        } catch {
            return Sora2ConfirmSendingResultProjection(
                status: .failed,
                transactionHash: ""
            )
        }
    }
}


final class ConfirmSendingViewModel {
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?

    weak var fiatService: FiatServiceProtocol?
    weak var view: ConfirmViewProtocol?
    var wireframe: ConfirmWireframeProtocol?
    let assetManager: AssetManagerProtocol
    let detailsFactory: DetailViewModelFactoryProtocol
    let debouncer = Debouncer(interval: 0.8)
    var items: [SoramitsuTableViewItemProtocol] = []

    private var confirmationState: ConfirmationState = .unavailable(WalletUX.text("Balance unavailable")) {
        didSet {
            updateContent()
            Task { @MainActor [weak self] in
                let fiatDate = await self?.fiatService?.getFiat() ?? []
                self?.updateContent(with: fiatDate)
            }
        }
    }

    private var balanceUnavailable = true
    var firstAssetBalance: BalanceData = BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0)) {
        didSet { updateConfirmationState() }
    }

    private func updateConfirmationState() {
        guard !firstAssetAmount.isNaN, firstAssetAmount > 0,
              !fee.isNaN, fee > 0 else {
            confirmationState = .unavailable(WalletUX.text("Enter a valid amount."))
            return
        }
        guard !balanceUnavailable,
              !firstAssetBalance.balance.decimalValue.isNaN,
              firstAssetBalance.balance.decimalValue >= 0,
              let feeBalance = assetsProvider?.getBalances(with: [WalletAssetId.xor.rawValue]).first,
              feeBalance.identifier == WalletAssetId.xor.rawValue,
              !feeBalance.isUnavailable,
              !feeBalance.balance.decimalValue.isNaN,
              feeBalance.balance.decimalValue >= 0 else {
            confirmationState = .unavailable(WalletUX.text("Balance unavailable"))
            return
        }
        guard let asset = assetManager.assetInfo(for: assetId) else {
            confirmationState = .unavailable(WalletUX.text("Balance unavailable"))
            return
        }
        let required = firstAssetAmount + (asset.isFeeAsset ? fee : 0)
        guard !required.isNaN else {
            confirmationState = .unavailable(WalletUX.text("Enter a valid amount."))
            return
        }
        if required > firstAssetBalance.balance.decimalValue {
            confirmationState = .notEnoughtBalance(asset.symbol)
        } else if fee > feeBalance.balance.decimalValue {
            confirmationState = .notEnoughtBalance(assetManager.assetInfo(for: WalletAssetId.xor.rawValue)?.symbol ?? "XOR")
        } else {
            confirmationState = .readyToSubmit
        }
    }

    let assetId: String
    let recipientAddress: String
    /// The name of the user's own account it goes to.
    let recipientName: String?
    var firstAssetAmount: Decimal
    var details: [DetailViewModel] = []
    let transactionType: TransactionType
    let fee: Decimal
    let walletService: WalletServiceProtocol
    private weak var assetsProvider: AssetProviderProtocol?
    private var isSubmitting = false
    private var preflightTask: Task<Void, Never>?
    private let signingAuthorization = Sora2TransferSigningAuthorization()

    var title: String? {
        return R.string.localizable.confirmSending(preferredLanguages: .currentLocale)
    }

    var imageName: String? {
        return nil
    }

    var keepsConfirmInReach: Bool { true }

    init(
        wireframe: ConfirmWireframeProtocol?,
        fiatService: FiatServiceProtocol,
        assetManager: AssetManagerProtocol,
        detailsFactory: DetailViewModelFactoryProtocol,
        assetId: String,
        recipientAddress: String,
        recipientName: String? = nil,
        firstAssetAmount: Decimal,
        transactionType: TransactionType,
        fee: Decimal,
        walletService: WalletServiceProtocol,
        assetsProvider: AssetProviderProtocol?
    ) {
        self.assetId = assetId
        self.recipientAddress = recipientAddress
        self.recipientName = recipientName
        self.fiatService = fiatService
        self.wireframe = wireframe
        self.assetManager = assetManager
        self.detailsFactory = detailsFactory
        self.assetsProvider = assetsProvider
        self.firstAssetAmount = firstAssetAmount
        self.transactionType = transactionType
        self.fee = fee
        self.walletService = walletService
        self.assetsProvider = assetsProvider
    }

    private func updateBalanceData() {
        let balance = assetsProvider?.getBalances(with: [assetId]).first
        balanceUnavailable = assetId.isEmpty || balance == nil || balance?.identifier != assetId || balance?.isUnavailable == true ||
            balance?.balance.decimalValue.isNaN == true || (balance?.balance.decimalValue ?? 0) < 0
        firstAssetBalance = balance ?? BalanceData(identifier: assetId, balance: AmountDecimal(value: 0))
    }

}

extension ConfirmSendingViewModel: ConfirmViewModelProtocol {
    func viewDidLoad() {
        updateBalanceData()
        assetsProvider?.add(observer: self)
    }

    func viewWillDisappear() {
        signingAuthorization.revoke()
        preflightTask?.cancel()
        preflightTask = nil
    }
}

extension ConfirmSendingViewModel: ConfirmSendingViewModelProtocol {
    func networkFeeInfoButtonTapped() {
        wireframe?.present(
            message: R.string.localizable.polkaswapNetworkFeeInfo(preferredLanguages: .currentLocale),
            title: R.string.localizable.networkFee(preferredLanguages: .currentLocale),
            closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
            from: view
        )
    }
}

extension ConfirmSendingViewModel: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        if Thread.isMainThread {
            updateBalanceData()
        } else {
            DispatchQueue.main.async { [weak self] in self?.updateBalanceData() }
        }
    }
}

extension ConfirmSendingViewModel {
    func updateContent(with fiatData: [PIExactFiatData] = []) {

        let firstAsset = self.assetManager.assetInfo(for: self.assetId)
        let firstAssetPrecision = firstAsset?.precision ?? 0
        let firstAssetFormatter: NumberFormatter = NumberFormatter.inputedAmoutFormatter(with: firstAssetPrecision)

        let symbol = firstAsset?.symbol ?? ""
        let amountText = firstAssetFormatter.stringFromDecimal(self.firstAssetAmount) ?? ""

        let reviewItem = SendReviewItem(imageViewModel: WalletSvgImageViewModel(svgString: firstAsset?.icon ?? ""),
                                        symbol: symbol,
                                        amount: amountText,
                                        fiat: self.setupFiatText(from: self.firstAssetAmount, assetId: self.assetId, fiatData: fiatData),
                                        recipient: self.recipientAddress,
                                        recipientName: self.recipientName)

        var details = self.detailsFactory.createSendingAssetViewModels(fee: self.fee, fiatData: fiatData, viewModel: self)
        // What leaves the wallet in all, where the fee is paid in the same token.
        if firstAsset?.isFeeAsset == true, !self.fee.isNaN, !self.firstAssetAmount.isNaN {
            let total = firstAssetFormatter.stringFromDecimal(self.firstAssetAmount + self.fee) ?? ""
            details.append(DetailViewModel(
                title: WalletUX.text("Total including fee"),
                assetAmountText: SoramitsuTextItem(text: "\(total) \(symbol)", fontData: FontType.textS,
                                                   textColor: .fgPrimary, alignment: .right)))
        }
        let detailItem = ConfirmDetailsItem(detailViewModels: details)

        // The button says what it does.
        let buttonText = SoramitsuTextItem(text: WalletUX.format("Send %@", "\(amountText) \(symbol)"),
                                           fontData: FontType.buttonM,
                                           textColor: self.confirmationState.textColor,
                                           alignment: .center)
        let buttonItem = SoramitsuButtonItem(title: buttonText, isEnable: self.confirmationState == .readyToSubmit) { [weak self] in
            self?.submit()
        }

        self.items = [reviewItem,
                      SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)),
                      detailItem,
                      SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)),
                      buttonItem]
        if case let .notEnoughtBalance(symbol) = confirmationState {
            let asset = assetManager.assetInfo(for: assetId)
            let payingFee = asset?.isFeeAsset == true
            let required = firstAssetAmount + (payingFee ? fee : 0)
            let missingAsset = max(0, required - firstAssetBalance.balance.decimalValue)
            let feeBalance = assetsProvider?.getBalances(with: [WalletAssetId.xor.rawValue]).first?.balance.decimalValue ?? 0
            let shortfall = missingAsset > 0 ? missingAsset : max(0, fee - feeBalance)
            let precision = missingAsset > 0 ? (asset?.precision ?? 18) : (assetManager.assetInfo(for: WalletAssetId.xor.rawValue)?.precision ?? 18)
            let formatter = NumberFormatter.inputedAmoutFormatter(with: precision)
            let missing = formatter.stringFromDecimal(shortfall) ?? NSDecimalNumber(decimal: shortfall).stringValue
            let message = String(format: WalletUX.text("You need %@ more %@ to cover this send and its network fee. Reduce the amount or receive more funds."), missing, symbol)
            self.items.insert(WalletInlineNoticeItem(message), at: self.items.count - 1)
        }
        if case let .unavailable(message) = confirmationState {
            self.items.insert(WalletInlineNoticeItem(message), at: self.items.count - 1)
        }
        self.setupItems?(self.items)
    }

    func submit() {
        updateBalanceData()
        guard !isSubmitting,
              confirmationState == .readyToSubmit,
              fee > 0 else {
            return
        }
        isSubmitting = true
        setCardLocked(true)
        wireframe?.showActivityIndicator()
        preflightTask = Task { @MainActor [weak self] in
            await self?.runExactTransferPreflight()
        }
    }

    @MainActor
    private func runExactTransferPreflight() async {
        let reviewedAmount = firstAssetAmount
        do {
            guard let selectedAccount =
                SelectedWalletSettings.shared.currentAccount else {
                throw WalletNetworkOperationFactoryError.invalidContext
            }
            let reviewInfo = try makeTransferInfo(
                fee: fee,
                selectedAccount: selectedAccount
            )

            // Obtain a live balance snapshot adjacent to the queued signer and
            // reject the reviewed transfer before secret use when it is already
            // unaffordable.
            let reviewedBalances = try await fetchLiveTransferBalances()
            try Sora2TransferFeeQualification.requireSufficientBalances(
                amount: firstAssetAmount,
                assetId: assetId,
                exactFee: fee,
                balances: reviewedBalances
            )
            try Task.checkCancellation()
            try requireReviewedAmount(reviewedAmount)
            try signingAuthorization.requireAuthorized()
            try requireSelectedAccount(selectedAccount)

            let prepared = try await walletService.prepareTransferSubmission(
                for: reviewInfo,
                preSigningValidation: { [weak self, signingAuthorization] in
                    guard let self else { throw CancellationError() }
                    try self.requireReviewedAmount(reviewedAmount)
                    try signingAuthorization.requireAuthorized()
                    try Self.requireSelectedAccountSnapshot(selectedAccount)
                }
            )
            defer { prepared.discard() }
            let exactFee = try Sora2TransferFeeQualification.requireExact(
                reviewedFee: fee,
                signedBytesFee: prepared.fee
            )

            // Re-read both balances after exact-byte fee qualification. This is
            // the final asynchronous affordability check before the transport
            // helper re-queries the exact same signed bytes and hands them off.
            let exactBalances = try await fetchLiveTransferBalances()
            try Sora2TransferFeeQualification.requireSufficientBalances(
                amount: firstAssetAmount,
                assetId: assetId,
                exactFee: exactFee,
                balances: exactBalances
            )
            let submissionInfo = try makeTransferInfo(
                fee: exactFee,
                selectedAccount: selectedAccount
            )
            try Task.checkCancellation()
            try requireReviewedAmount(reviewedAmount)
            try signingAuthorization.requireAuthorized()
            try requireSelectedAccount(selectedAccount)

            do {
                let hash = try await walletService.submitPreparedTransfer(
                    prepared,
                    info: submissionInfo,
                    preTransportValidation: { [weak self, signingAuthorization] in
                        guard let self else { throw CancellationError() }
                        try self.requireReviewedAmount(reviewedAmount)
                        try signingAuthorization.requireAuthorized()
                        try Self.requireSelectedAccountSnapshot(
                            selectedAccount
                        )
                    }
                )
                finishExactTransfer(with: .success(hash))
            } catch let transportError as PreparedExtrinsicTransportError {
                switch transportError {
                case .submissionUnknown:
                    finishExactTransfer(with: .failure(transportError))
                case .failedBeforeTransport:
                    throw transportError
                }
            }
        } catch is CancellationError {
            isSubmitting = false
            preflightTask = nil
            setCardLocked(false)
            wireframe?.hideActivityIndicator()
        } catch {
            finishExactTransferPreflight(with: error)
        }
    }

    /// While it is signed and handed to the network the card cannot be pulled away.
    private func setCardLocked(_ locked: Bool) {
        view?.controller.isModalInPresentation = locked
    }

    private func requireReviewedAmount(_ amount: Decimal) throws {
        guard firstAssetAmount == amount else {
            throw WalletNetworkOperationFactoryError.invalidContext
        }
    }

    @MainActor
    private func fetchLiveTransferBalances() async throws -> [BalanceData] {
        let assetIds = Array(Set([
            assetId,
            WalletAssetId.xor.rawValue
        ])).sorted()
        return try await withCheckedThrowingContinuation { continuation in
            walletService.fetchBalance(
                for: assetIds,
                runCompletionIn: .main
            ) { result in
                guard let result else {
                    continuation.resume(
                        throwing: WalletNetworkOperationFactoryError
                            .invalidContext
                    )
                    return
                }
                switch result {
                case let .success(balances):
                    guard let balances else {
                        continuation.resume(
                            throwing: WalletNetworkOperationFactoryError
                                .invalidContext
                        )
                        return
                    }
                    continuation.resume(returning: balances)
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func makeTransferInfo(
        fee exactFee: Decimal,
        selectedAccount: AccountItem
    ) throws -> TransferInfo {
        guard exactFee > 0,
              firstAssetAmount > 0 else {
            throw WalletNetworkOperationFactoryError.invalidAmount
        }
        let addressFactory = SS58AddressFactory()
        let accountId = try addressFactory.accountId(
            fromAddress: selectedAccount.address,
            type: selectedAccount.addressType
        ).toHex()
        let destinationAccountId = try addressFactory.accountId(
            fromAddress: recipientAddress,
            type: selectedAccount.addressType
        ).toHex()
        let networkFeeDescription = FeeDescription(
            identifier: WalletAssetId.xor.rawValue,
            assetId: WalletAssetId.xor.rawValue,
            type: "fee",
            parameters: [],
            accountId: nil,
            minValue: nil,
            maxValue: nil,
            context: nil
        )
        return TransferInfo(
            source: accountId,
            destination: destinationAccountId,
            amount: AmountDecimal(value: firstAssetAmount),
            asset: assetId,
            details: "",
            fees: [
                Fee(
                    value: AmountDecimal(value: exactFee),
                    feeDescription: networkFeeDescription
                )
            ],
            context: [
                TransactionContextKeys.transactionType:
                    TransactionType.outgoing.rawValue
            ]
        )
    }

    private func requireSelectedAccount(_ expected: AccountItem) throws {
        try Self.requireSelectedAccountSnapshot(expected)
    }

    private static func requireSelectedAccountSnapshot(
        _ expected: AccountItem
    ) throws {
        guard let current = SelectedWalletSettings.shared.currentAccount,
              current.isSelected,
              current.address == expected.address,
              current.publicKeyData == expected.publicKeyData,
              current.cryptoType == expected.cryptoType,
              current.networkType == expected.networkType else {
            throw SigningWrapperError.missingSelectedAccount
        }
    }

    @MainActor
    private func finishExactTransfer(with result: Result<Data, Swift.Error>) {
        isSubmitting = false
        preflightTask = nil
        setCardLocked(false)
        wireframe?.hideActivityIndicator()
        handleTransfer(result: result)
    }

    @MainActor
    private func finishExactTransferPreflight(with error: Swift.Error) {
        isSubmitting = false
        preflightTask = nil
        setCardLocked(false)
        wireframe?.hideActivityIndicator()
        let message: String
        if let runtimeMessage = ExtrinsicServiceError.runtimeUserMessage(
            for: error
        ) {
            message = runtimeMessage
        } else if let walletError = error as? WalletNetworkOperationFactoryError {
            switch walletError {
            case .insufficientBalance:
                message = R.string.localizable.commonNotEnoughBalance(
                    preferredLanguages: .currentLocale
                )
            case .invalidFee:
                message = NexusToriiError.quoteChanged.localizedDescription
            default:
                message = R.string.localizable.commonErrorRetry(
                    preferredLanguages: .currentLocale
                )
            }
        } else {
            message = R.string.localizable.commonErrorRetry(
                preferredLanguages: .currentLocale
            )
        }
        wireframe?.present(
            message: message,
            title: nil,
            closeAction: R.string.localizable.commonOk(
                preferredLanguages: .currentLocale
            ),
            from: view
        )
    }

    private func handleTransfer(result: Result<Data, Swift.Error>) {
        let projection = Sora2ConfirmSendingResultProjection.make(
            from: result
        )
        let base = TransactionBase(txHash: projection.transactionHash,
                                   blockHash: "",
                                   fee: Amount(value: fee * pow(10, 18)),
                                   status: projection.status,
                                   timestamp: "\(Date().timeIntervalSince1970)")
        let transaction = TransferTransaction(base: base,
                                                  amount: Amount(value: firstAssetAmount),
                                                  peer: recipientAddress,
                                                  transferType: .outcoming,
                                                  tokenId: assetId)
        EventCenter.shared.notify(with: NewTransactionCreatedEvent(item: transaction))
        let asset = assetManager.assetInfo(for: assetId)
        let amount = NumberFormatter.inputedAmoutFormatter(with: asset?.precision ?? 18).stringFromDecimal(firstAssetAmount) ?? ""
        let image = assetId == WalletAssetId.xor.rawValue
            ? SacredPlanet.image(diameter: 120) : RemoteSerializer.shared.image(with: asset?.icon ?? "")
        let isUncertain: Bool
        if case .failure = result { isUncertain = projection.status == .pending } else { isUncertain = false }
        let status = Sora2SendStatus(amount: "\(amount) \(asset?.symbol ?? "")", tokenImage: image,
                                     recipient: recipientAddress, transactionHash: projection.transactionHash,
                                     status: projection.status, isUncertain: isUncertain)
        wireframe?.showSendStatus(status, on: view?.controller, details: transaction, assetManager: assetManager) { [weak self] in
            self?.view?.dismiss(competion: {})
        }
    }

    func setupFiatText(from amount: Decimal, assetId: String, fiatData: [PIExactFiatData]) -> String {
        guard let asset = assetManager.assetInfo(for: assetId) else { return "" }

        var fiatText = ""

        if let usdPrice = fiatData.first(where: { $0.id == asset.assetId })?.priceUsd?.decimalValue {
            let fiatDecimal = amount * usdPrice
            fiatText = "$" + (NumberFormatter.fiat.stringFromDecimal(fiatDecimal) ?? "")
        }

        return fiatText
    }
}
