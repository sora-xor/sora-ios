// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// A line over time, the day it begins and the control that picks how far back it looks.
final class StatsChartView: UIView {
    var onRange: ((StatsRange) -> Void)?
    /// The moment under the finger, or nil once it is lifted.
    var onScrub: ((ValueSeries.Point?) -> Void)?

    let chart = LitLineChart()
    let control = LitRangeControl(titles: StatsRange.allCases.map { $0.title() },
                                  spoken: StatsRange.allCases.map { $0.spoken() }, selected: 0)
    private let startLabel = UILabel.portfolio(FontType.textXS, .caption2, color: PortfolioTheme.textTertiary, maximum: 18)
    private let noteLabel = UILabel.portfolio(FontType.textXS, .caption2, color: PortfolioTheme.textTertiary, lines: 0, maximum: 18)
    private let title: () -> String
    private let note: () -> String?
    private let value: (Double) -> String
    private(set) var model: StatsChartModel?

    /// - Parameters:
    ///   - bleed: How far the line goes on past this view on either side, to the edges of the sheet it is on.
    ///   - note: One line under the chart that says what it is, where that is not plain.
    ///   - title: What the line is, for VoiceOver.
    init(height: CGFloat, bleed: CGFloat, rangeAboveLine: Bool = false, title: @autoclosure @escaping () -> String,
         note: @autoclosure @escaping () -> String? = nil, value: @escaping (Double) -> String) {
        self.title = title
        self.note = note
        self.value = value
        super.init(frame: .zero)
        noteLabel.textAlignment = .right
        startLabel.isAccessibilityElement = false
        startLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // With no note, the date is the only label and must be free to fill the row.
        startLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let foot = UIStackView(arrangedSubviews: [startLabel, noteLabel])
        foot.spacing = 12
        foot.alignment = .firstBaseline
        // Under a line that runs from left to right.
        foot.semanticContentAttribute = .forceLeftToRight
        [chart, foot, control].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }
        // On Home the floating tab bar can cover a control placed below the chart.
        let vertical = rangeAboveLine ? [
            control.topAnchor.constraint(equalTo: topAnchor),
            chart.topAnchor.constraint(equalTo: control.bottomAnchor, constant: 8),
            foot.bottomAnchor.constraint(equalTo: bottomAnchor)
        ] : [
            chart.topAnchor.constraint(equalTo: topAnchor),
            control.topAnchor.constraint(equalTo: foot.bottomAnchor, constant: 4),
            control.bottomAnchor.constraint(equalTo: bottomAnchor)
        ]
        NSLayoutConstraint.activate(vertical + [
            chart.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -bleed),
            chart.trailingAnchor.constraint(equalTo: trailingAnchor, constant: bleed),
            chart.heightAnchor.constraint(equalToConstant: height),
            foot.topAnchor.constraint(equalTo: chart.bottomAnchor, constant: 4),
            foot.leadingAnchor.constraint(equalTo: leadingAnchor),
            foot.trailingAnchor.constraint(equalTo: trailingAnchor),
            foot.heightAnchor.constraint(greaterThanOrEqualToConstant: 14),
            control.leadingAnchor.constraint(equalTo: leadingAnchor),
            control.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        control.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onRange?(StatsRange.allCases[self.control.selectedIndex])
        }, for: .valueChanged)
        chart.onScrub = { [weak self] index in
            guard let self else { return }
            self.onScrub?(index.flatMap { place in
                self.model.flatMap { $0.series.points.indices.contains(place) ? $0.series.points[place] : nil }
            })
        }
        chart.chartDescription = { [weak self] in
            guard let self, let model = self.model else { return nil }
            return StatsSpeech.graph(self.title(), model, value: self.value)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Colours, fonts and words: the language can change while the screen is up.
    func applyTheme() {
        noteLabel.text = note()
        noteLabel.isHidden = noteLabel.text == nil
        control.rename(titles: StatsRange.allCases.map { $0.title() }, spoken: StatsRange.allCases.map { $0.spoken() })
        if let model { describe(model) }
        startLabel.textColor = PortfolioTheme.textTertiary
        noteLabel.textColor = PortfolioTheme.textTertiary
        control.font = PortfolioTheme.font(FontType.textBoldXS, size: 13, .footnote)
        control.applyTheme()
    }

    func show(_ newModel: StatsChartModel, animated: Bool) {
        control.select(StatsRange.allCases.firstIndex(of: newModel.selected) ?? 0, animated: animated)
        guard newModel != model else { return }
        model = newModel
        chart.isWaiting = newModel.isWaiting
        chart.set(newModel.points, animated: animated)
        describe(newModel)
    }

    private func describe(_ model: StatsChartModel) {
        startLabel.text = model.series.points.first.map { StatsFormat.start($0.time, range: model.range) } ?? " "
        chart.accessibilityLabel = StatsSpeech.summary(title(), model, value: value)
    }
}
