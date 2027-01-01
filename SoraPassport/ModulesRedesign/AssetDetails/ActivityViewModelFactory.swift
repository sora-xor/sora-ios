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

import SoraUIKit
import UIKit
import SoraFoundation

protocol ActivityViewModelFactoryProtocol {
    var currentDate: Date? { get set }
    func createActivityViewModels(with transactions: [Transaction],
                                  tapHandler: @escaping (Transaction) -> Void) -> [ActivitySection]
    func createActivityShimmerModels() -> [ActivitySection]
    func createActivityViewModel(with transaction: Transaction) -> ActivityContentViewModel?
}

final class ActivityViewModelFactory {
    private let symbols: [String: String]
    private let feeAssetID: String?
    private let assetManager: AssetManagerProtocol
    var currentDate: Date?

    init(walletAssets: [AssetInfo], assetManager: AssetManagerProtocol) {
        // Preserve the first match even when a saved catalogue has duplicate IDs.
        symbols = Dictionary(walletAssets.lazy.map { ($0.identifier, $0.symbol) },
                             uniquingKeysWith: { first, _ in first })
        feeAssetID = walletAssets.first(where: \.isFeeAsset)?.identifier
        self.assetManager = assetManager
    }

    private func makeRows() -> ActivityRows {
        ActivityRows(symbols: symbols, feeAssetID: feeAssetID, assetManager: assetManager)
    }
}

extension ActivityViewModelFactory: ActivityViewModelFactoryProtocol {
    func createActivityViewModels(with transactions: [Transaction],
                                  tapHandler: @escaping (Transaction) -> Void) -> [ActivitySection] {
        guard !transactions.isEmpty else { return [] }
        let rows = makeRows()
        let calendar = Calendar.current
        let formatter = DateFormatter.activityDate
        var sections: [ActivitySection] = []
        var day: Date?
        var items: [ActivitySectionItem] = []

        func finishDay() {
            guard !items.isEmpty else { return }
            sections.append(ActivitySection(date: day.map { formatter.string(from: $0) }, items: items))
            items = []
        }

        for transaction in transactions {
            guard let model = rows.createActivityViewModel(with: transaction) else { continue }
            let date = transaction.base.activityDate
            let nextDay = date.map { calendar.startOfDay(for: $0) }
            if day != nextDay {
                finishDay()
                day = nextDay
            }
            currentDate = date
            let item = ActivityItem(model: model)
            item.handler = { tapHandler(transaction) }
            items.append(.activity(item))
        }

        finishDay()
        return sections
    }

    func createActivityViewModel(with transaction: Transaction) -> ActivityContentViewModel? {
        makeRows().createActivityViewModel(with: transaction)
    }

    func createActivityShimmerModels() -> [ActivitySection] {
        let shimmerItems: [ActivitySectionItem] = (1...20).map { index in
            let model = ActivityContentViewModel(txHash: "\(index)")
            let item = ActivityItem(model: model)
            return .activity(item)
        }

        let spaceSection = ActivitySection(items: [.space(SoramitsuTableViewSpacerItem(space: 24,
                                                                                 radius: .extraLarge,
                                                                                 mask: .top))])

        let shimmerSection = ActivitySection(date: DateFormatter.activityDate.string(from: Date()),
                                             items: shimmerItems)

        return [spaceSection, shimmerSection]
    }
}

/// Scoped to a single page so new icons, metadata and language changes are picked up on the next read.
private final class ActivityRows {
    private struct Token {
        let symbol: String
        let image: UIImage?
    }

    private let symbols: [String: String]
    private let feeAssetID: String?
    private let assetManager: AssetManagerProtocol
    private var tokens: [String: Token] = [:]
    private let isRTL = LocalizationManager.shared.isRightToLeft
    private lazy var amounts = NumberFormatter.cryptoAmounts
    private lazy var swapImage = PortfolioGlyphs.polkaswapMark

    init(symbols: [String: String], feeAssetID: String?, assetManager: AssetManagerProtocol) {
        self.symbols = symbols
        self.feeAssetID = feeAssetID
        self.assetManager = assetManager
    }

    private func pairToken(_ id: String) -> Token? {
        ActivityAssetLookup.pairToken(id) { self.token($0) }
    }

    private func token(_ id: String, requireListed: Bool = true) -> Token? {
        guard !id.isEmpty else { return nil }
        let symbol = symbols[id]
        guard symbol != nil || !requireListed else { return nil }
        if let cached = tokens[id] { return cached }
        let info = assetManager.assetInfo(for: id)
        let image = info?.icon.flatMap { $0.isEmpty ? nil : RemoteSerializer.shared.image(with: $0) }
        let result = Token(symbol: info?.symbol ?? symbol ?? "", image: image)
        tokens[id] = result
        return result
    }

    private func balance(_ amount: Decimal, symbol: String, credit: Bool = false,
                         color: SoramitsuColor = .fgPrimary) -> SoramitsuTextItem {
        let value = amounts.holdingAmountString(amount)
        let text = isRTL ? "\(symbol) \(value)" + (credit ? " +" : "")
                         : (credit ? "+ " : "") + "\(value) \(symbol)"
        return SoramitsuTextItem(text: text, fontData: FontType.textM, textColor: credit ? .statusSuccess : color,
                                 alignment: isRTL ? .left : .right)
    }

