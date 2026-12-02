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

final class SwapViewModel {
    var detailsItem: PoolDetailsItem?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    
    weak var fiatService: FiatServiceProtocol?
    weak var view: LiquidityViewProtocol?
    weak var polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol?
    var wireframe: LiquidityWireframeProtocol?
    let assetManager: AssetManagerProtocol?
    let detailsFactory: DetailViewModelFactoryProtocol
    let eventCenter: EventCenterProtocol
    let interactor: PolkaswapMainInteractorInputProtocol
    let networkFacade: WalletNetworkOperationFactoryProtocol?
    
    let debouncer = Debouncer(interval: 0.8)
    
    var title: String? {
        return nil
    }
    
    var imageName: String? {
        return "Wallet/polkaswapLogo"
    }
    
    var isSwap: Bool {
        return true
    }
    
    var firstFieldEmptyStateFullFiatText: String? { R.string.localizable.swapWantFrom(preferredLanguages: .currentLocale) }
    var secondFieldEmptyStateFullFiatText: String? { R.string.localizable.swapWantTo(preferredLanguages: .currentLocale) }
    
    /// The Polkaswap flower on a raised pad; it turns as the pair turns over. Swap controls show the flower only.
    var actionButtonImage: UIImage? {
        PortfolioGlyphs.flowerImage(size: 22).withRenderingMode(.alwaysOriginal)
    }
    
    var middleButtonActionHandler: (() -> Void)?
    
    var details: [DetailViewModel] = [] {
        didSet {
            DispatchQueue.main.async {
                self.view?.update(details: self.details)
            }
        }
    }
    
    /// Whether each token's balance is a figure that was read. While it is not (the first read has not ended,
    /// or the last one could not give it) the balance is unknown: it is not written as 0, and nothing is called
    /// insufficient on it.
    private(set) var firstAssetBalanceKnown = true
    private(set) var secondAssetBalanceKnown = true

