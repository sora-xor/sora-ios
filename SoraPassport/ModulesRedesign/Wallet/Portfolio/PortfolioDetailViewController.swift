// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// Where it lives: one token's holdings by network and wallet, with the route to Polkaswap.
final class PortfolioDetailViewController: UIViewController {
    var onAction: ((PortfolioActionPlan.Action, String) -> Void)?
    var onPolkaswap: ((String?) -> Void)?

    private let tokenId: String
    private var selectedHoldingId: String?
    private let modelProvider: (String, String?) -> PortfolioDetailModel?
    private var model: PortfolioDetailModel?

    private let aurora = AuroraView()
    private let scrollView = UIScrollView()
    private let content = UIStackView()
    private let sky = PortfolioSkyView()
    private let skyRoom = PortfolioSkyRoom()
    private var skyTop: NSLayoutConstraint?
    private var skyHeight: NSLayoutConstraint?
    private let placesRow = PortfolioPlacesRow()
    /// The network whose piece of the ring stands up.
    private var pickedNetwork: String?
    private let symbolLabel = UILabel.portfolio(FontType.displayL, .largeTitle, maximum: 52)
    private let nameLabel = UILabel.portfolio(FontType.textM, .body, color: PortfolioTheme.textSecondary, maximum: 28)
    private let amountLabel = UILabel.portfolio(FontType.displayM, .title2, lines: 0, maximum: 40)
    private let summaryLabel = UILabel.portfolio(FontType.amountS, .subheadline, lines: 0, maximum: 28)
    private let sectionTitle = UILabel.portfolio(FontType.headline1, .title2, lines: 0, maximum: 40)
    private let countsLabel = UILabel.portfolio(FontType.eyebrow, .caption2, color: PortfolioTheme.textSecondary, maximum: 18)
    private let stats: TokenStatsFeed?
    private let statsCard = GlassView()
    private lazy var statsRow = inset(statsCard)
    private var statsView: TokenStatsView?
    private let priceLabel = UILabel.portfolio(FontType.headline2, .title3, maximum: 32)
    private let priceChangeLabel = UILabel.portfolio(FontType.amountS, .subheadline, maximum: 26)
    private let holdingsCard = GlassView()
    private let holdingsStack = UIStackView()
    private let polkaswapCard = GlassView()
    private let polkaswapStack = UIStackView()
    private var parallax: PortfolioParallaxController?

