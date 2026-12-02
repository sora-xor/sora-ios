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

/// The two token cards of a pair with the control that stands between them: on the swap screen it turns
/// the pair over, and says so.
final class InputAssetsView: SoramitsuView {

    public var firstAsset: InputAssetField = InputAssetsView.makeField()

    /// Between the two cards, in a row of its own: a raised pad at least 44 points each way, with a glyph
    /// (the Polkaswap flower on the swap screen) and, where it does something, the word for it.
    public let middleButton = SwapDirectionButton()

    public var secondAsset: InputAssetField = InputAssetsView.makeField()

    private static func makeField() -> InputAssetField {
        let field = InputAssetField()
        field.sora.assetArrow = R.image.wallet.arrow()
        field.sora.assetImage = PortfolioGlyphs.emptyTokenImage()
        field.textField.sora.placeholder = "0"
        field.sora.inputedFiatAmountText = ""
        field.translatesAutoresizingMaskIntoConstraints = false
        field.sora.state = .default
        field.textField.keyboardType = .decimalPad
        return field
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
        sora.backgroundColor = .custom(uiColor: .clear)
        // The cards reach the edges of this view; clipping would cut their
        // focus glow.
        sora.clipsToBounds = false
        translatesAutoresizingMaskIntoConstraints = false
        addSubviews(firstAsset, secondAsset, middleButton)
    }

    private func setupLayout() {
        middleButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            firstAsset.topAnchor.constraint(equalTo: topAnchor),
            firstAsset.leadingAnchor.constraint(equalTo: leadingAnchor),
            firstAsset.trailingAnchor.constraint(equalTo: trailingAnchor),

            middleButton.topAnchor.constraint(equalTo: firstAsset.bottomAnchor, constant: SwapDirectionButton.gap),
            middleButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            middleButton.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),

            secondAsset.topAnchor.constraint(equalTo: middleButton.bottomAnchor, constant: SwapDirectionButton.gap),
            secondAsset.leadingAnchor.constraint(equalTo: leadingAnchor),
            secondAsset.trailingAnchor.constraint(equalTo: trailingAnchor),
            secondAsset.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}

/// The control between the two cards of a pair. On the swap screen: the Polkaswap flower and "Switch" on a
/// raised pad; a tap turns the pair over and the flower turns with it. On a pool screen: the plus between
/// the two tokens, which does nothing and says nothing.
final class SwapDirectionButton: UIControl {
    /// The space kept above and below the control, between it and each card.
    static let gap: CGFloat = 6
    static let minimumSide: CGFloat = 44

    private let plate = LitPlateLayer()
    private let row = UIStackView()
    let glyphView = UIImageView()
    let titleLabel = UILabel()

    var glyph: UIImage? {
        didSet { glyphView.image = glyph }
    }

    /// The word beside the glyph. Without one the control is a round pad with the glyph alone.
    var title: String? {
        didSet {
            titleLabel.text = title
            titleLabel.isHidden = (title ?? "").isEmpty
            applySides()
        }
    }

    private var leading: NSLayoutConstraint?
    private var trailing: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        plate.material = .pad
        plate.elevation = 8
        layer.insertSublayer(plate, at: 0)

        glyphView.contentMode = .scaleAspectFit
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.textColor = Lit.ink
        titleLabel.isHidden = true
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.isUserInteractionEnabled = false
        row.translatesAutoresizingMaskIntoConstraints = false
        row.addArrangedSubview(glyphView)
        row.addArrangedSubview(titleLabel)
        addSubview(row)

        let leading = row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 11)
        let trailing = trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: 11)
        self.leading = leading
        self.trailing = trailing
        NSLayoutConstraint.activate([
            leading, trailing,
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8),
            glyphView.widthAnchor.constraint(equalToConstant: 22),
            glyphView.heightAnchor.constraint(equalToConstant: 22),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumSide),
            widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumSide)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        applyFont()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func applySides() {
        // A lone glyph sits in the middle of a round pad; with a word the pad is a capsule.
        let side: CGFloat = titleLabel.isHidden ? 11 : 16
        leading?.constant = side
        trailing?.constant = side
    }

    private func applyFont() {
        let base = UIFont.systemFont(ofSize: 14, weight: .bold)
        titleLabel.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: base, maximumPointSize: 24,
                                                                              compatibleWith: traitCollection)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            applyFont()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.cornerRadiusValue = bounds.height / 2
        plate.frame = bounds
        CATransaction.commit()
    }

    override var isEnabled: Bool {
        didSet {
            row.alpha = isEnabled ? 1 : 0.4
            accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
        }
    }
            
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            plate.isPressedIn = isHighlighted
            UIView.animate(withDuration: isHighlighted ? 0.07 : 0.14, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
                self.row.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
            }
        }
    }
            
    /// The glyph turns half over; the control and its word stay upright.
    func turnGlyph() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0.6,
                       options: [.allowUserInteraction]) {
            self.glyphView.transform = self.glyphView.transform.rotated(by: .pi)
        }
    }
}