    var firstAssetBalance: BalanceData = BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0)) {
        didSet {
            let fiatText = firstAssetBalanceKnown ? setupFullBalanceText(from: firstAssetBalance) : unknownBalanceText(of: firstAssetId)
            view?.updateFirstAsset(balance: fiatText)
            checkBalances()
            
            let inputedFiatText = setupInputedFiatText(from: inputedFirstAmount, assetId: firstAssetId)
            let text = shouldShowBalanceError ? R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale) : inputedFiatText
            let amountColor: SoramitsuColor = shouldShowBalanceError ? .statusError : .fgPrimary
            let fiatColor: SoramitsuColor = shouldShowBalanceError ? .statusError : .fgSecondary
            var state: InputFieldState = focusedField == .one ? .focused : .default
            state = shouldShowBalanceError ? .fail : state
            
            view?.updateFirstAsset(state: state, amountColor: amountColor, fiatColor: fiatColor)
            view?.updateFirstAsset(fiatText: text)
        }
    }
    
    var secondAssetBalance: BalanceData = BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0)) {
        didSet {
            let fiatText = secondAssetBalanceKnown ? setupFullBalanceText(from: secondAssetBalance) : unknownBalanceText(of: secondAssetId)
            view?.updateSecondAsset(balance: fiatText)
        }
    }
    
    var firstAssetId: String = "" {
        didSet {
            guard let asset = assetManager?.assetInfo(for: firstAssetId) else { return }
            let image = RemoteSerializer.shared.image(with: asset.icon ?? "")
            view?.updateFirstAsset(symbol: asset.symbol, image: image)
            updateAssetsBalance()
            view?.updateMiddleButton(isEnabled: !secondAssetId.isEmpty && !firstAssetId.isEmpty)
            isPairUnroutable = false
            routeLookupBlocks = nil
            
            if !firstAssetId.isEmpty, !secondAssetId.isEmpty, firstAssetId != secondAssetId {
                marketSourcer = SwapMarketSourcer(fromAssetId: firstAssetId, toAssetId: secondAssetId)
                marketSourcerPair = firstAssetId + ">" + secondAssetId
                routeLookupBlocks = 0
                interactor.checkIsPathAvailable(fromAssetId: firstAssetId, toAssetId: secondAssetId)
                loadQuote()
            }
            publishReviewHint()
        }
    }
    
    var secondAssetId: String = "" {
        didSet {
            guard let asset = assetManager?.assetInfo(for: secondAssetId) else { return }
            let image = RemoteSerializer.shared.image(with: asset.icon ?? "")
            view?.updateSecondAsset(symbol: asset.symbol, image: image)
            updateAssetsBalance()
            view?.updateMiddleButton(isEnabled: !secondAssetId.isEmpty && !firstAssetId.isEmpty)
            isPairUnroutable = false
            routeLookupBlocks = nil
            
            if !firstAssetId.isEmpty, !secondAssetId.isEmpty, firstAssetId != secondAssetId {
                marketSourcer = SwapMarketSourcer(fromAssetId: firstAssetId, toAssetId: secondAssetId)
                marketSourcerPair = firstAssetId + ">" + secondAssetId
                routeLookupBlocks = 0
                interactor.checkIsPathAvailable(fromAssetId: firstAssetId, toAssetId: secondAssetId)
                loadQuote()
            }
            publishReviewHint()
        }
    }
    
    var inputedFirstAmount: Decimal = 0 {
        didSet(oldValue) {
            if oldValue != inputedFirstAmount, swapVariant == .desiredInput {
                loadQuote()
            }

            let inputedFiatText = setupInputedFiatText(from: inputedFirstAmount, assetId: firstAssetId)
            let text = shouldShowBalanceError ? R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale) : inputedFiatText
            let amountColor: SoramitsuColor = shouldShowBalanceError ? .statusError : .fgPrimary
            let fiatColor: SoramitsuColor = shouldShowBalanceError ? .statusError : .fgSecondary
            var state: InputFieldState = focusedField == .one ? .focused : .default
            state = shouldShowBalanceError ? .fail : state
            
            view?.updateFirstAsset(state: state, amountColor: amountColor, fiatColor: fiatColor)
            view?.updateFirstAsset(fiatText: text)
        }
    }
    
    var inputedSecondAmount: Decimal = 0 {
        didSet(oldValue) {
            if oldValue != inputedSecondAmount, swapVariant == .desiredOutput {
                loadQuote()
            }

            let inputedFiatText = setupInputedFiatText(from: inputedSecondAmount, assetId: secondAssetId)
            let state: InputFieldState = self.focusedField == .two ? .focused : .default
            view?.updateSecondAsset(state: state, amountColor: .fgPrimary, fiatColor: .fgSecondary)
            view?.updateSecondAsset(fiatText: inputedFiatText)
        }
    }
    
    var slippageTolerance: PolkaswapSlippage = .defaultValue {
        didSet {
            view?.update(slippageTolerance: slippageTolerance.displayValue)
            loadQuote()
        }
    }
    
    var selectedMarket: LiquiditySourceType = .smart {
        didSet {
            loadQuote()
            view?.update(selectedMarket: selectedMarket.titleForLocale(.current))
        }
    }
    
    var amounts: SwapQuoteAmounts? {
        didSet {
            // A quote renewed on a new block leaves the amount it filled in on screen until the new one is in,
            // instead of blanking it for the moment the node takes.
            if amounts == nil, isRenewingQuote { return }
            switch swapVariant {
            case .desiredInput:
                inputedSecondAmount = amounts?.toAmount ?? 0
                let formatter = NumberFormatter.inputedAmoutFormatter(with: assetManager?.assetInfo(for: secondAssetId)?.precision ?? 0)
                let text = formatter.stringFromDecimal(inputedSecondAmount) ?? ""
                view?.set(secondAmountText: text)
                quotedSecondText = amounts == nil ? nil : text
            case .desiredOutput:
                inputedFirstAmount = amounts?.toAmount ?? 0
                let formatter = NumberFormatter.inputedAmoutFormatter(with: assetManager?.assetInfo(for: firstAssetId)?.precision ?? 0)
                let text = formatter.stringFromDecimal(inputedFirstAmount) ?? ""
                view?.set(firstAmountText: text)
                quotedFirstText = amounts == nil ? nil : text
            }
            
            updateWarningModel()
        }
    }
    
    var focusedField: FocusedField = .one {
        didSet {
            view?.setAccessoryView(isHidden: focusedField == .two)
            // Turning the pair over sets the direction itself.
            guard !isTurningPair else { return }
            let variant: SwapVariant = focusedField == .one ? .desiredInput : .desiredOutput
            guard variant != swapVariant else { return }
            let tapped = focusedField == .one ? inputedFirstAmount : inputedSecondAmount
            let other = focusedField == .one ? inputedSecondAmount : inputedFirstAmount
            // A tap on the empty field beside an amount whose quote is still on its way changes nothing yet:
            // that amount stays the one the swap is quoted on until an amount is entered in the field tapped.
            guard tapped > 0 else {
                // Nothing on either side: the direction alone follows the field.
                if !(other > 0) { swapVariant = variant }
                return
            }
            // The amount in the field tapped is now the one that is fixed. It is asked for at once, as the
            // field shows it, and the other amount stays on screen until the answer: also while the quote
            // that was on screen is being renewed.
            fix(focusedField, keepingOtherAmount: true)
        }
    }
    var swapVariant: SwapVariant = .desiredInput
    var marketSourcer: SwapMarketSourcerProtocol?

    private var quoteRevision = UUID()
    private var quote: SwapValues?
    private var quoteParams: PolkaswapMainInteractorQuoteParams?

    /// Whether Review can be pressed, as the screen was last told; the line under it says why not.
    private(set) var isReviewEnabled = false
    /// The chain said this pair has no route.
    private var isPairUnroutable = false
    /// The request the node last answered with no quote, and on which market: until the request changes, a
    /// new block asks again without the reason under Review going away in between.
    private var failedQuote: (params: PolkaswapMainInteractorQuoteParams, market: LiquiditySourceType)?
    /// What was last asked for, to tell a new request from the same one asked again on a new block.
    private var requestKey: String?
    /// A quote that was on screen is being asked for again on a new block: its amounts and details stay on
    /// screen until the answer replaces them, since nothing the owner did changed.
    private var isRenewingQuote = false
    /// New blocks that came while a renewal was still unanswered.
    private var unansweredRenewals = 0
    /// The pair is being turned over: its halfway states are not said.
    private var isTurningPair = false
    /// The text a quote wrote into each amount field, while it is still there. A quoted amount can have more digits
    /// than the field prints, so a tap on that field asks for what it shows; an amount typed or chosen with Max is
    /// asked for exactly as it was entered.
    private var quotedFirstText: String?
    private var quotedSecondText: String?
    /// Blocks since the pair's route (path, then markets) was last asked for while no answer has come; nil while
    /// nothing is on its way. One look-up at a time: a node that drops a failed look-up is asked again after three.
    private var routeLookupBlocks: Int?
    /// The pair ("from>to") `marketSourcer` was made for.
    private var marketSourcerPair: String?
    
    private let feeProvider: FeeProviderProtocol
    private var fiatData: [PIExactFiatData] = [] {
        didSet {
            updateAssetsBalance()
        }
    }
    private var fee: Decimal = 0 {
        didSet {

        }
    }
    private var dexId: UInt32 = 0
    private var slippageLimit: Decimal = 0
    private var selectedTokenId: String
    private var selectedSecondTokenId: String
    private weak var assetsProvider: AssetProviderProtocol?
    private var lpServiceFee: LPFeeServiceProtocol
    private let marketCapService: MarketCapServiceProtocol
    
    private var warningViewModelFactory: WarningViewModelFactory
    private var warningViewModel: WarningViewModel? {
        didSet {
            guard let warningViewModel else { return }
            view?.updateWarinignView(model: warningViewModel)
        }
    }

    private var shouldShowBalanceError: Bool {
        // An empty amount is not a failed swap. Readiness still requires a
        // positive amount, a current quote, fee and sufficient balances.
        // An unknown balance is not a balance that is too small.
        guard inputedFirstAmount > 0, firstAssetBalanceKnown, let shortfall = funds.shortfall else { return false }
        return shortfall != .feeAssetUnknown
    }

    private func hasSufficientSwapBalances() -> Bool {
        funds.shortfall == nil
    }

    /// What the swap is paid from, as this screen knows it now.
    var funds: SwapFunds {
        var tokens: SwapFunds.Tokens?
        var feeAssetBalance: Decimal?
        if let assetManager,
           let fromAsset = assetManager.assetInfo(for: firstAssetId),
           let toAsset = assetManager.assetInfo(for: secondAssetId),
           let feeAsset = assetManager.getAssetList()?.first(where: { $0.isFeeAsset }) {
            tokens = SwapFunds.Tokens(sourceId: fromAsset.assetId, targetId: toAsset.assetId,
                                      feeAssetId: feeAsset.assetId, sourceIsFeeAsset: fromAsset.isFeeAsset,
                                      targetIsFeeAsset: toAsset.isFeeAsset)
            // Unknown (not read yet, or the read failed) stays nil: it is never taken for 0. Read and not held is 0.
            feeAssetBalance = isBalanceUnknown(feeAsset.assetId) ? nil : assetsProvider?.getBalances(with: [feeAsset.assetId]).first
                .flatMap { $0.identifier == feeAsset.assetId && !$0.isUnavailable ? $0.balance.decimalValue : nil } ?? 0
        }
        return SwapFunds(direction: swapVariant, sold: inputedFirstAmount, received: inputedSecondAmount,
                         limit: slippageLimit, fee: fee, sourceBalance: firstAssetBalance.balance.decimalValue,
                         sourceBalanceKnown: firstAssetBalanceKnown, targetBalance: secondAssetBalance.balance.decimalValue,
                         targetBalanceKnown: secondAssetBalanceKnown, tokens: tokens, feeAssetBalance: feeAssetBalance)
    }

    /// Why Review cannot be pressed yet, or nil when nothing stands in the way.
    var reviewBlocker: SwapReviewBlocker? {
        let enteredId = swapVariant == .desiredInput ? firstAssetId : secondAssetId
        let entered = swapVariant == .desiredInput ? inputedFirstAmount : inputedSecondAmount
        let enteredAsset = assetManager?.assetInfo(for: enteredId)
        let isRepresentable = enteredAsset.flatMap { Int16(exactly: $0.precision) }
            .flatMap { entered.toSubstrateAmount(precision: $0) }.map { $0 > 0 } ?? false
        let isMarketless = marketSourcer.map { $0.isLoaded() && $0.isEmpty() } ?? false
        let isQuoteFailed = failedQuote.map { matchesCurrentRequest($0.params) && $0.market == selectedMarket } ?? false
        let hasQuote = quote != nil && amounts != nil && (quoteParams.map(matchesCurrentRequest) ?? false)
        let feeAsset = assetManager?.getAssetList()?.first(where: { $0.isFeeAsset })
        let facts = SwapReviewBlocker.Facts(
            sourceId: firstAssetId, targetId: secondAssetId,
            sourceSymbol: assetManager?.assetInfo(for: firstAssetId)?.symbol ?? "",
            feeSymbol: feeAsset?.symbol ?? "", isUnroutable: isPairUnroutable || isMarketless,
            enteredAmount: entered, isEnteredAmountRepresentable: isRepresentable, quoteFailed: isQuoteFailed,
            hasQuote: hasQuote, funds: funds)
        return SwapReviewBlocker.blocker(for: facts)
    }

    /// Review is enabled or not, and the line under it says why not.
    private func setReviewEnabled(_ isEnabled: Bool) {
        isReviewEnabled = isEnabled
        view?.setupButton(isEnabled: isEnabled)
        publishReviewHint()
    }

    private func publishReviewHint() {
        guard !isTurningPair else { return }
        guard !isReviewEnabled else {
            view?.updateReviewHint(nil, isWaiting: false, isProblem: false, isRenewal: false)
            return
        }
        // Review may stay off for a moment after everything is in: the fee and the details are still on
        // their way.
        let blocker = reviewBlocker ?? .fetchingQuote
        view?.updateReviewHint(blocker.text, isWaiting: blocker.isWaiting, isProblem: blocker.isProblem,
                               isRenewal: isRenewingQuote)
    }
    
    init(
        selectedTokenId: String = WalletAssetId.xor.rawValue,
        selectedSecondTokenId: String = "",
        wireframe: LiquidityWireframeProtocol?,
        fiatService: FiatServiceProtocol?,
        assetManager: AssetManagerProtocol?,
        detailsFactory: DetailViewModelFactoryProtocol,
        eventCenter: EventCenterProtocol,
        interactor: PolkaswapMainInteractorInputProtocol,
        networkFacade: WalletNetworkOperationFactoryProtocol?,
        assetsProvider: AssetProviderProtocol?,
        lpServiceFee: LPFeeServiceProtocol,
        polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol?,
        warningViewModelFactory: WarningViewModelFactory = WarningViewModelFactory(),
        marketCapService: MarketCapServiceProtocol,
        feeProvider: FeeProviderProtocol = FeeProvider()
    ) {
        self.assetsProvider = assetsProvider
        self.fiatService = fiatService
        self.wireframe = wireframe
        self.assetManager = assetManager
        self.detailsFactory = detailsFactory
        self.feeProvider = feeProvider
        self.interactor = interactor
        self.networkFacade = networkFacade
        self.selectedTokenId = selectedTokenId
        self.selectedSecondTokenId = selectedSecondTokenId
        self.eventCenter = eventCenter
        self.lpServiceFee = lpServiceFee
        self.polkaswapNetworkFacade = polkaswapNetworkFacade
        self.warningViewModelFactory = warningViewModelFactory
        self.marketCapService = marketCapService
        // New blocks arrive on the main queue, where every other change to this screen's state is made.
        self.eventCenter.add(observer: self, dispatchIn: .main)
    }
}

