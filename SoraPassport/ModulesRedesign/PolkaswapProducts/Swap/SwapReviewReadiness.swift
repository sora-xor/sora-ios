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

/// What a swap has to be paid from, as the swap screen knows it once a quote and its fee have arrived.
/// Whether those funds cover the swap is decided here and nowhere else: Review opens only when
/// `shortfall` is nil, and the line under Review names the shortfall when it is not.
struct SwapFunds: Equatable {
    /// Which amount the owner fixed: the amount sold or the amount received.
    var direction: SwapVariant
    /// The amount in the first field (sold) and in the second (received).
    var sold: Decimal
    var received: Decimal
    /// The slippage limit of the quote: the least received (fixed input) or the most sold (fixed output).
    var limit: Decimal
    /// The network fee, in the fee asset. Zero while it is not known.
    var fee: Decimal
    var sourceBalance: Decimal
    /// False while the balance of the token sold is not known (not read yet, or the read failed). `sourceBalance`
    /// is then no figure at all: nothing is called insufficient on it, and Review stays off.
    var sourceBalanceKnown = true
    var targetBalance: Decimal
    /// False while the balance of the token bought is not known; it counts for the fee when that token pays it.
    var targetBalanceKnown = true
    /// The tokens of the pair and the token fees are paid in; nil while any of them is unknown.
    var tokens: Tokens?
    /// The balance of the fee asset when it is neither token of the pair; nil when it could not be read.
    var feeAssetBalance: Decimal?

    struct Tokens: Equatable {
        var sourceId: String
        var targetId: String
        var feeAssetId: String
        var sourceIsFeeAsset: Bool
        var targetIsFeeAsset: Bool
    }

    enum Shortfall: Equatable {
        /// The quote has no limit that can be signed (it rounds to nothing in its asset).
        case limit
        /// The network fee is not known.
        case fee
        /// There is no amount to sell.
        case amount
        /// The token sold: more is to be sold than is held.
        case source
        /// The token sold: what is held is not known.
        case sourceUnknown
        /// The fee asset: what is held is not known, and the swap alone may not cover the fee.
        case feeAssetUnknown
        /// The pair or the fee asset is not known.
        case tokens
        /// The fee asset: the fee cannot be paid from it, beside or after the swap.
        case feeAsset
    }

    /// The most the swap can take of the token sold.
    var maximumSpend: Decimal {
        direction == .desiredOutput ? limit : sold
    }

    var shortfall: Shortfall? {
        if direction == .desiredOutput, !(limit > 0) { return .limit }
        let maximumSpend = self.maximumSpend
        guard fee > 0 else { return .fee }
        guard maximumSpend > 0 else { return .amount }
        guard sourceBalanceKnown else { return .sourceUnknown }
        guard maximumSpend <= sourceBalance else { return .source }
        guard let tokens else { return .tokens }

        if tokens.sourceIsFeeAsset {
            // The fee comes out of what is left of the token sold.
            return tokens.sourceId == tokens.feeAssetId && maximumSpend + fee <= sourceBalance ? nil : .feeAsset
        }

        if tokens.targetIsFeeAsset {
            // The fee may be paid from what the swap is sure to bring in.
            let guaranteedReceive = direction == .desiredInput ? limit : received
            guard guaranteedReceive > 0 else { return .limit }
            guard tokens.targetId == tokens.feeAssetId else { return .feeAsset }
            if guaranteedReceive >= fee { return nil }
            // An unknown balance is not one that is too small.
            guard targetBalanceKnown else { return .feeAssetUnknown }
            return targetBalance + guaranteedReceive >= fee ? nil : .feeAsset
        }

        guard let feeAssetBalance else { return .feeAssetUnknown }
        guard feeAssetBalance >= fee else { return .feeAsset }
        return nil
    }
}

/// Why Review cannot be used yet. There is always exactly one reason, the first that applies, and the swap
/// screen says it under the button.
enum SwapReviewBlocker: Equatable {
    /// A token of the pair has not been chosen.
    case chooseToken
    /// The same token is on both sides.
    case sameToken
    /// The chain has no route or no market for the pair.
    case noRoute
    /// No amount has been entered.
    case enterAmount
    /// The amount is less than one unit of its token, or its limit rounds to nothing.
    case amountTooSmall
    case invalidPrecision(Int)
    /// The node answered that it cannot quote the pair for this amount.
    case noLiquidity
    /// A quote, or the fee that belongs to it, is on its way.
    case fetchingQuote
    /// The network fee could not be read.
    case feeUnavailable
    /// More of the token sold is needed than is held.
    case insufficientBalance(symbol: String)
    /// What is held of the token sold could not be read: unknown, which is not "too little".
    case balanceUnavailable
    /// The fee asset does not cover the network fee.
    case insufficientFeeBalance(symbol: String)

