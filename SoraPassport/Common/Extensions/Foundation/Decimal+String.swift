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
import SoraFoundation
import SoraUIKit

extension Decimal {
    // Decimal has at most 39 coefficient digits and an exponent from -128 to 127.
    // Its longest plain spelling is the largest integer (39 + 127 digits).
    private static let maximumAmountWidth = 166
    private static let amountLocale = Locale(identifier: "en_US_POSIX")

    /// Parse a complete, ungrouped, nonnegative user-entered amount without precision loss.
    static func parseLocalizedAmount(_ raw: String, locale: Locale) -> Decimal? {
        var input = raw.unicodeScalars.makeIterator()
        let separator = (locale.decimalSeparator ?? ".").unicodeScalars
        guard let point = separator.first else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(40)
        var hasDigit = false
        var hasPoint = false
        var trailingSpace = false
        var end = 0
        while let scalar = input.next() {
            if scalar.properties.isWhitespace {
                trailingSpace = hasDigit || hasPoint
                continue
            }
            guard !trailingSpace else { return nil }
            if scalar == point {
                guard !hasPoint else { return nil }
                for next in separator.dropFirst() {
                    guard input.next() == next else { return nil }
                }
                hasPoint = true
                if bytes.isEmpty { bytes.append(0x30) }
                bytes.append(0x2E)
                continue
            }

            let digit: UInt8
            if (0x30...0x39).contains(scalar.value) {
                digit = UInt8(scalar.value)
            } else if scalar.properties.numericType == .decimal,
                      let value = Character(scalar).wholeNumberValue {
                digit = 0x30 + UInt8(value)
            } else {
                return nil
            }
            hasDigit = true
            if digit == 0x30 && bytes.isEmpty { continue }
            // Extra fractional zeros are harmless. A later nonzero digit
            // still has to fit, even after an arbitrarily long run of zeros.
            if bytes.count >= maximumAmountWidth {
                if hasPoint && digit == 0x30 { continue }
                return nil
            }
            bytes.append(digit)
            if !hasPoint || digit != 0x30 { end = bytes.count }
        }

        guard hasDigit else { return nil }
        guard end > 0 else { return .zero }
        let canonical = String(decoding: bytes[..<end], as: UTF8.self)
        guard let value = Decimal(string: canonical, locale: amountLocale),
              value.isFinite, value.stringWithPointSeparator == canonical else { return nil }
        return value
    }

    /// Format a transaction value directly from Decimal, keeping every significant fraction digit.
    var transactionAmountText: String {
        formatted(.number.locale(LocalizationManager.shared.selectedLocale).precision(.fractionLength(0...38)))
    }

    /// Editable amounts use the keyboard's decimal separator and no grouping, just like parseLocalizedAmount.
    var transactionInputText: String {
        formatted(.number.locale(.current).grouping(.never).precision(.fractionLength(0...38)))
    }

    var stringWithPointSeparator: String {
        let separator = [NSLocale.Key.decimalSeparator: "."]
        var value = self

        return NSDecimalString(&value, separator)
    }
    
    func reduceScale(to places: Int) -> Decimal {
        // Match the floor rounding used by the fiat formatter. Multiplying and
        // dividing by the same power of ten leaves the original scale intact.
        rounded(with: places, mode: .down)
    }
    
    func formatNumber() -> String {
        let num = abs(self)
        let sign = (self < 0) ? "-" : ""

        switch num {
        case 1_000_000_000...:
            var formatted = num / 1_000_000_000
            formatted = formatted.reduceScale(to: 1)
            let text = NumberFormatter.fiat.stringFromDecimal(formatted) ?? ""
            return "\(sign)\(text)B"

        case 1_000_000...:
            var formatted = num / 1_000_000
            formatted = formatted.reduceScale(to: 1)
            let text = NumberFormatter.fiat.stringFromDecimal(formatted) ?? ""
            return "\(sign)\(text)M"

        case 1_000...:
            var formatted = num / 1_000
            formatted = formatted.reduceScale(to: 1)
            let text = NumberFormatter.fiat.stringFromDecimal(formatted) ?? ""
            return "\(sign)\(text)K"

        case 0...:
            let text = NumberFormatter.fiat.stringFromDecimal(num) ?? ""
            return "\(sign)\(text)"

        default:
            return "\(sign)\(self)"
        }
    }
    
    func assetDetailPriceText() -> String {        
        let formatter = self > 0.01 ? NumberFormatter.fiat : NumberFormatter.cryptoAssets
        
        return "$" + (formatter.stringFromDecimal(self) ?? "")
    }
    
    private static let oneCent = Decimal(sign: .plus, exponent: -2, significand: 1)

    func priceText() -> String {
        guard !isNaN else { return "" }
        guard !isZero else { return "$0" }
        if self > 0 && self < Self.oneCent { return "<$0.01" }

        // Match the wallet's fiat rounding and locale without constructing
        // a new NumberFormatter for every row of a balance refresh.
        let language = LocalizationManager.shared
        let locale = language.isArabic ? Locale.current : language.selectedLocale
        return "$" + formatted(.number.locale(locale).precision(.fractionLength(0...2)).rounded(rule: .down))
    }

    func priceDeltaAttributedText() -> SoramitsuAttributedText? {
        guard let percentText = NumberFormatter.percent.stringFromDecimal(self) else { return nil }

        let deltaColor: SoramitsuColor
        let sign: String
        
        switch self {
        case let x where x < 0:
            sign = ""
            deltaColor = .statusError
        case let x where x == 0:
            sign = ""
            deltaColor = .fgPrimary
        case let x where x > 0:
            sign = "+"
            deltaColor = .statusSuccess
        default:
            sign = ""
            deltaColor = .fgPrimary
        }
        
        let isRTL = LocalizationManager.shared.isRightToLeft
        
        let deltaText = "\(sign)\(percentText)%"
        let deltaTextReversed = "%\(percentText)\(sign)"
        
        let text = isRTL ? deltaTextReversed : deltaText
        let alignment: NSTextAlignment = isRTL ? .left : .right

        let attributes = SoramitsuTextAttributes(fontData: FontType.textBoldXS, textColor: deltaColor, alignment: alignment)
        return SoramitsuTextItem(text: text, attributes: attributes)
    }
}

extension Decimal? {
    func priceText() -> String {
        guard let self else { return "" }
        return self.priceText()
    }
    
    func priceDeltaAttributedText() -> SoramitsuAttributedText? {
        guard let self else { return nil }
        return self.priceDeltaAttributedText()
    }
}
