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

extension TransferInfo {
    var type: TransactionType {
        if let context = self.context,
           let type = context[TransactionContextKeys.transactionType] {
            return TransactionType(rawValue: type) ?? TransactionType.outgoing
        }
        return TransactionType.outgoing
    }

    /// The amounts a swap signs, in the chain units of each asset.
    ///
    /// `amount` is in the source asset, the estimated amount in the
    /// destination asset. Each is scaled by the decimals of its own asset:
    /// the fixed side exactly, the slippage limit to whole units as master
    /// rounds it (minimum received down, maximum sold up). The decimals come
    /// from the caller, which takes them from the account's assets, never
    /// from an assumed 18.
    func amountCall(
        sourcePrecision: Int16,
        destinationPrecision: Int16
    ) -> [SwapVariant: SwapAmount]? {
        guard sourcePrecision >= 0,
              destinationPrecision >= 0,
              WalletAssetPrecision.isPossible(UInt32(sourcePrecision)),
              WalletAssetPrecision.isPossible(UInt32(destinationPrecision)) else {
            return nil
        }
        if type == .swap,
           let context = self.context,
           let raw = context[TransactionContextKeys.desire],
           let desire = SwapVariant(rawValue: raw),
           let estimated =  context[TransactionContextKeys.estimatedAmount],
           let estimatedAmount = AmountDecimal(string: estimated),
           let minMax = context[TransactionContextKeys.minMaxValue],
           let minMaxAmount = AmountDecimal(string: minMax),
           let rawSlippage = context[TransactionContextKeys.slippage],
           let slippage = PolkaswapSlippage(contextValue: rawSlippage) {
            let fixedInput = desire == .desiredInput
            let fixed = fixedInput ? amount.decimalValue : estimatedAmount.decimalValue
            let quote = fixedInput ? estimatedAmount.decimalValue : amount.decimalValue
            let fixedPrecision = fixedInput ? sourcePrecision : destinationPrecision
            let quotePrecision = fixedInput ? destinationPrecision : sourcePrecision
            guard let desired = fixed.exactSubstrateAmount(precision: fixedPrecision),
                  desired.bitWidth <= 128,
                  let limit = slippage.swapLimit(for: quote, precision: quotePrecision, direction: desire),
                  limit.matches(minMaxAmount.decimalValue) else { return nil }
            return [desire: SwapAmount(type: desire, desired: desired, slip: limit.units)]
        }
        return nil
    }
}
