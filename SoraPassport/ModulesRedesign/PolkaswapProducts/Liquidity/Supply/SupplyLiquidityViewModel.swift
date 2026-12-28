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

final class SupplyLiquidityViewModel {
    var detailsItem: PoolDetailsItem?
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    
    weak var apyService: APYServiceProtocol?
    weak var fiatService: FiatServiceProtocol?
    weak var view: LiquidityViewProtocol?
    var wireframe: LiquidityWireframeProtocol?
    var poolsService: PoolsServiceInputProtocol?
    let assetManager: AssetManagerProtocol?
    let detailsFactory: DetailViewModelFactoryProtocol
    
    let debouncer = Debouncer(interval: 0.8)
    
    var title: String? {
        return R.string.localizable.commonSupplyLiquidityTitle(preferredLanguages: .currentLocale)
    }
    
    var imageName: String? {
        return nil
    }
    
    var isSwap: Bool {
        return false
    }
    
    var actionButtonImage: UIImage? {
        return R.image.wallet.plus()
    }
    
    var middleButtonActionHandler: (() -> Void)?
    
    var poolInfo: PoolInfo? {
        didSet {
            updateDetails()
            updateButtonState()
        }
    }
    
    var details: [DetailViewModel] = [] {
        didSet {
            DispatchQueue.main.async {
                self.view?.update(details: self.details)
            }
        }
    }
    
