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
import SoraUIKit

import RobinHood
import SoraFoundation
import sorawallet

final class ConfirmSwapViewModel {
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    
    weak var view: ConfirmViewProtocol?
    var wireframe: ConfirmWireframeProtocol?
    let assetManager: AssetManagerProtocol
    let eventCenter: EventCenterProtocol
    let debouncer = Debouncer(interval: 0.8)
    
    var firstAssetId: String
    var secondAssetId: String
    var firstAssetAmount: Decimal
    var secondAssetAmount: Decimal
    var slippageTolerance: PolkaswapSlippage
    var details: [DetailViewModel]
    var amounts: SwapQuoteAmounts
    let market: LiquiditySourceType
    let walletService: WalletServiceProtocol
    let fee: Decimal
    var swapVariant: SwapVariant
    var minMaxValue: Decimal
    private var dexId: UInt32
    /// The route of the quote on screen; empty until the review's first quote.
    private var quoteRoute: [String] = []
    private let interactor: PolkaswapMainInteractorInputProtocol
    private var quoteParams: PolkaswapMainInteractorQuoteParams
    private weak var assetsProvider: AssetProviderProtocol?
    private var items: [SoramitsuTableViewItemProtocol] = [] {
        didSet {
            setupItems?(items)
        }
    }
    private let quoteExpansion = SwapQuoteExpansion()
    private var isQuoteAvailable = true
    private enum ReviewState: Equatable {
        case ready, priceUnavailable, feeUnavailable, balanceUnavailable, insufficient(String)
        case submitting(UUID), submitted, failed

        var isLocked: Bool {
            switch self {
            case .submitting, .submitted, .failed: return true
            default: return false
            }
        }

        var shortfall: String? {
            if case let .insufficient(message) = self { return message }
            return nil
        }
    }

    private var reviewState: ReviewState = .balanceUnavailable {
        didSet {
            guard oldValue != reviewState,
                  let button = items.compactMap({ $0 as? SoramitsuButtonItem }).first else { return }
            button.title = confirmationTitle
            button.isEnable = reviewState == .ready
            if oldValue.shortfall != reviewState.shortfall {
                var rows = items.filter { !($0 is WalletInlineNoticeItem) }
                if let message = reviewState.shortfall {
                    rows.insert(WalletInlineNoticeItem(message), at: rows.count - 1)
                }
                items = rows
            } else {
                reloadItems?(items)
            }
        }
    }