extension SwapViewModel: EventVisitorProtocol {
    func processNewBlockAppeared(event: NewBlockEvent) {
        renewQuote()
    }
}

extension SwapViewModel: LiquidityViewModelProtocol {
    /// A share of a balance, cut down to whole units of its asset: half of
    /// 20.03 of an asset with two decimals is 10.01, the amount that can be
    /// quoted and signed, not 10.015.
    private static func wholeUnits(_ amount: Decimal, of asset: AssetInfo?) -> Decimal {
        guard let asset else { return amount }
        var input = amount
        var output = Decimal()
        NSDecimalRound(&output, &input, Int(asset.precision), .down)
        return output
    }

    /// An amount as a field shows it (grouped, in the phone's locale), read back exactly.
    private static func shownAmount(_ text: String) -> Decimal? {
        let ungrouped = text.replacingOccurrences(of: Locale.current.groupingSeparator ?? ",", with: "")
        return Decimal.parseLocalizedAmount(ungrouped, locale: Locale.current)
    }

    /// The amount in `field` becomes the one the swap is quoted on (sold exactly, or received exactly) and is
    /// asked for at once. `keepingOtherAmount`: the other amount on screen still belongs to this swap (its
    /// field was only tapped), so it stays there until the answer replaces it, and what is asked for is the
    /// amount as its field shows it: a quoted amount can have more digits than the field prints. Without it
    /// (an amount was entered in `field`) the other amount is worked out afresh.
    private func fix(_ field: FocusedField, keepingOtherAmount: Bool) {
        let variant: SwapVariant = field == .one ? .desiredInput : .desiredOutput
        guard variant != swapVariant else { return }
        let other = field == .one ? inputedSecondAmount : inputedFirstAmount
        if keepingOtherAmount, let text = field == .one ? quotedFirstText : quotedSecondText {
            let amount = field == .one ? inputedFirstAmount : inputedSecondAmount
            // Set before the direction turns, so that it is asked for once, below.
            if let shown = Self.shownAmount(text), shown > 0, shown != amount {
                if field == .one { inputedFirstAmount = shown } else { inputedSecondAmount = shown }
            }
        }
        // The amount in this field is now the one entered.
        if field == .one { quotedFirstText = nil } else { quotedSecondText = nil }
        swapVariant = variant
        loadQuote(keepingAmounts: keepingOtherAmount && other > 0)
    }

