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
import os
import SoraFoundation

extension NumberFormatter {
    static var vote: NumberFormatter {
        let numberFormatter = NumberFormatter()
        numberFormatter.numberStyle = .decimal
        numberFormatter.minimumIntegerDigits = 1
        numberFormatter.maximumFractionDigits = 0
        numberFormatter.minimumFractionDigits = 0
        numberFormatter.roundingMode = .floor
        numberFormatter.usesGroupingSeparator = true
        return numberFormatter
    }

    static var amount: NumberFormatter {
        let numberFormatter = NumberFormatter()
        numberFormatter.numberStyle = .decimal
        numberFormatter.minimumIntegerDigits = 1
        numberFormatter.usesGroupingSeparator = true
        numberFormatter.alwaysShowsDecimalSeparator = false
        return numberFormatter
    }

    // Only display formats are shared. Input fields still get their own mutable formatter.
    private static let twoDigits = WalletNumberFormat.Preset(fractionDigits: 2)
    private static let threeDigits = WalletNumberFormat.Preset(fractionDigits: 3)
    private static let sevenDigits = WalletNumberFormat.Preset(fractionDigits: 7)
    private static let eightDigits = WalletNumberFormat.Preset(fractionDigits: 8)
    private static let fixedAmounts = WalletNumberFormat.Preset(fractionDigits: 3, fixedSeparators: true)
    private static let history = WalletNumberFormat.Preset(fractionDigits: 8)

    static var percent: WalletNumberFormat { twoDigits.localized }
    static var fiat: WalletNumberFormat { twoDigits.localized }
    static var polkaswapBalance: WalletNumberFormat { threeDigits.localized }
    static var holdingAmounts: WalletNumberFormat { threeDigits.localized }
    static var apy: WalletNumberFormat { sevenDigits.localized }
    static var cryptoAssets: WalletNumberFormat { eightDigits.localized }
    static var cryptoAmounts: WalletNumberFormat { fixedAmounts.localized }
    static var historyAmount: WalletNumberFormat { history.format(for: .current) }

    static var reward: NumberFormatter {
        let numberFormatter = NumberFormatter()
        numberFormatter.numberStyle = .currency
        numberFormatter.minimumIntegerDigits = 1
        numberFormatter.maximumFractionDigits = 2
        numberFormatter.minimumFractionDigits = 0
        numberFormatter.roundingMode = .floor
        numberFormatter.alwaysShowsDecimalSeparator = false
        return numberFormatter
    }

    static var poolShare: NumberFormatter {
        let numberFormatter = NumberFormatter()
        numberFormatter.numberStyle = .decimal
        numberFormatter.minimumIntegerDigits = 1
        numberFormatter.maximumFractionDigits = 2
        numberFormatter.minimumFractionDigits = 0
        numberFormatter.roundingMode = .floor
        numberFormatter.alwaysShowsDecimalSeparator = false
        return numberFormatter
    }

    static var anyInteger: NumberFormatter {
        let numberFormatter = NumberFormatter()
        numberFormatter.numberStyle = .decimal
        numberFormatter.minimumIntegerDigits = 1
        numberFormatter.maximumFractionDigits = 0
        numberFormatter.minimumFractionDigits = 0
        numberFormatter.roundingMode = .floor
        numberFormatter.usesGroupingSeparator = true
        return numberFormatter
    }
    
    static func inputedAmoutFormatter(with precision: UInt32) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.roundingMode = .floor
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = Int(precision)
        formatter.roundingMode = .floor
        formatter.usesGroupingSeparator = true
        formatter.alwaysShowsDecimalSeparator = false
        formatter.locale = Locale.current
        return formatter
    }
}

/// A read-only snapshot. A language change replaces the cached value without
/// altering any formatter already in use by a row or a page of activity.
struct WalletNumberFormat: Sendable {
    fileprivate struct Preset: Sendable {
        let fractionDigits: Int
        let fixedSeparators: Bool
        private let cache = OSAllocatedUnfairLock<WalletNumberFormat?>(initialState: nil)

        init(fractionDigits: Int, fixedSeparators: Bool = false) {
            self.fractionDigits = fractionDigits
            self.fixedSeparators = fixedSeparators
        }

        var localized: WalletNumberFormat {
            let language = LocalizationManager.shared.selectedLocalization
            return format(for: language == "ar" ? .current : Locale(identifier: language))
        }

        func format(for locale: Locale) -> WalletNumberFormat {
            cache.withLock { cached in
                if let cached, cached.locale == locale { return cached }
                let format = WalletNumberFormat(preset: self, locale: locale)
                cached = format
                return format
            }
        }
    }

    private let formatter: NumberFormatter
    private let locale: Locale
    let smallestAmountStep: Decimal

    private init(preset: Preset, locale: Locale) {
        self.locale = locale
        let formatter = NumberFormatter.amount
        formatter.roundingMode = .floor
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = preset.fractionDigits
        if preset.fixedSeparators {
            formatter.groupingSeparator = ","
            formatter.decimalSeparator = "."
        }
        formatter.locale = locale
        self.formatter = formatter
        smallestAmountStep = Decimal(sign: .plus, exponent: -preset.fractionDigits, significand: 1)
    }

    func string(from value: NSNumber) -> String? {
        formatter.string(from: value)
    }

    func stringFromDecimal(_ value: Decimal) -> String? {
        formatter.stringFromDecimal(value)
    }

    /// A token amount as this formatter writes it, except that a positive amount below its smallest
    /// step reads "<0.001" (in the formatter's own digits and separator, see `AmountThreshold`)
    /// instead of a "0" that would say the holding is empty. Zero stays "0".
    func holdingAmountString(_ value: Decimal) -> String {
        let step = smallestAmountStep
        if value > 0, value < step {
            return AmountThreshold.written(step: stringFromDecimal(step) ?? "")
        }
        return stringFromDecimal(value) ?? ""
    }
}