    /// - Parameter stats: The token's price over time; without it the screen has no price card.
    init(tokenId: String, holdingId: String?, stats: TokenStatsFeed? = nil,
         modelProvider: @escaping (String, String?) -> PortfolioDetailModel?) {
        self.tokenId = tokenId
        self.stats = stats
        selectedHoldingId = holdingId
        self.modelProvider = modelProvider
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = PortfolioTheme.tokens.canvas
        navigationItem.largeTitleDisplayMode = .never
        [aurora, scrollView].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview($0)
        }
        scrollView.alwaysBounceVertical = true
        scrollView.delegate = self
        // The bar takes its material (standard appearance) once content scrolls under it.
        setContentScrollView(scrollView, for: .top)
        content.axis = .vertical
        content.spacing = 0
        content.translatesAutoresizingMaskIntoConstraints = false
        // The rings run behind the bar and to both edges of the window, as on the home.
        sky.centerY = PortfolioTheme.Sky.tokenCenterY
        sky.translatesAutoresizingMaskIntoConstraints = false
        sky.onPieceTap = { [weak self] key in self?.pick(key) }
        scrollView.addSubview(sky)
        scrollView.addSubview(content)
        let skyTop = sky.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor)
        let skyHeight = sky.heightAnchor.constraint(equalToConstant: PortfolioTheme.Sky.tokenHeight + PortfolioTheme.Sky.skirt)
        self.skyTop = skyTop
        self.skyHeight = skyHeight
        NSLayoutConstraint.activate([
            skyTop, skyHeight,
            sky.leadingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.leadingAnchor),
            sky.trailingAnchor.constraint(equalTo: scrollView.frameLayoutGuide.trailingAnchor),
            aurora.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            aurora.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            aurora.topAnchor.constraint(equalTo: view.topAnchor),
            aurora.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -32)
        ])
        // The same place on a phone; a readable column in the middle of a wider window.
        WalletDisplay.pinReadable(content, inScroll: scrollView, margin: 0)

        skyRoom.sky = sky
        skyRoom.heightAnchor.constraint(equalToConstant: PortfolioTheme.Sky.tokenHeight + PortfolioTheme.Sky.skirt).isActive = true
        content.addArrangedSubview(skyRoom)

        let titleLine = UIStackView(arrangedSubviews: [symbolLabel, nameLabel, UIView()])
        titleLine.axis = .horizontal
        titleLine.spacing = 10
        titleLine.alignment = .lastBaseline
        let header = UIStackView(arrangedSubviews: [titleLine, amountLabel, summaryLabel, placesRow])
        header.axis = .vertical
        header.spacing = 6
        header.setCustomSpacing(2, after: titleLine)
        header.setCustomSpacing(12, after: summaryLabel)
        placesRow.onPick = { [weak self] key in self?.pick(key) }
        header.isLayoutMarginsRelativeArrangement = true
        // Margins are the design's, not widened where a row passes the home indicator.
        header.insetsLayoutMarginsFromSafeArea = false
        header.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 24, bottom: 20, trailing: 24)
        header.accessibilityElements = [symbolLabel, nameLabel, amountLabel, summaryLabel, placesRow]
        content.addArrangedSubview(header)
        content.addArrangedSubview(statsRow)
        content.setCustomSpacing(24, after: statsRow)
        statsRow.isHidden = true
        statsCard.shape = .rounded(24)

        // The counts sit under the title: side by side they truncate at most widths.
        countsLabel.numberOfLines = 0
        let sectionLine = UIStackView(arrangedSubviews: [sectionTitle, countsLabel])
        sectionLine.axis = .vertical
        sectionLine.alignment = .leading
        sectionLine.spacing = 4
        sectionLine.isLayoutMarginsRelativeArrangement = true
        sectionLine.insetsLayoutMarginsFromSafeArea = false
        sectionLine.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 24, bottom: 12, trailing: 24)
        sectionTitle.text = PortfolioStrings.whereItLives
        sectionTitle.accessibilityTraits = .header
        content.addArrangedSubview(sectionLine)

        holdingsStack.axis = .vertical
        holdingsStack.translatesAutoresizingMaskIntoConstraints = false
        holdingsCard.shape = .rounded(24)
        holdingsCard.contentView.addSubview(holdingsStack)
        polkaswapStack.axis = .vertical
        polkaswapStack.spacing = 12
        polkaswapStack.translatesAutoresizingMaskIntoConstraints = false
        polkaswapCard.shape = .rounded(24)
        polkaswapCard.border = .spectrum
        polkaswapCard.contentView.addSubview(polkaswapStack)
        NSLayoutConstraint.activate([
            holdingsStack.leadingAnchor.constraint(equalTo: holdingsCard.contentView.leadingAnchor),
            holdingsStack.trailingAnchor.constraint(equalTo: holdingsCard.contentView.trailingAnchor),
            holdingsStack.topAnchor.constraint(equalTo: holdingsCard.contentView.topAnchor, constant: 4),
            holdingsStack.bottomAnchor.constraint(equalTo: holdingsCard.contentView.bottomAnchor, constant: -4),
            polkaswapStack.leadingAnchor.constraint(equalTo: polkaswapCard.contentView.leadingAnchor, constant: 18),
            polkaswapStack.trailingAnchor.constraint(equalTo: polkaswapCard.contentView.trailingAnchor, constant: -18),
            polkaswapStack.topAnchor.constraint(equalTo: polkaswapCard.contentView.topAnchor, constant: 18),
            polkaswapStack.bottomAnchor.constraint(equalTo: polkaswapCard.contentView.bottomAnchor, constant: -18)
        ])
        content.addArrangedSubview(inset(holdingsCard))
        content.setCustomSpacing(16, after: content.arrangedSubviews.last!)
        content.addArrangedSubview(inset(polkaswapCard))

        parallax = PortfolioParallaxController(layers: [
            .init(view: sky.stackAnchor, depth: PortfolioTheme.Depth.stack)
        ])
        parallax?.onRender = { [weak self] x, y in self?.sky.setTilt(x: x, y: y) }
        SoramitsuUI.updates.addObserver(self)
        stats?.onChange = { [weak self] model in self?.showStats(model, animated: true) }
        reload()
    }

    // MARK: Price

    private func showStats(_ model: TokenStatsFeed.Model, animated: Bool) {
        guard model.isShown, let symbol = self.model?.symbol else {
            statsRow.isHidden = true
            return
        }
        let view = statsView ?? makeStatsView(symbol: symbol)
        if statsRow.isHidden {
            statsRow.isHidden = false
            LitMotion.rise(statsCard)
        }
        view.show(model, animated: animated)
        showPrice()
    }

    private func makeStatsView(symbol: String) -> TokenStatsView {
        let view = TokenStatsView(symbol: symbol, bleed: 18)
        view.onRange = { [weak self] range in self?.stats?.select(range) }
        view.onScrub = { [weak self] point, range in self?.showPrice(at: point, range: range) }
        priceLabel.adjustsFontSizeToFitWidth = true
        priceLabel.minimumScaleFactor = 0.6
        priceChangeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = UIStackView(arrangedSubviews: [priceLabel, UIView(), priceChangeLabel])
        top.alignment = .firstBaseline
        top.spacing = 8
        let stack = UIStackView(arrangedSubviews: [top, view])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        statsCard.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: statsCard.contentView.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: statsCard.contentView.trailingAnchor, constant: -18),
            stack.topAnchor.constraint(equalTo: statsCard.contentView.topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: statsCard.contentView.bottomAnchor, constant: -18)
        ])
        statsView = view
        return view
    }

    /// The price now and what it did over the line's range, or the price at the moment under the finger.
    private func showPrice(at point: ValueSeries.Point? = nil, range: StatsRange? = nil) {
        guard let line = stats?.model.chart, let last = line.series.points.last else {
            // The line is being read: the figure comes with it.
            priceLabel.text = " "
            priceChangeLabel.text = nil
            return
        }
        let tokens = PortfolioTheme.tokens
        priceLabel.textColor = tokens.textPrimary
        priceLabel.text = TokenStatsView.priceText(point?.value ?? last.value)
        if let point, let range {
            priceChangeLabel.text = StatsFormat.moment(point.time, range: range)
            priceChangeLabel.textColor = tokens.textSecondary
        } else if let relative = line.series.relativeChange {
            let isFlat = PortfolioFormat.isFlat(Decimal(relative * 100))
            priceChangeLabel.text = (isFlat ? "" : relative < 0 ? "▼ " : "▲ ") + StatsFormat.percent(relative) + " · " + line.range.title()
            priceChangeLabel.textColor = isFlat ? tokens.textSecondary : relative < 0 ? tokens.error : tokens.success
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setNavigationBarHidden(false, animated: animated)
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        parallax?.surface = sky
        parallax?.start()
        followScroll()
        #if !F_RELEASE
        if let tilt = PortfolioDebugOptions.injectedTilt {
            parallax?.inject(x: tilt.x, y: tilt.y)
        }
        #endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        parallax?.stop()
        sky.setLooping(false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = view.safeAreaInsets.top
        guard sky.topInset != inset else { return }
        sky.topInset = inset
        skyTop?.constant = -inset
        skyHeight?.constant = inset + PortfolioTheme.Sky.tokenHeight + PortfolioTheme.Sky.skirt
    }

    /// The rings lag behind the page and rest once it has covered them.
    private func followScroll() {
        let isShown = scrollView.contentOffset.y < 240
        sky.setScroll(offset: scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
        parallax?.setHeroVisible(isShown)
        sky.setLooping(isShown)
    }

    private func inset(_ view: UIView) -> UIView {
        let wrapper = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        wrapper.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 16),
            view.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -16),
            view.topAnchor.constraint(equalTo: wrapper.topAnchor),
            view.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor)
        ])
        return wrapper
    }

    func reload(forceAppearance: Bool = false) {
        guard isViewLoaded else { return }
        guard let model = modelProvider(tokenId, selectedHoldingId) else {
            self.model = nil
            scrollView.isHidden = true
            navigationItem.title = nil
            if let navigation = navigationController {
                if navigation.topViewController === self {
                    navigation.popViewController(animated: true)
                } else if navigation.viewControllers.contains(where: { $0 === self }) {
                    navigation.setViewControllers(navigation.viewControllers.filter { $0 !== self }, animated: false)
                }
            }
            return
        }
        selectedHoldingId = model.panel?.holdingId
        guard forceAppearance || self.model != model else { return }
        self.model = model
        stats?.update(price: model.priceUSD, liquidityUSD: nil)
        if let stats { showStats(stats.model, animated: false) }
        statsCard.apply()
        scrollView.isHidden = false
        let tokens = PortfolioTheme.tokens
        view.backgroundColor = tokens.canvas
        showPlaces(model, animated: false)
        symbolLabel.text = model.symbol
        symbolLabel.textColor = tokens.textPrimary
        nameLabel.text = model.name
        nameLabel.textColor = tokens.textSecondary
        // "XOR XOR": the name says nothing the symbol has not.
        nameLabel.isHidden = model.name.caseInsensitiveCompare(model.symbol) == .orderedSame
        amountLabel.text = model.amount
        amountLabel.textColor = tokens.textPrimary
        // The small line under the amount: its dollar value, change and share. Never "Price unavailable"
        // or the testnet dash under what the user holds: without a dollar value that part is left out,
        // and with nothing left the line is not shown.
        let summary = NSMutableAttributedString()
        func add(_ part: String, _ color: UIColor) {
            guard !part.isEmpty else { return }
            summary.append(NSAttributedString(string: (summary.length > 0 ? "   " : "") + part,
                                              attributes: [.foregroundColor: color]))
        }
        add(PortfolioPresenter.fiatLine(model.value), tokens.textSecondary)
        add(model.change ?? "", model.direction == .down ? tokens.error : tokens.success)
        add(model.share, tokens.textSecondary)
        summaryLabel.attributedText = summary
        summaryLabel.isHidden = summary.length == 0
        sectionTitle.textColor = tokens.textPrimary
        countsLabel.setEyebrow(model.counts, color: tokens.textSecondary)
        navigationItem.title = scrollView.contentOffset.y > 220 ? PortfolioStrings.format("%@ · where it lives", model.symbol) : nil
        buildHoldings(model)
        buildPolkaswap(model)
    }

    /// The ring, and its legend under the total: with one network there is nothing to tell apart.
    private func showPlaces(_ model: PortfolioDetailModel, animated: Bool) {
        if !model.rings.contains(pickedNetwork ?? "") { pickedNetwork = nil }
        sky.apply(PortfolioSkyModel(rings: model.rings, highlightedKey: pickedNetwork,
                                    coin: model.tokenId == PortfolioSnapshotBuilder.xorId ? nil : model.icon), animated: animated)
        placesRow.isHidden = model.places.count < 2
        placesRow.configure(model.places.map { place in
            let name = PortfolioStrings.networkName(place.network), key = place.network.rawValue
            return PortfolioLegendChip(key: key, title: name, percent: place.amount, slot: place.slot,
                                       isSelected: key == pickedNetwork, opensToken: false,
                                       accessibilityLabel: "\(name), \(place.amount) \(model.symbol)")
        })
    }

    /// A network picked on the ring or its legend stands up, and its largest holding opens in the list. Picked again, the
    /// ring is whole.
    private func pick(_ key: String) {
        guard let model, let place = model.places.first(where: { $0.network.rawValue == key }) else { return }
        pickedNetwork = pickedNetwork == key ? nil : key
        showPlaces(model, animated: true)
        if pickedNetwork != nil { select(place.holdingId) }
    }

    private func select(_ holdingId: String) {
        guard holdingId != selectedHoldingId else { return }
        selectedHoldingId = holdingId
        if UIAccessibility.isReduceMotionEnabled {
            reload()
        } else {
            UIView.animate(withDuration: NeonMotion.base) {
                self.reload()
                self.view.layoutIfNeeded()
            }
        }
        if let index = model?.holdings.firstIndex(where: { $0.id == holdingId }),
           holdingsStack.arrangedSubviews.indices.contains(index) {
            UIAccessibility.post(notification: .layoutChanged, argument: holdingsStack.arrangedSubviews[index])
        }
    }

    // MARK: Holdings

    private func buildHoldings(_ model: PortfolioDetailModel) {
        holdingsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        holdingsCard.apply()
        for (index, holding) in model.holdings.enumerated() {
            let row = PortfolioDetailHoldingRow()
            row.configure(holding, showsSeparator: index > 0 && !(model.holdings[index - 1].isSelected))
            row.onTap = { [weak self] in
                self?.pickedNetwork = nil
                self?.select(holding.id)
            }
            if holding.isSelected, let panel = model.panel {
                let container = UIStackView(arrangedSubviews: [row, makePanel(panel, symbol: model.symbol)])
                container.axis = .vertical
                container.isLayoutMarginsRelativeArrangement = true
                container.insetsLayoutMarginsFromSafeArea = false
                let accent = UIView()
                accent.backgroundColor = PortfolioTheme.flowerPink
                accent.layer.cornerRadius = 1.5
                accent.translatesAutoresizingMaskIntoConstraints = false
                let wrapper = UIView()
                wrapper.backgroundColor = PortfolioTheme.isDark ? PortfolioTheme.flowerPink.withAlphaComponent(0.07)
                    : PortfolioTheme.flowerPink.withAlphaComponent(0.04)
                container.translatesAutoresizingMaskIntoConstraints = false
                wrapper.addSubview(container)
                wrapper.addSubview(accent)
                NSLayoutConstraint.activate([
                    container.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor),
                    container.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
                    container.topAnchor.constraint(equalTo: wrapper.topAnchor),
                    container.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -16),
                    accent.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 4),
                    accent.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 12),
                    accent.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -12),
                    accent.widthAnchor.constraint(equalToConstant: 3)
                ])
                holdingsStack.addArrangedSubview(wrapper)
            } else {
                holdingsStack.addArrangedSubview(row)
            }
        }
    }

    private func makePanel(_ panel: PortfolioDetailModel.Panel, symbol: String) -> UIView {
        let tokens = PortfolioTheme.tokens
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.insetsLayoutMarginsFromSafeArea = false
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 2, leading: 16, bottom: 0, trailing: 16)

        // Breakdown: a bar with a pattern for the locked part, never colour alone.
        let breakdown = PortfolioBreakdownView()
        breakdown.configure(panel)
        stack.addArrangedSubview(breakdown)

        let route = PortfolioRouteCard()
        route.configure(panel.route)
        stack.addArrangedSubview(route)

        if let note = panel.switchNote {
            let label = UILabel.portfolio(FontType.paragraphS, .footnote, color: tokens.textSecondary, lines: 0, maximum: 26)
            let attachment = NSTextAttachment(image: PortfolioGlyphs.symbol("arrow.triangle.2.circlepath", pointSize: 12,
                                                                            color: tokens.info) ?? UIImage())
            let text = NSMutableAttributedString(attachment: attachment)
            text.append(NSAttributedString(string: " " + note))
            label.attributedText = text
            stack.addArrangedSubview(label)
        }

        let primary = PortfolioPrimaryButton(title: panel.primary.title,
                                             style: panel.primary.kind == .swap ? .swap : .primary,
                                             showsFlower: panel.primary.kind == .swap) { [weak self] in
            self?.onAction?(panel.primary.kind, panel.holdingId)
        }
        primary.isEnabled = panel.primary.isEnabled
        stack.addArrangedSubview(primary)
        if let reason = panel.primary.reason, reason != panel.route.text {
            stack.addArrangedSubview(reasonLabel(reason))
        }
        let secondary = UIStackView()
        secondary.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        secondary.spacing = 10
        secondary.distribution = .fillEqually
        var reasons: [String] = []
        for action in panel.secondary {
            let button = PortfolioSecondaryButton(action: action) { [weak self] in
                self?.onAction?(action.kind, panel.holdingId)
            }
            secondary.addArrangedSubview(button)
            if let reason = action.reason, reason != panel.route.text { reasons.append("\(action.title): \(reason)") }
        }
        stack.addArrangedSubview(secondary)
        reasons.forEach { stack.addArrangedSubview(reasonLabel($0)) }
        return stack
    }

    private func reasonLabel(_ text: String) -> UILabel {
        let label = UILabel.portfolio(FontType.textXS, .caption1, color: PortfolioTheme.textSecondary, lines: 0, maximum: 22)
        label.text = text
        return label
    }

    // MARK: Polkaswap card

    private func buildPolkaswap(_ model: PortfolioDetailModel) {
        polkaswapStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        polkaswapCard.apply()
        let tokens = PortfolioTheme.tokens
        let badge = UIImageView(image: PortfolioGlyphs.flowerImage(size: 26, color: .white))
        badge.contentMode = .center
        badge.backgroundColor = PortfolioTheme.flowerPink
        badge.layer.cornerRadius = 24
        badge.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([badge.widthAnchor.constraint(equalToConstant: 48),
                                     badge.heightAnchor.constraint(equalToConstant: 48)])
        let title = UILabel.portfolio(FontType.headline2, .title3, maximum: 32)
        title.text = "Polkaswap"
        title.textColor = tokens.textPrimary
        let detail = UILabel.portfolio(FontType.paragraphS, .subheadline, color: tokens.textSecondary, lines: 0, maximum: 26)
        detail.text = PortfolioStrings.text("The SORA DEX. Swaps happen on SORA2, so the token has to be there.")
        let texts = UIStackView(arrangedSubviews: [title, detail])
        texts.axis = .vertical
        texts.spacing = 2
        let top = UIStackView(arrangedSubviews: [badge, texts])
        top.axis = .horizontal
        top.spacing = 14
        top.alignment = .center
        polkaswapStack.addArrangedSubview(top)
        // Only what is still to do: ticks for what is already true were a list to read past.
        for check in model.polkaswap.checks where !check.isMet {
            let symbol = check.isMet ? "checkmark" : "circle"
            let color = check.isMet ? tokens.success : tokens.textTertiary
            let label = UILabel.portfolio(FontType.textS, .subheadline, lines: 0, maximum: 26)
            let text = NSMutableAttributedString(attachment: NSTextAttachment(
                image: PortfolioGlyphs.symbol(symbol, pointSize: 13, weight: .bold, color: color) ?? UIImage()))
            text.append(NSAttributedString(string: "  " + check.text, attributes: [.foregroundColor: tokens.textPrimary]))
            label.attributedText = text
            label.accessibilityLabel = check.text + ", " + (check.isMet ? PortfolioStrings.text("Done")
                                                                        : PortfolioStrings.text("Not yet"))
            polkaswapStack.addArrangedSubview(label)
        }
        let action = model.polkaswap.action
        if action.kind == .swap, let id = model.polkaswap.holdingId,
           let source = model.holdings.first(where: { $0.id == id && !$0.isSelected }) {
            polkaswapStack.addArrangedSubview(reasonLabel(source.walletName + " · " + source.availability))
        }
        // A raised pad: the holding's own action above is the page's one slab of red glass.
        let button = PortfolioSecondaryButton(action: action) { [weak self] in
            guard let self else { return }
            if action.kind == .swap {
                self.onPolkaswap?(self.model?.polkaswap.holdingId)
            } else {
                self.onAction?(.receiveOnSora2, self.selectedHoldingId ?? "")
            }
        }
        polkaswapStack.setCustomSpacing(16, after: polkaswapStack.arrangedSubviews.last!)
        polkaswapStack.addArrangedSubview(button)
        if let reason = action.reason, reason != PortfolioStrings.polkaswapRunsOnSora2 {
            polkaswapStack.addArrangedSubview(reasonLabel(reason))
        }
    }
}

