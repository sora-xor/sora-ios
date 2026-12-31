// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// Two overlapping token icons, with an optional reward badge on the trailing token.
final class AssetPairIconView: SoramitsuView {
    static let pairWidth: CGFloat = 64
    private static let diameter: CGFloat = 40

    let first = SoramitsuImageView()
    let second = SoramitsuImageView()

    init(reward: SoramitsuImageView? = nil, shimmers: Bool = true) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false

        for icon in [first, second] {
            addSubview(icon)
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.isUserInteractionEnabled = false
            if shimmers { enableShimmer(on: icon) }
            icon.widthAnchor.constraint(equalToConstant: Self.diameter).isActive = true
            icon.heightAnchor.constraint(equalTo: heightAnchor).isActive = true
            icon.topAnchor.constraint(equalTo: topAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.pairWidth),
            heightAnchor.constraint(equalToConstant: Self.diameter),
            first.leadingAnchor.constraint(equalTo: leadingAnchor),
            second.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        if let reward { addBadge(reward) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func enableShimmer(on icon: SoramitsuImageView) {
        icon.sora.loadingPlaceholder.type = .shimmer
        icon.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
    }

    func addBadge(_ reward: SoramitsuImageView) {
        if first.sora.loadingPlaceholder.type == .shimmer { enableShimmer(on: reward) }
        let border = SoramitsuView()
        border.translatesAutoresizingMaskIntoConstraints = false
        border.sora.backgroundColor = .bgPage
        border.sora.cornerRadius = .circle
        border.sora.isUserInteractionEnabled = false
        addSubview(border)

        reward.translatesAutoresizingMaskIntoConstraints = false
        reward.sora.cornerRadius = .circle
        reward.sora.borderColor = .bgPage
        reward.sora.backgroundColor = .additionalPolkaswap
        reward.sora.isUserInteractionEnabled = false
        border.addSubview(reward)

        NSLayoutConstraint.activate([
            reward.trailingAnchor.constraint(equalTo: second.trailingAnchor),
            reward.bottomAnchor.constraint(equalTo: second.bottomAnchor),
            reward.heightAnchor.constraint(equalToConstant: 18),
            reward.widthAnchor.constraint(equalToConstant: 18),
            border.centerXAnchor.constraint(equalTo: reward.centerXAnchor),
            border.centerYAnchor.constraint(equalTo: reward.centerYAnchor),
            border.heightAnchor.constraint(equalToConstant: 22),
            border.widthAnchor.constraint(equalToConstant: 22),
        ])
    }
}
