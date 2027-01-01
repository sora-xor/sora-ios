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

final class PoolListCell: SoramitsuTableViewCell {

    private var assetItem: PoolListItem?
    private var localizationManager = LocalizationManager.shared

    private lazy var poolView: PoolView = {
        let view = PoolView(mode: .view)
        view.firstCurrencyImageView.sora.loadingPlaceholder.type = .none
        view.secondCurrencyImageView.sora.loadingPlaceholder.type = .none
        view.rewardImageView.sora.loadingPlaceholder.type = .none
        view.titleLabel.sora.loadingPlaceholder.type = .none
        view.subtitleLabel.sora.loadingPlaceholder.type = .none
        view.amountUpLabel.sora.loadingPlaceholder.type = .none
        view.sora.favoriteButtonImage = R.image.wallet.star()
        view.sora.unfavoriteButtonImage = R.image.wallet.unstar()
        view.sora.unvisibilityButtonImage = R.image.wallet.crossedOutEye()
        view.firstCurrencyImageView.sora.loadingPlaceholder.type = .none
        view.secondCurrencyImageView.sora.loadingPlaceholder.type = .none
        view.rewardImageView.sora.loadingPlaceholder.type = .none
        view.titleLabel.sora.loadingPlaceholder.type = .none
        view.subtitleLabel.sora.loadingPlaceholder.type = .none
        view.amountUpLabel.sora.loadingPlaceholder.type = .none
        view.amountDownLabel.sora.loadingPlaceholder.type = .none
        view.favoriteButton.sora.associate(states: .pressed) { [weak self] _ in
            guard let item = self?.assetItem else { return }
            view.sora.isFavorite.toggle()
            self?.assetItem?.favoriteHandle?(item)
        }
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
        contentView.addSubview(poolView)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            poolView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.sideInset),
            poolView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            poolView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            poolView.topAnchor.constraint(equalTo: contentView.topAnchor),
        ])
    }

    private static let sideInset: CGFloat = 24

    /// The table measures the row for a width before it lays it out: the amounts are fitted to that
    /// width first, so the height reported holds amounts that stand under the pair.
    override func willMeasure(forWidth width: CGFloat) {
        poolView.fitAmounts(toWidth: width - 2 * Self.sideInset)
    }
}

extension PoolListCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? PoolListItem else {
            assertionFailure("Incorect type of item")
            return
        }
        
        poolView.sora.firstPoolImage = item.poolViewModel.baseAssetImage
        poolView.sora.secondPoolImage = item.poolViewModel.targetAssetImage
        poolView.sora.rewardTokenImage = item.poolViewModel.rewardAssetImage
        poolView.sora.titleText = item.poolViewModel.title
        // The pooled amounts are the row's number; their dollar value and the change sit under them.
        // Editing hides that column, so the amounts move under the pair, one per line, until it ends.
        poolView.sora.subtitleText = item.poolViewModel.mode == .edit ? item.poolViewModel.amountLines : ""
        poolView.sora.mode = item.poolViewModel.mode
        poolView.sora.upAmountText = item.poolViewModel.amountLines
        poolView.amountUpLabel.accessibilityLabel = AmountThreshold.spoken(item.poolViewModel.subtitle)
        poolView.subtitleLabel.accessibilityLabel = item.poolViewModel.mode == .edit
            ? AmountThreshold.spoken(item.poolViewModel.subtitle) : nil
        // Long amounts leave the pair ("XOR-VAL") at least the width of its widest piece.
        poolView.keepNameWidth(atLeast: RowNameWidth.ofLongestPart(item.poolViewModel.title))
        poolView.sora.isFavorite = item.poolInfo.isFavorite
        poolView.isRightToLeft = localizationManager.isRightToLeft
        poolView.amountDownLabel.sora.attributedText = HoldingValueLine.make(
            fiat: item.poolViewModel.fiatText, change: item.poolViewModel.deltaArributedText,
            isRightToLeft: localizationManager.isRightToLeft)
        // The value line is set last: beside the pair while everything fits, the amounts under it when not.
        poolView.refitAmounts()
        assetItem = item
    }
}

