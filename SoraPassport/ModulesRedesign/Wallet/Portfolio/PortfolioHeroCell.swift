// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// The hero row: sky, scope chip and the glass card with the total.
final class PortfolioHeroItem: NSObject {
    var model: PortfolioHeroModel? {
        didSet {
            if let model, var previous = oldValue, previous.chipText != model.chipText {
                previous.chipText = model.chipText
                if previous == model {
                    onAgeChange?(model)
                    return
                }
            }
            if model != oldValue { onModelChange?() }
        }
    }

    /// The line of the total over time. Nil while there is nothing to draw.
    var chart: StatsChartModel? {
        didSet {
            guard chart != oldValue else { return }
            onChartChange?()
            if (chart == nil) != (oldValue == nil) { onHeightChange?() }
        }
    }

    /// Height of the safe area above the sky's content.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { onModelChange?() } }
    }

    /// How far the header goes on over the page beside this one, on a screen with two.
    var skyOverhang: CGFloat = 0 {
        didSet { if skyOverhang != oldValue { onModelChange?() } }
    }

    /// The sky is on screen (the parallax gate).
    var isSkyVisible = false {
        didSet { if isSkyVisible != oldValue { onVisibilityChange?(isSkyVisible) } }
    }

    /// How far the page has scrolled, for the sky's parallax.
    var scrollOffset: CGFloat = 0 {
        didSet { if scrollOffset != oldValue { onScroll?(scrollOffset) } }
    }

    var onScope: (() -> Void)?
    var onChip: (() -> Void)?
    var onCaption: (() -> Void)?
    var onGroup: ((String) -> Void)?
    var onQuickAction: ((PortfolioQuickAction) -> Void)?
    var onBreakdown: ((StatsRange, TimeInterval?) -> Void)?
    var onRange: ((StatsRange) -> Void)?
    /// The row is taller or shorter than it was.
    var onHeightChange: (() -> Void)?

    fileprivate var onChartChange: (() -> Void)?
    fileprivate var onAgeChange: ((PortfolioHeroModel) -> Void)?
    fileprivate var onModelChange: (() -> Void)?
    fileprivate var onVisibilityChange: ((Bool) -> Void)?
    fileprivate var onScroll: ((CGFloat) -> Void)?
}

extension PortfolioHeroItem: SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { PortfolioHeroCell.self }
    var backgroundColor: SoramitsuColor { .custom(uiColor: .clear) }
    var clipsToBounds: Bool { false }

    func itemHeight(forWidth width: CGFloat, context: SoramitsuTableViewContext?) -> CGFloat {
        UITableView.automaticDimension
    }
}

