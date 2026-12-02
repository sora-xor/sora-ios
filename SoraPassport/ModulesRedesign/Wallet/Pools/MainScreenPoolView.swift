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
import SoraFoundation

/// A pool on the home's Pools card: the pair and its farm rewards at the left, the pooled token
/// amounts over their dollar value at the right. When the pair and the amounts do not fit side by side
/// (two long amounts on a narrow phone), the amounts and their value move under the pair, so neither
/// is ever cut (`RowAmountFit`).
public final class MainScreenPoolView: SoramitsuControl {
    
    // MARK: - UI
    
    let currenciesView: SoramitsuView = {
        let view = SoramitsuView()
        view.sora.isUserInteractionEnabled = false
        return view
    }()
    
    let firstCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isUserInteractionEnabled = false
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    let secondCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isUserInteractionEnabled = false
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()

    
    let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textM
        label.sora.textColor = .fgPrimary
        label.sora.isUserInteractionEnabled = false
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        // The pair stays whole on one line: long amounts move under it. Only a pair wider than the
        // row itself wraps, at its hyphen, instead of being cut.
        label.sora.numberOfLines = 2
        label.sora.lineBreakMode = .byWordWrapping
        label.setContentHuggingPriority(.defaultLow + 1, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh + 2, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }()
    
    /// The dollar value of the pooled amounts, small under them.
    public let fiatLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .right
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.sora.isUserInteractionEnabled = false
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    let rewardViewContainter: SoramitsuView = {
        let view = SoramitsuView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.sora.backgroundColor = .bgPage
        view.sora.cornerRadius = .circle
        view.sora.isUserInteractionEnabled = false
        return view
    }()
    