    func createActivityViewModel(with transaction: Transaction) -> ActivityContentViewModel? {
        if let transferTransaction = transaction as? TransferTransaction {
            return transferTransactionViewModel(from: transferTransaction)
        }

        if let swapTransaction = transaction as? Swap {
            return swapTransactionViewModel(from: swapTransaction)
        }

        if let liquidityTransaction = transaction as? Liquidity {
            return liquidityTransactionViewModel(from: liquidityTransaction)
        }

        if let bondTransaction = transaction as? ReferralBondTransaction {
            return bondTransactionViewModel(from: bondTransaction)
        }

        if let setReferrerTransaction = transaction as? SetReferrerTransaction {
            return setReferrerTransactionViewModel(from: setReferrerTransaction)
        }

        if let claimRewardTransaction = transaction as? ClaimReward {
            return claimRewardTransactionViewModel(from: claimRewardTransaction)
        }

        if let farmLiquidity = transaction as? FarmLiquidity {
            return farmLiquidityTransactionViewModel(from: farmLiquidity)
        }

        if let submitted = transaction as? SubmittedTransaction {
            return submittedTransactionViewModel(from: submitted)
        }

        return nil
    }

    /// A sent transaction known only from the app's own journal: what it
    /// is and what became of it. The journal does not keep amounts, so the
    /// row shows none; the network's fee token stands for the network.
    func submittedTransactionViewModel(from transaction: SubmittedTransaction) -> ActivityContentViewModel {
        let feeAsset = feeAssetID.flatMap { token($0) }
        return ActivityContentViewModel(txHash: transaction.base.txHash,
                                        title: SubmittedTransaction.title,
                                        subtitle: transaction.outcome.explanation,
                                        typeTransactionImage: R.image.wallet.send(),
                                        firstAssetImageViewModel: feeAsset?.image,
                                        fiatText: "",
                                        status: transaction.base.status)
    }

    func transferTransactionViewModel(from transaction: TransferTransaction) -> ActivityContentViewModel {
        let asset = token(transaction.tokenId)
        let firstBalanceText = balance(transaction.amount.decimalValue, symbol: asset?.symbol ?? "",
                                       credit: transaction.transferType == .incoming)
        return ActivityContentViewModel(txHash: transaction.base.txHash,
                                        title: transaction.transferType.title,
                                        subtitle: transaction.peer,
                                        typeTransactionImage: transaction.transferType.image,
                                        firstAssetImageViewModel: asset?.image,
                                        firstBalanceText: firstBalanceText,
                                        fiatText: "",
                                        status: transaction.base.status)
    }

    func swapTransactionViewModel(from swap: Swap) -> ActivityContentViewModel {
        let fromAsset = pairToken(swap.fromTokenId)
        let toAsset = pairToken(swap.toTokenId)
        let fromBalanceText = balance(swap.fromAmount.decimalValue, symbol: fromAsset?.symbol ?? "")
        let arrowText = SoramitsuTextItem(text: isRTL ? " ← " : " → ",
                                                fontData: FontType.textM,
                                                textColor: .fgPrimary,
                                                alignment: isRTL ? .left : .right)

        let toBalanceText = balance(swap.toAmount.decimalValue, symbol: toAsset?.symbol ?? "", color: .statusSuccess)
        let balanceText: SoramitsuAttributedText = isRTL ? [ toBalanceText, arrowText, fromBalanceText ] : [ fromBalanceText, arrowText, toBalanceText ]

        let subtitle = isRTL ? "\(toAsset?.symbol ?? "") ← \(fromAsset?.symbol ?? "")" : "\(fromAsset?.symbol ?? "") → \(toAsset?.symbol ?? "")"

        return ActivityContentViewModel(txHash: swap.base.txHash,
                                        title: R.string.localizable.polkaswapSwapped(preferredLanguages: .currentLocale),
                                        subtitle: subtitle,
                                        typeTransactionImage: swapImage,
                                        firstAssetImageViewModel: fromAsset?.image,
                                        secondAssetImageViewModel: toAsset?.image,
                                        firstBalanceText: balanceText,
                                        fiatText: "",
                                        status: swap.base.status,
                                        isNeedTwoImage: true)
    }