extension PortfolioDetailViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let model else { return }
        let title = scrollView.contentOffset.y > 220 ? PortfolioStrings.format("%@ · where it lives", model.symbol) : nil
        if navigationItem.title != title { navigationItem.title = title }
        followScroll()
    }
}

extension PortfolioDetailViewController: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        guard options.contains(.palette) else { return }
        sky.applyTheme()
        reload(forceAppearance: true)
    }
}

/// The room the rings show in at the page's top. They lie behind the page, so it hands them their touches.
private final class PortfolioSkyRoom: UIView {
    weak var sky: PortfolioSkyView?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let sky, bounds.contains(point), sky.point(inside: convert(point, to: sky), with: event) else { return nil }
        return sky
    }
}

/// The legend of a token's ring: each network and the amount there, in a row that scrolls or, under the largest text, in a
/// column.
private final class PortfolioPlacesRow: UIScrollView {
    var onPick: ((String) -> Void)?
    private let stack = UIStackView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsHorizontalScrollIndicator = false
        clipsToBounds = false
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: frameLayoutGuide.heightAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 40)
        ])
        layoutForContentSize()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ chips: [PortfolioLegendChip]) {
        while stack.arrangedSubviews.count > chips.count { stack.arrangedSubviews.last?.removeFromSuperview() }
        while stack.arrangedSubviews.count < chips.count {
            let chip = PortfolioLegendChipView()
            chip.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            stack.addArrangedSubview(chip)
        }
        for (view, chip) in zip(stack.arrangedSubviews, chips) { (view as? PortfolioLegendChipView)?.configure(chip) }
    }

    private func layoutForContentSize() {
        let isLarge = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        stack.axis = isLarge ? .vertical : .horizontal
        stack.alignment = isLarge ? .leading : .center
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        layoutForContentSize()
    }

    @objc private func tapped(_ sender: PortfolioLegendChipView) { onPick?(sender.key) }
}

