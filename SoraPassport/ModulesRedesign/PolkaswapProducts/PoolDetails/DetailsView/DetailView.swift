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

final class DetailView: SoramitsuControl {
    public var isShimmerHidden: Bool = true {
        didSet {
            setupShimmer()
        }
    }

    let leftInfoStackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        view.sora.axis = .horizontal
        view.sora.alignment = .leading
        view.spacing = 4
        return view
    }()
    
    let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()
    
    let infoButton: ImageButton = {
        let view = ImageButton(size: CGSize(width: 14, height: 14))
        view.sora.isHidden = true
        view.sora.tintColor = .fgSecondary
        view.sora.image = R.image.wallet.info()
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    let rightInfoStackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        view.sora.axis = .horizontal
        view.sora.alignment = .center
        view.spacing = 8
        return view
    }()
    
    let assetImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 16).isActive = true
        view.widthAnchor.constraint(equalToConstant: 16).isActive = true
        view.sora.isUserInteractionEnabled = false
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        view.sora.backgroundColor = .custom(uiColor: .clear)
        return view
    }()
    
    /// A transaction's status as a seal. Hidden unless the row is given one.
    let sealView: SacredSealView = {
        let view = SacredSealView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 18).isActive = true
        view.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let palette = SoramitsuUI.shared.theme.palette
        view.workingColor = palette.color(.fgSecondary)
        view.settledColor = palette.color(.statusSuccess)
        view.brokenColor = palette.color(.statusError)
        view.isHidden = true
        return view
    }()

    let valueLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.textColor = .fgPrimary
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.sora.backgroundColor = .custom(uiColor: .clear)
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle

        return label
    }()
    
    let fiatValueLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.backgroundColor = .custom(uiColor: .clear)
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()
    
    let progressView: ProgressView = {
        let view = ProgressView()
        view.sora.isHidden = true
        view.sora.cornerRadius = .circle
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        view.heightAnchor.constraint(equalToConstant: 4).isActive = true
        return view
    }()
    
    convenience init(transaction model: DetailViewModel) {
        self.init(transactionLayout: true)
        assetImageView.isHidden = model.rewardAssetImage == nil
        if let image = model.rewardAssetImage { assetImageView.sora.picture = .logo(image: image) }
        titleLabel.sora.text = model.title
        valueLabel.sora.attributedText = model.assetAmountText
        fiatValueLabel.sora.attributedText = model.fiatAmountText
        fiatValueLabel.sora.isHidden = model.fiatAmountText?.attributedString.string.isEmpty ?? true
        infoButton.sora.isHidden = model.infoHandler == nil
        if let showInfo = model.infoHandler {
            isAccessibilityElement = true
            accessibilityTraits = .button
            accessibilityLabel = model.title
            accessibilityValue = [model.assetAmountText.attributedString.string, model.fiatAmountText?.attributedString.string]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
            // Keep the small info glyph, but make the full row the touch target.
            transactionRow?.isUserInteractionEnabled = false
            sora.addHandler(for: .touchUpInside) { showInfo() }
            infoButton.accessibilityLabel = model.title
            infoButton.sora.addHandler(for: .touchUpInside) { showInfo() }
        }
    }

    init(transactionLayout: Bool = false) {
        super.init(frame: .zero)
        setup()
        if transactionLayout {
            setupTransactionLayout()
        } else {
            valueLabel.heightAnchor.constraint(equalToConstant: 25).isActive = true
            setupLayout()
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setup() {
        sora.backgroundColor = .custom(uiColor: .clear)
        
        addSubviews(leftInfoStackView, rightInfoStackView)
        
        leftInfoStackView.addArrangedSubviews(titleLabel, infoButton)
        rightInfoStackView.addArrangedSubviews(progressView, assetImageView, sealView, valueLabel, fiatValueLabel)
    }

    private var transactionRow: UIStackView?
    private var transactionValueWidth: NSLayoutConstraint?

    private func setupTransactionLayout() {
        titleLabel.sora.font = FontType.textS
        titleLabel.sora.numberOfLines = 0
        titleLabel.sora.dynamicTextStyle = .footnote
        titleLabel.sora.dynamicTextMaximumPointSize = 22
        titleLabel.sora.lineBreakMode = .byWordWrapping
        leftInfoStackView.sora.alignment = .center
        let values = UIStackView(arrangedSubviews: [valueLabel, fiatValueLabel])
        values.axis = .vertical
        values.alignment = .fill
        values.spacing = 2
        rightInfoStackView.addArrangedSubview(values)
        // A flexible spacer can otherwise leave the value with only half of the row.
        let width = values.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        width.priority = UILayoutPriority(998)
        width.isActive = true
        transactionValueWidth = width
        for label in [valueLabel, fiatValueLabel] {
            label.sora.numberOfLines = 0
            label.sora.lineBreakMode = .byCharWrapping
            label.sora.dynamicTextStyle = .footnote
            label.sora.dynamicTextMaximumPointSize = label === valueLabel ? 24 : 20
            label.setContentCompressionResistancePriority(UILayoutPriority(751), for: .horizontal)
        }
        let row = UIStackView(arrangedSubviews: [leftInfoStackView, UIView(), rightInfoStackView])
        transactionRow = row
        row.alignment = .center
        row.spacing = 4
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            bottom,
            heightAnchor.constraint(greaterThanOrEqualToConstant: 24)
        ])
    }

    func prepareTransactionRow(forWidth width: CGFloat) {
        guard let row = transactionRow, width > 0 else { return }
        // Measure each line independently of its previously assigned width.
        func lineWidth(_ label: UILabel) -> CGFloat {
            guard !label.isHidden else { return 0 }
            return ceil(label.sizeThatFits(CGSize(width: 10_000, height: 10_000)).width)
        }
        let imageWidth: CGFloat = assetImageView.isHidden ? 0 : 24
        let valueWidth = max(lineWidth(valueLabel), lineWidth(fiatValueLabel))
        let available = max(0, width - imageWidth)
        let minimum = min(available, valueWidth)
        if transactionValueWidth?.constant != minimum { transactionValueWidth?.constant = minimum }
        let needed = lineWidth(titleLabel) + (infoButton.isHidden ? 0 : 18) + imageWidth + 8 + valueWidth
        let stacked = traitCollection.preferredContentSizeCategory.isAccessibilityCategory || needed > width
        // A multiline label can keep the narrower width from the table's initial sizing pass.
        let lines = valueWidth > available ? 0 : 1
        for label in [valueLabel, fiatValueLabel] where label.numberOfLines != lines {
            label.sora.numberOfLines = lines
        }
        if stacked != (row.axis == .vertical) {
            row.arrangedSubviews[1].isHidden = stacked
            row.rearranging {
                row.axis = stacked ? .vertical : .horizontal
                row.alignment = stacked ? .leading : .center
            }
        }
    }

    override func layoutSubviews() {
        prepareTransactionRow(forWidth: bounds.width)
        super.layoutSubviews()
    }

    private func setupLayout() {
        NSLayoutConstraint.activate([
            leftInfoStackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            leftInfoStackView.centerYAnchor.constraint(equalTo: rightInfoStackView.centerYAnchor),
            leftInfoStackView.trailingAnchor.constraint(lessThanOrEqualTo: rightInfoStackView.leadingAnchor),
            
            rightInfoStackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            rightInfoStackView.topAnchor.constraint(equalTo: topAnchor),
            rightInfoStackView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    
    private func setupShimmer() {
        if isShimmerHidden { return }
        valueLabel.heightAnchor.constraint(equalToConstant: 25).isActive = true
        valueLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
    }
}

/// The editor and review each keep their own disclosure state while quotes refresh.
final class SwapQuoteExpansion {
    var isExpanded = false
}

/// The limit and fee stay outside this group, visible at both steps.
final class SwapQuoteDetailsView: UIStackView {
    private let expansion: SwapQuoteExpansion
    private let toggle = UIButton(type: .system)
    private let rows = UIStackView()
    var onResize: (() -> Void)?

    init(expansion: SwapQuoteExpansion = SwapQuoteExpansion()) {
        self.expansion = expansion
        super.init(frame: .zero)
        axis = .vertical
        spacing = 8
        rows.axis = .vertical
        rows.spacing = 8
        var style = UIButton.Configuration.plain()
        style.title = R.string.localizable.sendStatusDetails(preferredLanguages: .currentLocale)
        style.imagePlacement = .trailing
        style.imagePadding = 6
        // Keep the disclosure at the scale of the quote it expands.
        toggle.maximumContentSizeCategory = .accessibilityMedium
        toggle.configuration = style
        toggle.tintColor = Lit.inkSecondary
        toggle.accessibilityIdentifier = "swap.details"
        toggle.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        toggle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.expansion.isExpanded.toggle()
            self.updateDisclosure()
            self.onResize?()
        }, for: .touchUpInside)
        addArrangedSubview(toggle)
        updateDisclosure()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(_ details: [DetailViewModel]) {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for model in details { rows.addArrangedSubview(DetailView(transaction: model)) }
    }

    func prepareRows(forWidth width: CGFloat) {
        for case let row as DetailView in rows.arrangedSubviews {
            row.prepareTransactionRow(forWidth: width)
        }
    }

    private func updateDisclosure() {
        let expanded = expansion.isExpanded
        if expanded {
            addArrangedSubview(rows)
        } else {
            rows.removeFromSuperview()
        }
        toggle.accessibilityTraits = expanded ? [.button, .selected] : .button
        let config = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        toggle.configuration?.image = UIImage(systemName: expanded ? "chevron.up" : "chevron.down", withConfiguration: config)
    }
}