    /// Max beside a balance of nothing has nothing to enter, and a tap on it changes nothing.
    func canUseWholeBalance(of field: FocusedField) -> Bool {
        (field == .one ? firstAssetBalance : secondAssetBalance).balance.decimalValue > 0
    }

    func didSelect(variant: Decimal) {
        if focusedField == .one {
            guard firstAssetBalance.balance.decimalValue > 0 else { return }
            let isFeeAsset = assetManager?.assetInfo(for: firstAssetId)?.isFeeAsset ?? false
            let value = firstAssetBalance.balance.decimalValue * variant
            let afterFee = isFeeAsset ? value - fee : value
            inputedFirstAmount = Self.wholeUnits(max(0, afterFee), of: assetManager?.assetInfo(for: firstAssetId))
            let formatter = NumberFormatter.inputedAmoutFormatter(with: assetManager?.assetInfo(for: firstAssetId)?.precision ?? 0)
            view?.set(firstAmountText: formatter.stringFromDecimal(inputedFirstAmount) ?? "")
        }
        
        if focusedField == .two {
            guard secondAssetBalance.balance.decimalValue > 0 else { return }
            let isFeeAsset = assetManager?.assetInfo(for: secondAssetId)?.isFeeAsset ?? false
            let value = secondAssetBalance.balance.decimalValue * variant
            let afterFee = isFeeAsset ? value - fee : value
            inputedSecondAmount = Self.wholeUnits(max(0, afterFee), of: assetManager?.assetInfo(for: secondAssetId))
            let formatter = NumberFormatter.inputedAmoutFormatter(with: assetManager?.assetInfo(for: secondAssetId)?.precision ?? 0)
            view?.set(secondAmountText: formatter.stringFromDecimal(inputedSecondAmount) ?? "")
        }
        // A share of the balance is an amount entered in that field: the swap is quoted on it.
        if focusedField == .one { quotedFirstText = nil } else { quotedSecondText = nil }
        fix(focusedField, keepingOtherAmount: false)
    }
    
    func viewDidLoad() {
        firstAssetId = selectedTokenId
        secondAssetId = selectedSecondTokenId
        selectedMarket = .smart
        slippageTolerance = .defaultValue

        middleButtonActionHandler = { [weak self] in
            guard let self = self else { return }

            // The amount the swap is quoted on moves with its token to the other side.
            let typedInFirst = self.swapVariant == .desiredInput
            self.isTurningPair = true
            self.quotedFirstText = nil
            self.quotedSecondText = nil
            let tmpAssetId = self.firstAssetId
            self.firstAssetId = self.secondAssetId
            self.secondAssetId = tmpAssetId
            
            // The pair has turned over: each amount now sits in the other
            // field and is written with the decimals of the asset it is in.
            let firstFormatter = NumberFormatter.inputedAmoutFormatter(with: self.assetManager?.assetInfo(for: self.firstAssetId)?.precision ?? 0)
            let secondFormatter = NumberFormatter.inputedAmoutFormatter(with: self.assetManager?.assetInfo(for: self.secondAssetId)?.precision ?? 0)
            let movedToSecond = secondFormatter.stringFromDecimal(self.inputedFirstAmount) ?? ""
            let movedToFirst = firstFormatter.stringFromDecimal(self.inputedSecondAmount) ?? ""
            self.view?.set(secondAmountText: movedToSecond)
            self.view?.set(firstAmountText: movedToFirst)
            
            // What is quoted is the amount as the field now shows it, written with its new token's decimals.
            if typedInFirst {
                self.inputedSecondAmount = Self.shownAmount(movedToSecond) ?? self.inputedFirstAmount
            } else {
                self.inputedFirstAmount = Self.shownAmount(movedToFirst) ?? self.inputedSecondAmount
            }
            // The amount typed moved with its token to the other side, and is the one the swap is quoted on from
            // now: asked for at once, not at the next block.
            self.swapVariant = typedInFirst ? .desiredOutput : .desiredInput
            self.focusedField = typedInFirst ? .two : .one
            self.isTurningPair = false
            self.loadQuote()
            self.view?.focus(field: self.focusedField)
            let fixed = typedInFirst ? self.inputedSecondAmount : self.inputedFirstAmount
            // A pair already answered as having no route has nothing to wait for.
            self.view?.update(isNeedLoadingState: fixed > 0 && !self.isPairUnroutable)
        }

        view?.updateMiddleButton(isEnabled: !firstAssetId.isEmpty && !secondAssetId.isEmpty)
        setReviewEnabled(false)
        updateAssetsBalance()
        assetsProvider?.add(observer: self)
        updateDetails()
    }
    
    
    func choiсeBaseAssetButtonTapped() {
        guard let assetManager = assetManager,
              let fiatService = fiatService,
              let assets = assetManager.getAssetList()?.filter({ $0.identifier != secondAssetId }) else { return }
        
        let factory = AssetViewModelFactory(walletAssets: assets,
                                            assetManager: assetManager,
                                            fiatService: fiatService)
        
        wireframe?.showChoiсeBaseAsset(on: view?.controller,
                                       assetManager: assetManager,
                                       fiatService: fiatService,
                                       assetViewModelFactory: factory,
                                       assetsProvider: assetsProvider,
                                       assetIds: assets.map { $0.identifier },
                                       marketCapService: marketCapService) { [weak self] assetId in
            self?.firstAssetId = assetId
        }
    }
    
