// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// The price's line with its range control and, under it, the token's last day.
final class TokenStatsView: UIView {
    var onRange: ((StatsRange) -> Void)?
    /// The moment under the finger and the range it is on, or nil once it is lifted.
    var onScrub: ((ValueSeries.Point?, StatsRange) -> Void)?

    private let chart: StatsChartView
    private let span = LitSpanView()
    private let spanTitle = TokenStatsView.caption()
    private let low = TokenStatsView.figure()
    private let high = TokenStatsView.figure()
    private let volume = StatsFigureView()
    private let liquidity = StatsFigureView()
    private lazy var ends = UIStackView(arrangedSubviews: [low, high])
    private lazy var spanRow: UIStackView = {
        ends.semanticContentAttribute = .forceLeftToRight
        ends.distribution = .fillEqually
        low.textAlignment = .left
        high.textAlignment = .right
        let row = UIStackView(arrangedSubviews: [spanTitle, span, ends])
        row.axis = .vertical
        row.spacing = 6
        row.isAccessibilityElement = true
        return row
    }()
    private lazy var figures = UIStackView(arrangedSubviews: [volume, liquidity])

    private static func caption() -> UILabel {
        .portfolio(FontType.textXS, .caption1, color: PortfolioTheme.textSecondary, lines: 0, maximum: 22)
    }

    private static func figure() -> UILabel {
        let label = UILabel.portfolio(FontType.amountS, .subheadline, maximum: 26)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        return label
    }

    static func priceText(_ value: Double) -> String {
        let price = Decimal(value)
        return price >= 1 ? PortfolioFormat.fiat(price) : price.assetDetailPriceText()
    }

    init(symbol: String, bleed: CGFloat) {
        chart = StatsChartView(height: 132, bleed: bleed, title: symbol, value: Self.priceText)
        super.init(frame: .zero)
        figures.spacing = 12
        figures.distribution = .fillEqually
        figures.alignment = .top
        let stack = UIStackView(arrangedSubviews: [chart, spanRow, figures])
        stack.axis = .vertical
        stack.spacing = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        chart.onRange = { [weak self] range in self?.onRange?(range) }
        chart.onScrub = { [weak self] point in
            guard let self, let range = self.chart.model?.range else { return }
            self.onScrub?(point, range)
        }
        layoutForContentSize()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ model: TokenStatsFeed.Model, animated: Bool) {
        if let line = model.chart { chart.show(line, animated: animated) }
        spanTitle.text = PortfolioStrings.text("24h range")
        spanRow.isHidden = model.day == nil
        if let day = model.day {
            low.text = Self.priceText(day.low)
            high.text = Self.priceText(day.high)
            span.set(CGFloat(day.position), animated: animated)
            spanRow.accessibilityLabel = "\(spanTitle.text ?? ""): \(PortfolioStrings.text("Lowest")) \(low.text ?? ""), "
                + "\(PortfolioStrings.text("Highest")) \(high.text ?? "")"
        }
        volume.show(PortfolioStrings.text("Volume (24h)"), model.day?.volumeUSD.map(StatsFormat.compactFiat))
        liquidity.show(PortfolioStrings.text("Liquidity"), model.liquidityUSD.map(StatsFormat.compactFiat))
        figures.isHidden = volume.isHidden && liquidity.isHidden
        applyTheme()
    }

    func applyTheme() {
        chart.applyTheme()
        spanTitle.textColor = PortfolioTheme.textSecondary
        [low, high].forEach { $0.textColor = PortfolioTheme.textPrimary }
        [volume, liquidity].forEach { $0.applyTheme() }
    }

    private func layoutForContentSize() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        figures.axis = large ? .vertical : .horizontal
        ends.axis = large ? .vertical : .horizontal
        ends.spacing = large ? 4 : 10
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layoutForContentSize()
    }
}

/// One figure under its name. Unknown, it is not there at all.
final class StatsFigureView: UIView {
    private let caption = UILabel.portfolio(FontType.textXS, .caption1, color: PortfolioTheme.textSecondary, lines: 0, maximum: 22)
    private let figure = UILabel.portfolio(FontType.headline3, .headline, maximum: 30)
    /// A dot in the colour of the bars it stands for.
    private let dot = LitDotView(diameter: 7)

    init(dotColor: UIColor? = nil) {
        super.init(frame: .zero)
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.isHidden = dotColor == nil
        if let dotColor { dot.setColor(dotColor) }
        let top = UIStackView(arrangedSubviews: [dot, caption])
        top.spacing = 6
        top.alignment = .center
        figure.adjustsFontSizeToFitWidth = true
        figure.minimumScaleFactor = 0.6
        let stack = UIStackView(arrangedSubviews: [top, figure])
        stack.axis = .vertical
        stack.spacing = 3
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        isAccessibilityElement = true
        isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ name: String, _ text: String?, animated: Bool = false) {
        isHidden = text == nil
        caption.text = name
        guard let text else { return }
        LitRoller.setText(NSAttributedString(string: text, attributes: [
            .font: PortfolioTheme.font(FontType.headline3, .headline, maximum: 30).litTabularDigits,
            .foregroundColor: PortfolioTheme.textPrimary
        ]), on: figure, animated: animated)
        accessibilityLabel = "\(name): \(text)"
    }

    func applyTheme() {
        caption.textColor = PortfolioTheme.textSecondary
        figure.textColor = PortfolioTheme.textPrimary
    }
}
