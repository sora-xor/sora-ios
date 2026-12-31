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
import BigInt

protocol SwapQuoteConverterProtocol {
    func createAmounts(fromAsset: AssetInfo, toAsset: AssetInfo, params: PolkaswapMainInteractorQuoteParams, quote: SwapValues) -> SwapQuoteAmounts?
}

/// The two amounts of a quote, in decimal units.
///
/// `fromAmount` is the amount the user entered and `toAmount` is the amount
/// the node quoted for it. With a fixed input the entered amount is in the
/// source asset and the quote in the destination asset. With a fixed output
/// it is the other way round: the user entered the amount to receive, and the
/// quote is the amount of the source asset it costs.
struct SwapQuoteAmounts: Equatable {
    let fromAmount: Decimal
    let toAmount: Decimal
    /// The decimals of the source and the destination asset the raw amounts
    /// were scaled by; nil for amounts that were not decoded from a quote.
    /// A review hands them to the signer, which signs only when the decimals
    /// it scales by are the same.
    let sourcePrecision: Int16?
    let destinationPrecision: Int16?

    init(fromAmount: Decimal, toAmount: Decimal, sourcePrecision: Int16? = nil, destinationPrecision: Int16? = nil) {
        self.fromAmount = fromAmount
        self.toAmount = toAmount
        self.sourcePrecision = sourcePrecision
        self.destinationPrecision = destinationPrecision
    }
}

extension SwapQuoteAmounts {
    /// The slippage limit of this quote as it is signed: the least received
    /// in whole units of the destination asset (fixed input), or the most
    /// sold in whole units of the source asset (fixed output). The swap
    /// screen, its details and the review all take the limit from here, with
    /// the decimals the quote was decoded with; the assets serve amounts that
    /// carry none.
    func slippageLimit(_ slippage: PolkaswapSlippage,
                       direction: SwapVariant,
                       fromAsset: AssetInfo?,
                       toAsset: AssetInfo?) -> Decimal {
        switch direction {
        case .desiredInput:
            let precision = destinationPrecision ?? toAsset.map { Int16(clamping: $0.precision) }
            return precision.map { slippage.minimumAmount(for: toAmount, precision: $0) }
                ?? slippage.minimumAmount(for: toAmount)
        case .desiredOutput:
            let precision = sourcePrecision ?? fromAsset.map { Int16(clamping: $0.precision) }
            return precision.map { slippage.maximumAmount(for: toAmount, precision: $0) }
                ?? slippage.maximumAmount(for: toAmount)
        }
    }
}

/// Only round to the quoted asset's indivisible units. All significant digits survive formatting.
enum SwapAmountText {
    static func string(_ value: Decimal, precision: Int, roundingUp: Bool) -> String {
        value.rounded(with: precision, mode: roundingUp ? .up : .down).transactionAmountText
    }
}

extension SwapValues {
    /// Change in the receive-per-pay rate relative to the same route without price impact.
    func priceImpactPercent(_ direction: SwapVariant) -> Decimal? {
        func raw(_ text: String) -> Decimal? {
            guard text.utf8.count <= 39, text.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = BigUInt(text), value > 0, value.bitWidth <= 128 else { return nil }
            return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))
        }
        guard let amountWithoutImpact, let reference = raw(amountWithoutImpact), let actual = raw(amount) else { return nil }
        let rate = direction == .desiredInput ? actual / reference : reference / actual
        return (rate - 1) * 100
    }
}

class SwapQuoteAmountsFactory: SwapQuoteConverterProtocol {
    func createAmounts(fromAsset: AssetInfo, toAsset: AssetInfo, params: PolkaswapMainInteractorQuoteParams, quote: SwapValues) -> SwapQuoteAmounts? {
        // Each raw amount is scaled by the decimals of the asset it is in.
        // Scaling a fixed output by the source asset's decimals would show,
        // review and sign another quantity whenever the two assets differ.
        let enteredAsset = params.swapVariant == .desiredInput ? fromAsset : toAsset
        let quotedAsset = params.swapVariant == .desiredInput ? toAsset : fromAsset

        guard
            WalletAssetPrecision.isPossible(enteredAsset.precision),
            WalletAssetPrecision.isPossible(quotedAsset.precision),
            let enteredPrecision = Int16(exactly: enteredAsset.precision),
            let quotedPrecision = Int16(exactly: quotedAsset.precision),
            let enteredAmountBig = BigUInt(params.amount),
            let quotedAmountBig = BigUInt(quote.amount),
            enteredAmountBig.bitWidth <= 128, quotedAmountBig.bitWidth <= 128,
            let enteredAmount = Decimal.fromSubstrateAmount(enteredAmountBig, precision: enteredPrecision),
            let quotedAmount = Decimal.fromSubstrateAmount(quotedAmountBig, precision: quotedPrecision),
            enteredAmount.toSubstrateAmount(precision: enteredPrecision) == enteredAmountBig,
            quotedAmount.toSubstrateAmount(precision: quotedPrecision) == quotedAmountBig else {
                return nil
        }

        let fixedInput = params.swapVariant == .desiredInput
        return SwapQuoteAmounts(fromAmount: enteredAmount,
                                toAmount: quotedAmount,
                                sourcePrecision: fixedInput ? enteredPrecision : quotedPrecision,
                                destinationPrecision: fixedInput ? quotedPrecision : enteredPrecision)
    }
}