    func choiсeTargetAssetButtonTapped() {
        guard let assetManager = assetManager,
              let fiatService = fiatService,
              let assets = assetManager.getAssetList()?.filter({ $0.identifier != firstAssetId }) else { return }

        let factory = AssetViewModelFactory(walletAssets: assetManager.getAssetList() ?? [],
                                            assetManager: assetManager,
                                            fiatService: fiatService)
        
        wireframe?.showChoiсeBaseAsset(on: view?.controller,
                                       assetManager: assetManager,
                                       fiatService: fiatService,
                                       assetViewModelFactory: factory,
                                       assetsProvider: assetsProvider,
                                       assetIds: assets.map { $0.identifier },
                                       marketCapService: marketCapService) { [weak self] assetId in
            self?.secondAssetId = assetId
        }
    }
    
    func changeSlippageTolerance() {
        wireframe?.showSlippageTolerance(on: view?.controller.navigationController,
                                         currentLocale: slippageTolerance,
                                         completion: { [weak self] slippageTolerance in
            self?.slippageTolerance = slippageTolerance
        })
    }
    
    func changeMarket() {
        wireframe?.showChoiсeMarket(on: view?.controller.navigationController,
                                    selectedMarket: selectedMarket,
                                    markets: (marketSourcer?.getMarketSources().filter { $0 == .smart || $0 == .tbc }) ?? [ .smart ],
                                    completion: { [weak self] market in
            self?.selectedMarket = market
        })
    }
    
    func reviewButtonTapped() {
        updateAssetsBalance()
        // A limit of less than one unit of its asset cannot be signed.
        guard updateButtonState(), checkBalances(), slippageLimit > 0,
              let assetManager, let amounts, let quoteParams,
              matchesCurrentRequest(quoteParams) else { return }
        wireframe?.showSwapConfirmation(on: view?.controller.navigationController,
                                        baseAssetId: firstAssetId,
                                        targetAssetId: secondAssetId,
                                        assetManager: assetManager,
                                        eventCenter: eventCenter,
                                        // The review states the amounts of the quote itself: what it
                                        // was asked for and what it answered, in whole units of each
                                        // asset. An amount entered with more decimals than its asset
                                        // has is reviewed as the amount that is quoted and signed.
                                        firstAssetAmount: swapVariant == .desiredInput ? amounts.fromAmount : amounts.toAmount,
                                        secondAssetAmount: swapVariant == .desiredInput ? amounts.toAmount : amounts.fromAmount,
                                        slippageTolerance: slippageTolerance,
                                        market: selectedMarket,
                                        details: details,
                                        amounts: amounts,
                                        fee: fee,
                                        swapVariant: swapVariant,
                                        networkFacade: networkFacade,
                                        minMaxValue: slippageLimit,
                                        dexId: dexId,
                                        quoteParams: quoteParams,
                                        assetsProvider: assetsProvider,
                                        fiatData: fiatData,
                                        polkaswapNetworkFacade: polkaswapNetworkFacade)
    }
    
    /// After each keystroke, which turns Review off on the screen at once: a keystroke that left the request
    /// as it was (a trailing zero) leaves the quote on screen good, and Review comes back as it was.
    func recalculate(field: FocusedField) {
        if field == .one { quotedFirstText = nil } else { quotedSecondText = nil }
        // The field typed in holds the amount the swap is quoted on, also when the tap on it alone did not
        // make it so (it was empty then, beside an amount waiting for its quote).
        fix(field, keepingOtherAmount: false)
        setReviewEnabled(isReviewEnabled && (quoteParams.map(matchesCurrentRequest) ?? false))
    }
}

extension SwapViewModel: PolkaswapMainInteractorOutputProtocol {
    func didCheckPath(fromAssetId: String, toAssetId: String, isAvailable: Bool) {
        guard fromAssetId == firstAssetId, toAssetId == secondAssetId,
              !firstAssetId.isEmpty, !secondAssetId.isEmpty else { return }

        let wasUnroutable = isPairUnroutable
        isPairUnroutable = !isAvailable
        if !isAvailable {
            routeLookupBlocks = nil
            view?.setupMarketButton(isLoadingState: false)
            // Whatever was on its way for this pair no longer counts, and nothing is being waited for.
            isRenewingQuote = false
            invalidateQuote()
            view?.update(isNeedLoadingState: false)
        } else if marketSourcer?.isLoaded() ?? false {
            // A late answer to a look-up asked again: the pair's markets are known already.
            routeLookupBlocks = nil
            if wasUnroutable { loadQuote() }
        } else {
            // The markets are on their way now.
            routeLookupBlocks = 0
            view?.setupMarketButton(isLoadingState: true)
            interactor.loadMarketSources(fromAssetId: fromAssetId, toAssetId: toAssetId)
        }
    }
    
