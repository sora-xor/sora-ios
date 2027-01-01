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


protocol ActivityDetailsViewModelProtocol: SoramitsuTableViewPaginationHandlerProtocol {
    func updateContent(completion: ([SoramitsuTableViewItemProtocol]) -> Void)
    func dismiss()
}

final class ActivityDetailsViewModel {
    var setupItem: (([SoramitsuTableViewItemProtocol]) -> Void)?
    
    var items: [SoramitsuTableViewItemProtocol] = []
    private(set) var model: Transaction
    let assetManager: AssetManagerProtocol
    let detailsFactory: ActivityDetailsViewModelFactoryProtocol
    let historyService: HistoryServiceProtocol
    var wireframe: ActivityDetailsWireframeProtocol?
    var assetId: String = ""
    weak var view: ActivityDetailsViewProtocol?
    var completion: (() -> Void)?
    private var appEventService = AppEventService()
    private let lpServiceFee: LPFeeServiceProtocol
    private let accountAddress: String
    /// A saved journal result or a block result already received by this
    /// account. Reads a file and must be called off the main thread.
    private let journalOutcome: (String) -> SubmittedTransaction.Outcome?
    private var hasCheckedJournal = false
    
    init(model: Transaction,
         wireframe: ActivityDetailsWireframeProtocol?,
         assetManager: AssetManagerProtocol,
         detailsFactory: ActivityDetailsViewModelFactoryProtocol,
         historyService: HistoryServiceProtocol,
         lpServiceFee: LPFeeServiceProtocol,
         journalOutcome: ((String) -> SubmittedTransaction.Outcome?)? = nil) {
        self.model = model
        self.wireframe = wireframe
        self.assetManager = assetManager
        self.detailsFactory = detailsFactory
        self.historyService = historyService
        self.lpServiceFee = lpServiceFee
        // The receipt stays with the account that opened it, even if another
        // wallet is selected before a refresh or background journal read.
        let address = SelectedWalletSettings.shared.currentAccount?.address
        self.accountAddress = address ?? ""
        self.journalOutcome = journalOutcome ?? Self.journalReader(for: address)
        EventCenter.shared.add(observer: self, dispatchIn: .main)
        // A result may already have been recorded before this receipt opened.
        // Let an immediate resolution notification satisfy this first read.
        if model.base.status == .pending, !model.base.txHash.isEmpty {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasCheckedJournal else { return }
                self.checkJournal()
            }
        }
    }

    static func journalReader(
        for address: String? = SelectedWalletSettings.shared.currentAccount?.address
    ) -> (String) -> SubmittedTransaction.Outcome? {
        { hash in
            guard let address, !address.isEmpty,
                  let key = Sora2PendingSubmissionStore.normalizedHash(hash) else { return nil }
            if let outcome = SentTransactionJournalOverlay.finalOutcome(
                transactionHash: hash,
                address: address,
                journal: HistoryService.sentTransactionJournal()
            ) {
                return outcome
            }
            // The live confirmation can precede both this observer and
            // the reconciler's next pass over the journal.
            switch LocalTransactionStorage.shared.status(forKey: key, address: address) {
            case .success: return .succeeded
            case .failed: return .failed
            case .pending, nil: return nil
            }
        }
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

extension ActivityDetailsViewModel: ActivityDetailsViewModelProtocol {
    func updateContent(completion: ([SoramitsuTableViewItemProtocol]) -> Void) {
        var items: [SoramitsuTableViewItemProtocol] = []
        
        if let headerItem = createHeaderActivityDetailsViewModel(with: model) {
            items.append(headerItem)
            items.append(SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)))
        }
        
        if let detailsItem = createDetailsActivityDetailsViewModel(with: model) {
            detailsItem.copyToClipboardHander = { [weak self] value in
                let title = NSAttributedString(string: R.string.localizable.commonCopied(preferredLanguages: .currentLocale))
                let viewModel = AppEventViewController.ViewModel(title: title)
                let appEventController = AppEventViewController(style: .custom(viewModel))
                self?.appEventService.showToasterIfNeeded(viewController: appEventController)
                UIPasteboard.general.string = value
            }
            items.append(detailsItem)
            items.append(SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)))
        }
        
        let buttonTitle = SoramitsuTextItem(text: R.string.localizable.commonClose(preferredLanguages: .currentLocale),
                                            fontData: FontType.buttonM,
                                            textColor: .accentTertiary,
                                            alignment: .center)
        items.append(SoramitsuButtonItem(title: buttonTitle, buttonBackgroudColor: .bgSurface, handler: { [weak self] in
            self?.view?.controller.dismiss(animated: true, completion: self?.completion)
        }))
        
        self.items = items
        completion(items)
    }
    
    func dismiss() {
        view?.controller.dismiss(animated: true, completion: completion)
    }
}

