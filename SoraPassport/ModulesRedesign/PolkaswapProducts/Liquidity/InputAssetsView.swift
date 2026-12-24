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

    /// Centred between the two amounts, with a full 48-point hit target.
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

            middleButton.centerYAnchor.constraint(equalTo: firstAsset.bottomAnchor, constant: 6),
            middleButton.centerXAnchor.constraint(equalTo: centerXAnchor),

            secondAsset.topAnchor.constraint(equalTo: firstAsset.bottomAnchor, constant: 12),
            secondAsset.heightAnchor.constraint(equalTo: firstAsset.heightAnchor),
            secondAsset.leadingAnchor.constraint(equalTo: leadingAnchor),
            secondAsset.trailingAnchor.constraint(equalTo: trailingAnchor),
            secondAsset.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }
}

/// The swap reverses direction. The same space on liquidity screens holds a static plus.
final class SwapDirectionButton: UIControl {
    let glyphView = UIImageView()
    /// A round pad standing over the edges of both cards, a little inside its hit target.
    private let plate = LitPlateLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        plate.material = .pad
        plate.elevation = 10
        layer.insertSublayer(plate, at: 0)
        glyphView.tintColor = Lit.lacquerText
        glyphView.contentMode = .scaleAspectFit
        glyphView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyphView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 48),
            heightAnchor.constraint(equalTo: widthAnchor),
            glyphView.centerXAnchor.constraint(equalTo: centerXAnchor),
            glyphView.centerYAnchor.constraint(equalTo: centerYAnchor),
            glyphView.widthAnchor.constraint(equalToConstant: 20),
            glyphView.heightAnchor.constraint(equalTo: glyphView.widthAnchor)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEnabled: Bool {
        didSet {
            glyphView.alpha = isEnabled ? 1 : 0.45
            accessibilityTraits = isEnabled ? .button : [.button, .notEnabled]
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad = bounds.insetBy(dx: 2, dy: 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plate.cornerRadiusValue = pad.height / 2
        plate.frame = pad
        CATransaction.commit()
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            plate.isPressedIn = isHighlighted
            LitMotion.press(self, pressed: isHighlighted, scale: 0.94)
        }
    }

    func turnGlyph() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0.6,
                       options: [.allowUserInteraction]) {
            self.glyphView.transform = self.glyphView.transform.rotated(by: .pi)
        }
    }
}