    func didLoadMarketSources(_ serverMarketSources: [String], fromAssetId: String, toAssetId: String) {
        guard fromAssetId == firstAssetId, toAssetId == secondAssetId,
              !firstAssetId.isEmpty, !secondAssetId.isEmpty, let marketSourcer = marketSourcer else { return }

        marketSourcer.didLoad(serverMarketSources)
        routeLookupBlocks = nil
        view?.setupMarketButton(isLoadingState: false)
        updateSelectedMarketSourceIfNecessary()
        loadQuote()
    }
    
    func didLoadQuote(_ quote: SwapValues?, dexId: UInt32, params: PolkaswapMainInteractorQuoteParams) {
        guard matchesCurrentRequest(params) else { return }
        guard updateButtonState()  else {
            isRenewingQuote = false
            view?.update(isNeedLoadingState: false)
            return
        }

        guard let quote = quote else {
            isRenewingQuote = false
            invalidateQuote()
            // The reason is said under Review: the pair has no pool for this amount.
            failedQuote = (params, selectedMarket)
            setReviewEnabled(false)
            view?.update(isNeedLoadingState: false)
            return
        }
        failedQuote = nil

        guard updateButtonState() else {
            view?.update(isNeedLoadingState: false)
            return
        }

        guard params.fromAssetId == firstAssetId, params.toAssetId == secondAssetId else {
            view?.update(isNeedLoadingState: false)
            return
        }
        
        updateDetails(params: params, quote: quote, dexId: dexId) { [weak self] in
            guard let self else { return }
            self.isRenewingQuote = false
            guard self.slippageLimit > 0, self.checkBalances() else {
                self.view?.update(isNeedLoadingState: false)
                // A limit that rounds to nothing cannot be signed: Review is off, whatever it was.
                self.setReviewEnabled(false)
                return
            }

            self.setReviewEnabled(true)
        }
    }
    
    func didUpdatePoolSubscription() {
        renewQuote()
    }
}

extension SwapViewModel: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        // The provider calls from its own queue; this screen's state is only changed on the main queue.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.balancesChanged() }
            return
        }
        balancesChanged()
    }

    /// A balance changed on the chain. Both balances are read again, and the quote on screen is checked
    /// against them at once: Review goes off when the swap can no longer be paid for and comes back when it
    /// can, with the line under it, instead of waiting for the next block's quote.
    private func balancesChanged() {
        updateAssetsBalance()
        updateWarningModel()
        guard quote != nil, amounts != nil, quoteParams.map(matchesCurrentRequest) ?? false else {
            publishReviewHint()
            return
        }
        if updateButtonState(), slippageLimit > 0, checkBalances() {
            setReviewEnabled(true)
        }
    }
}

extension SwapViewModel {
    
    /// The balance of `assetId` is not a figure now: no read from the node has ended yet, or the last one could
    /// not give it. (An asset the read gave no entry for, with nothing wrong, is simply not held.)
    private func isBalanceUnknown(_ assetId: String) -> Bool {
        guard !assetId.isEmpty, let assetsProvider else { return false }
        return assetsProvider.isAwaitingFirstRead || assetsProvider.unavailableBalanceAssetIds(among: [assetId]).contains(assetId)
    }

    /// What stands in the balance's place while it is unknown: "Balance unavailable" after a failed read, and
    /// nothing yet while the first read is on its way. Never "0".
    private func unknownBalanceText(of assetId: String) -> String {
        assetsProvider?.isAwaitingFirstRead == true ? "…" : WalletUX.text("Balance unavailable")
    }

    func updateAssetsBalance() {
        firstAssetBalanceKnown = !isBalanceUnknown(firstAssetId)
        secondAssetBalanceKnown = !isBalanceUnknown(secondAssetId)
        firstAssetBalance = assetsProvider?.getBalances(with: [firstAssetId])
            .first(where: { $0.identifier == firstAssetId && !$0.isUnavailable })
            ?? BalanceData(identifier: firstAssetId, balance: AmountDecimal(value: 0))
        secondAssetBalance = assetsProvider?.getBalances(with: [secondAssetId])
            .first(where: { $0.identifier == secondAssetId && !$0.isUnavailable })
            ?? BalanceData(identifier: secondAssetId, balance: AmountDecimal(value: 0))
    }

    func setupFullBalanceText(from balanceData: BalanceData) -> String {
        WalletUX.heldBalanceText(balanceData.balance.decimalValue,
                                 price: fiatData.first(where: { $0.id == balanceData.identifier })?.priceUsd?.decimalValue)
    }
    
    func setupInputedFiatText(from inputedAmount: Decimal, assetId: String) -> String {
        guard let asset = assetManager?.assetInfo(for: assetId) else { return "" }
        
        var fiatText = ""
        
        if let usdPrice = fiatData.first(where: { $0.id == asset.assetId })?.priceUsd?.decimalValue {
            let fiatDecimal = inputedAmount * usdPrice
            fiatText = "$" + (NumberFormatter.fiat.stringFromDecimal(fiatDecimal) ?? "")
        }
        
        return fiatText
    }
    