/// A holding row in Where it lives: the network and wallet, the token amount over its dollar value.
final class PortfolioDetailHoldingRow: UIControl {
    var onTap: (() -> Void)?
    private let separator = UIView()
    private let badge = PortfolioTokenIconView(size: 36)
    private let title = UILabel.portfolio(FontType.textBoldM, .body, maximum: 30)
    private let availability = UILabel.portfolio(FontType.textXS, .caption1, lines: 0, maximum: 24)
    private let dot = UIView()
    private let subtitle = UILabel.portfolio(FontType.textS, .subheadline, color: PortfolioTheme.textSecondary, maximum: 26)
    private let tagView = PortfolioTagView()
    private let amount = UILabel.portfolio(FontType.amountM, .body, maximum: 30)
    private let value = UILabel.portfolio(FontType.amountS, .subheadline, color: PortfolioTheme.textSecondary, maximum: 26)

    override init(frame: CGRect) {
        super.init(frame: frame)
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)
        dot.layer.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        // The network and its balance share the first line. The wallet name and network tag
        // can use the whole text column below it, including the space under a long amount.
        title.setContentCompressionResistancePriority(.required, for: .horizontal)
        tagView.setContentCompressionResistancePriority(.required, for: .horizontal)
        tagView.setContentHuggingPriority(.required, for: .horizontal)
        amount.setContentCompressionResistancePriority(.defaultHigh + 2, for: .horizontal)
        amount.adjustsFontSizeToFitWidth = true
        amount.minimumScaleFactor = 0.75
        subtitle.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        subtitle.numberOfLines = 0
        value.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let subtitleLine = UIStackView(arrangedSubviews: [dot, subtitle, tagView])
        subtitleLine.spacing = 6
        subtitleLine.alignment = .center
        let right = UIStackView(arrangedSubviews: [amount, value])
        right.axis = .vertical
        right.spacing = 3
        right.alignment = .trailing
        amount.textAlignment = .right
        value.textAlignment = .right
        value.adjustsFontSizeToFitWidth = true
        value.minimumScaleFactor = 0.75
        let balanceLine = UIStackView(arrangedSubviews: [title, UIView(), right])
        balanceLine.spacing = 6
        balanceLine.alignment = .top
        let texts = UIStackView(arrangedSubviews: [balanceLine, subtitleLine, availability])
        texts.axis = .vertical
        texts.spacing = 3
        let main = UIStackView(arrangedSubviews: [badge, texts])
        main.spacing = 12
        main.alignment = .center
        main.isUserInteractionEnabled = false
        main.translatesAutoresizingMaskIntoConstraints = false
        addSubview(main)
        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 64),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
            main.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            main.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            main.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            main.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 68)
        ])
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ holding: PortfolioDetailModel.Holding, showsSeparator: Bool) {
        let tokens = PortfolioTheme.tokens
        separator.backgroundColor = tokens.hairline
        separator.isHidden = !showsSeparator
        badge.configure(.network(holding.network))
        title.text = PortfolioStrings.networkName(holding.network)
        title.textColor = tokens.textPrimary
        subtitle.text = holding.walletName
        subtitle.textColor = tokens.textSecondary
        dot.isHidden = holding.walletSlot == nil
        dot.backgroundColor = holding.walletSlot.map(PortfolioTheme.color(for:))
        if let tag = holding.tag {
            tagView.configure(tag)
            tagView.isHidden = false
        } else {
            tagView.isHidden = true
        }
        availability.text = holding.availability
        availability.textColor = tokens.textSecondary
        availability.isHidden = holding.isSelected
        amount.text = holding.amount
        amount.textColor = tokens.textPrimary
        value.text = holding.value
        value.isHidden = holding.value.isEmpty
        value.textColor = tokens.textSecondary
        accessibilityLabel = holding.accessibilityLabel
        accessibilityTraits = holding.isSelected ? [.button, .selected] : .button
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.7 : 1 }
    }

    @objc private func tapped() { onTap?() }
}

