// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Accessibility
import SoraUIKit
import UIKit

/// The network's figures on Explore's page.
enum ExploreNetwork: Equatable {
    /// They could not be read, or nobody reads them here: no card.
    case hidden
    case loading
    case loaded(NetworkStatistics)
}

/// Explore's first card: what the pools hold, what was traded and how much went on, with a bar for each day. Beside the
/// figures turns a globe with a grain for every transaction of the last day.
final class NetworkStatsCard: SoramitsuView {
    private let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        label.accessibilityTraits = .header
        return label
    }()
    private let dayLabel = UILabel.portfolio(FontType.textBoldXS, .caption1, color: PortfolioTheme.textSecondary, maximum: 20)
    private let volume = StatsFigureView()
    private let liquidity = StatsFigureView()
    private let transactions = StatsFigureView()
    private lazy var figures = UIStackView(arrangedSubviews: [volume, liquidity, transactions])
    private let globe = CloudGlobeView()
    private lazy var top = UIStackView(arrangedSubviews: [figures, globe])
    private let bars = LitBarChart()
    private static let globeSide: CGFloat = 148
    private(set) var statistics: NetworkStatistics?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        sora.backgroundColor = .bgSurface
        sora.cornerRadius = .max
        sora.clipsToBounds = false
        figures.axis = .vertical
        figures.spacing = 12
        figures.alignment = .leading
        top.spacing = 12
        top.alignment = .center
        globe.drift = 0.22
        globe.followLight()
        globe.isHidden = true
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        dayLabel.isAccessibilityElement = false
        let header = UIStackView(arrangedSubviews: [titleLabel, dayLabel])
        header.spacing = 8
        header.alignment = .firstBaseline
        let stack = UIStackView(arrangedSubviews: [header, top, bars])
        stack.axis = .vertical
        stack.spacing = 14
        stack.setCustomSpacing(18, after: top)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            bars.heightAnchor.constraint(equalToConstant: 56),
            globe.widthAnchor.constraint(equalToConstant: Self.globeSide),
            globe.heightAnchor.constraint(equalToConstant: Self.globeSide),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
        bars.onSelect = { [weak self] index in self?.select(index) }
        bars.chartDescription = { [weak self] in self?.graph() }
        updateTexts()
        globe.onUnavailable = { [weak self] in self?.globe.isHidden = true }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateTexts() {
        titleLabel.sora.text = PortfolioStrings.text("SORA network")
        showFigures(animated: false)
    }

    func show(_ network: ExploreNetwork, animated: Bool) {
        switch network {
        case .hidden, .loading: statistics = nil
        case let .loaded(read): statistics = read
        }
        showFigures(animated: animated)
        showGlobe(animated: animated)
        let days = statistics?.days ?? []
        bars.set(days.enumerated().map { index, day in
            // Today is not over: its bar is lighter.
            LitBarChart.Bar(parts: [.init(value: day.volumeUSD, color: Lit.lacquerRed)], isPartial: index == days.count - 1)
        }, animated: animated)
        bars.isHidden = network != .loading && days.count < 2
    }

    private func showFigures(animated: Bool, day: NetworkStatistics.Day? = nil) {
        // "—" is a figure that is not known, never a zero.
        let unknown = "—"
        volume.show(day == nil ? PortfolioStrings.text("Volume (24h)") : PortfolioStrings.text("Volume"),
                    (day?.volumeUSD ?? statistics?.volumeDayUSD).map(StatsFormat.compactFiat) ?? unknown, animated: animated)
        liquidity.show(PortfolioStrings.text("Liquidity"), statistics?.liquidityUSD.map(StatsFormat.compactFiat) ?? unknown,
                       animated: animated)
        transactions.show(PortfolioStrings.text("Transactions (24h)"), statistics?.transactionsDay.map(StatsFormat.count) ?? unknown,
                          animated: animated)
        [liquidity, transactions].forEach { $0.alpha = day == nil ? 1 : 0.35 }
        dayLabel.text = day.map { StatsFormat.day($0.time, timeZone: .utc) }
        bars.accessibilityLabel = PortfolioStrings.text("Volume") + ", " + StatsRange.month.spoken()
    }

    /// How many grains stand for this many transactions: one each, as far as they can be told apart.
    static func grains(for transactions: Int) -> Int { min(max(transactions, 120), 1500) }

    private func showGlobe(animated: Bool) {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        guard let count = statistics?.transactionsDay, count > 0, globe.isAvailable, !isLarge else {
            globe.isHidden = true
            return
        }
        let comes = globe.isHidden
        globe.isHidden = false
        globe.middle = CGPoint(x: Self.globeSide / 2, y: Self.globeSide / 2)
        globe.set(parts: [.init(share: 1, direction: SIMD3(0, 0, 1), ink: CloudGlobeView.ink(Lit.lacquerRed))],
                  radius: 56, grains: Self.grains(for: count))
        if comes, animated { globe.gather() }
    }

    private func select(_ index: Int?) {
        let days = statistics?.days ?? []
        showFigures(animated: index == nil, day: index.flatMap { days.indices.contains($0) ? days[$0] : nil })
    }

    private func graph() -> AXChartDescriptor? {
        guard let days = statistics?.days, days.count > 1 else { return nil }
        let title = PortfolioStrings.text("Volume")
        return StatsSpeech.bars(title: title, days: days.map { StatsFormat.day($0.time, timeZone: .utc) },
                                series: [(title, days.map(\.volumeUSD))], value: StatsFormat.compactFiat)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        showGlobe(animated: false)
    }
}

extension TimeZone {
    /// PI's days end at midnight UTC.
    static let utc = TimeZone(identifier: "UTC") ?? .current
}