    var firstAssetBalance: BalanceData = BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0)) {
        didSet {
            setupFullBalanceText(from: firstAssetBalance) { [weak self] text in
                DispatchQueue.main.async {
                    self?.view?.updateFirstAsset(balance: text)
                }
            }
        }
    }
    
    var secondAssetBalance: BalanceData = BalanceData(identifier: WalletAssetId.xor.rawValue, balance: AmountDecimal(value: 0)) {
        didSet {
            setupFullBalanceText(from: secondAssetBalance) { [weak self] text in
                DispatchQueue.main.async {
                    self?.view?.updateSecondAsset(balance: text)
                }
            }
        }
    }
    
    var firstAssetId: String = "" {
        didSet {
            if let asset = assetManager?.assetInfo(for: firstAssetId) {
                let image = RemoteSerializer.shared.image(with: asset.icon ?? "")
                view?.updateFirstAsset(symbol: asset.symbol, image: image)
            }
            updateBalanceData()
            updatePairInfo()
            view?.setAccessoryView(isHidden: false)
            recalculate(field: .one)
        }
    }
    
    var secondAssetId: String = "" {
        didSet {
            if let asset = assetManager?.assetInfo(for: secondAssetId) {
                let image = RemoteSerializer.shared.image(with: asset.icon ?? "")
                view?.updateSecondAsset(symbol: asset.symbol, image: image)
            }
            updateBalanceData()
            updatePairInfo()
            view?.setAccessoryView(isHidden: false)
            recalculate(field: .two)
        }
    }
    
    var inputedFirstAmount: Decimal = 0 {
        didSet {
            let inputedFiatText = setupInputedFiatText(from: inputedFirstAmount, assetId: firstAssetId)
            let text = isEnoughtFirstAssetLiquidity ? inputedFiatText : R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale)
            let amountColor: SoramitsuColor = isEnoughtFirstAssetLiquidity ? .fgPrimary : .statusError
            let fiatColor: SoramitsuColor = isEnoughtFirstAssetLiquidity ? .fgSecondary : .statusError
            var state: InputFieldState = focusedField == .one ? .focused : .default
            state = isEnoughtFirstAssetLiquidity ? state : .fail
            
            view?.updateFirstAsset(state: state, amountColor: amountColor, fiatColor: fiatColor)
            view?.updateFirstAsset(fiatText: text)
        }
    }
    
    var inputedSecondAmount: Decimal = 0 {
        didSet {
            let inputedFiatText = setupInputedFiatText(from: inputedSecondAmount, assetId: secondAssetId)
            let text = isEnoughtSecondAssetLiquidity ? inputedFiatText : R.string.localizable.commonNotEnoughBalance(preferredLanguages: .currentLocale)
            let amountColor: SoramitsuColor = isEnoughtSecondAssetLiquidity ? .fgPrimary : .statusError
            let fiatColor: SoramitsuColor = isEnoughtSecondAssetLiquidity ? .fgSecondary : .statusError
            var state: InputFieldState = focusedField == .two ? .focused : .default
            state = isEnoughtSecondAssetLiquidity ? state : .fail
            
            view?.updateSecondAsset(state: state, amountColor: amountColor, fiatColor: fiatColor)
            view?.updateSecondAsset(fiatText: text)
        }
    }
    
    var slippageTolerance: PolkaswapSlippage = .defaultValue {
        didSet {
            view?.update(slippageTolerance: slippageTolerance.displayValue)
            detailsTask?.cancel()
            detailsRequestId = nil
            fee = .zero
            debouncer.perform { [weak self] in
                self?.updateDetails()
            }
        }
    }
    
    var focusedField: FocusedField = .one {
        didSet {
            if focusedField == .one {
                view?.setAccessoryView(isHidden: firstAssetId.isEmpty)
            }
            if focusedField == .two {
                view?.setAccessoryView(isHidden: secondAssetId.isEmpty)
            }
        }
    }
    private var apy: Decimal?
    /// The pair `apy` was read for; a rate is never shown for another pair.
    private var apyPair: String?
    private var fiatData: [PIExactFiatData] = [] {
        didSet {
            updateBalanceData()
        }
    }

    private var fee: Decimal = 0 {
        didSet {
            let feeAssetSymbol = assetManager?.getAssetList()?.first { $0.isFeeAsset }?.symbol ?? ""
            warningViewModel = warningViewModelFactory.insufficientBalanceViewModel(feeAssetSymbol: feeAssetSymbol, feeAmount: fee)
            updateButtonState()
        }
    }
    
    /// The share of a balance picked last (Max is all of it) and the amount it gave. The network prices a
    /// supply only once it has an amount, so a share of the asset that pays the fee is entered before the fee
    /// is known, and again without the fee when it is.
    private var chosenShare: (field: FocusedField, assetId: String, share: Decimal, amount: Decimal)?

    private var isPairEnabled = false
    private var isPairPresented = false
    private var isPairStateValid = false
    private var pairStateTask: Task<Void, Never>?
    private var pairStateRequestId: UUID?
    private var detailsTask: Task<Void, Never>?
    private var detailsRequestId: UUID?
    private var transactionType: TransactionType = .liquidityAdd {
        didSet {
            detailsTask?.cancel()
            detailsRequestId = nil
            fee = .zero
        }
    }
    private let operationFactory: WalletNetworkOperationFactoryProtocol
    private weak var assetsProvider: AssetProviderProtocol?
    private var marketCapService: MarketCapServiceProtocol
    
    /// The base assets of the chain's DEXes, by DEX id.
    private let dexBaseAssetIds: () -> [String]
    private var warningViewModelFactory: WarningViewModelFactory
    private var warningViewModel: WarningViewModel? {
        didSet {
            guard let warningViewModel else { return }
            view?.updateWarinignView(model: warningViewModel)
        }
    }
    
    private lazy var firstLiquidityProviderWarningViewModel: WarningViewModel? = warningViewModelFactory.firstLiquidityProviderViewModel() {
        didSet {
            guard let firstLiquidityProviderWarningViewModel else { return }
            view?.updateFirstLiquidityWarinignView(model: firstLiquidityProviderWarningViewModel)
        }
    }
    
    private var isEnoughtFirstAssetLiquidity: Bool {
        let requiredFee = firstAssetId == WalletAssetId.xor.rawValue ? fee : .zero
        return inputedFirstAmount >= 0
            && inputedFirstAmount + requiredFee <= firstAssetBalance.balance.decimalValue
    }
    
    private var isEnoughtSecondAssetLiquidity: Bool {
        let requiredFee = secondAssetId == WalletAssetId.xor.rawValue ? fee : .zero
        return inputedSecondAmount >= 0
            && inputedSecondAmount + requiredFee <= secondAssetBalance.balance.decimalValue
    }

    private var isEnoughtFeeAssetLiquidity: Bool {
        guard fee > 0 else { return false }
        if firstAssetId == WalletAssetId.xor.rawValue {
            return firstAssetBalance.balance.decimalValue >= inputedFirstAmount + fee
        }
        if secondAssetId == WalletAssetId.xor.rawValue {
            return secondAssetBalance.balance.decimalValue >= inputedSecondAmount + fee
        }
        guard let xorBalance = assetsProvider?.liquidityBalance(for: WalletAssetId.xor.rawValue) else {
            return false
        }
        return xorBalance.balance.decimalValue >= fee
    }
    
    init(
        wireframe: LiquidityWireframeProtocol?,
        poolInfo: PoolInfo?,
        fiatService: FiatServiceProtocol?,
        apyService: APYServiceProtocol?,
        poolsService: PoolsServiceInputProtocol?,
        assetManager: AssetManagerProtocol?,
        detailsFactory: DetailViewModelFactoryProtocol,
        operationFactory: WalletNetworkOperationFactoryProtocol,
        assetsProvider: AssetProviderProtocol?,
        warningViewModelFactory: WarningViewModelFactory = WarningViewModelFactory(),
        marketCapService: MarketCapServiceProtocol,
        dexBaseAssetIds: @escaping () -> [String] = { DexInfoService.shared.knownDexes.map(\.baseAssetId) }
    ) {
        self.poolInfo = poolInfo
        self.fiatService = fiatService
        self.apyService = apyService
        self.wireframe = wireframe
        self.poolsService = poolsService
        self.assetManager = assetManager
        self.detailsFactory = detailsFactory
        self.operationFactory = operationFactory
        self.assetsProvider = assetsProvider
        self.warningViewModelFactory = warningViewModelFactory
        self.marketCapService = marketCapService
        self.dexBaseAssetIds = dexBaseAssetIds
    }

    deinit {
        pairStateTask?.cancel()
        detailsTask?.cancel()
    }
}

