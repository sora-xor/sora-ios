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

final class ConfirmAssetView: SoramitsuStackView {

    public let imageView: UIImageView = {
        let view = UIImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isUserInteractionEnabled = false
        view.heightAnchor.constraint(equalToConstant: 36).isActive = true
        view.widthAnchor.constraint(equalToConstant: 36).isActive = true
        return view
    }()
    
    public let amountLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.displayM
        label.sora.textColor = .fgPrimary
        label.sora.dynamicTextStyle = .title2
        label.sora.dynamicTextMaximumPointSize = 32
        label.sora.alignment = .right
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.65
        label.sora.lineBreakMode = .byCharWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }()
    
    public let symbolLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldM
        label.sora.textColor = .fgPrimary
        label.sora.dynamicTextStyle = .body
        label.sora.dynamicTextMaximumPointSize = 24
        label.sora.numberOfLines = 0
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()

    
    init() {
        super.init(frame: .zero)
        setup()
        spacing = 8
        layoutMargins = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        isLayoutMarginsRelativeArrangement = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        sora.backgroundColor = .custom(uiColor: .clear)
        
        let token = UIStackView(arrangedSubviews: [imageView, symbolLabel])
        token.spacing = 8
        token.alignment = .center
        addArrangedSubviews(token, amountLabel)
    }

    override func layoutSubviews() {
        prepare(forWidth: bounds.width)
        super.layoutSubviews()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }

    func prepare(forWidth width: CGFloat) {
        guard width > 0 else { return }
        let size = CGSize(width: 10_000, height: 10_000)
        let available = width - layoutMargins.left - layoutMargins.right
        let tokenWidth = 36 + 8 + symbolLabel.sizeThatFits(size).width + 16
        let naturalWidth = amountLabel.sizeThatFits(size).width
        let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ||
            tokenWidth + naturalWidth * 0.93 > available
        if stacked != (axis == .vertical) {
            rearranging {
                sora.axis = stacked ? .vertical : .horizontal
                sora.alignment = stacked ? .fill : .center
            }
        }
        let wraps = naturalWidth * amountLabel.minimumScaleFactor > available
        if wraps != (amountLabel.numberOfLines == 0) {
            amountLabel.sora.numberOfLines = wraps ? 0 : 1
            amountLabel.adjustsFontSizeToFitWidth = !wraps
        }
    }
}