final class PortfolioHeroCell: SoramitsuTableViewCell, SoramitsuTableViewCellProtocol {
    private weak var item: PortfolioHeroItem?
    private let sky = PortfolioSkyView()
    private let scopeButton = PortfolioScopeButton()
    private let card = GlassView()
    private let stack = UIStackView()
    private let eyebrow = UILabel.portfolio(FontType.eyebrow, .caption2, color: PortfolioTheme.textSecondary, maximum: 18)
    private let chip = PortfolioFreshnessChip()
    private let totalLabel = UILabel()
    private let changePill = PortfolioChangePill()
    /// The pill hugs its text: the row's spacer takes the rest of the width.
    private lazy var changeRow = UIStackView(arrangedSubviews: [changePill, UIView()])
    private var changeLabel: UILabel { changePill.label }
    private let captionButton = UIButton(type: .system)
    private let chart = StatsChartView(height: 92, bleed: 18, rangeAboveLine: true, title: PortfolioStrings.text("Total balance"),
                                       note: PortfolioStrings.text("Your tokens now, at past prices")) {
        PortfolioFormat.fiat(Decimal($0))
    }
    /// The moment of the line under the finger: the total and the pill are that moment's while it is held.
    private var scrubbed: ValueSeries.Point?
    private var shownTotal: String?
    private var rippledAt: CFTimeInterval = 0
    private let legendScroll = UIScrollView()
    private let legendStack = UIStackView()
    private let actionsStack = UIStackView()
    private let actionRows = [UIStackView(), UIStackView()]
    private lazy var actionViews: [PortfolioQuickActionView] = ([.send, .receive, .bridge, .swap] as [PortfolioQuickAction]).map {
        let view = PortfolioQuickActionView(action: $0)
        view.addTarget(self, action: #selector(quickAction(_:)), for: .touchUpInside)
        return view
    }
    private let emptyTitle = UILabel.portfolio(FontType.headline2, .title3, lines: 0)
    private let emptyDetail = UILabel.portfolio(FontType.paragraphS, .subheadline, color: PortfolioTheme.textSecondary, lines: 0)
    private lazy var emptyReceive = PortfolioPrimaryButton(title: PortfolioStrings.receive) { [weak self] in
        self?.item?.onQuickAction?(.receive)
    }
    private var hasEntered = false
    private var selectedChip: String?
    private var wasLoading = false
    private var skyHeight: NSLayoutConstraint?
    private var scopeTop: NSLayoutConstraint?
    private lazy var parallax = PortfolioParallaxController(layers: [
        .init(view: sky.stackAnchor, depth: PortfolioTheme.Depth.stack)
    ])

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        clipsToBounds = false
        contentView.clipsToBounds = false
        setupViews()
        parallax.onRender = { [weak self] x, y in
            self?.sky.setTilt(x: x, y: y)
        }
        SoramitsuUI.updates.addObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        [sky, card, scopeButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview($0)
        }
        card.shape = .rounded(26)
        card.fill = .strong
        card.elevation = 18
        // The shell discs pass behind this sheet's top edge and show through the glass.
        card.blursBackdrop = true
        card.plate.setShowsSheen(true)

        stack.axis = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(stack)

        let header = UIStackView(arrangedSubviews: [eyebrow, UIView(), chip])
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8
        eyebrow.text = PortfolioStrings.totalBalance
        chip.addTarget(self, action: #selector(chipTapped), for: .touchUpInside)

        totalLabel.numberOfLines = 1
        totalLabel.adjustsFontSizeToFitWidth = true
        totalLabel.minimumScaleFactor = 0.6
        totalLabel.adjustsFontForContentSizeCategory = true
        totalLabel.accessibilityTraits = .header

        captionButton.contentHorizontalAlignment = .leading
        captionButton.titleLabel?.numberOfLines = 0
        captionButton.addTarget(self, action: #selector(captionTapped), for: .touchUpInside)

        legendScroll.showsHorizontalScrollIndicator = false
        legendScroll.alwaysBounceHorizontal = true
        legendScroll.clipsToBounds = false
        legendStack.axis = .horizontal
        legendStack.spacing = 8
        legendStack.alignment = .center
        legendStack.translatesAutoresizingMaskIntoConstraints = false
        legendScroll.addSubview(legendStack)

        actionRows.forEach {
            $0.axis = .horizontal
            $0.distribution = .fillEqually
            $0.spacing = 8
        }
        actionsStack.axis = .vertical
        actionsStack.spacing = 16
        actionRows.forEach { actionsStack.addArrangedSubview($0) }

        changePill.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(showBreakdown)))
        changePill.accessibilityTraits = .button
        changeRow.axis = .horizontal
        changeRow.alignment = .center

        // The line comes after its prices are read: under the buttons, so that none of them moves away from a finger.
        [header, totalLabel, changeRow, captionButton, legendScroll, actionsStack, chart,
         emptyTitle, emptyDetail, emptyReceive].forEach { stack.addArrangedSubview($0) }
        stack.setCustomSpacing(10, after: header)
        stack.setCustomSpacing(6, after: totalLabel)
        stack.setCustomSpacing(12, after: changeRow)
        stack.setCustomSpacing(14, after: captionButton)
        stack.setCustomSpacing(18, after: legendScroll)
        stack.setCustomSpacing(18, after: actionsStack)
        stack.setCustomSpacing(6, after: emptyTitle)
        stack.setCustomSpacing(18, after: emptyDetail)
        emptyTitle.text = PortfolioStrings.walletReady
        emptyDetail.text = PortfolioStrings.walletReadyDetail

        scopeButton.addTarget(self, action: #selector(scopeTapped), for: .touchUpInside)
        sky.onPieceTap = { [weak self] key in self?.item?.onGroup?(key) }
        chart.isHidden = true
        chart.onRange = { [weak self] range in self?.item?.onRange?(range) }
        chart.onScrub = { [weak self] point in self?.scrub(to: point) }

        let skyHeight = sky.heightAnchor.constraint(equalToConstant: PortfolioTheme.Sky.height + PortfolioTheme.Sky.skirt)
        let scopeTop = scopeButton.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6)
        self.skyHeight = skyHeight
        self.scopeTop = scopeTop
        let scopeLeading = scopeButton.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        let cardLeading = card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16)
        let cardTrailing = card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16)
        sideConstraints = [scopeLeading, cardLeading, cardTrailing]
        NSLayoutConstraint.activate([
            sky.topAnchor.constraint(equalTo: contentView.topAnchor),
            sky.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sky.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            skyHeight,
            scopeTop,
            scopeLeading,
            // The name may use the row: nothing stands to its right, and half the width cut ordinary names.
            scopeButton.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: sky.bottomAnchor,
                                      constant: -PortfolioTheme.Sky.cardOverlap - PortfolioTheme.Sky.skirt),
            cardLeading,
            cardTrailing,
            card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -18),
            legendStack.leadingAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.leadingAnchor),
            legendStack.trailingAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.trailingAnchor),
            legendStack.topAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.topAnchor),
            legendStack.bottomAnchor.constraint(equalTo: legendScroll.contentLayoutGuide.bottomAnchor),
            legendStack.heightAnchor.constraint(equalTo: legendScroll.frameLayoutGuide.heightAnchor),
            legendScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
    }

    // The sky paints from edge to edge of any window. In one wider than the readable width the card
    // and the wallet button keep to that width, in line with the cards under them.
    override var spansFullWidth: Bool { true }
    private var sideConstraints: [NSLayoutConstraint] = []

    private func keepReadable(rowWidth: CGFloat) {
        let side = 16 + LayoutCanvas.readableInset(forWidth: rowWidth)
        for constraint in sideConstraints {
            let wanted = constraint.constant < 0 ? -side : side
            if constraint.constant != wanted { constraint.constant = wanted }
        }
    }

    override func systemLayoutSizeFitting(_ targetSize: CGSize,
                                          withHorizontalFittingPriority horizontalFittingPriority: UILayoutPriority,
                                          verticalFittingPriority: UILayoutPriority) -> CGSize {
        keepReadable(rowWidth: targetSize.width)
        return super.systemLayoutSizeFitting(targetSize,
                                             withHorizontalFittingPriority: horizontalFittingPriority,
                                             verticalFittingPriority: verticalFittingPriority)
    }

    override func layoutSubviews() {
        keepReadable(rowWidth: bounds.width)
        super.layoutSubviews()
    }

    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? PortfolioHeroItem else { return }
        self.item?.onModelChange = nil
        self.item?.onAgeChange = nil
        self.item?.onChartChange = nil
        self.item?.onVisibilityChange = nil
        self.item?.onScroll = nil
        self.item = item
        item.onScroll = { [weak self] offset in self?.sky.setScroll(offset: offset) }
        sky.setScroll(offset: item.scrollOffset)
        item.onModelChange = { [weak self] in self?.reload(animated: true) }
        item.onAgeChange = { [weak self] in self?.updateAge($0) }
        item.onChartChange = { [weak self] in self?.chartDidChange() }
        item.onVisibilityChange = { [weak self] visible in
            self?.parallax.setHeroVisible(visible)
            self?.sky.setLooping(visible)
        }
        reload(animated: false)
        parallax.setHeroVisible(item.isSkyVisible)
        sky.setLooping(item.isSkyVisible)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            parallax.surface = sky
            parallax.start()
            #if !F_RELEASE
            if let tilt = PortfolioDebugOptions.injectedTilt {
                parallax.inject(x: tilt.x, y: tilt.y)
            }
            #endif
            if item?.model != nil { runEntranceIfNeeded(empty: item?.model?.isEmpty ?? true) }
        } else {
            parallax.stop()
        }
    }

    private func updateAge(_ model: PortfolioHeroModel) {
        chip.configure(text: model.chipText, tone: model.chipTone)
        chip.isHidden = model.isLoading || model.chipText.isEmpty
        totalLabel.accessibilityLabel = model.accessibilityTotal
    }

    private func reload(animated: Bool) {
        guard let item, let model = item.model else { return }
        let tokens = PortfolioTheme.tokens
        skyHeight?.constant = item.topInset + PortfolioTheme.Sky.height + PortfolioTheme.Sky.skirt
        scopeTop?.constant = item.topInset + 6
        sky.topInset = item.topInset
        sky.overhang = item.skyOverhang

        scopeButton.configure(title: model.scopeTitle, icon: model.scopeIcon, enabled: model.canChangeScope)
        showTotal(animated: animated)
        updateAge(model)
        showChange()

        captionButton.isHidden = model.caption == nil
        if let caption = model.caption {
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = .zero
            configuration.imagePadding = 7
            configuration.image = PortfolioGlyphs.symbol("info.circle", pointSize: 14, weight: .regular, color: tokens.info)
            configuration.attributedTitle = AttributedString(caption, attributes: AttributeContainer([
                .font: PortfolioTheme.font(FontType.textS, .footnote, maximum: 24),
                .foregroundColor: tokens.textSecondary
            ]))
            captionButton.configuration = configuration
            captionButton.accessibilityHint = PortfolioStrings.howWeCount
        }

        configureLegend(model.legend, animated: animated)
        sky.applyTheme()
        sky.apply(model.sky, animated: animated)
        // When a read finishes, fresh light crosses the plate and a ring goes out from the chip's light.
        if wasLoading, !model.isLoading, animated {
            card.plate.sweepSheen()
            chip.ping()
        }
        rippleIfNew(total: model.isLoading ? nil : model.totalWhole + model.totalFraction, animated: animated)
        wasLoading = model.isLoading
        sky.setReading(model.isLoading)
        // While the total is read its dash breathes, so it reads as on the way rather than as nothing.
        if model.isLoading, !UIAccessibility.isReduceMotionEnabled {
            if totalLabel.layer.animation(forKey: "reading") == nil {
                let breathe = CABasicAnimation(keyPath: "opacity")
                breathe.fromValue = 1
                breathe.toValue = 0.3
                breathe.duration = 0.9
                breathe.autoreverses = true
                breathe.repeatCount = .infinity
                breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                totalLabel.layer.add(breathe, forKey: "reading")
            }
        } else {
            totalLabel.layer.removeAnimation(forKey: "reading")
        }
        actionViews.forEach { $0.applyTheme() }
        chart.applyTheme()
        layoutForContentSize()

        let empty = model.isEmpty
        [totalLabel, legendScroll, actionsStack].forEach { $0.isHidden = empty }
        changeRow.isHidden = changeRow.isHidden || empty
        captionButton.isHidden = captionButton.isHidden || empty
        legendScroll.isHidden = empty || model.legend.isEmpty
        showChart(animated: animated)
        [emptyTitle, emptyDetail, emptyReceive].forEach { $0.isHidden = !empty }
        emptyTitle.textColor = tokens.textPrimary
        emptyDetail.textColor = tokens.textSecondary

        accessibilityElements = [scopeButton, totalLabel, changePill, captionButton, chip] + legendStack.arrangedSubviews +
            actionViews + [chart, emptyTitle, emptyDetail, emptyReceive]
        runEntranceIfNeeded(empty: empty)
    }

    // MARK: The total and its line

    /// The card's total, or the one of the moment under the finger.
    private func showTotal(animated: Bool) {
        guard let model = item?.model else { return }
        let tokens = PortfolioTheme.tokens
        let wholeFont = PortfolioTheme.font(FontType.displayHero, .largeTitle, maximum: 64)
        let fractionFont = PortfolioTheme.font(FontType.displayHero, size: 26, .title2)
        let primary = model.isDimmed ? tokens.textSecondary : tokens.textPrimary
        let parts = scrubbed.map { PortfolioFormat.fiatParts(Decimal($0.value)) }
            ?? (whole: model.totalWhole, fraction: model.totalFraction)
        // Digits of one width, so only the ones that change move.
        let total = NSMutableAttributedString(string: parts.whole, attributes: [
            .font: wholeFont.litTabularDigits, .foregroundColor: primary, .kern: -0.5
        ])
        total.append(NSAttributedString(string: parts.fraction, attributes: [
            .font: fractionFont.litTabularDigits, .foregroundColor: tokens.textSecondary
        ]))
        LitRoller.setText(total, on: totalLabel, animated: animated, rollsUp: model.direction != .down)
    }

    private var breakdownRange: StatsRange = .day
    private var breakdownStart: TimeInterval?

    @objc private func showBreakdown() {
        guard !changeRow.isHidden, scrubbed == nil else { return }
        item?.onBreakdown?(breakdownRange, breakdownStart)
    }

    /// The pill: what the total did over the chosen range, or the moment under the finger.
    private func showChange() {
        guard let model = item?.model else { return }
        let tokens = PortfolioTheme.tokens
        eyebrow.setEyebrow(scrubbed == nil ? PortfolioStrings.totalBalance : PortfolioStrings.upper(PortfolioStrings.text("Value at past prices")),
                            color: tokens.textSecondary)
        changeLabel.isAccessibilityElement = false
        let line = chart.isHidden ? nil : item?.chart
        changePill.isAccessibilityElement = scrubbed == nil
        if let scrubbed, let line {
            changeRow.isHidden = false
            changePill.tint(tokens.textSecondary)
            changeLabel.attributedText = NSAttributedString(string: StatsFormat.moment(scrubbed.time, range: line.range), attributes: [
                .font: PortfolioTheme.font(FontType.amountM, .subheadline, maximum: 26), .foregroundColor: tokens.textSecondary
            ])
            return
        }
        // Over 24 hours the figure is the app's own, the one the rows below add up to, where there is one.
        var change = (amount: model.changeAmount, percent: model.changePercent, direction: model.direction)
        var span = PortfolioStrings.hours24
        breakdownRange = .day
        breakdownStart = nil
        if let line, line.range != .day || model.changeAmount == nil, let amount = line.series.change, let relative = line.series.relativeChange {
            let percent = Decimal(relative * 100)
            change = (PortfolioFormat.signedFiat(Decimal(amount)), PortfolioFormat.signedPercent(percent),
                      PortfolioFormat.isFlat(percent) ? .flat : amount < 0 ? .down : .up)
            span = line.range.title()
            breakdownRange = line.range
            breakdownStart = line.series.points.first?.time
        }
        changeRow.isHidden = model.isEmpty || change.amount == nil
        guard let amount = change.amount, let percent = change.percent else { return }
        let color: UIColor
        let arrow: String
        switch change.direction {
        case .up: color = tokens.success; arrow = "▲ "
        case .down: color = tokens.error; arrow = "▼ "
        case .flat: color = tokens.textSecondary; arrow = ""
        }
        let tone = model.isDimmed ? tokens.textSecondary : color
        changePill.tint(tone)
        let text = NSMutableAttributedString(string: arrow + amount, attributes: [
            .font: PortfolioTheme.font(FontType.amountM, .subheadline, maximum: 26),
            .foregroundColor: tone
        ])
        text.append(NSAttributedString(string: " · \(percent) · \(span)", attributes: [
            .font: PortfolioTheme.font(FontType.amountS, .subheadline, maximum: 24),
            .foregroundColor: tokens.textSecondary
        ]))
        changePill.accessibilityLabel = PortfolioStrings.text("Price changes by token") + ", " + text.string
        text.append(NSAttributedString(string: "  ›", attributes: [.foregroundColor: tokens.textSecondary,
            .font: PortfolioTheme.font(FontType.amountS, .subheadline, maximum: 24)]))
        changeLabel.attributedText = text
    }

    /// The line changed on its own, not with the card: the row may need more room than it was given.
    private func chartDidChange() {
        let hadChange = !changeRow.isHidden
        showChart(animated: true)
        if hadChange == changeRow.isHidden { item?.onHeightChange?() }
    }

    private func showChart(animated: Bool) {
        let line = item?.model.flatMap { $0.isEmpty || $0.isLoading ? nil : item?.chart }
        chart.isHidden = line == nil
        if let line { chart.show(line, animated: animated) }
        if line == nil, scrubbed != nil {
            scrubbed = nil
            showTotal(animated: false)
        }
        showChange()
    }

    private func scrub(to point: ValueSeries.Point?) {
        scrubbed = point
        // Under the finger the figures keep up with it; let go, they roll back.
        showTotal(animated: point == nil)
        showChange()
    }

    /// A new total sends a wave out through the shell, not more often than one can enjoy it.
    private func rippleIfNew(total: String?, animated: Bool) {
        guard let total else { return }
        defer { shownTotal = total }
        let now = CACurrentMediaTime()
        guard animated, let shownTotal, shownTotal != total, item?.isSkyVisible == true, now - rippledAt > 20 else { return }
        rippledAt = now
        sky.ripple(strength: 0.8)
    }

    /// The first time the card is seen it rises into place and the glass buttons pop up in turn.
    private func runEntranceIfNeeded(empty: Bool) {
        guard !hasEntered, !empty, window != nil, FxPolicy.current.litMotion else { return }
        hasEntered = true
        LitMotion.rise(card, by: 22)
        card.plate.sweepSheen()
        actionViews.enumerated().forEach { index, view in view.popIn(after: 0.18 + 0.065 * Double(index)) }
    }

    private func configureLegend(_ chips: [PortfolioLegendChip], animated: Bool) {
        while legendStack.arrangedSubviews.count < chips.count {
            let view = PortfolioLegendChipView()
            view.addTarget(self, action: #selector(legendTapped(_:)), for: .touchUpInside)
            legendStack.addArrangedSubview(view)
        }
        for (index, view) in legendStack.arrangedSubviews.enumerated() {
            guard let chipView = view as? PortfolioLegendChipView else { continue }
            if index < chips.count {
                chipView.configure(chips[index])
                chipView.isHidden = false
            } else {
                chipView.isHidden = true
            }
        }
        // A piece tapped on the rings brings its chip into sight, with its name and share.
        let selected = chips.first { $0.isSelected }?.key
        defer { selectedChip = selected }
        guard let selected, selected != selectedChip,
              let index = chips.firstIndex(where: { $0.key == selected }) else { return }
        legendScroll.layoutIfNeeded()
        let frame = legendStack.arrangedSubviews[index].frame.insetBy(dx: -18, dy: 0)
        legendScroll.scrollRectToVisible(frame, animated: animated && !UIAccessibility.isReduceMotionEnabled)
    }

    private func layoutForContentSize() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        legendStack.axis = large ? .vertical : .horizontal
        legendStack.alignment = large ? .leading : .center
        legendScroll.isScrollEnabled = !large
        actionRows.forEach { row in row.arrangedSubviews.forEach { $0.removeFromSuperview() } }
        if large {
            actionRows[0].addArrangedSubview(actionViews[0])
            actionRows[0].addArrangedSubview(actionViews[1])
            actionRows[1].addArrangedSubview(actionViews[2])
            actionRows[1].addArrangedSubview(actionViews[3])
            actionRows[1].isHidden = false
        } else {
            actionViews.forEach { actionRows[0].addArrangedSubview($0) }
            actionRows[1].isHidden = true
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            reload(animated: false)
        }
    }

    // MARK: Actions

    @objc private func scopeTapped() { item?.onScope?() }
    @objc private func chipTapped() { item?.onChip?() }
    @objc private func captionTapped() { item?.onCaption?() }

    @objc private func legendTapped(_ sender: PortfolioLegendChipView) {
        item?.onGroup?(sender.key)
    }

    @objc private func quickAction(_ sender: PortfolioQuickActionView) {
        item?.onQuickAction?(sender.action)
    }
}