extension SupplyLiquidityViewModel: LiquidityViewModelProtocol {
    func canUseWholeBalance(of field: FocusedField) -> Bool {
        let balance = field == .one ? firstAssetBalance : secondAssetBalance
        return !balance.isUnavailable && balance.balance.decimalValue > 0
    }

    // Presets and pool ratios may produce a fraction of a token's smallest unit.
    // Keep the calculated amount identical to the editable amount.
    private func wholeUnits(_ amount: Decimal, for assetId: String) -> Decimal {
        guard let asset = assetManager?.assetInfo(for: assetId) else { return .zero }
        return amount.rounded(with: Int(asset.precision), mode: .down)
    }

    func didSelect(variant: Decimal) {
        let field = focusedField
        let assetId = field == .one ? firstAssetId : secondAssetId
        let balance = (field == .one ? firstAssetBalance : secondAssetBalance).balance.decimalValue
        guard balance > 0 else { return }
        enter(share: variant, of: balance, assetId: assetId, in: field)
    }

    private func enter(share: Decimal, of balance: Decimal, assetId: String, in field: FocusedField) {
        let amount = shareAmount(share, of: balance, assetId: assetId)
        chosenShare = (field, assetId, share, amount)
        if field == .one {
            inputedFirstAmount = amount
            view?.set(firstAmountText: amount.transactionInputText)
        } else {
            inputedSecondAmount = amount
            view?.set(secondAmountText: amount.transactionInputText)
        }

        recalculate(field: field)
    }

    private func shareAmount(_ share: Decimal, of balance: Decimal, assetId: String) -> Decimal {
        guard let asset = assetManager?.assetInfo(for: assetId) else { return .zero }
        return BalanceShare.amount(balance: balance, share: share, fee: asset.isFeeAsset ? fee : .zero,
                                   precision: Int(asset.precision))
    }

