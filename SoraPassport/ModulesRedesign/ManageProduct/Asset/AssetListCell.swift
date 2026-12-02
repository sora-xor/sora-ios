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

final class AssetListCell: SoramitsuTableViewCell {

    private var assetItem: AssetListItem?
    private var localizationManager = LocalizationManager.shared

    private lazy var assetView: AssetView = {
        let view = AssetView(mode: .view)
        view.assetImageView.sora.loadingPlaceholder.type = .none
        view.titleLabel.sora.loadingPlaceholder.type = .none
        view.subtitleLabel.sora.loadingPlaceholder.type = .none
        view.amountUpLabel.sora.loadingPlaceholder.type = .none
        view.amountDownLabel.sora.loadingPlaceholder.type = .none
        view.sora.favoriteButtonImage = R.image.wallet.star()
        view.sora.unfavoriteButtonImage = R.image.wallet.unstar()
        view.sora.dragDropImage = R.image.wallet.burger()
        view.assetImageView.sora.loadingPlaceholder.type = .none
        view.titleLabel.sora.loadingPlaceholder.type = .none
        view.subtitleLabel.sora.loadingPlaceholder.type = .none
        view.amountUpLabel.sora.loadingPlaceholder.type = .none
        view.amountDownLabel.sora.loadingPlaceholder.type = .none
        view.favoriteButton.sora.associate(states: .pressed) { [weak self] _ in
            guard let item = self?.assetItem else {
                return
            }
            
            if item.canFavorite {
                view.sora.isFavorite.toggle()
                self?.assetItem?.favoriteHandle?(item)
            }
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
        contentView.addSubview(assetView)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            assetView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            assetView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            assetView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            assetView.topAnchor.constraint(equalTo: contentView.topAnchor),
        ])
    }
    
}

extension AssetListCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? AssetListItem else {
            assertionFailure("Incorect type of item")
            return
        }

        assetView.sora.firstAssetImage = item.assetViewModel.icon
        assetView.sora.titleText = item.assetViewModel.title
        // Editing hides the right-hand column: the amount moves to the line under the name until it ends.
        let subtitle = Self.subtitle(of: item.assetViewModel, symbol: item.assetInfo.symbol)
        assetView.sora.subtitleText = subtitle
        assetView.subtitleLabel.accessibilityLabel = AmountThreshold.spoken(subtitle)
        assetView.sora.mode = item.assetViewModel.mode
        assetView.sora.isFavorite = item.showsAsFavorite
        assetView.dragDropImageView.isHidden = true
        let isRightToLeft = localizationManager.isRightToLeft
        let numbers = Self.numbers(of: item.assetViewModel, isRightToLeft: isRightToLeft)
        assetView.sora.upAmountText = numbers.top
        assetView.amountUpLabel.accessibilityLabel = AmountThreshold.spoken(numbers.top)
        // A long amount leaves the name at least the symbol's width.
        assetView.keepNameWidth(atLeast: RowNameWidth.of(item.assetInfo.symbol))
        assetView.amountDownLabel.sora.attributedText = numbers.bottom
        
        assetView.favoriteButton.sora.isEnabled = item.canFavorite
        assetView.isRightToLeft = isRightToLeft
        
        assetItem = item
    }

    /// The line under the name: the symbol and any note; while editing, when the right-hand column is
    /// hidden, the amount in the symbol's place ("5 TKN · Hidden by the Polkaswap blacklist").
    static func subtitle(of model: AssetViewModel, symbol: String) -> String {
        guard model.mode == .edit, !model.amountText.isEmpty else { return model.subtitle }
        if model.subtitle.isEmpty || model.subtitle == symbol { return model.amountText }
        if model.subtitle.hasPrefix(symbol + " · ") {
            return model.amountText + String(model.subtitle.dropFirst(symbol.count))
        }
        return model.amountText + " · " + model.subtitle
    }

    /// The token amount on top; its dollar value and the price change on the smaller line under it.
    /// A row with no amount (a price row) keeps the price on top and the change under it.
    static func numbers(of model: AssetViewModel, isRightToLeft: Bool) -> (top: String, bottom: SoramitsuAttributedText?) {
        guard !model.amountText.isEmpty else {
            return (model.fiatText, model.deltaPriceText)
        }
        return (model.amountText, HoldingValueLine.make(fiat: model.fiatText, change: model.deltaPriceText,
                                                        isRightToLeft: isRightToLeft))
    }
}