extension ActivityDetailsViewModel: EventVisitorProtocol {
    
    func processNewTransaction(event: WalletNewTransactionInserted) {
        let key = model.base.hashKey
        guard !key.isEmpty, let transaction = event.items.first(where: {
            TransactionBase.hashKey($0.extrinsicHash.toHex(includePrefix: true)) == key
        }) else { return }
        show(transaction.processingResult.isSuccess ? .succeeded : .failed)
    }

    /// A pass over the sent transactions gave some of them their final
    /// status. If the one on screen is still shown as pending, it takes
    /// the status the journal now has for it: succeeded, failed, or not
    /// included.
    func processPendingSubmissionsResolved(event _: Sora2PendingSubmissionsResolved) {
        checkJournal()
    }

    private func checkJournal() {
        let hash = model.base.txHash
        guard model.base.status == .pending, !hash.isEmpty else { return }
        hasCheckedJournal = true
        let journalOutcome = self.journalOutcome
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let outcome = journalOutcome(hash), outcome != .pending else { return }
            DispatchQueue.main.async {
                // A live confirmation may have arrived while the file was being read.
                guard let self, self.model.base.status == .pending, self.model.base.txHash == hash else { return }
                self.show(outcome)
            }
        }
    }

    private func show(_ outcome: SubmittedTransaction.Outcome) {
        var updatedModel = model
        updatedModel.base.status = outcome.status
        if let submitted = updatedModel as? SubmittedTransaction {
            updatedModel = SubmittedTransaction(base: submitted.base, outcome: outcome)
        }
        model = updatedModel
        guard let headerItem = createHeaderActivityDetailsViewModel(with: updatedModel),
              let shown = items.first as? HeaderActivityDetailsItem else { return }
        shown.details = headerItem.details
        shown.firstBalanceText = headerItem.firstBalanceText
        view?.update(items: items)
    }
}

extension ActivityDetailsViewModel {
    private func createHeaderActivityDetailsViewModel(with transaction: Transaction) -> HeaderActivityDetailsItem? {
        if let transferTransaction = transaction as? TransferTransaction {
            assetId = transferTransaction.tokenId
            return headerTransferTransactionViewModel(from: transferTransaction)
        }
        
        if let swapTransaction = transaction as? Swap {
            assetId = swapTransaction.fromTokenId
            return headerSwapTransactionViewModel(from: swapTransaction)
        }
        
        if let liquidityTransaction = transaction as? Liquidity {
            assetId = liquidityTransaction.firstTokenId
            return headerLiquidityTransactionViewModel(from: liquidityTransaction)
        }
        
        if let bondTransaction = transaction as? ReferralBondTransaction {
            assetId = bondTransaction.tokenId
            return headerBondTransactionViewModel(from: bondTransaction)
        }
        
        if let setReferrerTransaction = transaction as? SetReferrerTransaction {
            assetId = setReferrerTransaction.tokenId
            return headerSetReferrerTransactionViewModel(from: setReferrerTransaction)
        }
        
        if let transferTransaction = transaction as? ClaimReward {
            assetId = transferTransaction.rewardTokenId
            return claimRewardTransactionViewModel(from: transferTransaction)
        }
        
        if let transferTransaction = transaction as? FarmLiquidity {
            assetId = transferTransaction.rewardTokenId
            return farmLiquidityTransactionViewModel(from: transferTransaction)
        }

        if let submitted = transaction as? SubmittedTransaction {
            return headerSubmittedTransactionViewModel(from: submitted)
        }
        
        return nil
    }