    func updateDetails(params: PolkaswapMainInteractorQuoteParams? = nil,
                       quote: SwapValues? = nil,
                       dexId: UInt32 = 0,
                       completion: (() -> Void)? = nil) {
        
        // Review depends on the quote and the fee. Prices only decorate the
        // amounts: they are read on the side and filled in when they arrive,
        // so a slow or failed price read never holds Review back.
        loadFiatData()
        let revision = UUID()
        quoteRevision = revision
        let expectedVariant = swapVariant
        let expectedSlippage = slippageTolerance
        let expectedMarket = selectedMarket

        // On the main actor, like the price task beside it: the two change
        // the same texts and details and must not do so at the same time.
        Task { @MainActor [weak self] in
            guard let self else { return }
            let fee = await self.feeProvider.getFee(for: .swap)
            guard self.quoteRevision == revision,
                  self.swapVariant == expectedVariant,
                  self.slippageTolerance == expectedSlippage,
                  self.selectedMarket == expectedMarket,
                  params.map(self.matchesCurrentRequest) ?? true else { return }
            // The balances are read again on every update, as they were
            // when the prices were set at this point.
            self.updateAssetsBalance()
            self.fee = fee
            
            self.quote = quote
            self.quoteParams = params
            self.dexId = dexId
            
            guard let params = params,
                  let quote = quote,
                  let fromAsset = self.assetManager?.assetInfo(for: self.firstAssetId),
                  let toAsset = self.assetManager?.assetInfo(for: self.secondAssetId) else { return }
            
            
            guard let amounts = SwapQuoteAmountsFactory().createAmounts(fromAsset: fromAsset,
                                                                        toAsset: toAsset,
                                                                        params: params,
                                                                        quote: quote) else { return }
            self.amounts = amounts
            
            // The limit as it is signed: whole units of the asset it is in
            // (least received in the destination, most sold in the source).
            self.slippageLimit = amounts.slippageLimit(self.slippageTolerance,
                                                       direction: self.swapVariant,
                                                       fromAsset: fromAsset,
                                                       toAsset: toAsset)
            // The pay card's balance warning is worked out again with this quote's fee and limit in place.
            self.updateAssetsBalance()
            self.updateWarningModel()
            self.details = self.makeDetails(fromAsset: fromAsset, toAsset: toAsset, amounts: amounts)
            self.view?.update(isNeedLoadingState: false)
            completion?()
        }
    }

    private func makeDetails(fromAsset: AssetInfo, toAsset: AssetInfo, amounts: SwapQuoteAmounts) -> [DetailViewModel] {
        let amount = swapVariant == .desiredInput ? inputedFirstAmount : inputedSecondAmount
        let route = quote?.route.compactMap({ assetManager?.assetInfo(for: $0)?.symbol }).joined(separator: " → ")
        return detailsFactory.createSwapViewModels(fromAsset: fromAsset,
                                                   toAsset: toAsset,
                                                   slippage: slippageTolerance,
                                                   amount: amount,
                                                   quote: amounts,
                                                   direction: swapVariant,
                                                   fiatData: fiatData,
                                                   swapFee: fee,
                                                   route: route ?? "",
                                                   viewModel: self)
    }

    /// Reads the prices beside the quote. When they differ from the ones in
    /// use, the fiat texts and the details already on screen are worked out
    /// again; nothing else depends on them.
    private func loadFiatData() {
        Task { @MainActor [weak self] in
            let loaded = await self?.fiatService?.getFiat() ?? []
            guard let self, loaded != self.fiatData else { return }
            // Setting the prices also renews the balance texts and the fiat
            // text of the first amount.
            self.fiatData = loaded
            let secondFiatText = self.setupInputedFiatText(from: self.inputedSecondAmount, assetId: self.secondAssetId)
            self.view?.updateSecondAsset(fiatText: secondFiatText)

            guard !self.details.isEmpty,
                  let amounts = self.amounts,
                  let params = self.quoteParams,
                  params.fromAssetId == self.firstAssetId,
                  params.toAssetId == self.secondAssetId,
                  let fromAsset = self.assetManager?.assetInfo(for: self.firstAssetId),
                  let toAsset = self.assetManager?.assetInfo(for: self.secondAssetId) else { return }
            self.details = self.makeDetails(fromAsset: fromAsset, toAsset: toAsset, amounts: amounts)
        }
    }
    
    func updateSelectedMarketSourceIfNecessary() {
        guard let marketSourcer = marketSourcer else { return }

        if !marketSourcer.contains(selectedMarket) {
            selectedMarket = marketSourcer.getMarketSources().last ?? .smart
        }
    }

    private func matchesCurrentRequest(_ params: PolkaswapMainInteractorQuoteParams) -> Bool {
        let id = swapVariant == .desiredInput ? firstAssetId : secondAssetId
        let amount = swapVariant == .desiredInput ? inputedFirstAmount : inputedSecondAmount
        guard params.fromAssetId == firstAssetId, params.toAssetId == secondAssetId,
              firstAssetId != secondAssetId, params.swapVariant == swapVariant, matchesSelectedMarket(params),
              amount > 0, let asset = assetManager?.assetInfo(for: id),
              let precision = Int16(exactly: asset.precision),
              let raw = amount.toSubstrateAmount(precision: precision) else { return false }
        return params.amount == String(raw)
    }

    /// The quote was asked on the market that is chosen now: SMART over every source, a chosen market alone.
    private func matchesSelectedMarket(_ params: PolkaswapMainInteractorQuoteParams) -> Bool {
        selectedMarket == .smart
            ? params.filterMode == .disabled
            : params.filterMode == .allowSelected && params.liquiditySources == [selectedMarket.rawValue]
    }

    private func invalidateQuote() {
        quoteRevision = UUID()
        quote = nil
        quoteParams = nil
        amounts = nil
        slippageLimit = 0
        // The details of a quote being renewed stay until the new ones replace them: the page does not jump.
        if !isRenewingQuote { details = [] }
        setReviewEnabled(false)
    }

    /// The same request asked again (a new block, a pool that changed): the quote on screen is replaced by the
    /// new one without its amounts and details blinking out meanwhile.
    private func renewQuote() {
        // A pair whose route is not known is looked up again: one answered as having no route (a node that failed
        // to answer once is not a pair without a pool, and its reason must not stay under Review until the screen
        // is closed), and one whose path or markets never came (the interactor drops a failed look-up). One
        // look-up at a time: another once the last is answered, or after it has gone unanswered for three blocks.
        let isPairValid = !firstAssetId.isEmpty && !secondAssetId.isEmpty && firstAssetId != secondAssetId
            && assetManager?.assetInfo(for: firstAssetId) != nil && assetManager?.assetInfo(for: secondAssetId) != nil
        let pair = firstAssetId + ">" + secondAssetId
        if isPairValid, marketSourcerPair != pair {
            // The pair was chosen before its tokens were known: its markets are asked for now.
            marketSourcer = SwapMarketSourcer(fromAssetId: firstAssetId, toAssetId: secondAssetId)
            marketSourcerPair = pair
            isPairUnroutable = false
            routeLookupBlocks = nil
        }
        if isPairValid, isPairUnroutable || !(marketSourcer?.isLoaded() ?? false) {
            if let blocks = routeLookupBlocks, blocks < 3 {
                routeLookupBlocks = blocks + 1
            } else {
                routeLookupBlocks = 0
                interactor.checkIsPathAvailable(fromAssetId: firstAssetId, toAssetId: secondAssetId)
            }
        }
        unansweredRenewals = isRenewingQuote ? unansweredRenewals + 1 : 0
        let isQuoteOnScreen = quote != nil && (quoteParams.map(matchesCurrentRequest) ?? false)
        // A renewal still unanswered stays one for another block or two; a node that stopped answering lets the
        // amounts on screen go.
        isRenewingQuote = isQuoteOnScreen || (isRenewingQuote && unansweredRenewals < 3)
        loadQuote()
    }