/// Transferable, Locked and Total counted, with a bar: solid for transferable, striped for locked.
final class PortfolioBreakdownView: UIView {
    private let bar = PortfolioBreakdownBar()
    private let rows = UIStackView()
    private lazy var backing = LitBacking(host: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backing.style = .pressed(floor: nil, depth: 2.6)
        rows.axis = .vertical
        rows.spacing = 10
        let stack = UIStackView(arrangedSubviews: [bar, rows])
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 8),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ panel: PortfolioDetailModel.Panel) {
        bar.fraction = CGFloat(panel.transferableFraction)
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        rows.addArrangedSubview(row(swatch: .solid, title: PortfolioStrings.transferable, value: panel.transferable))
        rows.addArrangedSubview(row(swatch: .striped, title: PortfolioStrings.locked, value: panel.locked))
        rows.addArrangedSubview(row(swatch: nil, title: PortfolioStrings.totalCounted, value: panel.total))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backing.layout(radius: 16)
    }

    private enum Swatch {
        case solid
        case striped
    }

    private func row(swatch: Swatch?, title: String, value: String) -> UIView {
        let tokens = PortfolioTheme.tokens
        let label = UILabel.portfolio(FontType.textM, .body, color: tokens.textSecondary, maximum: 28)
        label.text = title
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        let amount = UILabel.portfolio(FontType.amountM, .body, maximum: 28)
        amount.text = value
        amount.textAlignment = .right
        amount.adjustsFontSizeToFitWidth = true
        amount.minimumScaleFactor = 0.7
        var views: [UIView] = []
        if let swatch {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 12)).image { _ in
                let rect = CGRect(x: 0, y: 0, width: 12, height: 12)
                let path = UIBezierPath(roundedRect: rect, cornerRadius: 3)
                switch swatch {
                case .solid:
                    PortfolioTheme.flowerPink.setFill()
                    path.fill()
                case .striped:
                    PortfolioBreakdownBar.lockedFill.setFill()
                    path.fill()
                    path.addClip()
                    PortfolioBreakdownBar.lockedStripe.setStroke()
                    for offset in stride(from: -12, through: 12, by: 4) {
                        let line = UIBezierPath()
                        line.move(to: CGPoint(x: CGFloat(offset), y: 12))
                        line.addLine(to: CGPoint(x: CGFloat(offset) + 12, y: 0))
                        line.lineWidth = 1.5
                        line.stroke()
                    }
                }
            }
            let swatchView = UIImageView(image: image)
            swatchView.setContentHuggingPriority(.required, for: .horizontal)
            views.append(swatchView)
        }
        views += [label, UIView(), amount]
        let line = UIStackView(arrangedSubviews: views)
        line.spacing = 10
        line.alignment = .center
        line.isAccessibilityElement = true
        line.accessibilityLabel = "\(title), \(AmountThreshold.spoken(value))"
        return line
    }
}

