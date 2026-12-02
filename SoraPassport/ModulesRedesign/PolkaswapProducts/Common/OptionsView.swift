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
import SoraUIKit
import UIKit

/// The swap's two settings, each in a row of its own in one card: the market the swap is routed through,
/// and the slippage it tolerates. A row says what it sets, shows the value on a pad at its far side, and
/// opens the setting's screen wherever it is tapped. The two are told apart by their words and glyphs,
/// not by guessing which of two like pads is which.
final class OptionsView: SoramitsuView {

    /// One setting: a glyph, its name, and its value on a pad. The whole row is the button.
    final class Row: UIControl {
        let glyphView = UIImageView()
        let stack = UIStackView()
        fileprivate weak var valueButton: SoramitsuButton?
        fileprivate weak var nameLabel: SoramitsuLabel?

        init(glyph: String, name: SoramitsuLabel, value: SoramitsuButton, identifier: String) {
            super.init(frame: .zero)
            valueButton = value
            nameLabel = name
            translatesAutoresizingMaskIntoConstraints = false
            glyphView.image = OptionsView.glyph(glyph)
            glyphView.contentMode = .center
            glyphView.setContentHuggingPriority(.required, for: .horizontal)
            glyphView.setContentCompressionResistancePriority(.required, for: .horizontal)
            let spacer = UIView()
            spacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
            spacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            // Every touch in the row is the row's: the value's pad is drawn here, not pressed on its own.
            stack.isUserInteractionEnabled = false
            stack.addArrangedSubview(glyphView)
            stack.addArrangedSubview(name)
            stack.addArrangedSubview(spacer)
            stack.addArrangedSubview(value)
            addSubview(stack)
            // The heights are below required: a row hidden in its stack (a pool has no market) is made zero high.
            let top = stack.topAnchor.constraint(equalTo: topAnchor, constant: 6)
            let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
            let height = heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
            [top, bottom, height].forEach { $0.priority = UILayoutPriority(999) }
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
                top, bottom, height,
                glyphView.widthAnchor.constraint(equalToConstant: 20)
            ])
            // A tap anywhere in the row is a tap on its value.
            addTarget(self, action: #selector(tapped), for: .touchUpInside)
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityIdentifier = identifier
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        @objc private func tapped() {
            valueButton?.sendActions(for: .touchUpInside)
        }

        override var isHighlighted: Bool {
            didSet { alpha = isHighlighted ? 0.6 : 1 }
        }

        // Read as one thing: "Market, Smart, button".
        override var accessibilityLabel: String? {
            get { nameLabel?.sora.text }
            set { super.accessibilityLabel = newValue }
        }

        override var accessibilityValue: String? {
            get { valueButton?.sora.title }
            set { super.accessibilityValue = newValue }
        }

        override func accessibilityActivate() -> Bool {
            guard isUserInteractionEnabled else { return false }
            tapped()
            return true
        }

        /// A row that only shows its setting (on a confirmation) is read as text and cannot be pressed.
        var isEditable = true {
            didSet {
                isUserInteractionEnabled = isEditable
                accessibilityTraits = isEditable ? .button : .staticText
            }
        }
    }

    let stackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        view.sora.axis = .vertical
        view.sora.alignment = .fill
        view.clipsToBounds = false
        view.spacing = 0
        return view
    }()

    private let cardView: SoramitsuView = {
        let view = SoramitsuView()
        view.sora.cornerRadius = .max
        view.sora.backgroundColor = .bgSurface
        view.sora.borderWidth = 1
        view.sora.borderColor = .bgSurfaceVariant
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    public let slipageTitleLabel: SoramitsuLabel = {
        let label = OptionsView.nameLabel()
        label.sora.text = R.string.localizable.slippage(preferredLanguages: .currentLocale)
        return label
    }()
    
    public lazy var slipageButton: SoramitsuButton = {
        let button = OptionsView.valueButton()
        // The value opens an editor.
        button.sora.rightImage = OptionsView.glyph("chevron.right", size: 11)
        return button
    }()
    
    public let marketLabel: SoramitsuLabel = {
        let label = OptionsView.nameLabel()
        label.sora.text = R.string.localizable.polkaswapMarket(preferredLanguages: .currentLocale)
        return label
    }()
    
    public lazy var marketButton: SoramitsuButton = {
        let button = OptionsView.valueButton()
        button.sora.title = "Smart"
        // The value is one of a list.
        button.sora.rightImage = OptionsView.glyph("chevron.up.chevron.down", size: 11)
        return button
    }()

    private(set) lazy var marketRow = Row(glyph: "arrow.triangle.branch", name: marketLabel, value: marketButton,
                                          identifier: "swap.market")
    private(set) lazy var slippageRow = Row(glyph: "plusminus", name: slipageTitleLabel, value: slipageButton,
                                            identifier: "swap.slippage")
    private let rule = LitEngravedLine()

    /// False where the settings are only shown (a confirmation): no chevrons, nothing to press.
    var isEditable = true {
        didSet {
            marketRow.isEditable = isEditable
            slippageRow.isEditable = isEditable
            slipageButton.sora.rightImage = isEditable ? OptionsView.glyph("chevron.right", size: 11) : nil
            marketButton.sora.rightImage = isEditable ? OptionsView.glyph("chevron.up.chevron.down", size: 11) : nil
        }
    }

    /// The market row is for swaps only: a pool has no market to choose.
    var showsMarket = true {
        didSet {
            marketRow.isHidden = !showsMarket
            rule.isHidden = !showsMarket
            marketLabel.sora.isHidden = !showsMarket
            marketButton.sora.isHidden = !showsMarket
        }
    }

    private static func nameLabel() -> SoramitsuLabel {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldS
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .left
        label.sora.dynamicTextStyle = .subheadline
        label.sora.dynamicTextMaximumPointSize = 24
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }

    private static func valueButton() -> SoramitsuButton {
        let button = SoramitsuButton(size: .extraSmall, type: .bleached(.secondary))
        button.sora.horizontalOffset = 12
        button.sora.cornerRadius = .circle
        button.sora.imageSize = 14
        // The pad's shadow falls outside it.
        button.clipsToBounds = false
        button.isAccessibilityElement = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    static func glyph(_ name: String, size: CGFloat = 13) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .bold))?
            .withTintColor(Lit.lacquerText, renderingMode: .alwaysOriginal)
    }
    
    init() {
        super.init(frame: .zero)
        setup()
        setupLayout()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        clipsToBounds = false
        sora.backgroundColor = .custom(uiColor: .clear)
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(cardView)
        cardView.addSubview(stackView)
        stackView.addArrangedSubviews(marketRow, rule, slippageRow)
    }

    private func setupLayout() {
        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: trailingAnchor),
            cardView.topAnchor.constraint(equalTo: topAnchor),
            cardView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stackView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 2),
            stackView.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -2)
        ])
    }
}