    private var confirmationTitle: SoramitsuTextItem {
        let text: String
        switch reviewState {
        case .ready: text = WalletUX.text("Confirm swap")
        case .priceUnavailable: text = WalletUX.text("Price unavailable")
        case .feeUnavailable: text = WalletUX.text("Network fee unavailable")
        case .balanceUnavailable: text = WalletUX.text("Balance unavailable")
        case .insufficient: text = R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale)
        case .submitting: text = WalletUX.text("Submitting swap…")
        case .submitted: text = WalletUX.text("Swap submitted")
        case .failed: text = WalletUX.text("Swap failed")
        }
        return SoramitsuTextItem(text: text, fontData: FontType.buttonM,
                                  textColor: reviewState == .ready ? .fgInverted : .fgSecondary, alignment: .center)
    }

    private lazy var detailsFactory = DetailViewModelFactory(assetManager: assetManager)
    private let fiatData: [PIExactFiatData]
    var keepsConfirmInReach: Bool { true }

    var title: String? {
        return nil
    }
    
    var imageName: String? {
        return "Wallet/polkaswapLogo"
    }
    
    init(
        wireframe: ConfirmWireframeProtocol?,
        firstAssetId: String,
        secondAssetId: String,
        assetManager: AssetManagerProtocol,
        eventCenter: EventCenterProtocol,
        firstAssetAmount: Decimal,
        secondAssetAmount: Decimal,
        slippageTolerance: PolkaswapSlippage,
        details: [DetailViewModel],
        market: LiquiditySourceType,
        amounts: SwapQuoteAmounts,
        walletService: WalletServiceProtocol,
        fee: Decimal,
        swapVariant: SwapVariant,
        minMaxValue: Decimal,
        dexId: UInt32,
        interactor: PolkaswapMainInteractorInputProtocol,
        quoteParams: PolkaswapMainInteractorQuoteParams,
        assetsProvider: AssetProviderProtocol?,
        fiatData: [PIExactFiatData]
    ) {
        self.firstAssetId = firstAssetId
        self.secondAssetId = secondAssetId
        self.wireframe = wireframe
        self.assetManager = assetManager
        self.firstAssetAmount = firstAssetAmount
        self.secondAssetAmount = secondAssetAmount
        self.slippageTolerance = slippageTolerance
        self.details = details
        self.market = market
        self.amounts = amounts
        self.walletService = walletService
        self.fee = fee
        self.swapVariant = swapVariant
        self.minMaxValue = minMaxValue
        self.dexId = dexId
        self.interactor = interactor
        self.quoteParams = quoteParams
        self.assetsProvider = assetsProvider
        self.fiatData = fiatData
        self.eventCenter = eventCenter
        self.eventCenter.add(observer: self)
    }
    
    /// Only require balances that fund this swap. A missing fee balance must not be read as zero.
    private func currentReviewState() -> ReviewState {
        reviewState.isLocked ? reviewState : validateReview()
    }

    private func validateReview() -> ReviewState {
        guard isQuoteAvailable,
              !firstAssetId.isEmpty, !secondAssetId.isEmpty, firstAssetId != secondAssetId,
              let fromAsset = assetManager.assetInfo(for: firstAssetId),
              let toAsset = assetManager.assetInfo(for: secondAssetId) else { return .priceUnavailable }
        guard fee > 0, let feeAsset = assetManager.getAssetList()?.first(where: { $0.isFeeAsset }) else {
            return .feeUnavailable
        }
        func available(_ assetId: String) -> Decimal? {
            guard let assetsProvider, !assetsProvider.isAwaitingFirstRead else { return nil }
            return assetsProvider.availableBalance(for: assetId)?.balance.decimalValue
        }
        let maximumSpend = swapVariant == .desiredOutput ? minMaxValue : firstAssetAmount
        guard maximumSpend > 0 else { return .priceUnavailable }
        guard let spendable = available(firstAssetId) else { return .balanceUnavailable }
        if fromAsset.isFeeAsset {
            guard fromAsset.assetId == feeAsset.assetId else { return .feeUnavailable }
            let needed = maximumSpend + fee
            guard !needed.isNaN else { return .priceUnavailable }
            guard needed > spendable else { return .ready }
            return .insufficient(WalletUX.format("You need %@ more %@ for the swap and fee.",
                                                (needed - spendable).transactionAmountText, feeAsset.symbol))
        }

        guard let feeBalance = available(feeAsset.assetId) else { return .balanceUnavailable }
        var feeFunds = feeBalance
        if toAsset.isFeeAsset {
            guard toAsset.assetId == feeAsset.assetId else { return .feeUnavailable }
            let guaranteedReceive = swapVariant == .desiredInput ? minMaxValue : secondAssetAmount
            guard guaranteedReceive > 0 else { return .priceUnavailable }
            feeFunds += guaranteedReceive
            guard !feeFunds.isNaN else { return .balanceUnavailable }
        }
        if maximumSpend > spendable {
            let missing = (maximumSpend - spendable).transactionAmountText
            if fee > feeFunds {
                return .insufficient(WalletUX.format("You need %@ more %@ to swap and %@ more %@ for the fee.",
                                                    missing, fromAsset.symbol, (fee - feeFunds).transactionAmountText, feeAsset.symbol))
            }
            return .insufficient(WalletUX.format("You need %@ more %@ to swap.", missing, fromAsset.symbol))
        }
        if fee > feeFunds {
            return .insufficient(WalletUX.format("You need %@ more %@ for the fee.",
                                                (fee - feeFunds).transactionAmountText, feeAsset.symbol))
        }
        return .ready
    }

    private func hasCurrentExactQuote() -> Bool {
        guard fee > 0,
              !firstAssetId.isEmpty,
              !secondAssetId.isEmpty,
              firstAssetId != secondAssetId,
              assetManager.assetInfo(for: firstAssetId) != nil,
              assetManager.assetInfo(for: secondAssetId) != nil,
              amounts.fromAmount > 0,
              amounts.toAmount > 0 else {
            return false
        }
        let expectedLimit = slippageLimit(for: amounts)
        let amountsMatch = swapVariant == .desiredInput
            ? firstAssetAmount == amounts.fromAmount
                && secondAssetAmount == amounts.toAmount
            : firstAssetAmount == amounts.toAmount
                && secondAssetAmount == amounts.fromAmount
        // The signer needs the decimals the quote was decoded with, and a
        // limit of less than one unit of its asset cannot be signed.
        return amountsMatch
            && amounts.sourcePrecision != nil && amounts.destinationPrecision != nil
            && minMaxValue > 0 && minMaxValue == expectedLimit
    }

    /// The slippage limit of a quote as it is signed: the least received in
    /// whole units of the destination asset, or the most sold in whole units
    /// of the source asset. The review shows, checks balances against and
    /// submits this value.
    private func slippageLimit(for amounts: SwapQuoteAmounts) -> Decimal {
        amounts.slippageLimit(slippageTolerance,
                              direction: swapVariant,
                              fromAsset: assetManager.assetInfo(for: firstAssetId),
                              toAsset: assetManager.assetInfo(for: secondAssetId))
    }

    /// What a Confirm button was drawn with. A newer quote changes the model
    /// before the screen is redrawn; the button still on screen belongs to
    /// the quote it shows and does not submit another.
    private struct ShownQuote: Equatable {
        let firstAssetAmount: Decimal
        let secondAssetAmount: Decimal
        let limit: Decimal
        let dexId: UInt32
        let route: [String]
    }

    private var shownQuote: ShownQuote {
        ShownQuote(firstAssetAmount: firstAssetAmount, secondAssetAmount: secondAssetAmount, limit: minMaxValue,
                   dexId: dexId, route: quoteRoute)
    }
}
 