    func loadQuote() {
        loadQuote(keepingAmounts: false)
    }

    /// `keepingAmounts`: a new request whose amounts are both on screen already (the other field became the
    /// fixed one), so they stay there until its answer, as for a renewal.
    private func loadQuote(keepingAmounts: Bool) {
        // A different request from the last one is no renewal, and the answers to the last do not apply.
        let entered = swapVariant == .desiredInput ? inputedFirstAmount : inputedSecondAmount
        let key = [firstAssetId, secondAssetId, "\(swapVariant)", "\(entered)", selectedMarket.rawValue,
                   "\(slippageTolerance.basisPoints)"].joined(separator: "|")
        if key != requestKey {
            requestKey = key
            isRenewingQuote = keepingAmounts
            unansweredRenewals = 0
            // An earlier "no pool" was for another request; this one is asked afresh.
            failedQuote = nil
        }
        invalidateQuote()
        view?.updateReviewButton(title: R.string.localizable.review(preferredLanguages: .currentLocale))

        let amountValue: Decimal
        let assetInfo: AssetInfo?
        if swapVariant == .desiredInput {
            assetInfo = assetManager?.assetInfo(for: firstAssetId)
            amountValue = inputedFirstAmount
        } else {
            assetInfo = assetManager?.assetInfo(for: secondAssetId)
            amountValue = inputedSecondAmount
        }
        guard amountValue > 0,
              let assetInfo,
              let substratePrecision = Int16(exactly: assetInfo.precision),
              let substrateAmount = amountValue.toSubstrateAmount(
                precision: substratePrecision
              ),
              substrateAmount > 0 else {
            setReviewEnabled(false)
            // No amount, no quote to wait for (the switch may have started the shimmer for one).
            view?.update(isNeedLoadingState: false)
            return
        }
        let amount = String(substrateAmount)

        // request quote
        guard let marketSourcer = marketSourcer,
                marketSourcer.isLoaded() else {
            return
        }

        // A chosen market is quoted on that market alone: the signed call keeps only the selected source, so a
        // quote over every source could show a route (and price) the swap will not take.
        let filterMode: FilterMode = selectedMarket == .smart ? .disabled : .allowSelected
        let liquiditySources = selectedMarket == .smart
            ? marketSourcer.getServerMarketSources()
            : [selectedMarket.rawValue]
        let params = PolkaswapMainInteractorQuoteParams(fromAssetId: firstAssetId,
                                                        toAssetId: secondAssetId,
                                                        amount: amount,
                                                        swapVariant: swapVariant,
                                                        liquiditySources: liquiditySources,
                                                        filterMode: filterMode)

        debouncer.perform { [weak self] in
            DispatchQueue.global(qos: .userInteractive).async { [weak self] in
                self?.interactor.quote(params: params)
            }
        }
    }
    
    func updateButtonState() -> Bool {
        guard !firstAssetId.isEmpty && !secondAssetId.isEmpty && firstAssetId != secondAssetId, !isPairUnroutable else {
            setReviewEnabled(false)
            return false
        }

        if let marketSourcer = marketSourcer, marketSourcer.isLoaded() && marketSourcer.isEmpty() {
            setReviewEnabled(false)
            return false
        }

        if swapVariant == .desiredInput && !(inputedFirstAmount > 0) {
            setReviewEnabled(false)
            return false
        } else if swapVariant == .desiredOutput && !(inputedSecondAmount > 0) {
            setReviewEnabled(false)
            return false
        }

        return true
    }
    
    func checkBalances() -> Bool {
        guard hasSufficientSwapBalances() else {
            setReviewEnabled(false)
            return false
        }

        return true
    }
    
    func updateWarningModel() {
        guard let feeAsset = assetManager?.getAssetList()?.first(where: { $0.isFeeAsset }) else { return }
        guard let feeAssetBalance = assetsProvider?.getBalances(with: [feeAsset.assetId]).first else {
            // A balance that is not known says nothing about the fee: a note shown before goes.
            warningViewModel = warningViewModelFactory.insufficientBalanceViewModel(
                feeAssetSymbol: feeAsset.symbol, feeAmount: fee, isHidden: true)
            return
        }

        var isDisclamerHidden = true

        if feeAsset.assetId == firstAssetId {
            let maximumSpend = swapVariant == .desiredOutput && slippageLimit > 0
                ? slippageLimit
                : inputedFirstAmount
            isDisclamerHidden = firstAssetBalance.balance.decimalValue - maximumSpend - fee > fee
        } else {
            isDisclamerHidden = feeAssetBalance.balance.decimalValue - fee > fee
        }
        
        if firstAssetId.isEmpty ||
            secondAssetId.isEmpty ||
            inputedFirstAmount == 0 ||
            inputedSecondAmount == 0 ||
            firstAssetBalance.balance.decimalValue == 0 {
            isDisclamerHidden = true
        }

        warningViewModel = warningViewModelFactory.insufficientBalanceViewModel(
            feeAssetSymbol: feeAsset.symbol,
            feeAmount: fee,
            isHidden: isDisclamerHidden
        )
    }
}


extension SwapViewModel: DetailViewModelDelegate {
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