    public let rewardImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.sora.cornerRadius = .circle
        view.sora.borderColor = .bgPage
        view.sora.isUserInteractionEnabled = false
        view.sora.backgroundColor = .additionalPolkaswap
        view.sora.loadingPlaceholder.type = .shimmer
        view.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .circle
        return view
    }()
    
    /// The row's number: the pooled token amounts, one per line ("2 XOR" over "5 VAL",
    /// `PoolViewModel.amountLines`), set through `amounts`. `fitAmounts(toWidth:)` decides where they
    /// stand and how large they are drawn; no line wraps or is cut.
    public let amountUpLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.amountM
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .right
        label.sora.numberOfLines = 0
        // A net under the fit: should the row ever give the amounts less than the fit counted on,
        // they get smaller instead of being cut.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = RowAmountFit.smallestScale
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        label.sora.loadingPlaceholder.type = .shimmer
        label.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return label
    }()
    
    public let farmedRewardAssetStackView: SoramitsuStackView = {
        let stackView = SoramitsuStackView()
        stackView.sora.alignment = .trailing
        stackView.sora.axis = .horizontal
        stackView.sora.distribution = .fill
        stackView.spacing = 8
        stackView.sora.loadingPlaceholder.type = .shimmer
        stackView.sora.loadingPlaceholder.shimmerview.sora.cornerRadius = .small
        return stackView
    }()

    private let localizationManager = LocalizationManager.shared

    /// The icons, the pair's column and, beside it, the amounts' column.
    private let row: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = MainScreenPoolView.columnSpacing
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    /// The pair and its farm rewards, centred beside the icons; under them the amounts' column when
    /// the amounts do not fit beside the pair.
    private let nameColumn: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 4
        stack.alignment = .leading
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    /// The amounts over their dollar value: at the trailing edge beside the pair, or under it.
    private let amountColumn: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 2
        stack.alignment = .trailing
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    /// Not required, so it can never make the row unsatisfiable on a narrow phone.
    private lazy var nameMinimumWidth: NSLayoutConstraint = {
        let constraint = titleLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 0)
        constraint.priority = UILayoutPriority(999)
        return constraint
    }()

    /// The pair keeps at least `width` (its widest piece) however long the amounts are.
    public func keepNameWidth(atLeast width: CGFloat) {
        nameMinimumWidth.constant = max(0, ceil(width))
    }

    // MARK: - Amounts that are never cut

    private static let iconsWidth: CGFloat = 64
    private static let columnSpacing: CGFloat = 8
    private static let rewardSize: CGFloat = 14

    /// The pool this row shows. A row handed another pool starts clean: nothing of the pool it showed
    /// before (its amounts, its dollar value) stays under the new pair while the new values are read.
    public var poolIdentifier: String? {
        didSet {
            guard poolIdentifier != oldValue, oldValue != nil else { return }
            amounts = ""
            fiatLabel.sora.text = ""
            refitAmounts()
        }
    }

    /// The pooled amounts, one per line.
    public var amounts: String = "" {
        didSet {
            guard amounts != oldValue else { return }
            amountUpLabel.sora.text = amounts
            refitAmounts()
        }
    }

    /// Where the amounts stand and how large they are drawn at the width last given.
    public private(set) var amountFit = RowAmountFit(placement: .beside, scale: 1, text: "")
    private var fitWidth: CGFloat = 0
    private var fitInputs: [String] = []
    private var rewardCount = 0

    private func textWidth(of label: UILabel) -> CGFloat {
        guard !label.isHidden, let text = label.attributedText, text.length > 0 else { return 0 }
        return ceil(text.size().width)
    }

    /// Fits the amounts into a row `width` points wide: beside the pair while both fit whole, under it
    /// when they do not. The row lays itself out with this; the Pools card calls it with the width it
    /// is being measured for, so the height it reports is the fitted rows'.
    public func fitAmounts(toWidth width: CGFloat) {
        guard width > 0 else { return }
        let inputs = [amounts, titleLabel.text ?? "", fiatLabel.text ?? "", String(rewardCount),
                      localizationManager.isRightToLeft ? "rtl" : ""]
        guard width != fitWidth || inputs != fitInputs || amountUpLabel.sora.text != amountFit.text else { return }
        fitWidth = width
        fitInputs = inputs
        let rewards = rewardCount == 0 ? 0
            : CGFloat(rewardCount) * Self.rewardSize + CGFloat(rewardCount - 1) * farmedRewardAssetStackView.spacing
        let name = max(textWidth(of: titleLabel), rewards)
        let row = width - Self.iconsWidth - Self.columnSpacing
        let fit = RowAmountFit.fit(amounts: amounts, font: FontType.amountM, value: textWidth(of: fiatLabel),
                                   name: name, row: row, spacing: Self.columnSpacing)
        // The widths the lines may wrap at, set outright: a label that wraps works out its own from the
        // width it was last laid out at, and one laid out narrow before the fit would keep that width.
        titleLabel.preferredMaxLayoutWidth = max(0, row)
        amountUpLabel.preferredMaxLayoutWidth = fit.placement == .under ? max(0, row) : max(0, row - name - Self.columnSpacing)
        apply(fit)
    }

    /// Fits the amounts again at the width last given, after the row's texts changed.
    public func refitAmounts() {
        fitAmounts(toWidth: fitWidth)
    }

    private func apply(_ fit: RowAmountFit) {
        let moved = fit.placement != amountFit.placement
        amountFit = fit
        let lineBreak: NSLineBreakMode = fit.breaksInsideNumbers ? .byCharWrapping : .byTruncatingTail
        if amountUpLabel.sora.lineBreakMode != lineBreak { amountUpLabel.sora.lineBreakMode = lineBreak }
        if moved {
            amountColumn.removeFromSuperview()
            switch fit.placement {
            case .beside:
                row.addArrangedSubview(amountColumn)
                amountColumn.alignment = .trailing
            case .under:
                nameColumn.addArrangedSubview(amountColumn)
                amountColumn.alignment = .leading
            }
        }
        let font = FontType.amountM.scaled(by: fit.scale)
        if amountUpLabel.sora.font.font != font.font { amountUpLabel.sora.font = font }
        if amountUpLabel.sora.text != fit.text { amountUpLabel.sora.text = fit.text }
        setupSemantics()
    }

    public override func layoutSubviews() {
        // Before the row's own layout, so it is laid out once, fitted.
        fitAmounts(toWidth: bounds.width)
        super.layoutSubviews()
    }
    
    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        setup()
        setupSemantics()
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    public func setupFarmedAssetImages(pictures: [Picture]) {
        farmedRewardAssetStackView.removeArrangedSubviews()
        
        let images = pictures.map { picture in
            let image = SoramitsuImageView()
            image.heightAnchor.constraint(equalToConstant: Self.rewardSize).isActive = true
            image.widthAnchor.constraint(equalToConstant: Self.rewardSize).isActive = true
            image.sora.picture = picture
            return image
        }

        farmedRewardAssetStackView.addArrangedSubviews(images)
        farmedRewardAssetStackView.sora.isHidden = images.isEmpty
        rewardCount = images.count
        refitAmounts()
    }
}

