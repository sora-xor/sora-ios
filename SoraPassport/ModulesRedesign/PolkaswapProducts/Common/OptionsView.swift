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

/// The full row opens its setting. Confirmation reuses the labels as read-only values.
final class OptionsView: SoramitsuView {
    final class Row: UIControl {
        let stack = UIStackView()
        fileprivate weak var valueButton: SoramitsuButton?
        fileprivate weak var nameLabel: SoramitsuLabel?

        init(name: SoramitsuLabel, value: SoramitsuButton, identifier: String) {
            super.init(frame: .zero)
            valueButton = value
            nameLabel = name
            translatesAutoresizingMaskIntoConstraints = false
            let spacer = UIView()
            spacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
            spacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
            stack.axis = .horizontal
            stack.alignment = .center
            stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            // Every touch in the row is the row's: the value's pad is drawn here, not pressed on its own.
            stack.isUserInteractionEnabled = false
            stack.addArrangedSubview(name)
            stack.addArrangedSubview(spacer)
            stack.addArrangedSubview(value)
            addSubview(stack)
            // The heights are below required: a row hidden in its stack (a pool has no market) is made zero high.
            let top = stack.topAnchor.constraint(equalTo: topAnchor, constant: 6)
            let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6)
            let height = heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
            [top, bottom, height].forEach { $0.priority = UILayoutPriority(999) }
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
                top, bottom, height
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

        var requiredWidth: CGFloat {
            guard let nameLabel, let valueButton else { return .greatestFiniteMagnitude }
            let name = nameLabel.sizeThatFits(CGSize(width: 10_000, height: 100)).width
            let value = valueButton.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
            return 32 + 2 * stack.spacing + ceil(name) + ceil(value)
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
        view.sora.material = .solid
        view.sora.backgroundColor = .custom(uiColor: .white)
        view.sora.cornerRadius = .max
        view.layer.cornerCurve = .continuous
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

    private(set) lazy var marketRow = Row(name: marketLabel, value: marketButton,
                                          identifier: "swap.market")
    private(set) lazy var slippageRow = Row(name: slipageTitleLabel, value: slipageButton,
                                            identifier: "swap.slippage")
    private let rule = UIView()
    private lazy var horizontalRule = rule.heightAnchor.constraint(equalToConstant: 0.5)
    private lazy var verticalRule = rule.widthAnchor.constraint(equalToConstant: 0.5)
    private lazy var equalColumns = marketRow.widthAnchor.constraint(equalTo: slippageRow.widthAnchor)

    /// Keep both settings in a single row only when their names and values
    /// fit at the chosen text size. Pools have a single full-width setting.
    func prepare(forWidth width: CGFloat) {
        guard width > 0 else { return }
        let paired = showsMarket && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            && max(marketRow.requiredWidth, slippageRow.requiredWidth) * 2 + 1 <= width
        guard paired != (stackView.axis == .horizontal) else { return }
        horizontalRule.isActive = false
        verticalRule.isActive = false
        equalColumns.isActive = false
        stackView.rearranging { stackView.sora.axis = paired ? .horizontal : .vertical }
        equalColumns.isActive = paired
        (paired ? verticalRule : horizontalRule).isActive = true
    }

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
            if !showsMarket { prepare(forWidth: max(1, bounds.width)) }
            marketRow.isHidden = !showsMarket
            rule.isHidden = !showsMarket
            marketLabel.sora.isHidden = !showsMarket
            marketButton.sora.isHidden = !showsMarket
        }
    }

    private static func nameLabel() -> SoramitsuLabel {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.textColor = .fgSecondary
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
        let button = SoramitsuButton(size: .extraSmall, type: .text(.secondary))
        button.sora.horizontalOffset = 0
        button.sora.imageSize = 14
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
        rule.backgroundColor = Lit.rule
        horizontalRule.priority = UILayoutPriority(999)
        horizontalRule.isActive = true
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
