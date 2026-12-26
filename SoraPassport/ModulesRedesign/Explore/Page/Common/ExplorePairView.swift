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

import SoraFoundation
import SoraUIKit
import UIKit

/// The ranked token pair shared by Explore's pools and farms.
public class ExplorePairView: SoramitsuView {
    let stackView = UIStackView()
    let icons = AssetPairIconView()

    public lazy var serialNumber: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = LocalizationManager.shared.isRightToLeft ? .right : .left
        let width = label.widthAnchor.constraint(equalToConstant: 30)
        // The stack gives a hidden view no width at all.
        width.priority = .required - 1
        width.isActive = true
        return label
    }()

    let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textM
        label.sora.textColor = .fgPrimary
        label.sora.isUserInteractionEnabled = false
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()

    let subtitleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.sora.isUserInteractionEnabled = false
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()

    let amountUpLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldM
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .center
        label.sora.backgroundColor = .bgSurfaceVariant
        label.sora.cornerRadius = .circle
        label.sora.contentInsets = SoramitsuInsets(top: 0, left: 10, bottom: 0, right: 10)
        label.sora.isUserInteractionEnabled = false
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        label.heightAnchor.constraint(equalToConstant: 32).isActive = true
        label.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()

    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false

        let alignment: NSTextAlignment = LocalizationManager.shared.isRightToLeft ? .right : .left
        titleLabel.sora.alignment = alignment
        subtitleLabel.sora.alignment = alignment
        let infoStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        infoStack.axis = .vertical
        infoStack.spacing = 4
        infoStack.distribution = .fillEqually
        infoStack.isUserInteractionEnabled = false

        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.isUserInteractionEnabled = false
        stackView.addArrangedSubview(serialNumber)
        stackView.addArrangedSubview(icons)
        stackView.setCustomSpacing(8, after: icons)
        stackView.addArrangedSubview(infoStack)

        addSubview(stackView)
        addSubview(amountUpLabel)
        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackView.heightAnchor.constraint(equalToConstant: 40),
            amountUpLabel.leadingAnchor.constraint(equalTo: stackView.trailingAnchor, constant: 8),
            amountUpLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
            amountUpLabel.centerYAnchor.constraint(equalTo: stackView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configurePair(rank: String?, base: UIImage?, target: UIImage?, title: String?, tvl: String?, rate: String?) {
        serialNumber.sora.text = rank
        serialNumber.isHidden = rank == nil
        icons.first.sora.picture = base.map { .logo(image: $0) }
        icons.second.sora.picture = target.map { .logo(image: $0) }
        icons.first.sora.loadingPlaceholder.type = base == nil ? .shimmer : .none
        icons.second.sora.loadingPlaceholder.type = target == nil ? .shimmer : .none
        titleLabel.sora.text = title ?? ""
        titleLabel.sora.loadingPlaceholder.type = title == nil ? .shimmer : .none
        subtitleLabel.sora.text = tvl ?? ""
        subtitleLabel.sora.loadingPlaceholder.type = tvl == nil ? .shimmer : .none
        amountUpLabel.sora.text = rate ?? ""
        amountUpLabel.sora.loadingPlaceholder.type = rate == nil ? .shimmer : .none
    }
}