    func liquidityTransactionViewModel(from liquidity: Liquidity) -> ActivityContentViewModel {
        let fromAsset = pairToken(liquidity.firstTokenId)
        let toAsset = pairToken(liquidity.secondTokenId)
        let credit = liquidity.type == .withdraw
        let textColor: SoramitsuColor = credit ? .statusSuccess : .fgPrimary
        let fromBalanceText = balance(liquidity.firstAmount.decimalValue, symbol: fromAsset?.symbol ?? "", credit: credit)
        let slashText = SoramitsuTextItem(text: " / ",
                                                fontData: FontType.textM,
                                                textColor: textColor,
                                                alignment: isRTL ? .left : .right)

        let toBalanceText = balance(liquidity.secondAmount.decimalValue, symbol: toAsset?.symbol ?? "", credit: credit)
        let balanceText: SoramitsuAttributedText = isRTL ? [ toBalanceText, slashText, fromBalanceText ] : [ fromBalanceText, slashText, toBalanceText ]

        let title = R.string.localizable.activityPoolTitle(preferredLanguages: .currentLocale)
        let subtitle = isRTL ? "\(toAsset?.symbol ?? "") / \(fromAsset?.symbol ?? "")" : "\(fromAsset?.symbol ?? "") / \(toAsset?.symbol ?? "")"

        return ActivityContentViewModel(txHash: liquidity.base.txHash,
                                        title: title,
                                        subtitle: subtitle,
                                        typeTransactionImage: liquidity.type.image,
                                        firstAssetImageViewModel: fromAsset?.image,
                                        secondAssetImageViewModel: toAsset?.image,
                                        firstBalanceText: balanceText,
                                        fiatText: "",
                                        status: liquidity.base.status,
                                        isNeedTwoImage: true)
    }

    func bondTransactionViewModel(from bond: ReferralBondTransaction) -> ActivityContentViewModel {
        let asset = token(bond.tokenId, requireListed: false)
        let balanceText = balance(bond.amount.decimalValue, symbol: asset?.symbol ?? "", credit: bond.type == .unbond)
        return ActivityContentViewModel(txHash: bond.base.txHash,
                                        title: bond.type.detailsTitle,
                                        subtitle: SelectedWalletSettings.shared.currentAccount?.address ?? "",
                                        typeTransactionImage: bond.type.image,
                                        firstAssetImageViewModel: asset?.image,
                                        firstBalanceText: balanceText,
                                        fiatText: "",
                                        status: bond.base.status,
                                        isNeedTwoImage: false)
    }

    func setReferrerTransactionViewModel(from setReferrer: SetReferrerTransaction) -> ActivityContentViewModel {
        let asset = token(setReferrer.tokenId, requireListed: false)
        let invitationText = R.string.localizable.activityInvitationCount("1", preferredLanguages: .currentLocale)
        let balanceText = SoramitsuTextItem(text: setReferrer.isMyReferrer ? "--" : invitationText,
                                            fontData: FontType.textM,
                                            textColor: .fgPrimary,
                                            alignment: isRTL ? .left : .right)
        let title = setReferrer.isMyReferrer ? R.string.localizable.referrerSet(preferredLanguages: .currentLocale) : WalletUX.text("Referral joined")
        let subtitle = setReferrer.isMyReferrer ? SelectedWalletSettings.shared.currentAccount?.address ?? "" : setReferrer.who
        return ActivityContentViewModel(txHash: setReferrer.base.txHash,
                                        title: title,
                                        subtitle: subtitle,
                                        typeTransactionImage: R.image.wallet.send(),
                                        firstAssetImageViewModel: asset?.image,
                                        firstBalanceText: balanceText,
                                        fiatText: "",
                                        status: setReferrer.base.status,
                                        isNeedTwoImage: false)
    }

    func claimRewardTransactionViewModel(from transaction: ClaimReward) -> ActivityContentViewModel {
        let asset = token(transaction.rewardTokenId)
        let firstBalanceText = balance(transaction.amount.decimalValue, symbol: asset?.symbol ?? "", credit: true)
        return ActivityContentViewModel(txHash: transaction.base.txHash,
                                        title: R.string.localizable.demeterClaimedReward(preferredLanguages: .currentLocale),
                                        subtitle: R.string.localizable.exploreDemeterTitle(preferredLanguages: .currentLocale),
                                        typeTransactionImage: R.image.wallet.claimStar(),
                                        firstAssetImageViewModel: asset?.image,
                                        firstBalanceText: firstBalanceText,
                                        fiatText: "",
                                        status: transaction.base.status)
    }

    func farmLiquidityTransactionViewModel(from transaction: FarmLiquidity) -> ActivityContentViewModel {
        let baseAsset = token(transaction.firstTokenId)
        let poolAsset = token(transaction.secondTokenId)
        let pair = isRTL ? "\(poolAsset?.symbol ?? "")-\(baseAsset?.symbol ?? "")"
                         : "\(baseAsset?.symbol ?? "")-\(poolAsset?.symbol ?? "")"
        let firstBalanceText = balance(transaction.amount.decimalValue, symbol: pair)
        return ActivityContentViewModel(txHash: transaction.base.txHash,
                                        title: transaction.type.subtitle,
                                        subtitle: R.string.localizable.exploreDemeterTitle(preferredLanguages: .currentLocale),
                                        typeTransactionImage: transaction.type.image,
                                        firstAssetImageViewModel: baseAsset?.image,
                                        secondAssetImageViewModel: poolAsset?.image,
                                        firstBalanceText: firstBalanceText,
                                        fiatText: "",
                                        status: transaction.base.status,
                                        isNeedTwoImage: true)
    }
}