    /// The fee just arrived: a share still in its field that leaves too little for it is entered again without
    /// it. A share too small to pay the fee at all stays, with the "not enough balance" it already shows.
    private func settleChosenShare() -> Bool {
        guard let chosenShare, chosenShare.field == focusedField else { return false }
        let isFirst = chosenShare.field == .one
        let balance = (isFirst ? firstAssetBalance : secondAssetBalance).balance.decimalValue
        guard chosenShare.assetId == (isFirst ? firstAssetId : secondAssetId),
              chosenShare.amount == (isFirst ? inputedFirstAmount : inputedSecondAmount) else { return false }
        let settled = shareAmount(chosenShare.share, of: balance, assetId: chosenShare.assetId)
        guard settled > 0, settled < chosenShare.amount else { return false }
        enter(share: chosenShare.share, of: balance, assetId: chosenShare.assetId, in: chosenShare.field)
        return true
    }
    
    func viewDidLoad() {
        if let firstAssetId = poolInfo?.baseAssetId {
            self.firstAssetId = firstAssetId
        }
        
        if let secondAssetId = poolInfo?.targetAssetId {
            self.secondAssetId = secondAssetId
        }

        if !secondAssetId.isEmpty {
            view?.focus(field: .one)
        }
        
        slippageTolerance = .defaultValue
        
        updateBalanceData()
        
        Task { @MainActor [weak self] in
            self?.fiatData = await self?.fiatService?.getFiat() ?? []
        }

        assetsProvider?.add(observer: self)
    }
    
    func infoButtonTapped() {
        wireframe?.present(
            message: R.string.localizable.addLiquidityAlertText(preferredLanguages: .currentLocale),
            title: R.string.localizable.addLiquidityTitle(preferredLanguages: .currentLocale),
            closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
            from: view
        )
    }
    
    func apyInfoButtonTapped() {
        wireframe?.present(
            message: R.string.localizable.polkaswapSbApyInfo(),
            title: Constants.apyTitle,
            closeAction: R.string.localizable.commonOk(),
            from: view
        )
    }
    
