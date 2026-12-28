// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Accessibility
import SoraUIKit
import UIKit

extension ActivityStatistics.Kind {
    /// Told apart with any colour vision, and named next to a count wherever they are used.
    var color: UIColor {
        switch self {
        case .sent: return Lit.lacquerRed
        case .received: return UIColor(red: 0x10 / 255, green: 0x9A / 255, blue: 0x90 / 255, alpha: 1)
        case .swapped: return UIColor(red: 0x2C / 255, green: 0x52 / 255, blue: 0xB4 / 255, alpha: 1)
        case .other: return UIColor(red: 0x8A / 255, green: 0x84 / 255, blue: 0x7A / 255, alpha: 1)
        }
    }

    var name: String {
        switch self {
        case .sent: return R.string.localizable.commonSent(preferredLanguages: .currentLocale)
        case .received: return R.string.localizable.commonReceived(preferredLanguages: .currentLocale)
        case .swapped: return R.string.localizable.polkaswapSwapped(preferredLanguages: .currentLocale)
        case .other: return PortfolioStrings.text("Other")
        }
    }
}

/// On top of the Activity list: how much went on, what it cost and what it was, day by day.
final class ActivityStatsCard: UIView {
    private let titleLabel = UILabel.portfolio(FontType.headline2, .headline, lines: 0, maximum: 30)
    private let count = StatsFigureView()
    private let fees = StatsFigureView()
    private lazy var figures = UIStackView(arrangedSubviews: [count, fees])
    private let bars = LitBarChart()
    private var legend: [ActivityStatistics.Kind: LegendItem] = [:]
    private let legendGrid = UIStackView()
    private(set) var statistics: ActivityStatistics?

    init() {
        super.init(frame: .zero)
        titleLabel.accessibilityTraits = .header
        figures.spacing = 12
        figures.distribution = .fillEqually
        figures.alignment = .top
        legendGrid.axis = .vertical
        legendGrid.spacing = 8
        let kinds = ActivityStatistics.Kind.allCases
        for pair in [kinds.prefix(2), kinds.suffix(2)] {
            let row = UIStackView(arrangedSubviews: pair.map { kind in
                let item = LegendItem(color: kind.color)
                legend[kind] = item
                return item
            })
            row.spacing = 24
            row.distribution = .fillEqually
            legendGrid.addArrangedSubview(row)
        }
        let stack = UIStackView(arrangedSubviews: [titleLabel, figures, bars, legendGrid])
        stack.axis = .vertical
        stack.spacing = 14
        stack.setCustomSpacing(18, after: figures)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20)
        let trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -24)
        // The table gives its header a size of its own before the card has been measured.
        [bottom, trailing].forEach { $0.priority = .required - 1 }
        NSLayoutConstraint.activate([
            bars.heightAnchor.constraint(equalToConstant: 56),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            trailing, bottom
        ])
        bars.onSelect = { [weak self] index in self?.showFigures(day: index, animated: index == nil) }
        bars.chartDescription = { [weak self] in self?.graph() }
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyTheme() {
        backgroundColor = SoramitsuUI.shared.theme.palette.color(.bgSurface)
        titleLabel.textColor = PortfolioTheme.textPrimary
        [count, fees].forEach { $0.applyTheme() }
        legend.values.forEach { $0.applyTheme() }
        layoutForContentSize()
    }

    func show(_ newStatistics: ActivityStatistics, animated: Bool) {
        statistics = newStatistics
        let days = newStatistics.days
        bars.set(days.enumerated().map { index, day in
            LitBarChart.Bar(parts: ActivityStatistics.Kind.allCases.map {
                .init(value: Double(day.counts[$0] ?? 0), color: $0.color)
            }, isPartial: index == days.count - 1)
        }, animated: animated)
        bars.accessibilityLabel = PortfolioStrings.text("Transactions") + ", " + title(of: newStatistics)
        showFigures(day: nil, animated: animated)
    }

    /// "Last 30 days", or the dates while the list does not go back that far or does not come up to today.
    private func title(of statistics: ActivityStatistics) -> String {
        guard let first = statistics.days.first?.start, let last = statistics.days.last?.start,
              !statistics.isWhole || !Calendar.current.isDateInToday(last) else {
            return PortfolioStrings.text("Last 30 days")
        }
        let formatter = DateIntervalFormatter()
        formatter.locale = PortfolioFormat.locale
        formatter.dateTemplate = "MMMd"
        return formatter.string(from: first, to: last)
    }

    private func showFigures(day index: Int?, animated: Bool) {
        guard let statistics else { return }
        let day = index.flatMap { statistics.days.indices.contains($0) ? statistics.days[$0] : nil }
        titleLabel.text = day.map { StatsFormat.day($0.start.timeIntervalSince1970) } ?? title(of: statistics)
        count.show(PortfolioStrings.text("Transactions"), StatsFormat.count(day?.total ?? statistics.count), animated: animated)
        let cost = day == nil ? statistics.fees : day?.fees
        fees.show(PortfolioStrings.text("Network fees"), cost.map { PortfolioFormat.amount($0, symbol: "XOR") }, animated: animated)
        for (kind, item) in legend {
            item.show(kind.name, day?.counts[kind] ?? (day == nil ? statistics.count(kind) : 0))
        }
    }

    private func graph() -> AXChartDescriptor? {
        guard let statistics else { return nil }
        return StatsSpeech.bars(title: PortfolioStrings.text("Transactions"),
                                days: statistics.days.map { StatsFormat.day($0.start.timeIntervalSince1970) },
                                series: ActivityStatistics.Kind.allCases.map { kind in
                                    (kind.name, statistics.days.map { Double($0.counts[kind] ?? 0) })
                                }, value: { StatsFormat.count(Int($0)) })
    }

    private func layoutForContentSize() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        figures.axis = isLarge ? .vertical : .horizontal
        legendGrid.arrangedSubviews.forEach { ($0 as? UIStackView)?.axis = isLarge ? .vertical : .horizontal }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layoutForContentSize()
    }

    /// A kind's colour, its name and how many there were.
    private final class LegendItem: UIView {
        private let dot = UIView()
        private let name = UILabel.portfolio(FontType.textS, .footnote, color: PortfolioTheme.textSecondary, maximum: 24)
        private let figure = UILabel.portfolio(FontType.amountS, .footnote, maximum: 24)

        init(color: UIColor) {
            super.init(frame: .zero)
            dot.backgroundColor = color
            dot.layer.cornerRadius = 4
            name.adjustsFontSizeToFitWidth = true
            name.minimumScaleFactor = 0.7
            figure.setContentCompressionResistancePriority(.required, for: .horizontal)
            figure.setContentHuggingPriority(.required, for: .horizontal)
            let stack = UIStackView(arrangedSubviews: [dot, name, figure])
            stack.spacing = 8
            stack.alignment = .center
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8),
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor)
            ])
            isAccessibilityElement = true
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func show(_ text: String, _ count: Int) {
            name.text = text
            figure.text = StatsFormat.count(count)
            alpha = count == 0 ? 0.45 : 1
            accessibilityLabel = "\(text): \(figure.text ?? "")"
        }

        func applyTheme() {
            name.textColor = PortfolioTheme.textSecondary
            figure.textColor = PortfolioTheme.textPrimary
        }
    }
}