extension PortfolioHeroCell: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        guard options.contains(.palette) else { return }
        reload(animated: false)
    }
}

/// The scope chip at the top-left of the sky: avatar, name, chevron.
final class PortfolioScopeButton: UIControl {
    private let background = GlassView()
    private let avatar = PortfolioTokenIconView(size: 26)
    private let title = UILabel.portfolio(FontType.headline3, .subheadline, maximum: 24)
    private let chevron = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        background.shape = .capsule
        background.fill = .strong
        background.isUserInteractionEnabled = false
        [background, avatar, title, chevron].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.isUserInteractionEnabled = false
            addSubview($0)
        }
        NSLayoutConstraint.activate([
            background.leadingAnchor.constraint(equalTo: leadingAnchor),
            background.trailingAnchor.constraint(equalTo: trailingAnchor),
            background.topAnchor.constraint(equalTo: topAnchor),
            background.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 9),
            title.centerYAnchor.constraint(equalTo: centerYAnchor),
            title.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            chevron.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title text: String, icon: PortfolioIcon, enabled: Bool) {
        let tokens = PortfolioTheme.tokens
        title.text = text
        title.textColor = tokens.textPrimary
        avatar.configure(icon)
        chevron.image = PortfolioGlyphs.symbol("chevron.down", pointSize: 12, color: tokens.textSecondary)
        chevron.isHidden = !enabled
        isEnabled = enabled
        background.apply()
        accessibilityLabel = text
        accessibilityHint = enabled ? PortfolioStrings.wallets : nil
        accessibilityTraits = enabled ? .button : .staticText
    }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { LitMotion.press(self, pressed: isHighlighted) } }
    }
}