    /// What the swap screen knows when it decides.
    struct Facts: Equatable {
        var sourceId: String
        var targetId: String
        var sourceSymbol: String
        var feeSymbol: String
        /// The pair was checked and cannot be routed, or its markets were read and there are none.
        var isUnroutable: Bool
        /// The amount the owner fixed (sold or received, by `funds.direction`).
        var enteredAmount: Decimal
        /// The fixed amount converts to a positive whole number of token units.
        var isEnteredAmountRepresentable: Bool
        var enteredPrecision: Int? = nil
        /// The node was asked for this pair and amount and gave no quote.
        var quoteFailed: Bool
        /// A quote for this pair and amount is on screen.
        var hasQuote: Bool
        var funds: SwapFunds
    }

    static func blocker(for facts: Facts) -> SwapReviewBlocker? {
        guard !facts.sourceId.isEmpty, !facts.targetId.isEmpty else { return .chooseToken }
        guard facts.sourceId != facts.targetId else { return .sameToken }
        guard !facts.isUnroutable else { return .noRoute }
        guard facts.enteredAmount > 0 else { return .enterAmount }
        guard facts.isEnteredAmountRepresentable else {
            return facts.enteredPrecision.map(Self.invalidPrecision) ?? .amountTooSmall
        }
        // The amount typed to be sold is known before any quote: more than is held is said at once.
        if facts.funds.direction == .desiredInput, facts.funds.sourceBalanceKnown, facts.funds.sold > facts.funds.sourceBalance {
            return .insufficientBalance(symbol: facts.sourceSymbol)
        }
        guard !facts.quoteFailed else { return .noLiquidity }
        guard facts.hasQuote else { return .fetchingQuote }
        // A limit that rounds to nothing in its token cannot be signed, whatever the funds.
        guard facts.funds.limit > 0 else { return .amountTooSmall }
        switch facts.funds.shortfall {
        case nil:
            return nil
        case .limit:
            return .amountTooSmall
        case .fee:
            return .feeUnavailable
        case .amount:
            return .enterAmount
        case .source:
            return .insufficientBalance(symbol: facts.sourceSymbol)
        case .sourceUnknown, .feeAssetUnknown:
            return .balanceUnavailable
        case .tokens:
            return .chooseToken
        case .feeAsset:
            return .insufficientFeeBalance(symbol: facts.feeSymbol)
        }
    }

    /// The screen is waiting for the node, not for the owner.
    var isWaiting: Bool {
        self == .fetchingQuote
    }

    /// Something the owner cannot fix by typing: shown in the error colour.
    var isProblem: Bool {
        switch self {
        case .chooseToken, .enterAmount, .fetchingQuote:
            return false
        case .sameToken, .noRoute, .amountTooSmall, .invalidPrecision, .noLiquidity, .feeUnavailable, .insufficientBalance,
             .insufficientFeeBalance, .balanceUnavailable:
            return true
        }
    }

    /// The reason in the app's language, as it is written under Review and read by VoiceOver.
    var text: String {
        switch self {
        case .chooseToken:
            return R.string.localizable.chooseToken(preferredLanguages: .currentLocale)
                .replacingOccurrences(of: "\n", with: " ")
        case .sameToken:
            return WalletUX.text("Choose two different tokens")
        case .noRoute, .noLiquidity:
            return R.string.localizable.polkaswapNoSuchPool(preferredLanguages: .currentLocale)
        case .enterAmount:
            return R.string.localizable.commonEnterAmount(preferredLanguages: .currentLocale)
        case .amountTooSmall:
            return WalletUX.text("Amount too small")
        case let .invalidPrecision(precision):
            return WalletUX.decimalLimit(precision)
        case .fetchingQuote:
            return WalletUX.text("Getting a quote…")
        case .feeUnavailable:
            return WalletUX.text("Network fee unavailable")
        case .insufficientBalance(let symbol):
            return R.string.localizable.polkaswapInsufficientBalance(symbol, preferredLanguages: .currentLocale)
        case .balanceUnavailable:
            return WalletUX.text("Balance unavailable")
        case .insufficientFeeBalance(let symbol):
            let reason = R.string.localizable.errorTransactionFeeTitle(preferredLanguages: .currentLocale)
            return symbol.isEmpty ? reason : "\(reason) (\(symbol))"
        }
    }
}
