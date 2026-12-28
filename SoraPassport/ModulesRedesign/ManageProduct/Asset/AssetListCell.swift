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

/// A picker is for choosing a token by its symbol and spendable balance.
/// Portfolio actions, price changes and repeated units stay out of this row.
final class TokenPickerCell: SoramitsuTableViewCell, SoramitsuTableViewCellProtocol {
    private let icon = UIImageView()
    private let initial = UILabel()
    private let check = UIImageView(image: UIImage(systemName: "checkmark.circle.fill"))
    private let symbol = UILabel()
    private let name = UILabel()
    private let identifier = UILabel()
    private let amount = UILabel()
    private let value = UILabel()
    private let columns = UIStackView()
    private let details = UIStackView()
    private let numbers = UIStackView()
    private lazy var balanceWidth = numbers.widthAnchor.constraint(equalToConstant: 0)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        icon.contentMode = .scaleAspectFit
        icon.clipsToBounds = true
        icon.layer.cornerRadius = 18
        initial.textAlignment = .center
        initial.font = FontType.textBoldM.font
        check.contentMode = .scaleAspectFit
        check.backgroundColor = WalletUX.surface
        check.layer.cornerRadius = 9
        check.tintColor = WalletUX.accent
        let mark = UIView()
        for view in [icon, initial, check] {
            view.translatesAutoresizingMaskIntoConstraints = false
            mark.addSubview(view)
        }
        for label in [symbol, name, identifier, amount, value] {
            let primary = label === symbol || label === amount
            let font = primary ? FontType.textBoldM.font : FontType.textS.font
            label.font = UIFontMetrics(forTextStyle: primary ? .body : .subheadline).scaledFont(for: font)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = primary ? WalletUX.foreground : WalletUX.secondary
            label.numberOfLines = 0
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        [identifier, symbol, amount, value].forEach { $0.lineBreakMode = .byCharWrapping }
        [details, numbers].forEach {
            $0.axis = .vertical
            $0.spacing = 2
            columns.addArrangedSubview($0)
        }
        [symbol, name, identifier].forEach(details.addArrangedSubview)
        [amount, value].forEach(numbers.addArrangedSubview)
        balanceWidth.priority = UILayoutPriority(999)
        let row = UIStackView(arrangedSubviews: [mark, columns])
        row.alignment = .center
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(row)
        let bottom = row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12), bottom,
            mark.widthAnchor.constraint(equalToConstant: 36), mark.heightAnchor.constraint(equalToConstant: 36),
            icon.widthAnchor.constraint(equalTo: mark.widthAnchor), icon.heightAnchor.constraint(equalTo: mark.heightAnchor),
            icon.centerXAnchor.constraint(equalTo: mark.centerXAnchor), icon.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
            initial.centerXAnchor.constraint(equalTo: mark.centerXAnchor), initial.centerYAnchor.constraint(equalTo: mark.centerYAnchor),
            check.widthAnchor.constraint(equalToConstant: 18), check.heightAnchor.constraint(equalToConstant: 18),
            check.trailingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 3),
            check.bottomAnchor.constraint(equalTo: mark.bottomAnchor, constant: 3)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? AssetListItem else { return }
        let asset = item.assetInfo
        let model = item.assetViewModel
        let ticker = asset.symbol.isEmpty ? asset.identifier : asset.symbol
        symbol.text = ticker
        name.text = model.title.caseInsensitiveCompare(ticker) == .orderedSame ? "" : model.title
        name.isHidden = name.text?.isEmpty != false
        identifier.text = item.matchingAssetId ? asset.identifier : item.pickerIdentifier
        identifier.isHidden = identifier.text == nil
        check.isHidden = !item.isCurrentToken
        isAccessibilityElement = true
        let local = asset.assetId == WalletAssetId.xor.rawValue || asset.assetId == WalletAssetId.pswap.rawValue
        icon.image = PortfolioIconCache.image(for: asset.icon, size: 36)
            ?? (local ? WalletUX.fallbackIcon(for: asset.assetId) : nil)
        icon.backgroundColor = icon.image == nil ? WalletUX.foreground.withAlphaComponent(0.07) : .clear
        initial.text = String(ticker.prefix(1))
        initial.textColor = WalletUX.secondary
        initial.isHidden = icon.image != nil

        let status = item.balanceUnavailable ? WalletUX.balanceUnavailableText
            : model.balanceIsLoading ? WalletUX.text("Loading…") : nil
        amount.text = status == nil ? NumberFormatter.holdingAmounts.holdingAmountString(item.balance) : ""
        amount.isHidden = status != nil
        value.text = status ?? model.fiatText
        value.isHidden = value.text?.isEmpty != false
        accessibilityIdentifier = "token.picker." + asset.identifier
        accessibilityTraits = item.isCurrentToken ? [.button, .selected] : .button
        accessibilityLabel = [ticker, name.text, identifier.isHidden ? nil : asset.identifier]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        accessibilityValue = [amount.text, value.text].compactMap { $0 }.filter { !$0.isEmpty }
            .map { AmountThreshold.spoken($0) }.joined(separator: ", ")
        willMeasure(forWidth: bounds.width)
    }

    override func willMeasure(forWidth width: CGFloat) {
        // Reserve the icon (36), gap (12) and margins (32). Move a long balance
        // below the name before either the ticker or amount gets squeezed.
        func naturalWidth(_ label: UILabel) -> CGFloat {
            guard !label.isHidden, let text = label.text else { return 0 }
            return ceil((text as NSString).size(withAttributes: [.font: label.font as Any]).width)
        }
        // Keep short figures snug to the trailing edge so the name has all remaining space.
        let figure = max(naturalWidth(amount), naturalWidth(value))
        let needed = max(naturalWidth(symbol), 90) + figure
        let stack = traitCollection.preferredContentSizeCategory.isAccessibilityCategory || needed + 12 > width - 80
        balanceWidth.constant = figure
        balanceWidth.isActive = !stack
        let axis: NSLayoutConstraint.Axis = stack ? .vertical : .horizontal
        let alignment: UIStackView.Alignment = stack ? .fill : .center
        let spacing: CGFloat = stack ? 4 : 12
        if columns.axis != axis {
            columns.rearranging {
                columns.axis = axis
                columns.alignment = alignment
                columns.spacing = spacing
            }
        } else {
            columns.alignment = alignment
            columns.spacing = spacing
        }
        let trailing: NSTextAlignment = effectiveUserInterfaceLayoutDirection == .rightToLeft ? .left : .right
        [amount, value].forEach { $0.textAlignment = stack ? .natural : trailing }
    }
}