    /// A sent transaction known only from the app's own journal: its
    /// status, when it was sent and one line saying what became of it.
    func headerSubmittedTransactionViewModel(from transaction: SubmittedTransaction) -> HeaderActivityDetailsItem {
        let feeAssetId = assetManager.getAssetList()?.first { $0.isFeeAsset }?.identifier ?? ""
        assetId = feeAssetId
        let assetInfo = assetManager.assetInfo(for: feeAssetId)
        let explanation = SoramitsuTextItem(text: transaction.outcome.explanation,
                                            fontData: FontType.textM,
                                            textColor: .fgSecondary,
                                            alignment: .center)
        let details = detailsFactory.createHeaderActivityDetailsViewModels(
            transactionBase: transaction.base,
            isHideFeeDetails: true,
            tapHandler: nil
        )
        return HeaderActivityDetailsItem(typeText: SubmittedTransaction.title,
                                         typeTransactionImage: R.image.wallet.send(),
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: assetInfo?.icon ?? ""),
                                         firstBalanceText: explanation.attributedString,
                                         details: details)
    }
    
    func headerTransferTransactionViewModel(from transaction: TransferTransaction) -> HeaderActivityDetailsItem {
        let assetInfo = assetManager.assetInfo(for: transaction.tokenId)
        
        let firstBalance = NumberFormatter.historyAmount.holdingAmountString(transaction.amount.decimalValue)
        let text = transaction.transferType == .incoming ? "+ \(firstBalance) \(assetInfo?.symbol ?? "")" : "\(firstBalance) \(assetInfo?.symbol ?? "")"
        let textColor: SoramitsuColor = transaction.transferType == .incoming ? .statusSuccess : .fgPrimary
        let firstBalanceText = SoramitsuTextItem(text: text,
                                                 fontData: FontType.headline3,
                                                 textColor: textColor,
                                                 alignment: .center)
        let isHideFeeDetails = transaction.transferType == .incoming
        let details = detailsFactory.createHeaderActivityDetailsViewModels(
            transactionBase: transaction.base,
            isHideFeeDetails: isHideFeeDetails
        ) { [weak self] in
            self?.networkFeeInfoButtonTapped()
        }
        
        return HeaderActivityDetailsItem(typeText: transaction.transferType.detailsTitle,
                                         typeTransactionImage: transaction.transferType.image,
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: assetInfo?.icon ?? ""),
                                         firstBalanceText: firstBalanceText.attributedString,
                                         details: details)
    }
    
    func claimRewardTransactionViewModel(from transaction: ClaimReward) -> HeaderActivityDetailsItem {
        let assetInfo = assetManager.assetInfo(for: transaction.rewardTokenId)
        
        let firstBalance = NumberFormatter.historyAmount.holdingAmountString(transaction.amount.decimalValue)
        let text = "+ \(firstBalance) \(assetInfo?.symbol ?? "")"
        let firstBalanceText = SoramitsuTextItem(text: text,
                                                 fontData: FontType.headline3,
                                                 textColor: .statusSuccess,
                                                 alignment: .center)
        let details = detailsFactory.createHeaderActivityDetailsViewModels(transactionBase: transaction.base, isHideFeeDetails: false) { [weak self] in
            self?.networkFeeInfoButtonTapped()
        }
        
        return HeaderActivityDetailsItem(typeText: R.string.localizable.demeterClaimedReward(preferredLanguages: .currentLocale),
                                         typeTransactionImage: R.image.wallet.claimStar(),
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: assetInfo?.icon ?? ""),
                                         firstBalanceText: firstBalanceText.attributedString,
                                         details: details)
    }
    
    func farmLiquidityTransactionViewModel(from transaction: FarmLiquidity) -> HeaderActivityDetailsItem {
        let baseAssetInfo = assetManager.assetInfo(for: transaction.firstTokenId)
        let poolAssetInfo = assetManager.assetInfo(for: transaction.secondTokenId)
        
        let firstBalance = NumberFormatter.historyAmount.holdingAmountString(transaction.amount.decimalValue)
        let text = "\(firstBalance) \(baseAssetInfo?.symbol ?? "")-\(poolAssetInfo?.symbol ?? "")"
        let firstBalanceText = SoramitsuTextItem(text: text,
                                                 fontData: FontType.headline3,
                                                 textColor: .fgPrimary,
                                                 alignment: .center)
        let details = detailsFactory.createHeaderActivityDetailsViewModels(transactionBase: transaction.base, isHideFeeDetails: false) { [weak self] in
            self?.networkFeeInfoButtonTapped()
        }
        
        return HeaderActivityDetailsItem(typeText: transaction.type.subtitle,
                                         typeTransactionImage: transaction.type.image,
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: baseAssetInfo?.icon ?? ""),
                                         secondAssetImageViewModel: RemoteSerializer.shared.image(with: poolAssetInfo?.icon ?? ""),
                                         firstBalanceText: firstBalanceText.attributedString,
                                         details: details)
    }
    
    func headerSwapTransactionViewModel(from swap: Swap) -> HeaderActivityDetailsItem {
        let fromAssetInfo = ActivityAssetLookup.pairToken(swap.fromTokenId, lookup: assetManager.assetInfo(for:))
        let toAssetInfo = ActivityAssetLookup.pairToken(swap.toTokenId, lookup: assetManager.assetInfo(for:))

        let formatter = NumberFormatter.historyAmount
        let fromBalance = formatter.holdingAmountString(swap.fromAmount.decimalValue)
        let fromBalanceText = SoramitsuTextItem(text: "\(fromBalance) \(fromAssetInfo?.symbol ?? "")",
                                                fontData: FontType.headline3,
                                                textColor: .fgPrimary,
                                                alignment: .right)
        
        let toBalance = formatter.holdingAmountString(swap.toAmount.decimalValue)
        let toBalanceText = SoramitsuTextItem(text: "\(toBalance) \(toAssetInfo?.symbol ?? "")",
                                              fontData: FontType.headline3,
                                              textColor: .statusSuccess,
                                              alignment: .right)
        
        let details = detailsFactory.createHeaderSwapActivityDetailsViewModels(
            transaction: swap,
            networkFeeTapHandler: { [weak self] in
                self?.networkFeeInfoButtonTapped()
            }, lpFeeTapHandler: { [weak self] in
                self?.swapFeeInfoButtonTapped()
            })
        
        return HeaderActivityDetailsItem(typeText: R.string.localizable.polkaswapSwapped(preferredLanguages: .currentLocale),
                                         typeTransactionImage: PortfolioGlyphs.polkaswapMark,
                                         actionTransactionImage: R.image.wallet.arrow(),
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: fromAssetInfo?.icon ?? ""),
                                         secondAssetImageViewModel: RemoteSerializer.shared.image(with: toAssetInfo?.icon ?? ""),
                                         firstBalanceText: fromBalanceText.attributedString,
                                         secondBalanceText: toBalanceText.attributedString,
                                         details: details)
    }
    
    func headerLiquidityTransactionViewModel(from liquidity: Liquidity) -> HeaderActivityDetailsItem {
        let fromAssetInfo = ActivityAssetLookup.pairToken(liquidity.firstTokenId, lookup: assetManager.assetInfo(for:))
        let toAssetInfo = ActivityAssetLookup.pairToken(liquidity.secondTokenId, lookup: assetManager.assetInfo(for:))
        
        let textColor: SoramitsuColor = liquidity.type == .withdraw ? .statusSuccess : .fgPrimary
        let formatter = NumberFormatter.historyAmount
        let fromBalance = formatter.holdingAmountString(liquidity.firstAmount.decimalValue)
        let fromText = liquidity.type == .withdraw ? "+ \(fromBalance) \(fromAssetInfo?.symbol ?? "")" : "\(fromBalance) \(fromAssetInfo?.symbol ?? "")"
        let fromBalanceText = SoramitsuTextItem(text: fromText,
                                                fontData: FontType.headline3,
                                                textColor: textColor,
                                                alignment: .right)
        
        let toBalance = formatter.holdingAmountString(liquidity.secondAmount.decimalValue)
        let toText = liquidity.type == .withdraw ? "+ \(toBalance) \(toAssetInfo?.symbol ?? "")" : "\(toBalance) \(toAssetInfo?.symbol ?? "")"
        let toBalanceText = SoramitsuTextItem(text: toText,
                                              fontData: FontType.headline3,
                                              textColor: textColor,
                                              alignment: .right)
        
        let details = detailsFactory.createHeaderActivityDetailsViewModels(transactionBase: liquidity.base, isHideFeeDetails: false) { [weak self] in
            self?.networkFeeInfoButtonTapped()
        }
        
        let title = liquidity.type == .add
            ? R.string.localizable.detailsSentToPool(preferredLanguages: .currentLocale)
            : R.string.localizable.detailsReceiveFromPool(preferredLanguages: .currentLocale)
        
        return HeaderActivityDetailsItem(typeText: title,
                                         typeTransactionImage: liquidity.type.image,
                                         actionTransactionImage: R.image.wallet.detailsPlus(),
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: fromAssetInfo?.icon ?? ""),
                                         secondAssetImageViewModel: RemoteSerializer.shared.image(with: toAssetInfo?.icon ?? ""),
                                         firstBalanceText: fromBalanceText.attributedString,
                                         secondBalanceText: toBalanceText.attributedString,
                                         details: details)
    }
    
    func headerBondTransactionViewModel(from bond: ReferralBondTransaction) -> HeaderActivityDetailsItem {
        let assetInfo = assetManager.assetInfo(for: bond.tokenId)
        
        let textColor: SoramitsuColor = bond.type == .unbond ? .statusSuccess : .fgPrimary
        let balance = NumberFormatter.historyAmount.holdingAmountString(bond.amount.decimalValue)
        let text = bond.type == .unbond ? "+ \(balance) \(assetInfo?.symbol ?? "")" : "\(balance) \(assetInfo?.symbol ?? "")"
        let balanceText = SoramitsuTextItem(text: text,
                                            fontData: FontType.headline3,
                                            textColor: textColor,
                                            alignment: .right)
        
        let details = detailsFactory.createHeaderActivityDetailsViewModels(transactionBase: bond.base, isHideFeeDetails: false) { [weak self] in
            self?.networkFeeInfoButtonTapped()
        }
        
        return HeaderActivityDetailsItem(typeText: bond.type.detailsTitle,
                                         typeTransactionImage: bond.type.image,
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: assetInfo?.icon ?? ""),
                                         firstBalanceText: balanceText.attributedString,
                                         details: details)
    }
    
    func headerSetReferrerTransactionViewModel(from setReferrer: SetReferrerTransaction) -> HeaderActivityDetailsItem {
        let assetInfo = assetManager.assetInfo(for: setReferrer.tokenId)
        
        let balance = NumberFormatter.historyAmount.holdingAmountString(setReferrer.base.fee.decimalValue / Decimal(1_000_000_000_000_000_000))
        let xorText = "\(balance) \(assetInfo?.symbol ?? "")"
        let invitationText = R.string.localizable.activityInvitationCount("1", preferredLanguages: .currentLocale)
        let balanceText = SoramitsuTextItem(text: setReferrer.isMyReferrer ? xorText : invitationText,
                                            fontData: FontType.headline3,
                                            textColor: .fgPrimary,
                                            alignment: .right)
        let title = setReferrer.isMyReferrer ? R.string.localizable.referrerSet(preferredLanguages: .currentLocale) : "Referral joined"
        
        let details = detailsFactory.createHeaderActivityDetailsViewModels(transactionBase: setReferrer.base,
                                                                           isHideFeeDetails: true) { [weak self] in
            self?.networkFeeInfoButtonTapped()
        }
        
        return HeaderActivityDetailsItem(typeText: title,
                                         typeTransactionImage: R.image.wallet.send(),
                                         firstAssetImageViewModel: RemoteSerializer.shared.image(with: assetInfo?.icon ?? ""),
                                         firstBalanceText: balanceText.attributedString,
                                         details: details)
    }
    
    private func createDetailsActivityDetailsViewModel(with transaction: Transaction) -> ActivityDetailsItem? {
        if let transferTransaction = transaction as? TransferTransaction {
            return detailsTransferTransactionViewModel(from: transferTransaction)
        }
        
        if let swapTransaction = transaction as? Swap {
            return detailsCommonTransactionViewModel(from: swapTransaction)
        }
        
        if let liquidityTransaction = transaction as? Liquidity {
            return detailsCommonTransactionViewModel(from: liquidityTransaction)
        }
        
        if let bondTransaction = transaction as? ReferralBondTransaction {
            return detailsCommonTransactionViewModel(from: bondTransaction)
        }
        
        if let setReferrerTransaction = transaction as? SetReferrerTransaction {
            return detailsSetReffererTransactionViewModel(from: setReferrerTransaction)
        }
        
        if let transferTransaction = transaction as? ClaimReward {
            return detailsClaimRewardTransactionViewModel(from: transferTransaction)
        }
        
        if let transferTransaction = transaction as? FarmLiquidity {
            return detailsFarmLiquidityTransactionViewModel(from: transferTransaction)
        }

        if let submitted = transaction as? SubmittedTransaction {
            return detailsCommonTransactionViewModel(from: submitted)
        }
        
        return nil
    }
    
    func detailsTransferTransactionViewModel(from transfer: TransferTransaction) -> ActivityDetailsItem {
        var details: [ActivityDetailViewModel] = []
        
        if !transfer.base.txHash.isEmpty {
            let txHash = ActivityDetailViewModel(title: R.string.localizable.transactionHash(preferredLanguages: .currentLocale),
                                                 value: transfer.base.txHash)
            details.append(txHash)
        }

        if !transfer.base.blockHash.isEmpty {
            let blockHash = ActivityDetailViewModel(title: R.string.localizable.blockId(preferredLanguages: .currentLocale),
                                                    value: transfer.base.blockHash)
            details.append(blockHash)
        }
        
        let receiptValue = transfer.transferType == .incoming ? accountAddress : transfer.peer
        let receipt = ActivityDetailViewModel(title: R.string.localizable.commonRecipient(preferredLanguages: .currentLocale),
                                              value: receiptValue)
        details.append(receipt)
        
        let senderValue = transfer.transferType == .incoming ? transfer.peer : accountAddress
        let sender = ActivityDetailViewModel(title: R.string.localizable.commonSender(preferredLanguages: .currentLocale),
                                             value: senderValue)
        details.append(sender)
        
        return ActivityDetailsItem(detailViewModels: details)
    }
    
    func detailsClaimRewardTransactionViewModel(from transfer: ClaimReward) -> ActivityDetailsItem {
        var details: [ActivityDetailViewModel] = []
        
        if !transfer.base.txHash.isEmpty {
            let txHash = ActivityDetailViewModel(title: R.string.localizable.transactionHash(preferredLanguages: .currentLocale),
                                                 value: transfer.base.txHash)
            details.append(txHash)
        }

        if !transfer.base.blockHash.isEmpty {
            let blockHash = ActivityDetailViewModel(title: R.string.localizable.blockId(preferredLanguages: .currentLocale),
                                                    value: transfer.base.blockHash)
            details.append(blockHash)
        }
        
        let receipt = ActivityDetailViewModel(title: R.string.localizable.commonRecipient(preferredLanguages: .currentLocale),
                                              value: transfer.peer)
        details.append(receipt)
        
        return ActivityDetailsItem(detailViewModels: details)
    }
    
    func detailsFarmLiquidityTransactionViewModel(from transfer: FarmLiquidity) -> ActivityDetailsItem {
        var details: [ActivityDetailViewModel] = []
        
        if !transfer.base.txHash.isEmpty {
            let txHash = ActivityDetailViewModel(title: R.string.localizable.transactionHash(preferredLanguages: .currentLocale),
                                                 value: transfer.base.txHash)
            details.append(txHash)
        }

        if !transfer.base.blockHash.isEmpty {
            let blockHash = ActivityDetailViewModel(title: R.string.localizable.blockId(preferredLanguages: .currentLocale),
                                                    value: transfer.base.blockHash)
            details.append(blockHash)
        }
        
        let sender = ActivityDetailViewModel(title: R.string.localizable.commonSender(preferredLanguages: .currentLocale),
                                             value: transfer.sender)
        details.append(sender)
        
        return ActivityDetailsItem(detailViewModels: details)
    }
    
    
    func detailsSetReffererTransactionViewModel(from setReferrer: SetReferrerTransaction) -> ActivityDetailsItem {
        var details: [ActivityDetailViewModel] = []
        
        if !setReferrer.base.txHash.isEmpty {
            let txHash = ActivityDetailViewModel(title: R.string.localizable.transactionHash(preferredLanguages: .currentLocale),
                                                 value: setReferrer.base.txHash)
            details.append(txHash)
        }

        if !setReferrer.base.blockHash.isEmpty {
            let blockHash = ActivityDetailViewModel(title: R.string.localizable.blockId(preferredLanguages: .currentLocale),
                                                    value: setReferrer.base.blockHash)
            details.append(blockHash)
        }
        
        if setReferrer.isMyReferrer {
            let referrer = ActivityDetailViewModel(title: R.string.localizable.historyReferrer(preferredLanguages: .currentLocale),
                                                   value: setReferrer.who)
            details.append(referrer)
            
            let referral = ActivityDetailViewModel(title: R.string.localizable.commonSender(preferredLanguages: .currentLocale),
                                                   value: accountAddress)
            details.append(referral)
        } else {
            let referral = ActivityDetailViewModel(title: R.string.localizable.commonSender(preferredLanguages: .currentLocale),
                                                   value: setReferrer.who)
            details.append(referral)
        }
        
        return ActivityDetailsItem(detailViewModels: details)
    }
    
    func detailsCommonTransactionViewModel(from transaction: Transaction) -> ActivityDetailsItem {
        var details: [ActivityDetailViewModel] = []
        
        if !transaction.base.txHash.isEmpty {
            let txHash = ActivityDetailViewModel(title: R.string.localizable.transactionHash(preferredLanguages: .currentLocale),
                                                 value: transaction.base.txHash)
            details.append(txHash)
        }

        if !transaction.base.blockHash.isEmpty {
            let blockHash = ActivityDetailViewModel(title: R.string.localizable.blockId(preferredLanguages: .currentLocale),
                                                    value: transaction.base.blockHash)
            details.append(blockHash)
        }
        
        let sender = ActivityDetailViewModel(title: R.string.localizable.commonSender(preferredLanguages: .currentLocale),
                                             value: accountAddress)
        details.append(sender)
        
        return ActivityDetailsItem(detailViewModels: details)
    }
}
