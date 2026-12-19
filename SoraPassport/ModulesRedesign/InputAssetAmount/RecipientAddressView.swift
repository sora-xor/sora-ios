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

/// The wallet receiving the request. Its address is read-only and always shown in full.
final class RecipientAddressView: SoramitsuView {
    let contactView = ContactView()
    private lazy var topInset = contactView.topAnchor.constraint(equalTo: topAnchor)
    private lazy var bottomInset = contactView.bottomAnchor.constraint(equalTo: bottomAnchor)

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        sora.material = .solid
        sora.cornerRadius = .max
        sora.backgroundColor = .custom(uiColor: .white)
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        contactView.sora.backgroundColor = .custom(uiColor: .clear)
        contactView.button.isHidden = true
        contactView.arrowImageView.isHidden = true
        // The contact picker normally adds a raised surface on top of the image.
        contactView.accountImageView.sora.material = .solid
        contactView.accountImageView.sora.shadow = .none
        contactView.accountImageView.sora.backgroundColor = .custom(uiColor: .clear)
        contactView.usernameTitle.sora.font = FontType.textBoldS
        contactView.usernameTitle.sora.textColor = .fgPrimary
        contactView.usernameTitle.sora.dynamicTextStyle = .body
        contactView.usernameTitle.sora.dynamicTextMaximumPointSize = 22
        contactView.usernameTitle.sora.numberOfLines = 0
        contactView.accountTitle.sora.textColor = .fgSecondary
        contactView.accountTitle.sora.font = FontType.mono
        contactView.accountTitle.sora.dynamicTextStyle = .footnote
        contactView.accountTitle.sora.dynamicTextMaximumPointSize = 19
        addSubview(contactView)
        NSLayoutConstraint.activate([
            topInset,
            contactView.leadingAnchor.constraint(equalTo: leadingAnchor),
            contactView.trailingAnchor.constraint(equalTo: trailingAnchor),
            bottomInset
        ])
        updateInsets()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateInsets()
        }
    }

    private func updateInsets() {
        // Give the full width to the address when the text grows.
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        contactView.accountImageView.isHidden = large
        topInset.constant = large ? 0 : 6
        bottomInset.constant = -topInset.constant
    }

    func show(name: String?, address: String?) {
        let address = address ?? ""
        let wallet = WalletUX.text("Receiving wallet")
        let nickname = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasName = !nickname.isEmpty && nickname != address
        contactView.usernameTitle.sora.text = hasName ? nickname : wallet
        contactView.accountTitle.sora.text = address
        contactView.accountImageView.image = address.isEmpty ? nil :
            PortfolioBadges.wallet(id: address, name: hasName ? nickname : wallet, size: 40)
        accessibilityLabel = hasName ? "\(wallet), \(nickname)" : wallet
        accessibilityValue = address
        isHidden = address.isEmpty
    }
}
