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
import SoraUIKit
import UIKit

/// Explore's page: the network's figures, Prediction markets, the tokens and the pools worth looking at, one card each.
final class ExploreHomeView: UIView, UIScrollViewDelegate {
    var openPredictionMarkets: (() -> Void)?
    var createPool: (() -> Void)?
    var compare: (() -> Void)?
    private let compareButton = UIButton(type: .system)
    var selectToken: ((ExploreAssetViewModel) -> Void)?
    var selectPool: ((ExplorePoolViewModel) -> Void)?

    var showsPredictionMarkets = false {
        didSet { marketsRow.isHidden = !showsPredictionMarkets }
    }

    let networkCard = NetworkStatsCard()
    let marketsRow = ExploreHomeRow(content: CategoryItem(frame: .zero))
    let tokensCard = ExploreHomeCard(row: { ExploreAssetView() })
    let poolsCard = ExploreHomeCard(row: { ExplorePoolView() })

    let priceNote: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.isHidden = true
        return label
    }()

    let createPoolButton: SoramitsuButton = {
        let button = SoramitsuButton(size: .small, type: .text(.primary))
        button.sora.horizontalOffset = 0
        return button
    }()

    private let scrollView: UIScrollView = {
        let view = UIScrollView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.alwaysBounceVertical = true
        view.showsVerticalScrollIndicator = false
        return view
    }()

    private let stack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 16
        return stack
    }()

    private var hasAppeared = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        setup()
        updateTexts()
        show(ExploreHomeContent())
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        placeCards()
        guard window != nil, !hasAppeared else { return }
        hasAppeared = true
        for (index, card) in stack.arrangedSubviews.filter({ !$0.isHidden }).enumerated() {
            LitMotion.rise(card, after: Double(index) * 0.05)
        }
    }

    /// The cards lie back a little as they come in from below.
    private func placeCards() {
        LitDepth.place(stack.arrangedSubviews.filter { !$0.isHidden }, in: scrollView)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        placeCards()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeCards()
    }

    func show(_ content: ExploreHomeContent) {
        priceNote.isHidden = !content.pricesAreMissing
        compareButton.isHidden = compare == nil || !content.canCompare
        let hadNetwork = !networkCard.isHidden
        networkCard.isHidden = content.network == .hidden
        networkCard.show(content.network, animated: window != nil)
        if !hadNetwork, !networkCard.isHidden, hasAppeared { LitMotion.rise(networkCard) }
        tokensCard.show(content.tokens, placeholder: ExploreAssetViewModel(),
                        configure: { row, token in
                            row.configure(with: token, rank: token.serialNumber)
                            row.showHistory(token.assetId.flatMap { content.histories[$0] })
                        },
                        select: { [weak self] in self?.selectToken?($0) })
        poolsCard.show(content.pools, placeholder: ExplorePoolViewModel(serialNumber: ""),
                       configure: { $0.configure(with: $1, rank: $1.serialNumber) },
                       select: { [weak self] in self?.selectPool?($0) })
    }

    func updateTexts() {
        compareButton.setTitle(WalletUX.text("Compare"), for: .normal)
        networkCard.updateTexts()
        let markets = marketsRow.content
        markets.titleLabel.sora.text = R.string.localizable.predictionMarkets(preferredLanguages: .currentLocale)
        markets.subtitleLabel.sora.text = R.string.localizable.pageTitlePolkamarkt(preferredLanguages: .currentLocale)
        marketsRow.describe([markets.titleLabel.sora.text, markets.subtitleLabel.sora.text])
        tokensCard.titleLabel.sora.text = PortfolioStrings.tokens
        poolsCard.titleLabel.sora.text = R.string.localizable.commonPools(preferredLanguages: .currentLocale)
        priceNote.sora.text = WalletUX.priceUnavailableText
        createPoolButton.sora.attributedText = SoramitsuTextItem(
            text: R.string.localizable.exploreCreatePool(preferredLanguages: .currentLocale),
            fontData: FontType.buttonM,
            textColor: .accentPrimary,
            alignment: .right
        )
    }

    private func setup() {
        let markets = marketsRow.content
        markets.sora.backgroundColor = .bgSurface
        markets.sora.cornerRadius = .max
        // Unclipped, so the row is a sheet with its shadow on the page.
        markets.sora.clipsToBounds = false
        markets.rightImageView.sora.picture = UIImage(systemName: "chart.bar.fill").map {
            .icon(image: $0, color: .custom(uiColor: Lit.lacquerText))
        }
        networkCard.isHidden = true
        marketsRow.isHidden = true
        marketsRow.isEnabled = true
        marketsRow.onTap = { [weak self] in self?.openPredictionMarkets?() }
        createPoolButton.sora.addHandler(for: .touchUpInside) { [weak self] in self?.createPool?() }
        compareButton.tintColor = Lit.lacquerText
        compareButton.titleLabel?.font = PortfolioTheme.font(FontType.textBoldS, .subheadline, maximum: 22)
        compareButton.accessibilityIdentifier = "explore.compare"
        compareButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        compareButton.addAction(UIAction { [weak self] _ in self?.compare?() }, for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [priceNote, compareButton])
        actions.axis = .vertical
        actions.alignment = .trailing
        tokensCard.setAccessory(actions)
        poolsCard.setAccessory(createPoolButton)

        addSubview(scrollView)
        scrollView.addSubview(stack)
        [networkCard, marketsRow, tokensCard, poolsCard].forEach(stack.addArrangedSubview)
        [networkCard, tokensCard, poolsCard].forEach { LitDepth.lean($0) }
        scrollView.delegate = self

        let content = scrollView.contentLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            content.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            // The column is the screen's: 16 points from the sides on a phone, the readable width in a wide window.
            stack.leadingAnchor.constraint(equalTo: litColumnGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: litColumnGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
        ])
    }
}