extension ConfirmSwapViewModel: EventVisitorProtocol {
    func processNewBlockAppeared(event: NewBlockEvent) {
        loadQuote()
    }
}

extension ConfirmSwapViewModel: ConfirmViewModelProtocol {
    func viewDidLoad() {
        reviewState = currentReviewState()
        setupContent()
        assetsProvider?.add(observer: self)
    }
}

extension ConfirmSwapViewModel: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        if Thread.isMainThread {
            reviewState = currentReviewState()
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.reviewState = self.currentReviewState()
            }
        }
    }
}


extension ConfirmSwapViewModel {
    func loadQuote() {
        debouncer.perform { [weak self] in
            guard let self = self else { return }
            self.interactor.quote(params: self.quoteParams)
        }
    }

    func setupContent() {
        guard let firstAsset = assetManager.assetInfo(for: firstAssetId) else { return }
        let secondAsset = assetManager.assetInfo(for: secondAssetId)
        // A token list refresh must not change the decimals of the quote under review.
        let paidPrecision = amounts.sourcePrecision.map(Int.init) ?? Int(firstAsset.precision)
        let receivedPrecision = amounts.destinationPrecision.map(Int.init) ?? Int(secondAsset?.precision ?? 18)
        let firstAssetImageModel = ConfirmAssetViewModel(imageViewModel: WalletSvgImageViewModel(reviewing: firstAsset, id: firstAssetId),
                                                         amountText: SwapAmountText.string(firstAssetAmount, precision: paidPrecision, roundingUp: true),
                                                         symbol: firstAsset.symbol)
        
        let secondAssetImageModel = ConfirmAssetViewModel(imageViewModel: WalletSvgImageViewModel(reviewing: secondAsset, id: secondAssetId),
                                                          amountText: SwapAmountText.string(secondAssetAmount, precision: receivedPrecision, roundingUp: false),
                                                          symbol: secondAsset?.symbol ?? "")
        
        let confirmAssetsItem = ConfirmAssetsItem(firstAssetImageModel: firstAssetImageModel,
                                                  secondAssetImageModel: secondAssetImageModel,
                                                  operationImageName: "Wallet/swapArrow")
        
        let symbol = swapVariant == .desiredInput ? "\(secondAsset?.symbol ?? "")" : "\(firstAsset.symbol)"
        let amount = slippageLimit(for: amounts)
        
        let minMaxAmountText = "\(amount.transactionAmountText) \(symbol)"

        let minReward = R.string.localizable.polkaswapOutputEstimated(minMaxAmountText,
                                                                      preferredLanguages: .currentLocale)
        let maxSold = R.string.localizable.polkaswapInputEstimated(minMaxAmountText,
                                                                   preferredLanguages: .currentLocale)
        let minimalRewardText = swapVariant == .desiredInput ? minReward : maxSold

        let minimalRewardAttributedText = SoramitsuTextItem(text: minimalRewardText,
                                                            fontData: FontType.paragraphS,
                                                            textColor: .fgPrimary,
                                                            alignment: .center)
        
        let minimalRewardTextItem = SoraTextItem(text: minimalRewardAttributedText)
        
        let detailItem = ConfirmDetailsItem(detailViewModels: details, quoteExpansion: quoteExpansion)
        
        let slipageItem = ConfirmOptionsItem(toleranceText: slippageTolerance.displayValue, market: market)
        
        let shown = shownQuote
        let buttonItem = SoramitsuButtonItem(title: confirmationTitle,
                                             buttonBackgroudColor: .additionalPolkaswap,
                                             isEnable: reviewState == .ready) { [weak self] in
            guard let self, self.shownQuote == shown else { return }
            self.submit()
        }
        let gap = { SoramitsuTableViewSpacerItem(space: 12, color: .custom(uiColor: .clear)) }
        var rows: [SoramitsuTableViewItemProtocol] = [confirmAssetsItem, gap()]
        if !details.contains(where: { $0.swapRole == .limit && $0.assetAmountText.attributedString.string == minMaxAmountText }) {
            rows += [minimalRewardTextItem, gap()]
        }
        if !details.isEmpty { rows += [detailItem, gap()] }
        rows += [slipageItem, gap()]
        if let message = reviewState.shortfall { rows.append(WalletInlineNoticeItem(message)) }
        rows.append(buttonItem)
        items = rows
    }