private extension MainScreenPoolView {
    func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        
        rewardViewContainter.addSubview(rewardImageView)
        
        currenciesView.addSubview(firstCurrencyImageView)
        currenciesView.addSubview(secondCurrencyImageView)
        currenciesView.addSubview(rewardViewContainter)
        
        nameColumn.addArrangedSubview(titleLabel)
        nameColumn.addArrangedSubview(farmedRewardAssetStackView)
        amountColumn.addArrangedSubview(amountUpLabel)
        amountColumn.addArrangedSubview(fiatLabel)
        row.addArrangedSubview(currenciesView)
        row.addArrangedSubview(nameColumn)
        row.addArrangedSubview(amountColumn)
        addSubview(row)

        // 56 points, taller only when the amounts take more lines or stand under the pair: the height
        // gives way to the clearance around the row's content, and both give way when the card folds
        // the row away (collapsed, it is hidden at zero height).
        let rowHeight = heightAnchor.constraint(equalToConstant: 56)
        rowHeight.priority = UILayoutPriority(998)
        let clearance = row.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 8)
        clearance.priority = UILayoutPriority(999)
        // Not required: the name column folds the reward icons away (zero height) when there are none.
        let rewardsHeight = farmedRewardAssetStackView.heightAnchor.constraint(equalToConstant: Self.rewardSize)
        rewardsHeight.priority = UILayoutPriority(999)
        // The amounts' column is as wide as its lines; the pair's column has the rest of the row.
        let amountsHug = amountColumn.widthAnchor.constraint(equalToConstant: 0)
        amountsHug.priority = .defaultLow
        nameMinimumWidth.isActive = true

        NSLayoutConstraint.activate([
            rowHeight,
            clearance,
            rewardsHeight,
            amountsHug,

            firstCurrencyImageView.leadingAnchor.constraint(equalTo: currenciesView.leadingAnchor),
            firstCurrencyImageView.centerYAnchor.constraint(equalTo: currenciesView.centerYAnchor),
            firstCurrencyImageView.topAnchor.constraint(equalTo: currenciesView.topAnchor),
            firstCurrencyImageView.heightAnchor.constraint(equalToConstant: 40),
            firstCurrencyImageView.widthAnchor.constraint(equalToConstant: 40),
            
            secondCurrencyImageView.leadingAnchor.constraint(equalTo: firstCurrencyImageView.leadingAnchor, constant: 24),
            secondCurrencyImageView.centerYAnchor.constraint(equalTo: currenciesView.centerYAnchor),
            secondCurrencyImageView.trailingAnchor.constraint(equalTo: currenciesView.trailingAnchor),
            secondCurrencyImageView.heightAnchor.constraint(equalToConstant: 40),
            secondCurrencyImageView.widthAnchor.constraint(equalToConstant: 40),
            
            rewardViewContainter.centerXAnchor.constraint(equalTo: rewardImageView.centerXAnchor),
            rewardViewContainter.centerYAnchor.constraint(equalTo: rewardImageView.centerYAnchor),
            rewardViewContainter.heightAnchor.constraint(equalToConstant: 22),
            rewardViewContainter.widthAnchor.constraint(equalToConstant: 22),
            
            rewardImageView.trailingAnchor.constraint(equalTo: secondCurrencyImageView.trailingAnchor),
            rewardImageView.bottomAnchor.constraint(equalTo: secondCurrencyImageView.bottomAnchor),
            rewardImageView.heightAnchor.constraint(equalToConstant: 18),
            rewardImageView.widthAnchor.constraint(equalToConstant: 18),
            
            currenciesView.heightAnchor.constraint(equalToConstant: 40),
            currenciesView.widthAnchor.constraint(equalToConstant: Self.iconsWidth),

            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    
    func setupSemantics() {
        let alignment: NSTextAlignment = localizationManager.isRightToLeft ? .right : .left
        let reversedAlignment: NSTextAlignment = localizationManager.isRightToLeft ? .left : .right
        // Amounts under the pair read from the same edge as the pair.
        let amountAlignment = amountFit.placement == .under ? alignment : reversedAlignment
        if titleLabel.sora.alignment != alignment { titleLabel.sora.alignment = alignment }
        if amountUpLabel.sora.alignment != amountAlignment { amountUpLabel.sora.alignment = amountAlignment }
        if fiatLabel.sora.alignment != amountAlignment { fiatLabel.sora.alignment = amountAlignment }
    }
}