/// A sheet with a title, something at the end of the title's line, and rows.
final class ExploreHomeCard<Content: UIView>: SoramitsuView {
    /// Rows that stand in for the ones being loaded.
    static var placeholderCount: Int { 3 }

    let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        label.accessibilityTraits = .header
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return label
    }()

    let messageLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.paragraphM
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .center
        label.sora.numberOfLines = 0
        return label
    }()

    private(set) var rows: [ExploreHomeRow<Content>] = []

    private let header: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        return stack
    }()

    private let stack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        return stack
    }()

    private let makeContent: () -> Content

    init(row makeContent: @escaping () -> Content) {
        self.makeContent = makeContent
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        sora.backgroundColor = .bgSurface
        sora.cornerRadius = .max
        sora.clipsToBounds = false

        addSubview(stack)
        header.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(header)
        stack.addArrangedSubview(messageLabel)
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            messageLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setAccessory(_ view: UIView) {
        view.setContentHuggingPriority(.required, for: .horizontal)
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        header.addArrangedSubview(view)
    }

    func show<Row>(_ content: ExploreHomeRows<Row>, placeholder: Row,
                   configure: (Content, Row) -> Void, select: @escaping (Row) -> Void) {
        let items: [Row]
        let isLoading: Bool
        switch content {
        case .loading:
            isLoading = true
            // Grey bars that do not move look like broken rows, so without motion a word stands in for them.
            items = LitMotion.allowed ? Array(repeating: placeholder, count: Self.placeholderCount) : []
        case .loaded(let loaded):
            isLoading = false
            items = loaded
        }
        messageLabel.isHidden = !items.isEmpty
        messageLabel.sora.text = isLoading
            ? R.string.localizable.loading(preferredLanguages: .currentLocale)
            : R.string.localizable.commonErrorNotFoundTitle(preferredLanguages: .currentLocale)

        // Rows are kept and filled again, so VoiceOver stays on the one it is reading.
        while rows.count > items.count {
            rows.removeLast().removeFromSuperview()
        }
        while rows.count < items.count {
            let row = ExploreHomeRow(content: makeContent())
            rows.append(row)
            stack.addArrangedSubview(row)
        }
        for (row, item) in zip(rows, items) {
            configure(row.content, item)
            row.isEnabled = !isLoading
            row.onTap = isLoading ? nil : { select(item) }
            row.describe(isLoading ? [] : (row.content as? ExploreRowDescribing)?.spokenTexts ?? [])
        }
    }
}

/// What a row says, in the order it is read out.
protocol ExploreRowDescribing {
    var spokenTexts: [String?] { get }
}

/// One thing to tap.
final class ExploreHomeRow<Content: UIView>: UIControl {
    let content: Content
    var onTap: (() -> Void)?

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            LitMotion.press(self, pressed: isHighlighted)
        }
    }

    init(content: Content) {
        self.content = content
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        content.isUserInteractionEnabled = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        accessibilityTraits = .button
        addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// One element for VoiceOver, or none while there is nothing to say.
    func describe(_ texts: [String?]) {
        let label = texts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        isAccessibilityElement = !label.isEmpty
        accessibilityLabel = label.isEmpty ? nil : label
    }
}