/// The breakdown's bar: a solid transferable part, a gap, then the locked part in stripes.
final class PortfolioBreakdownBar: UIView {
    // Ink stripes, not violet: the page is white and red.
    static let lockedFill = Lit.inkTertiary.withAlphaComponent(0.22)
    static let lockedStripe = Lit.inkSecondary

    var fraction: CGFloat = 1 {
        didSet { setNeedsLayout() }
    }

    private let solid = UIView()
    private let locked = UIView()
    private let stripes = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        layer.cornerRadius = 4
        layer.cornerCurve = .continuous
        clipsToBounds = true
        addSubview(solid)
        addSubview(locked)
        locked.clipsToBounds = true
        locked.layer.addSublayer(stripes)
        solid.backgroundColor = PortfolioTheme.flowerPink
        locked.backgroundColor = Self.lockedFill
        stripes.strokeColor = Self.lockedStripe.cgColor
        stripes.lineWidth = 2
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let share = min(1, max(0, fraction))
        let width = bounds.width
        let solidWidth = (width * share).rounded()
        let gap: CGFloat = share > 0 && share < 1 ? 2 : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        solid.frame = CGRect(x: 0, y: 0, width: solidWidth, height: bounds.height)
        locked.frame = CGRect(x: solidWidth + gap, y: 0, width: max(0, width - solidWidth - gap), height: bounds.height)
        let path = UIBezierPath()
        var x: CGFloat = -bounds.height
        while x < locked.bounds.width + bounds.height {
            path.move(to: CGPoint(x: x, y: bounds.height))
            path.addLine(to: CGPoint(x: x + bounds.height, y: 0))
            x += 5
        }
        stripes.frame = locked.bounds
        stripes.path = path.cgPath
        CATransaction.commit()
    }
}

