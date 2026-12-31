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

final class HeaderActivityDetailsCell: SoramitsuTableViewCell {
    /// The seal the status row last showed, so a change of status can be shown as one.
    private var shownSeal: SacredSealView.State?

    override func prepareForReuse() {
        super.prepareForReuse()
        shownSeal = nil
    }

    
    private var poolDetailsItem: HeaderActivityDetailsItem?
    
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
        view.spacing = 14
        view.layoutMargins = UIEdgeInsets(top: 0, left: 24, bottom: 24, right: 24)
        view.isLayoutMarginsRelativeArrangement = true
        return view
    }()
    
    let currenciesView: SoramitsuView = {
        let view = SoramitsuView()
        view.heightAnchor.constraint(equalToConstant: 72).isActive = true
        view.widthAnchor.constraint(equalToConstant: 72).isActive = true
        return view
    }()

    let firstCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 48).isActive = true
        view.widthAnchor.constraint(equalToConstant: 48).isActive = true
        return view
    }()

    let secondCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 48).isActive = true
        view.widthAnchor.constraint(equalToConstant: 48).isActive = true
        view.isHidden = true
        return view
    }()
    
    let oneCurrencyImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 72).isActive = true
        view.widthAnchor.constraint(equalToConstant: 72).isActive = true
        return view
    }()
    
    private let transactionTypeView: SoramitsuView = {
        var view = SoramitsuView()
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }()
    
    let transactionTypeImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.sora.tintColor = .fgSecondary
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 16).isActive = true
        view.widthAnchor.constraint(equalToConstant: 16).isActive = true
        return view
    }()
    
    let transactionTypeLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.textColor = .fgSecondary
        label.sora.font = FontType.textBoldXS
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()
    
    let firstAmoutLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        return label
    }()
    
    let transactionActionImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.sora.tintColor = .fgSecondary
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 16).isActive = true
        view.widthAnchor.constraint(equalToConstant: 16).isActive = true
        return view
    }()
    
    let secondAmountLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        return label
    }()
    
    private let detailsStackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.axis = .vertical
        view.spacing = 8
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
        currenciesView.addSubview(firstCurrencyImageView)
        currenciesView.addSubview(secondCurrencyImageView)
        currenciesView.addSubview(oneCurrencyImageView)
        
        transactionTypeView.addSubviews(transactionTypeImageView, transactionTypeLabel)
        
        stackView.addArrangedSubviews(currenciesView,
                                      transactionTypeView,
                                      firstAmoutLabel,
                                      transactionActionImageView,
                                      secondAmountLabel,
                                      detailsStackView)
        stackView.setCustomSpacing(8, after: currenciesView)
        stackView.setCustomSpacing(8, after: transactionTypeView)
        stackView.setCustomSpacing(2, after: firstAmoutLabel)
        stackView.setCustomSpacing(2, after: transactionActionImageView)
        stackView.setCustomSpacing(24, after: secondAmountLabel)
        
        contentView.addSubviews(containerView, stackView)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            firstCurrencyImageView.leadingAnchor.constraint(equalTo: currenciesView.leadingAnchor),
            firstCurrencyImageView.topAnchor.constraint(equalTo: currenciesView.topAnchor),

            secondCurrencyImageView.trailingAnchor.constraint(equalTo: currenciesView.trailingAnchor),
            secondCurrencyImageView.bottomAnchor.constraint(equalTo: currenciesView.bottomAnchor),
            
            oneCurrencyImageView.centerXAnchor.constraint(equalTo: currenciesView.centerXAnchor),
            oneCurrencyImageView.centerYAnchor.constraint(equalTo: currenciesView.centerYAnchor),
            
            transactionTypeImageView.leadingAnchor.constraint(equalTo: transactionTypeView.leadingAnchor),
            transactionTypeImageView.topAnchor.constraint(equalTo: transactionTypeView.topAnchor),
            transactionTypeImageView.centerYAnchor.constraint(equalTo: transactionTypeView.centerYAnchor),
            
            transactionTypeLabel.trailingAnchor.constraint(equalTo: transactionTypeView.trailingAnchor),
            transactionTypeLabel.centerYAnchor.constraint(equalTo: transactionTypeImageView.centerYAnchor),
            transactionTypeLabel.leadingAnchor.constraint(equalTo: transactionTypeImageView.trailingAnchor, constant: 4),
            
            containerView.leadingAnchor.constraint(equalTo: stackView.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: stackView.trailingAnchor),
            containerView.bottomAnchor.constraint(equalTo: stackView.bottomAnchor),
            containerView.topAnchor.constraint(equalTo: stackView.topAnchor, constant: 36),
            
            stackView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            stackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stackView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stackView.topAnchor.constraint(equalTo: contentView.topAnchor),
            
            detailsStackView.leadingAnchor.constraint(equalTo: stackView.leadingAnchor, constant: 24),
            detailsStackView.trailingAnchor.constraint(equalTo: stackView.trailingAnchor, constant: -24),
        ])
    }
}

