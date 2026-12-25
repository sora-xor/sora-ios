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
import Combine
import SoraFoundation

public final class ExploreAssetView: SoramitsuView {
    
    // MARK: - UI
    
    public let stackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .horizontal
        stackView.distribution = .fill
        // Keep the 24-point sparkline centered next to the 40-point asset icon.
        stackView.alignment = .center
        stackView.spacing = 0
        stackView.isUserInteractionEnabled = false
        return stackView
    }()
    
    public lazy var serialNumber: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = localizationManager.isRightToLeft ? .right : .left
        let width = label.widthAnchor.constraint(equalToConstant: 30)
        // The stack gives a hidden view no width at all.
        width.priority = .required - 1
        width.isActive = true
        return label
    }()
    
    public let assetImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 40).isActive = true
        view.widthAnchor.constraint(equalToConstant: 40).isActive = true
        view.isUserInteractionEnabled = false
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    public let infoStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = 4
        stackView.isUserInteractionEnabled = false
        stackView.distribution = .fillEqually
        stackView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return stackView
    }()
    
    public let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textM
        label.sora.textColor = .fgPrimary
        // A long name beside a price on a 375-point phone ("SORA Validator Token") gets a little smaller before
        // it is cut; the row is too short for a second line.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        label.sora.isUserInteractionEnabled = false
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    public let subtitleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.isUserInteractionEnabled = false
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    /// The price over the last 30 days; there only where the page knows it.
    let sparkline: LitSparkline = {
        let line = LitSparkline()
        line.isHidden = true
        return line
    }()

    public let amountStackView: UIStackView = {
        let stackView = UIStackView()
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.distribution = .fillEqually
        stackView.spacing = 4
        stackView.isUserInteractionEnabled = false
        stackView.setContentHuggingPriority(.required, for: .horizontal)
        stackView.setContentCompressionResistancePriority(.required, for: .horizontal)
        return stackView
    }()
    
    public let amountUpLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textM
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .right
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    public let amountDownLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .statusSuccess
        label.sora.alignment = .right
        label.sora.text = " "
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    public let tappableArea: SoramitsuControl = {
        let view = SoramitsuControl()
        view.sora.isHidden = true
        return view
    }()
    
    private let localizationManager = LocalizationManager.shared
    
    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        setup()
        setupSemantics()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The place in the list. Without one its column goes too.
    func setRank(_ rank: String) {
        serialNumber.sora.text = rank
        serialNumber.isHidden = rank.isEmpty
    }
}

extension ExploreAssetView {
    func configure(with viewModel: ExploreAssetViewModel, rank: String) {
        setRank(rank)
        let placeholder: SoramitsuLoadingPlaceholderType = viewModel.assetId == nil && LitMotion.allowed ? .shimmer : .none
        assetImageView.sora.picture = viewModel.icon.map { .logo(image: $0) }
        assetImageView.sora.loadingPlaceholder.type = placeholder
        titleLabel.sora.text = viewModel.title
        titleLabel.sora.loadingPlaceholder.type = placeholder
        amountUpLabel.sora.text = viewModel.price
        amountUpLabel.sora.loadingPlaceholder.type = placeholder
        subtitleLabel.sora.text = viewModel.marketCap.value
        subtitleLabel.sora.loadingPlaceholder.type = placeholder
        amountDownLabel.sora.attributedText = viewModel.deltaPrice.value ?? nil
        amountDownLabel.sora.loadingPlaceholder.type = placeholder
    }
}

extension ExploreAssetView {
    func showHistory(_ values: [Double]?) {
        let isShown = values != nil && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        if let values, isShown { sparkline.set(values, animated: window != nil) }
        sparkline.isHidden = !isShown
    }
}

extension ExploreAssetView: ExploreRowDescribing {
    var spokenTexts: [String?] {
        [serialNumber.sora.text, titleLabel.sora.text, subtitleLabel.sora.text, amountUpLabel.sora.text,
         amountDownLabel.sora.attributedText?.attributedString.string]
    }
}

private extension ExploreAssetView {
    /// The name's column keeps 100 points while it can. A price that needs more (a few millionths of a
    /// dollar, on a 375-point phone) takes it from the name, which is cut short: before, the price and the
    /// name both insisted and Auto Layout broke one of them.
    var infoMinimumWidth: NSLayoutConstraint {
        let minimum = infoStackView.widthAnchor.constraint(greaterThanOrEqualToConstant: 100)
        minimum.priority = .defaultHigh
        return minimum
    }

    func setup() {
        translatesAutoresizingMaskIntoConstraints = false

        addSubview(stackView)
        addSubview(tappableArea)
        
        infoStackView.addArrangedSubview(titleLabel)
        infoStackView.addArrangedSubview(subtitleLabel)
        
        amountStackView.addArrangedSubview(amountUpLabel)
        amountStackView.addArrangedSubview(amountDownLabel)
        
        stackView.addArrangedSubview(serialNumber)
        stackView.addArrangedSubview(assetImageView)
        stackView.setCustomSpacing(8, after: assetImageView)
        stackView.addArrangedSubview(infoStackView)
        stackView.setCustomSpacing(8, after: infoStackView)
        stackView.addArrangedSubview(sparkline)
        stackView.setCustomSpacing(12, after: sparkline)
        stackView.addArrangedSubview(amountStackView)
        // The figures come first: where a row is short of room, the line gets narrower.
        let lineWidth = sparkline.widthAnchor.constraint(equalToConstant: 48)
        lineWidth.priority = .defaultHigh - 10
        lineWidth.isActive = true

        NSLayoutConstraint.activate([
            tappableArea.leadingAnchor.constraint(equalTo: leadingAnchor),
            tappableArea.topAnchor.constraint(equalTo: topAnchor),
            tappableArea.centerXAnchor.constraint(equalTo: centerXAnchor),
            tappableArea.centerYAnchor.constraint(equalTo: centerYAnchor),
            
            amountStackView.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            amountStackView.centerYAnchor.constraint(equalTo: stackView.centerYAnchor),

            infoMinimumWidth,
            infoStackView.centerYAnchor.constraint(equalTo: stackView.centerYAnchor),
            sparkline.heightAnchor.constraint(equalToConstant: 24),
            
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            stackView.centerXAnchor.constraint(equalTo: centerXAnchor),
            stackView.centerYAnchor.constraint(equalTo: centerYAnchor),
            stackView.heightAnchor.constraint(equalToConstant: 40),
        ])
    }
    
    func setupSemantics() {
        let defaultAlignment: NSTextAlignment = localizationManager.isRightToLeft ? .right : .left
        let reversedAlignment: NSTextAlignment = localizationManager.isRightToLeft ? .left : .right
        titleLabel.sora.alignment = defaultAlignment
        subtitleLabel.sora.alignment = defaultAlignment
        amountUpLabel.sora.alignment = reversedAlignment
        amountDownLabel.sora.alignment = reversedAlignment
    }
}