/// What stands between the holding and a swap.
final class PortfolioRouteCard: UIView {
    private let chips = UIStackView()
    private let text = UILabel.portfolio(FontType.paragraphS, .subheadline, lines: 0, maximum: 28)
    private lazy var backing = LitBacking(host: self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        chips.axis = .horizontal
        chips.spacing = 8
        chips.alignment = .center
        let stack = UIStackView(arrangedSubviews: [chips, text])
        stack.axis = .vertical
        stack.spacing = 10
        stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14)
        ])
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ route: PortfolioDetailModel.Route) {
        let tokens = PortfolioTheme.tokens
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        chips.addArrangedSubview(networkChip(route.network))
        switch route.style {
        case .ready:
            chips.addArrangedSubview(arrow(dashed: false))
            chips.addArrangedSubview(polkaswapChip(dimmed: false))
            backing.style = .pressed(floor: PortfolioTheme.tintedFloor(PortfolioTheme.flowerPink), depth: 2.2)
        case .noRoute:
            chips.addArrangedSubview(arrow(dashed: true))
            chips.addArrangedSubview(polkaswapChip(dimmed: true))
            backing.style = .pressed(floor: nil, depth: 2.2)
        case .notListed:
            backing.style = .pressed(floor: nil, depth: 2.2)
        case .test:
            let tag = PortfolioTagView()
            tag.configure(.network(.testnet))
            chips.addArrangedSubview(tag)
            backing.style = .pressed(floor: PortfolioTheme.tintedFloor(tokens.warning), depth: 2.2)
        }
        text.text = route.text
        text.textColor = tokens.textPrimary
        accessibilityLabel = route.text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backing.layout(radius: 16)
    }

    private func networkChip(_ network: PortfolioNetwork) -> UIView {
        chip(icon: PortfolioBadges.network(network, size: 22), title: PortfolioStrings.networkName(network), dimmed: false)
    }

    private func polkaswapChip(dimmed: Bool) -> UIView {
        chip(icon: PortfolioGlyphs.flowerImage(size: 18), title: "Polkaswap", dimmed: dimmed)
    }

    private func chip(icon: UIImage?, title: String, dimmed: Bool) -> UIView {
        let tokens = PortfolioTheme.tokens
        let image = UIImageView(image: icon)
        image.contentMode = .center
        let label = UILabel.portfolio(FontType.textBoldS, .subheadline, maximum: 24)
        label.text = title
        label.textColor = tokens.textPrimary
        let stack = UIStackView(arrangedSubviews: [image, label])
        stack.spacing = 6
        stack.alignment = .center
        stack.isLayoutMarginsRelativeArrangement = true
        stack.insetsLayoutMarginsFromSafeArea = false
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 5, leading: 6, bottom: 5, trailing: 12)
        stack.backgroundColor = PortfolioTheme.isDark ? UIColor.white.withAlphaComponent(0.07) : tokens.surface
        stack.layer.cornerRadius = 16
        stack.alpha = dimmed ? 0.45 : 1
        return stack
    }

    private func arrow(dashed: Bool) -> UIView {
        let view = UIImageView(image: PortfolioGlyphs.symbol(dashed ? "arrow.right" : "arrow.right", pointSize: 12,
                                                             color: PortfolioTheme.textSecondary))
        view.alpha = dashed ? 0.45 : 1
        return view
    }
}