extension HeaderActivityDetailsCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? HeaderActivityDetailsItem else {
            assertionFailure("Incorect type of item")
            return
        }
        
        firstCurrencyImageView.isHidden = item.secondAssetImageViewModel == nil
        secondCurrencyImageView.isHidden = item.secondAssetImageViewModel == nil
        oneCurrencyImageView.isHidden = item.secondAssetImageViewModel != nil
        
        firstCurrencyImageView.image = item.firstAssetImageViewModel
        secondCurrencyImageView.image = item.secondAssetImageViewModel
        oneCurrencyImageView.image = item.firstAssetImageViewModel
        
        transactionTypeImageView.image = item.typeTransactionImage
        transactionTypeLabel.sora.text = item.typeText
        
        firstAmoutLabel.sora.attributedText = item.firstBalanceText
        firstAmoutLabel.accessibilityLabel = AmountThreshold.spoken(item.firstBalanceText.string)
        stackView.setCustomSpacing(item.secondBalanceText != nil ? 2 : 24, after: firstAmoutLabel)
        
        transactionActionImageView.isHidden = item.actionTransactionImage == nil
        transactionActionImageView.image = item.actionTransactionImage
        
        secondAmountLabel.sora.isHidden = item.secondBalanceText == nil
        secondAmountLabel.sora.attributedText = item.secondBalanceText
        secondAmountLabel.accessibilityLabel = item.secondBalanceText.map { AmountThreshold.spoken($0.string) }

        detailsStackView.arrangedSubviews.forEach { subview in
            detailsStackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        
        let detailsViews = item.details.map { detailModel -> DetailView in
            let view = DetailView()
            view.titleLabel.sora.text = detailModel.title
            view.valueLabel.sora.attributedText = detailModel.assetAmountText
            view.valueLabel.accessibilityLabel = AmountThreshold.spoken(detailModel.assetAmountText.text)
            view.infoButton.sora.isHidden = detailModel.infoHandler == nil
            view.assetImageView.isHidden = detailModel.statusAssetImage == nil || detailModel.seal != nil
            view.assetImageView.image = detailModel.statusAssetImage
            if let seal = detailModel.seal {
                view.sealView.isHidden = false
                // A status that changes while the screen is open is shown changing: the circle closes and
                // the stamp comes down as the transaction settles.
                if let shown = shownSeal, shown != seal {
                    view.sealView.setState(shown, animated: false)
                    DispatchQueue.main.async { [weak view] in view?.sealView.setState(seal, animated: true) }
                } else {
                    view.sealView.setState(seal, animated: false)
                }
                shownSeal = seal
            }
            view.infoButton.sora.addHandler(for: .touchUpInside) { [weak detailModel] in
                detailModel?.infoHandler?()
            }
            return view
        }
        
        detailsViews.enumerated().forEach { index, view in
            detailsStackView.addArrangedSubview(view)
            
            if index != detailsViews.count - 1 {
                let separatorView = SoramitsuView()
                separatorView.heightAnchor.constraint(equalToConstant: 1).isActive = true
                separatorView.sora.backgroundColor = .bgPage
                detailsStackView.addArrangedSubview(separatorView)
            }
        }
    }
}

