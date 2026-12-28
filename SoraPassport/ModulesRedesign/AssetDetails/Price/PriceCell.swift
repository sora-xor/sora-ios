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

final class PriceCell: SoramitsuTableViewCell {
    
    private let containerView: SoramitsuView = {
        var view = SoramitsuView()
        view.sora.backgroundColor = .bgSurface
        view.sora.cornerRadius = .max
        view.sora.shadow = .small
        return view
    }()
    
    private let stackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.axis = .vertical
        view.sora.cornerRadius = .max
        view.sora.distribution = .fill
        view.sora.alignment = .center
        view.spacing = 8
        view.layoutMargins = UIEdgeInsets(top: 0, left: 24, bottom: 24, right: 24)
        view.isLayoutMarginsRelativeArrangement = true
        return view
    }()

    let oneCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 72).isActive = true
        view.widthAnchor.constraint(equalToConstant: 72).isActive = true
        return view
    }()
    
    let symbolLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.textColor = .fgSecondary
        label.sora.font = FontType.textBoldXS
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()
    
    let ecosystemLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.textColor = .fgPrimary
        label.sora.font = FontType.headline1
        // A long name ("100x SORA TBC Dollar") takes a second line on a 375-point phone, centred.
        label.sora.numberOfLines = 2
        label.sora.alignment = .center
        return label
    }()
    
    let priceContainerView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.axis = .horizontal
        view.sora.distribution = .fill
        view.sora.alignment = .center
        view.spacing = 8
        return view
    }()
    
    private let priceLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline3
        label.sora.textColor = .fgSecondary
        return label
    }()
    
    private let priceTrendLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        return label
    }()

    private var statsView: TokenStatsView?
    private var item: PriceItem?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupView()
        setupConstraints()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setupView() {
        priceContainerView.addArrangedSubviews(priceLabel, priceTrendLabel)
        stackView.addArrangedSubviews(oneCurrencyImageView, symbolLabel, ecosystemLabel, priceContainerView)
        contentView.addSubviews(containerView, stackView)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: stackView.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: stackView.trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: stackView.bottomAnchor),
            containerView.topAnchor.constraint(equalTo: stackView.topAnchor, constant: 36),
            
            stackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            stackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stackView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stackView.topAnchor.constraint(equalTo: contentView.topAnchor),
        ])
    }
}

extension PriceCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? PriceItem else {
            assertionFailure("Incorect type of item")
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let icon = RemoteSerializer.shared.image(with: item.icon ?? "")
            DispatchQueue.main.async {
                self.oneCurrencyImageView.image = icon
            }
        }
        symbolLabel.sora.text = item.tokenSymbol
        ecosystemLabel.sora.text = item.tokenName
        self.item?.stats?.onChange = nil
        if self.item?.tokenSymbol != item.tokenSymbol {
            statsView?.removeFromSuperview()
            statsView = nil
        }
        self.item = item
        showPrice()
        guard let feed = item.stats else {
            statsView?.isHidden = true
            return
        }
        feed.onChange = { [weak self, weak context, weak item] model in
            guard let self, let item, self.item === item else { return }
            let oldHeight = self.statsView.flatMap { $0.isHidden ? nil : $0.bounds.height }
            self.showStats(model, symbol: item.tokenSymbol, animated: true)
            guard let table = context?.scrollView as? UITableView, let view = self.statsView else { return }
            // Day metrics may arrive in a different request from the line.
            let height = view.isHidden ? 0 : view.systemLayoutSizeFitting(
                CGSize(width: max(self.stackView.bounds.width - 48, 1), height: 0),
                withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
            ).height
            guard abs((oldHeight ?? 0) - height) > 0.5 else { return }
            UIView.performWithoutAnimation {
                table.beginUpdates()
                table.endUpdates()
            }
        }
        showStats(feed.model, symbol: item.tokenSymbol, animated: false)
    }

    /// The price and what it did in 24 hours, or over the range of the line.
    private func showPrice(at point: ValueSeries.Point? = nil, range: StatsRange? = nil) {
        guard let item else { return }
        priceTrendLabel.sora.isHidden = false
        if let point, let range {
            priceLabel.sora.text = TokenStatsView.priceText(point.value)
            priceTrendLabel.sora.attributedText = SoramitsuTextItem(text: StatsFormat.moment(point.time, range: range),
                                                                    fontData: FontType.textBoldXS, textColor: .fgSecondary)
            return
        }
        priceLabel.sora.text = item.priceText
        if let line = item.stats?.model.chart, line.range != .day, let relative = line.series.relativeChange {
            let isFlat = PortfolioFormat.isFlat(Decimal(relative * 100))
            priceTrendLabel.sora.attributedText = SoramitsuTextItem(
                text: StatsFormat.percent(relative) + " · " + line.range.title(), fontData: FontType.textBoldXS,
                textColor: isFlat ? .fgPrimary : relative < 0 ? .statusError : .statusSuccess
            )
            return
        }
        priceTrendLabel.sora.isHidden = item.deltaPriceText == nil
        priceTrendLabel.sora.attributedText = item.deltaPriceText
    }

    private func showStats(_ model: TokenStatsFeed.Model, symbol: String, animated: Bool) {
        guard model.isShown else {
            statsView?.isHidden = true
            return showPrice()
        }
        let view = statsView ?? makeStatsView(symbol: symbol)
        view.isHidden = false
        view.show(model, animated: animated)
        showPrice()
    }

    private func makeStatsView(symbol: String) -> TokenStatsView {
        let view = TokenStatsView(symbol: symbol, bleed: 24)
        view.onRange = { [weak self] range in self?.item?.stats?.select(range) }
        view.onScrub = { [weak self] point, range in self?.showPrice(at: point, range: range) }
        stackView.addArrangedSubview(view)
        stackView.setCustomSpacing(14, after: priceContainerView)
        view.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -48).isActive = true
        statsView = view
        return view
    }
}