    func submit() {
        reviewState = currentReviewState()
        guard reviewState == .ready else { return }
        guard hasCurrentExactQuote() else {
            reviewState = .priceUnavailable
            return
        }

        let networkFeeDescription = FeeDescription(identifier: WalletAssetId.xor.rawValue,
                                                   assetId: WalletAssetId.xor.rawValue,
                                                   type: "fee",
                                                   parameters: [],
                                                   accountId: nil,
                                                   minValue: nil,
                                                   maxValue: nil,
                                                   context: nil)
        let networkFee = Fee(value: AmountDecimal(value: fee), feeDescription: networkFeeDescription)

        let amount = AmountDecimal(value: firstAssetAmount)
        let sourceAsset = firstAssetId
        let estimatedAmount = AmountDecimal(value: secondAssetAmount)
        let destinationAsset = secondAssetId
        
        var context = [TransactionContextKeys.transactionType: TransactionType.swap.rawValue,
                       TransactionContextKeys.estimatedAmount: estimatedAmount.stringValue,
                       TransactionContextKeys.marketType: market.rawValue,
                       TransactionContextKeys.slippage: slippageTolerance.contextValue,
                       TransactionContextKeys.desire: swapVariant.rawValue,
                       TransactionContextKeys.minMaxValue: AmountDecimal(value: minMaxValue).stringValue,
                       TransactionContextKeys.dex: "\(dexId)"]
        // The decimals the reviewed amounts were scaled by. The signer scales
        // by its own and refuses when they differ.
        if let sourcePrecision = amounts.sourcePrecision, let destinationPrecision = amounts.destinationPrecision {
            context[TransactionContextKeys.sourcePrecision] = String(sourcePrecision)
            context[TransactionContextKeys.destinationPrecision] = String(destinationPrecision)
        }
        let transferInfo = TransferInfo(source: "",
                                        destination: destinationAsset,
                                        amount: amount,
                                        asset: sourceAsset,
                                        details: "",
                                        fees: [networkFee],
                                        context: context)

        // A newer quote can arrive while the swap is being sent. The activity
        // record is made from the amounts that were submitted.
        let submitted = (first: firstAssetAmount, second: secondAssetAmount)
        let attempt = UUID()
        reviewState = .submitting(attempt)
        wireframe?.showActivityIndicator()
        walletService.transfer(info: transferInfo, runCompletionIn: .main) { [weak self] (optionalResult) in
            guard let self, reviewState == .submitting(attempt) else { return }
            wireframe?.hideActivityIndicator()
            guard let result = optionalResult else {
                // A cancelled approval returns to the latest quote and balances.
                reviewState = validateReview()
                setupContent()
                return
            }
            handleTransfer(result: result, firstAssetAmount: submitted.first, secondAssetAmount: submitted.second)
        }
    }
    
