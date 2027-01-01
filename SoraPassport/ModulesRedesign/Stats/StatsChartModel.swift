// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Accessibility
import Foundation
import SoraUIKit

/// What a chart with its range control shows.
struct StatsChartModel: Equatable {
    /// The range the control stands on.
    let selected: StatsRange
    /// The range the line belongs to: the one before while the chosen one is read.
    let range: StatsRange
    /// Empty while the first read runs.
    let series: ValueSeries

    var isWaiting: Bool { series.points.isEmpty || selected != range }

    var points: [LitLineChart.Point] {
        guard let first = series.points.first, let last = series.points.last, last.time > first.time else { return [] }
        return series.points.map {
            LitLineChart.Point(x: CGFloat(($0.time - first.time) / (last.time - first.time)), value: $0.value,
                               followsHole: $0.followsHole)
        }
    }
}

extension StatsRange {
    private var components: DateComponents {
        switch self {
        case .day: return DateComponents(hour: 24)
        case .week: return DateComponents(day: 7)
        case .month: return DateComponents(day: 30)
        case .year: return DateComponents(year: 1)
        }
    }

    private func text(_ style: DateComponentsFormatter.UnitsStyle, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = style
        formatter.allowedUnits = self == .day ? [.hour] : self == .year ? [.year] : [.day]
        return formatter.string(from: components) ?? rawValue
    }

    /// "24H", "7D", "30D", "1Y", in the app's language.
    func title(locale: Locale = PortfolioFormat.locale) -> String {
        text(.abbreviated, locale: locale).uppercased(with: locale)
    }

    /// "24 hours", "7 days", as VoiceOver says it.
    func spoken(locale: Locale = PortfolioFormat.locale) -> String { text(.full, locale: locale) }
}

/// Dates and figures as the charts write them.
enum StatsFormat {
    private static func date(_ time: TimeInterval, locale: Locale, timeZone: TimeZone = .current,
                             fields: (Date.FormatStyle) -> Date.FormatStyle) -> String {
        guard time.isFinite else { return "—" }
        let style = Date.FormatStyle(locale: locale, calendar: locale.calendar, timeZone: timeZone)
        return Date(timeIntervalSince1970: time).formatted(fields(style))
    }

    /// The moment under the finger.
    static func moment(_ time: TimeInterval, range: StatsRange, locale: Locale = PortfolioFormat.locale) -> String {
        date(time, locale: locale) { style in
            let day = style.month(.abbreviated).day()
            return range.bucket == .hour ? day.hour().minute() : day.year()
        }
    }

    /// Where the line begins.
    static func start(_ time: TimeInterval, range: StatsRange, locale: Locale = PortfolioFormat.locale) -> String {
        date(time, locale: locale) { style in
            switch range {
            case .day: return style.hour().minute()
            case .year: return style.year().month(.abbreviated).day()
            case .week, .month: return style.month(.abbreviated).day()
            }
        }
    }

    static func day(_ time: TimeInterval, timeZone: TimeZone = .current, locale: Locale = PortfolioFormat.locale) -> String {
        date(time, locale: locale, timeZone: timeZone) { $0.month(.abbreviated).day() }
    }

    /// "$2.4K", "$1.32M": for figures that are read at a glance.
    static func compactFiat(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        let (part, unit): (Double, String)
        switch abs(value) {
        case 1_000_000_000...: (part, unit) = (value / 1_000_000_000, "B")
        case 1_000_000...: (part, unit) = (value / 1_000_000, "M")
        case 10_000...: (part, unit) = (value / 1_000, "K")
        default: return PortfolioFormat.fiat(Decimal(value))
        }
        let amount = Decimal(part)
        guard !amount.isNaN else { return "—" }
        return "$" + PortfolioFormat.string(amount, minFraction: 0, maxFraction: abs(part) < 100 ? 2 : 1) + unit
    }

    static func count(_ value: Int) -> String {
        PortfolioFormat.string(Decimal(value), minFraction: 0, maxFraction: 0)
    }

    static func percent(_ relative: Double) -> String {
        let percent = relative * 100
        guard percent.isFinite else { return "—" }
        return PortfolioFormat.signedPercent(Decimal(percent))
    }
}

/// What a line says without being seen.
enum StatsSpeech {
    /// "XOR price, 30 days: +12.4 %. Lowest $0.0031, highest $0.0044."
    static func summary(_ title: String, _ model: StatsChartModel, value: (Double) -> String) -> String {
        let head = "\(title), \(model.range.spoken())"
        guard let low = model.series.low, let high = model.series.high else {
            return head + ". " + R.string.localizable.loading(preferredLanguages: .currentLocale)
        }
        let change = model.series.relativeChange.map { ": " + StatsFormat.percent($0) } ?? ""
        return head + change + ". " + PortfolioStrings.text("Lowest") + " " + value(low) + ", "
            + PortfolioStrings.text("Highest") + " " + value(high)
    }

    /// The line as VoiceOver's audio graph plays it.
    static func graph(_ title: String, _ model: StatsChartModel, value: @escaping (Double) -> String) -> AXChartDescriptor? {
        let points = model.series.points
        guard points.count > 1, let first = points.first, let last = points.last,
              let low = model.series.low, let high = model.series.high, low.nextUp.isFinite else { return nil }
        let range = model.range
        let time = AXNumericDataAxisDescriptor(title: range.spoken(), range: first.time ... last.time, gridlinePositions: []) {
            StatsFormat.moment($0, range: range)
        }
        let amount = AXNumericDataAxisDescriptor(title: title, range: low ... max(high, low.nextUp), gridlinePositions: [],
                                                 valueDescriptionProvider: value)
        let series = AXDataSeriesDescriptor(name: title, isContinuous: true,
                                            dataPoints: points.map { AXDataPoint(x: $0.time, y: $0.value) })
        return AXChartDescriptor(title: title, summary: summary(title, model, value: value), xAxis: time, yAxis: amount,
                                 additionalAxes: [], series: [series])
    }

    /// Bars as VoiceOver's audio graph plays them, one series for each kind.
    static func bars(title: String, days: [String], series: [(name: String, values: [Double])],
                     value: @escaping (Double) -> String) -> AXChartDescriptor? {
        guard days.count > 1, !series.isEmpty else { return nil }
        var highest = 0.0
        for entry in series {
            guard entry.values.count == days.count else { return nil }
            for point in entry.values {
                guard point.isFinite, point >= 0 else { return nil }
                highest = max(highest, point)
            }
        }
        let time = AXNumericDataAxisDescriptor(title: StatsRange.month.spoken(), range: 0 ... Double(days.count - 1),
                                               gridlinePositions: []) { place in
            guard let index = Int(exactly: place.rounded()), days.indices.contains(index) else { return "" }
            return days[index]
        }
        let amount = AXNumericDataAxisDescriptor(title: title, range: 0 ... max(highest, 1), gridlinePositions: [],
                                                 valueDescriptionProvider: value)
        return AXChartDescriptor(title: title, summary: nil, xAxis: time, yAxis: amount, additionalAxes: [],
                                 series: series.map { entry in
                                     AXDataSeriesDescriptor(name: entry.name, isContinuous: false,
                                                            dataPoints: entry.values.enumerated().map { AXDataPoint(x: Double($0), y: $1) })
                                 })
    }
}