    func choiсeBaseAssetButtonTapped() {
        guard let assetManager = assetManager,
              let fiatService = fiatService else { return }

        // A pool is created on the DEX of its base asset. A supply with any other base (KXOR has
        // no DEX) fails after the fee is charged, so only these are offered.
        let assets = dexBaseAssetIds().compactMap { assetManager.assetInfo(for: $0) }
            .filter { $0.identifier != secondAssetId }
            .filter { $0.identifier != WalletAssetId.xstusd.rawValue || secondAssetId != WalletAssetId.xst.rawValue }
        guard !assets.isEmpty else { return }
        
        let factory = AssetViewModelFactory(walletAssets: assetManager.getAssetList() ?? [],
                                            assetManager: assetManager,
                                            fiatService: fiatService)
        
        performWalletUI { [weak self] in
            guard let self else { return }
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
    }
    
    func choiсeTargetAssetButtonTapped() {
        guard
            let assetManager = assetManager,
            let fiatService = fiatService,
            let assets = assetManager.getAssetList()?.filter({ asset in
                let assetId = asset.identifier
                
                let assetFilter = assetId != firstAssetId
                
                let unAcceptableAssetIds = [WalletAssetId.xor.rawValue, WalletAssetId.xstusd.rawValue]
                
                return assetFilter && !unAcceptableAssetIds.contains(assetId)
            }) else { return }

        let factory = AssetViewModelFactory(walletAssets: assetManager.getAssetList() ?? [],
                                            assetManager: assetManager,
                                            fiatService: fiatService)
        
        performWalletUI { [weak self] in
            guard let self else { return }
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
    }
    
    func changeSlippageTolerance() {
        wireframe?.showSlippageTolerance(on: view?.controller.navigationController,
                                         currentLocale: slippageTolerance,
                                         completion: { [weak self] slippageTolerance in
            self?.slippageTolerance = slippageTolerance
        })
    }
    
    func reviewButtonTapped() {
        updateBalanceData()
        guard isPairStateValid,
              fee > 0,
              inputedFirstAmount > 0,
              inputedSecondAmount > 0,
              isEnoughtFirstAssetLiquidity,
              isEnoughtSecondAssetLiquidity,
              isEnoughtFeeAssetLiquidity,
              !firstAssetId.isEmpty,
              !secondAssetId.isEmpty,
              firstAssetId != secondAssetId,
              let fiatService = fiatService,
              let poolsService = poolsService,
              let assetManager = assetManager else { return }
        wireframe?.showSupplyLiquidityConfirmation(on: view?.controller.navigationController,
                                                   baseAssetId: firstAssetId,
                                                   targetAssetId: secondAssetId,
                                                   fiatService: fiatService,
                                                   poolsService: poolsService,
                                                   assetManager: assetManager,
                                                   firstAssetAmount: inputedFirstAmount,
                                                   secondAssetAmount: inputedSecondAmount,
                                                   slippageTolerance: slippageTolerance,
                                                   details: details,
                                                   transactionType: transactionType,
                                                   fee: fee,
                                                   operationFactory: operationFactory,
                                                   feeChangeHandler: { [weak self] in
                                                       self?.updateDetails()
                                                   })
    }
    
    func recalculate(field: FocusedField) {
        detailsTask?.cancel()
        detailsRequestId = nil
        fee = .zero
        updateButtonState()

        if focusedField == .one {
            if let poolInfo = poolInfo, let baseAssetPooled = poolInfo.baseAssetPooledTotal, baseAssetPooled > 0 {
                let targetAssetPooled = poolInfo.targetAssetPooledTotal ?? 0
                inputedSecondAmount = wholeUnits(inputedFirstAmount * targetAssetPooled / baseAssetPooled,
                                                 for: secondAssetId)
            }

            view?.set(secondAmountText: inputedSecondAmount.transactionInputText)
            
        } else {
            if let poolInfo = poolInfo, let targetAssetPooled = poolInfo.targetAssetPooledTotal, targetAssetPooled > 0 {
                let baseAssetPooled = poolInfo.baseAssetPooledTotal ?? 0
                inputedFirstAmount = wholeUnits(inputedSecondAmount * baseAssetPooled / targetAssetPooled,
                                                for: firstAssetId)
            }

            view?.set(firstAmountText: inputedFirstAmount.transactionInputText)
        }
        
        debouncer.perform { [weak self] in
            self?.updateDetails { [weak self] in
                self?.updateButtonState()
            }
        }
    }
}

extension SupplyLiquidityViewModel: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateBalanceData() }
            return
        }
        updateBalanceData()
    }
}

extension SupplyLiquidityViewModel {
    
    func updateBalanceData() {
        if !firstAssetId.isEmpty {
            firstAssetBalance = assetsProvider?.liquidityBalance(for: firstAssetId)
                ?? .unavailable(identifier: firstAssetId)
        }
        
        if !secondAssetId.isEmpty {
            secondAssetBalance = assetsProvider?.liquidityBalance(for: secondAssetId)
                ?? .unavailable(identifier: secondAssetId)
        }
        updateButtonState()
    }
    