/// An outlined capsule action with an optional unavailable state.
final class PortfolioSecondaryButton: UIControl {
    private let label = UILabel.portfolio(FontType.buttonM, .headline, maximum: 26)
    private let glyph = UIImageView()
    private let handler: () -> Void
    private lazy var backing = LitBacking(host: self)

    init(action: PortfolioDetailModel.Action, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        let tokens = PortfolioTheme.tokens
        backing.style = .raised(elevation: 8)
        switch action.kind {
        case .send: glyph.image = PortfolioGlyphs.symbol("arrow.up.right", pointSize: 15, color: tokens.textPrimary)
        case .move: glyph.image = PortfolioGlyphs.moveImage(size: 20, color: tokens.textPrimary)
        case .swap: glyph.image = PortfolioGlyphs.flowerImage(size: 18)
        case .receiveOnSora2: glyph.image = PortfolioGlyphs.symbol("arrow.down.left", pointSize: 15, color: tokens.textPrimary)
        }
        label.text = action.title
        label.textColor = tokens.textPrimary
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.75
        let stack = UIStackView(arrangedSubviews: [glyph, label])
        stack.spacing = 8
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 12),
            stack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 10)
        ])
        isEnabled = action.isEnabled
        alpha = action.isEnabled ? 1 : 0.45
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityLabel = action.title
        accessibilityTraits = action.isEnabled ? .button : [.button, .notEnabled]
        accessibilityHint = action.reason
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backing.layout(radius: bounds.height / 2)
    }

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { LitMotion.press(self, pressed: isHighlighted) } }
    }

    @objc private func tapped() { handler() }
}
