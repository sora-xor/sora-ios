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
import SoraFoundation

final class PooledCell: SoramitsuTableViewCell {
    
    private var activityItem: PooledItem?
    private var localizationManager = LocalizationManager.shared

    private let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        return label
    }()

    private let fullStackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .bgSurface
        view.sora.axis = .vertical
        view.sora.cornerRadius = .max
        view.sora.distribution = .fill
        view.layoutMargins = UIEdgeInsets(top: 24, left: PooledCell.contentInset, bottom: 24, right: PooledCell.contentInset)
        view.isLayoutMarginsRelativeArrangement = true
        return view
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupView()
        setupConstraints()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupView() {
        contentView.addSubview(fullStackView)
        fullStackView.addArrangedSubviews(titleLabel)
        fullStackView.setCustomSpacing(16, after: titleLabel)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            fullStackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.cardInset),
            fullStackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            fullStackView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            fullStackView.topAnchor.constraint(equalTo: contentView.topAnchor),
        ])
    }

    /// The card's inset from the cell's sides, and its rows' inset from the card's.
    private static let cardInset: CGFloat = 24
    fileprivate static let contentInset: CGFloat = 24

    /// The table measures the card for a width before it lays it out: each pool row is fitted to that
    /// width first, so the height reported holds a row whose amounts stand under its pair.
    override func willMeasure(forWidth width: CGFloat) {
        let rowWidth = width - 2 * (Self.cardInset + Self.contentInset)
        fullStackView.arrangedSubviews.compactMap { $0 as? PoolView }.forEach { $0.fitAmounts(toWidth: rowWidth) }
    }
    
    private func updateSemantics() {
        let semanticContentAttribute: UISemanticContentAttribute = localizationManager.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        let alignment: NSTextAlignment = localizationManager.isRightToLeft ? .right : .left
        
        fullStackView.semanticContentAttribute = semanticContentAttribute
        titleLabel.sora.alignment = alignment
    }
}

extension PooledCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? PooledItem else {
            assertionFailure("Incorect type of item")
            return
        }
        
        titleLabel.sora.text = R.string.localizable.assetDetailsYourPools(item.assetSymbol, preferredLanguages: .currentLocale)
        
        fullStackView.arrangedSubviews.filter { $0 is PoolView }.forEach { subview in
            fullStackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        
        let poolViews = item.poolViewModels.map { poolModel -> PoolView in
            let poolView = PoolView(mode: .view)
            poolView.firstCurrencyImageView.sora.loadingPlaceholder.type = .none
            poolView.secondCurrencyImageView.sora.loadingPlaceholder.type = .none
            poolView.rewardImageView.sora.loadingPlaceholder.type = .none
            poolView.titleLabel.sora.loadingPlaceholder.type = .none
            poolView.subtitleLabel.sora.loadingPlaceholder.type = .none
            poolView.amountUpLabel.sora.loadingPlaceholder.type = .none
            poolView.sora.firstPoolImage = poolModel.baseAssetImage
            poolView.sora.secondPoolImage = poolModel.targetAssetImage
            poolView.sora.rewardTokenImage = poolModel.rewardAssetImage
            poolView.sora.titleText = poolModel.title
            // The pooled amounts are the row's number; their dollar value and the change sit under them.
            poolView.sora.subtitleText = ""
            poolView.sora.upAmountText = poolModel.amountLines
            poolView.amountUpLabel.accessibilityLabel = AmountThreshold.spoken(poolModel.subtitle)
            poolView.keepNameWidth(atLeast: RowNameWidth.ofLongestPart(poolModel.title))
            poolView.amountDownLabel.sora.attributedText = HoldingValueLine.make(
                fiat: poolModel.fiatText, change: poolModel.deltaArributedText,
                isRightToLeft: localizationManager.isRightToLeft)
            poolView.sora.addHandler(for: .touchUpInside) {
                item.openPoolDetailsHandler?(poolModel.identifier)
            }
            poolView.isRightToLeft = localizationManager.isRightToLeft
            return poolView
        }

        fullStackView.addArrangedSubviews(poolViews)
        activityItem = item
        
        updateSemantics()
    }
}