    func setupFullBalanceText(from balanceData: BalanceData, complention: @escaping (String) -> Void) {
        if balanceData.isUnavailable {
            complention(assetsProvider?.isAwaitingFirstRead == true ? "…" : WalletUX.text("Balance unavailable"))
            return
        }
        let price = fiatData.first(where: { $0.id == balanceData.identifier })?.priceUsd?.decimalValue
        complention(WalletUX.heldBalanceText(balanceData.balance.decimalValue, price: price))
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
    
    func updatePairInfo() {
        pairStateTask?.cancel()
        pairStateRequestId = nil
        detailsTask?.cancel()
        detailsRequestId = nil
        fee = .zero

        let baseAssetId = firstAssetId
        let targetAssetId = secondAssetId
        guard !baseAssetId.isEmpty,
              !targetAssetId.isEmpty,
              baseAssetId != targetAssetId,
              let poolsService else {
            isPairPresented = false
            isPairEnabled = false
            isPairStateValid = false
            updateButtonState()
            return
        }

        isPairPresented = false
        isPairEnabled = false
        isPairStateValid = false
        poolInfo = nil
        updateButtonState()

        let requestId = UUID()
        pairStateRequestId = requestId
        pairStateTask = Task { @MainActor [weak self, weak poolsService] in
            guard let poolsService else { return }
            do {
                let state = try await poolsService.loadPairState(
                    baseAssetId: baseAssetId,
                    targetAssetId: targetAssetId
                )
                let livePool: PoolInfo?
                if state.isPresented {
                    guard let loadedPool = await poolsService.loadPool(
                        by: baseAssetId,
                        targetAssetId: targetAssetId
                    ), loadedPool.baseAssetId == baseAssetId,
                       loadedPool.targetAssetId == targetAssetId else {
                        throw LiquidityConfirmationPreflightError.unavailable
                    }
                    livePool = loadedPool
                } else {
                    livePool = nil
                }

                try Task.checkCancellation()
                guard let self else { return }
                guard self.pairStateRequestId == requestId,
                      self.firstAssetId == baseAssetId,
                      self.secondAssetId == targetAssetId else {
                    return
                }

                self.pairStateRequestId = nil
                self.applyPairState(state)
                self.poolInfo = livePool
                if livePool != nil,
                   self.inputedFirstAmount > 0 || self.inputedSecondAmount > 0 {
                    self.recalculate(field: self.focusedField)
                }
            } catch is CancellationError {
                return
            } catch {
                guard let self else { return }
                guard !Task.isCancelled,
                      self.pairStateRequestId == requestId,
                      self.firstAssetId == baseAssetId,
                      self.secondAssetId == targetAssetId else {
                    return
                }
                self.pairStateRequestId = nil
                self.isPairPresented = false
                self.isPairEnabled = false
                self.isPairStateValid = false
                self.firstLiquidityProviderWarningViewModel?.isHidden = true
                self.updateButtonState()
            }
        }
    }

    private func applyPairState(_ state: PoolNetworkState) {
        isPairPresented = state.isPresented
        isPairEnabled = state.isEnabled
        let isNeedWarning: Bool

        // Runtime parity: register only when the trading pair is absent,
        // initialize whenever reserves are absent, then deposit.
        switch state.liquidityAction {
        case .registerInitializeAndDeposit:
            isNeedWarning = true
            isPairStateValid = true
            transactionType = .liquidityAddNewPool
        case .initializeAndDeposit:
            isNeedWarning = true
            isPairStateValid = true
            transactionType = .liquidityAddToExistingPoolFirstTime
        case .deposit:
            isNeedWarning = false
            isPairStateValid = true
            transactionType = .liquidityAdd
        case .reject:
            isNeedWarning = false
            isPairStateValid = false
            transactionType = .liquidityAdd
        }

        firstLiquidityProviderWarningViewModel?.isHidden = !isNeedWarning
        updateButtonState()
    }
    
    func updateDetails(completion: (() -> Void)? = nil) {
        detailsTask?.cancel()
        detailsRequestId = nil
        fee = .zero
        guard isPairStateValid,
              inputedFirstAmount > 0,
              inputedSecondAmount > 0,
              !firstAssetId.isEmpty,
              !secondAssetId.isEmpty,
              firstAssetId != secondAssetId,
              let assetManager else {
            completion?()
            return
        }

        let baseAssetId = firstAssetId
        let targetAssetId = secondAssetId
        let firstAmount = inputedFirstAmount
        let secondAmount = inputedSecondAmount
        let requestedType = transactionType
        let focusedField = focusedField
        let slippageTolerance = slippageTolerance
        let poolSnapshot = poolInfo
        let pairPresented = isPairPresented
        let pairEnabled = isPairEnabled
        let transferInfo: TransferInfo
        do {
            transferInfo = try LiquidityTransferInfoFactory.supply(
                baseAssetId: baseAssetId,
                targetAssetId: targetAssetId,
                firstAssetAmount: firstAmount,
                secondAssetAmount: secondAmount,
                slippageTolerance: slippageTolerance,
                transactionType: requestedType,
                fee: .zero,
                assetManager: assetManager
            )
        } catch {
            completion?()
            return
        }
        let requestId = UUID()
        detailsRequestId = requestId

        // The button depends on the fee. The APY is only shown: it is read
        // on the side and filled in when it arrives, so a slow or failed
        // read of the pool catalog never holds the fee, and with it the
        // button, back.
        let pair = "\(baseAssetId)-\(targetAssetId)"
        let apyRead = Task { [apyService] in
            await apyService?.getApy(
                for: baseAssetId,
                targetAssetId: targetAssetId
            )
        }

        detailsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let isCurrent = { [weak self] () -> Bool in
                guard let self else { return false }
                return !Task.isCancelled &&
                    self.detailsRequestId == requestId &&
                    self.isPairStateValid &&
                    self.isPairPresented == pairPresented &&
                    self.isPairEnabled == pairEnabled &&
                    self.firstAssetId == baseAssetId &&
                    self.secondAssetId == targetAssetId &&
                    self.inputedFirstAmount == firstAmount &&
                    self.inputedSecondAmount == secondAmount &&
                    self.transactionType == requestedType &&
                    self.slippageTolerance == slippageTolerance &&
                    self.poolInfo?.baseAssetReserves == poolSnapshot?.baseAssetReserves &&
                    self.poolInfo?.targetAssetReserves == poolSnapshot?.targetAssetReserves &&
                    self.poolInfo?.totalIssuances == poolSnapshot?.totalIssuances
            }
            do {
                let exactFee = try await operationFactory.estimateLiquidityFee(for: transferInfo)

                guard exactFee > 0, isCurrent() else {
                    return
                }

                if self.apyPair != pair {
                    self.apy = nil
                    self.apyPair = pair
                }
                self.fee = exactFee
                guard !self.settleChosenShare() else {
                    completion?()
                    return
                }
                self.warningViewModel?.isHidden = self.isEnoughtFeeAssetLiquidity

                let basedAmount = focusedField == .one ? firstAmount : secondAmount
                let targetAmount = focusedField == .one ? secondAmount : firstAmount
                let makeDetails = { [unowned self] () -> [DetailViewModel] in
                    self.detailsFactory.createSupplyLiquidityViewModels(
                        with: basedAmount,
                        targetAssetAmount: targetAmount,
                        pool: poolSnapshot,
                        apy: self.apy,
                        fiatData: self.fiatData,
                        focusedField: focusedField,
                        slippageTolerance: slippageTolerance,
                        isPresented: pairPresented,
                        isEnabled: pairEnabled,
                        fee: exactFee,
                        viewModel: self
                    )
                }
                self.details = makeDetails()
                completion?()

                let apy = await apyRead.value
                guard isCurrent(), apy != self.apy else { return }
                self.apy = apy
                self.details = makeDetails()
            } catch is CancellationError {
                return
            } catch {
                guard self.detailsRequestId == requestId,
                      self.firstAssetId == baseAssetId,
                      self.secondAssetId == targetAssetId,
                      self.inputedFirstAmount == firstAmount,
                      self.inputedSecondAmount == secondAmount,
                      self.transactionType == requestedType,
                      self.slippageTolerance == slippageTolerance else {
                    return
                }
                self.fee = .zero
                completion?()
            }
        }
    }
    
    private func updateButtonState() {
        guard isPairStateValid else {
            view?.setupButton(isEnabled: false)
            return
        }

        if firstAssetId.isEmpty || secondAssetId.isEmpty  {
            view?.setupButton(isEnabled: false)
            return
        }
        
        if inputedFirstAmount <= .zero || inputedSecondAmount <= .zero {
            view?.setupButton(isEnabled: false)
            return
        }
        
        if !isEnoughtFirstAssetLiquidity {
            view?.setupButton(isEnabled: false)
            return
        }
        
        if !isEnoughtSecondAssetLiquidity {
            view?.setupButton(isEnabled: false)
            return
        }

        if !isEnoughtFeeAssetLiquidity {
            view?.setupButton(isEnabled: false)
            return
        }

        view?.setupButton(isEnabled: true)
    }
}