    private func handleTransfer(result: Result<Data, Swift.Error>, firstAssetAmount: Decimal, secondAssetAmount: Decimal) {
        let status: TransactionBase.Status
        let txHash: String
        switch result {
        case let .success(hex):
            status = .pending
            txHash = hex.toHex(includePrefix: true)
            reviewState = .submitted
        case .failure:
            status = .failed
            txHash = ""
            reviewState = .failed
        }
        let base = TransactionBase(txHash: txHash,
                                   blockHash: "", 
                                   fee: Amount(value: fee * pow(10, 18)),
                                   status: status,
                                   timestamp: "\(Date().timeIntervalSince1970)")
        
        let swapTransaction = Swap(base: base,
                                   fromTokenId: firstAssetId,
                                   toTokenId: secondAssetId,
                                   fromAmount:  Amount(value: firstAssetAmount),
                                   toAmount:  Amount(value: secondAssetAmount),
                                   market: market)
        
        eventCenter.notify(with: NewTransactionCreatedEvent(item: swapTransaction))
        performWalletUI { [weak self] in
            guard let self else { return }
            wireframe?.showActivityDetails(on: view?.controller, model: swapTransaction, assetManager: assetManager) { [weak self] in
                self?.view?.dismiss(competion: {})
            }
        }
    }
    
    func updateDetails(params: PolkaswapMainInteractorQuoteParams? = nil,
                       quote: SwapValues? = nil,
                       dexId: UInt32 = 0,
                       completion: (() -> Void)? = nil) {
        if let params, !matchesReviewedRequest(params) {
            completion?()
            return
        }
        guard let quote,
              let fromAsset = assetManager.assetInfo(for: firstAssetId),
              let toAsset = assetManager.assetInfo(for: secondAssetId),
              let amounts = SwapQuoteAmountsFactory().createAmounts(
                fromAsset: fromAsset, toAsset: toAsset, params: quoteParams, quote: quote),
              amounts.fromAmount > 0, amounts.toAmount > 0 else {
            isQuoteAvailable = false
            reviewState = currentReviewState()
            completion?()
            return
        }
        isQuoteAvailable = true
        self.amounts = amounts
        self.dexId = dexId
        self.quoteRoute = quote.route
        
        let route = quote.route.compactMap({ self.assetManager.assetInfo(for: $0)?.symbol }).joined(separator: " → ")
        
        minMaxValue = slippageLimit(for: amounts)
        details = detailsFactory.createSwapViewModels(fromAsset: fromAsset,
                                                      toAsset: toAsset,
                                                      slippage: slippageTolerance,
                                                      amount: amounts.fromAmount,
                                                      quote: amounts,
                                                      direction: swapVariant,
                                                      fiatData: fiatData,
                                                      swapFee: fee,
                                                      route: route,
                                                      viewModel: self)
        
        if swapVariant == .desiredInput {
            firstAssetAmount = amounts.fromAmount
            secondAssetAmount = amounts.toAmount
        } else {
            firstAssetAmount = amounts.toAmount
            secondAssetAmount = amounts.fromAmount
        }
        reviewState = currentReviewState()
        // A live quote must not replace the amounts under an active submission.
        if !reviewState.isLocked { setupContent() }
        completion?()
    }
}

extension ConfirmSwapViewModel: PolkaswapMainInteractorOutputProtocol {
    func didLoadQuote(_ quote: SwapValues?, dexId: UInt32, params: PolkaswapMainInteractorQuoteParams) {
        guard matchesReviewedRequest(params) else { return }
        updateDetails(params: params, quote: quote, dexId: dexId)
    }

    private func matchesReviewedRequest(_ params: PolkaswapMainInteractorQuoteParams) -> Bool {
        params.fromAssetId == quoteParams.fromAssetId &&
            params.toAssetId == quoteParams.toAssetId &&
            params.amount == quoteParams.amount &&
            params.swapVariant == quoteParams.swapVariant &&
            params.liquiditySources == quoteParams.liquiditySources &&
            params.filterMode == quoteParams.filterMode
    }

    func didUpdatePoolSubscription() {
        loadQuote()
    }
}

extension ConfirmSwapViewModel: DetailViewModelDelegate {
    func minMaxReceivedInfoButtonTapped() {
        wireframe?.present(
            message: swapVariant.message,
            title: swapVariant.title,
            closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
            from: view
        )
    }
    
    func networkFeeInfoButtonTapped() {
        wireframe?.present(
            message: R.string.localizable.polkaswapNetworkFeeInfo(preferredLanguages: .currentLocale),
            title: R.string.localizable.networkFee(preferredLanguages: .currentLocale),
            closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
            from: view
        )
    }
    
    func swapFeeInfoButtonTapped() {
        wireframe?.present(
            message: R.string.localizable.polkaswapLiquidityTotalFeeDesc(preferredLanguages: .currentLocale),
            title: R.string.localizable.polkaswapLiquidityTotalFee(preferredLanguages: .currentLocale),
            closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
            from: view
        )
    }
}