/// The app's primary call to action: a slab of cut red glass.
final class PortfolioPrimaryButton: UIControl {
    enum Style {
        case primary
        case swap
    }

    private let glass = LitCutGlass()
    private let label = UILabel.portfolio(FontType.buttonM, .headline, maximum: 28)
    private let glyph = UIImageView()
    private let content = UIStackView()
    private let handler: () -> Void
    private let style: Style

    init(title: String, style: Style = .primary, showsFlower: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        self.style = style
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.insertSublayer(glass.layer, at: 0)
        content.axis = .horizontal
        content.spacing = 8
        content.alignment = .center
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        glyph.image = PortfolioGlyphs.flowerImage(size: 20, color: Lit.inlay)
        glyph.isHidden = !showsFlower
        content.addArrangedSubview(glyph)
        content.addArrangedSubview(label)
        addSubview(content)
        label.text = title
        label.textAlignment = .center
        label.numberOfLines = 0
        // As tall as every other screen's main button (it was 52 here, 56 on the forms).
        let minimumHeight = heightAnchor.constraint(greaterThanOrEqualToConstant: LayoutCanvas.primaryButtonHeight)
        let verticalInset = content.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 12)
        // A hidden arranged button must yield to UIStackView's required zero-height constraint.
        minimumHeight.priority = UILayoutPriority(999)
        verticalInset.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            minimumHeight,
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            verticalInset
        ])
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
        applyTheme()
        SoramitsuUI.updates.addObserver(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setTitle(_ title: String) {
        label.text = title
        accessibilityLabel = title
    }

    func applyTheme() {
        label.textColor = Lit.inlay
        alpha = isEnabled ? 1 : 0.45
        setNeedsLayout()
    }

    override var isEnabled: Bool {
        didSet {
            alpha = isEnabled ? 1 : 0.45
            accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
        }
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            // Set down on the sheet: it moves a point and its light tightens under it.
            LitMotion.press(self, pressed: isHighlighted, scale: 1)
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let tokens = PortfolioTheme.tokens
        glass.layout(in: self, radius: Lit.controlRadius,
                     color: (style == .swap ? tokens.ctaSwap : tokens.ctaPrimary).colors.first ?? Lit.lacquerRed,
                     pressed: isHighlighted)
    }

    @objc private func tapped() { handler() }
}

extension PortfolioPrimaryButton: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        if options.contains(.palette) { applyTheme() }
    }
}
