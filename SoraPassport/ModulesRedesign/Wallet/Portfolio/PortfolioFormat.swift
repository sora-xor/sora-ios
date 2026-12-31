// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Number formatting of the portfolio surfaces. The app shows USD with a "$" prefix everywhere,
/// so the portfolio does too ("the app's selected fiat currency").
enum PortfolioFormat {
    private static let localeLock = NSLock()
    private static var selectedLocale = Locale.current
    private static let halfCent = Decimal(sign: .plus, exponent: -3, significand: 5)

    static var locale: Locale {
        get { localeLock.withLock { selectedLocale } }
        set { localeLock.withLock { selectedLocale = newValue } }
    }

    // Foundation reuses identical format styles. Keep the locale and precision
    // on each value so a language change cannot mutate an in-use formatter.
    static func string(_ value: Decimal, minFraction: Int, maxFraction: Int, locale: Locale = PortfolioFormat.locale) -> String {
        guard !value.isNaN, minFraction >= 0, maxFraction >= minFraction else { return "—" }
        return value.formatted(.number.locale(locale)
            .precision(.fractionLength(minFraction...maxFraction))
            .rounded(rule: .toNearestOrEven))
    }

    /// Digits without grouping, for an editable field.
    static func plain(_ value: Decimal, maxFraction: Int, locale: Locale) -> String {
        guard !value.isNaN else { return "" }
        // Truncate before formatting so Max cannot round above the balance.
        // Keep the entire amount as Decimal, including integers above 2^53.
        var input = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &input, min(max(0, maxFraction), 128), value < 0 ? .up : .down)
        return rounded.formatted(.number.locale(locale).grouping(.never)
            .precision(.fractionLength(0...max(0, -rounded.exponent))))
    }

    /// Editable amounts are ungrouped, as produced by `plain`. Reject the whole
    /// input when it is malformed or cannot be represented exactly by Decimal.
    static func parseAmount(_ raw: String, locale: Locale) -> Decimal? {
        Decimal.parseLocalizedAmount(raw, locale: locale)
    }

    /// "$12,480.55" (always cents). Below one cent but above zero: "<$0.01".
    static func fiat(_ value: Decimal) -> String {
        fiat(value, locale: locale)
    }

    private static func fiat(_ value: Decimal, locale: Locale) -> String {
        guard !value.isNaN else { return "—" }
        if value > 0 && value <= halfCent { return "<$0.01" }
        return "$" + string(value, minFraction: 2, maxFraction: 2, locale: locale)
    }

    /// The hero total split into whole part and cents: ("$12,480", ".55").
    static func fiatParts(_ value: Decimal) -> (whole: String, fraction: String) {
        let locale = Self.locale
        let text = fiat(value, locale: locale)
        let separator = locale.decimalSeparator ?? "."
        guard !text.hasPrefix("<"), let range = text.range(of: separator, options: .backwards) else {
            return (text, "")
        }
        return (String(text[..<range.lowerBound]), String(text[range.lowerBound...]))
    }

    /// Signed fiat change: "+$148.20", "−$12.00".
    static func signedFiat(_ value: Decimal) -> String {
        guard !value.isNaN else { return "—" }
        let sign = value < 0 ? "−" : "+"
        return sign + fiat(abs(value))
    }

    /// Signed percent with up to two decimals: "+1.2%", "−0.8%".
    static func signedPercent(_ value: Decimal) -> String {
        guard !value.isNaN else { return "—" }
        let sign = value < 0 ? "−" : "+"
        return sign + string(abs(value), minFraction: 0, maxFraction: abs(value) < 10 ? 2 : 1) + "%"
    }

    /// The most fraction digits an amount is written with (amounts below one).
    static let amountMaxFraction = 6

    /// The smallest positive amount written as other than zero: 0.000001.
    static var smallestAmountStep: Decimal {
        Decimal(sign: .plus, exponent: -amountMaxFraction, significand: 1)
    }

    /// Token amounts: up to six decimals below one, four below a thousand, two below a million,
    /// grouping always. A positive amount below the smallest step reads "<0.000001" (in the
    /// locale's separator), never "0", which would say the holding is empty; zero stays "0".
    /// Holdings with a negative amount never reach a row (`PortfolioAggregator.scopedHoldings`).
    static func amount(_ value: Decimal) -> String {
        if value > 0, value < smallestAmountStep {
            return AmountThreshold.written(step: string(smallestAmountStep, minFraction: amountMaxFraction,
                                                        maxFraction: amountMaxFraction))
        }
        let magnitude = abs(value)
        let digits: Int
        switch magnitude {
        case 0: digits = 0
        case ..<1: digits = amountMaxFraction
        case ..<1_000: digits = 4
        case ..<1_000_000: digits = 2
        default: digits = 0
        }
        return string(value, minFraction: 0, maxFraction: digits)
    }

    static func amount(_ value: Decimal, symbol: String) -> String {
        amount(value) + " " + symbol
    }

    /// Whole percent of a 0...1 share; "<1%" for a sliver.
    static func share(_ share: Decimal) -> String {
        let percent = share * 100
        guard !percent.isNaN else { return "—" }
        if percent > 0 && percent < 1 { return "<1%" }
        return string(percent, minFraction: 0, maxFraction: 0) + "%"
    }

    /// The change is flat when it rounds to 0.00 %.
    static func isFlat(_ percent: Decimal?) -> Bool {
        guard let percent, !percent.isNaN else { return true }
        return abs(percent) <= halfCent
    }

    /// A short address for rows: "cnTQ1k…X9wd".
    static func shortAddress(_ address: String) -> String {
        guard address.count > 12 else { return address }
        return String(address.prefix(6)) + "…" + String(address.suffix(4))
    }
}
