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

import Combine

enum TransferableActionType {
    case send
    case receive
    case swap
    case bridge
    case frozenDetails
}

final class TransferableCell: SoramitsuTableViewCell {
    
    private var cancellables: Set<AnyCancellable> = []
    
    private var transferableItem: TransferableItem? {
        didSet {
            guard let item = transferableItem else { return }
            // The cell is reused: what an earlier item published is not
            // for this one.
            cancellables.removeAll()
            item.bridgeable
                .receive(on: DispatchQueue.main)
                .sink { [weak self] bridgeable in
                    self?.bridgeButton.sora.isHidden = !bridgeable
                    self?.actionsStackView.spacing = bridgeable ? 8 : 20
                }
                .store(in: &cancellables)
            item.service.$balanceUnavailable
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.showBalance()
                }
                .store(in: &cancellables)
            item.service.$balanceAmount
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.showBalance()
                }
                .store(in: &cancellables)
            item.service.$fiatBalanceText
                .receive(on: DispatchQueue.main)
                .sink { [weak self] value in
                    guard let value = value, !value.isEmpty,
                          self?.transferableItem?.service.balanceUnavailable == false else { return }
                    self?.showFiat(value)
                }
                .store(in: &cancellables)
            item.service.$publishedFrozenAmount
                .receive(on: DispatchQueue.main)
                .sink { [weak self] value in
                    guard let value = value, let item = self?.transferableItem,
                          !item.service.balanceUnavailable else { return }
                    self?.frozenContainerView.sora.isHidden = (value.decimalValue ).isZero
                    self?.frozenAmountLabel.sora.text = (value.stringValue ) + " " + item.assetInfo.symbol
                }
                .store(in: &cancellables)
            item.service.$frozenFiat
                .receive(on: DispatchQueue.main)
                .sink { [weak self] value in
                    guard let value = value, !value.isEmpty,
                          self?.transferableItem?.service.balanceUnavailable == false else { return }
                    self?.showFrozenFiat(value)
                }
                .store(in: &cancellables)
        }
    }
    
    private var localizationManager = LocalizationManager.shared
    
    private let containerView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .bgSurface
        view.sora.shadow = .small
        view.sora.cornerRadius = .max
        view.clipsToBounds = false
        view.sora.axis = .vertical
        view.sora.alignment = .center
        view.layoutMargins = UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        view.isLayoutMarginsRelativeArrangement = true
        return view
    }()
    
    private let transferableContainerView: SoramitsuView = {
        var view = SoramitsuView()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        return view
    }()
    
    private let transferableLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        label.sora.text = R.string.localizable.assetDetailsLiquidBalance(preferredLanguages: .currentLocale)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()
    
    /// The card's number: the liquid token amount, as large as the heading beside it.
    private let balanceLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        label.sora.isUserInteractionEnabled = false
        // A long amount does not fit beside the heading on a 375-point phone: it gets smaller (the
        // heading never gives way) and keeps 8 points from it.
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        return label
    }()
    
    /// The amount's dollar value, small under it; the notice when the balance could not be read.
    private let fiatLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.isUserInteractionEnabled = false
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.75
        label.sora.text = " "
        return label
    }()

    private let separatorView: SoramitsuView = {
        let view = SoramitsuView()
        view.sora.backgroundColor = .fgOutline
        return view
    }()
    
    private lazy var frozenContainerView: SoramitsuControl = {
        var view = SoramitsuControl()
        view.sora.isHidden = true
        view.sora.backgroundColor = .custom(uiColor: .clear)
        view.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.transferableItem?.actionHandler?(.frozenDetails)
        }
        return view
    }()
    
    private let frozenTitleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline3
        label.sora.textColor = .fgSecondary
        label.sora.text = R.string.localizable.detailsFrozen(preferredLanguages: .currentLocale)
        label.setContentHuggingPriority(.required, for: .horizontal)
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        return label
    }()
    
    let logoImageView: SoramitsuImageView = {
        let view = SoramitsuImageView()
        view.image = R.image.wallet.lock()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.heightAnchor.constraint(equalToConstant: 16).isActive = true
        view.widthAnchor.constraint(equalToConstant: 16).isActive = true
        return view
    }()
    
    /// The frozen token amount, at the right of its heading in the heading's type.
    private let frozenAmountLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline3
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .right
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        label.sora.text = " "
        return label
    }()
    
    /// Its dollar value, small under it.
    private let frozenFiatAmountLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textBoldXS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .right
        label.sora.text = " "
        return label
    }()
    
    private let actionsStackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.backgroundColor = .custom(uiColor: .clear)
        view.sora.axis = .horizontal
        view.sora.distribution = .equalSpacing
        view.sora.alignment = .center
        view.sora.shadow = .small
        view.spacing = 20
        view.clipsToBounds = false
        return view
    }()
    
    private lazy var sendButton: AssetActionView = {
        let view = AssetActionView()
        view.titleLabel.sora.text = R.string.localizable.commonSend(preferredLanguages: .currentLocale)
        view.button.sora.leftImage = R.image.wallet.send()
        view.button.sora.horizontalOffset = 16
        view.accessibilityIdentifier = "assetDetails.send"
        view.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.transferableItem?.actionHandler?(.send)
        }
        return view
    }()
    
    private lazy var receiveButton: AssetActionView = {
        let view = AssetActionView()
        view.titleLabel.sora.text = R.string.localizable.commonReceive(preferredLanguages: .currentLocale)
        view.button.sora.leftImage = R.image.wallet.receive()
        view.button.sora.horizontalOffset = 16
        view.accessibilityIdentifier = "assetDetails.receive"
        view.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.transferableItem?.actionHandler?(.receive)
        }
        return view
    }()
    
    private lazy var swapButton: AssetActionView = {
        let view = AssetActionView()
        view.titleLabel.sora.text = R.string.localizable.historySwap(preferredLanguages: .currentLocale)
        // Polkaswap is the only swap the wallet has: its flower, in its own colour.
        view.button.sora.leftImage = PortfolioGlyphs.polkaswapMark
        view.button.sora.horizontalOffset = 16
        view.accessibilityIdentifier = "assetDetails.swap"
        view.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.transferableItem?.actionHandler?(.swap)
        }
        return view
    }()

    /// HASHI bridge: shown once the asset is known to be registered on the bridge.
    private lazy var bridgeButton: AssetActionView = {
        let view = AssetActionView()
        view.titleLabel.sora.text = HashiBridgeL10n.bridgeAction
        view.button.sora.leftImage = HashiBridgeGlyph.image()
        view.button.sora.horizontalOffset = 16
        view.accessibilityIdentifier = "assetDetails.bridge"
        view.sora.isHidden = true
        view.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.transferableItem?.actionHandler?(.bridge)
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
        contentView.addSubview(containerView)
        actionsStackView.addArrangedSubviews(sendButton, receiveButton, swapButton, bridgeButton)
        transferableContainerView.addSubviews(transferableLabel, balanceLabel, fiatLabel)
        frozenContainerView.addSubviews(frozenTitleLabel, logoImageView, frozenAmountLabel, frozenFiatAmountLabel)
        containerView.addArrangedSubviews(transferableContainerView, frozenContainerView, separatorView, actionsStackView)
        
        containerView.setCustomSpacing(16, after: transferableContainerView)
        containerView.setCustomSpacing(16, after: frozenContainerView)
        containerView.setCustomSpacing(24, after: separatorView)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            containerView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            containerView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            containerView.topAnchor.constraint(equalTo: contentView.topAnchor),
            
            transferableContainerView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            transferableContainerView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            
            separatorView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            separatorView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            
            transferableLabel.leadingAnchor.constraint(equalTo: transferableContainerView.leadingAnchor),
            transferableLabel.topAnchor.constraint(equalTo: transferableContainerView.topAnchor),
            
            // The amount at the right of the heading, its dollar value under it.
            balanceLabel.trailingAnchor.constraint(equalTo: transferableContainerView.trailingAnchor),
            balanceLabel.leadingAnchor.constraint(greaterThanOrEqualTo: transferableLabel.trailingAnchor, constant: 8),
            balanceLabel.topAnchor.constraint(equalTo: transferableContainerView.topAnchor),

            fiatLabel.leadingAnchor.constraint(greaterThanOrEqualTo: transferableContainerView.leadingAnchor),
            fiatLabel.trailingAnchor.constraint(equalTo: transferableContainerView.trailingAnchor),
            fiatLabel.topAnchor.constraint(equalTo: balanceLabel.bottomAnchor, constant: 4),
            fiatLabel.topAnchor.constraint(greaterThanOrEqualTo: transferableLabel.bottomAnchor, constant: 4),
            fiatLabel.bottomAnchor.constraint(equalTo: transferableContainerView.bottomAnchor),
            
            frozenTitleLabel.leadingAnchor.constraint(equalTo: frozenContainerView.leadingAnchor),
            frozenTitleLabel.topAnchor.constraint(equalTo: frozenContainerView.topAnchor),
            
            logoImageView.leadingAnchor.constraint(equalTo: frozenTitleLabel.trailingAnchor, constant: 8),
            logoImageView.centerYAnchor.constraint(equalTo: frozenTitleLabel.centerYAnchor),
            
            frozenAmountLabel.trailingAnchor.constraint(equalTo: frozenContainerView.trailingAnchor),
            frozenAmountLabel.topAnchor.constraint(equalTo: frozenContainerView.topAnchor),
            frozenAmountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: logoImageView.trailingAnchor, constant: 8),
            frozenAmountLabel.bottomAnchor.constraint(equalTo: frozenTitleLabel.bottomAnchor),
            
            frozenFiatAmountLabel.leadingAnchor.constraint(greaterThanOrEqualTo: frozenContainerView.leadingAnchor),
            frozenFiatAmountLabel.trailingAnchor.constraint(equalTo: frozenContainerView.trailingAnchor),
            frozenFiatAmountLabel.topAnchor.constraint(equalTo: frozenTitleLabel.bottomAnchor, constant: 4),
            frozenFiatAmountLabel.bottomAnchor.constraint(equalTo: frozenContainerView.bottomAnchor),
            
            frozenContainerView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            frozenContainerView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),

            separatorView.heightAnchor.constraint(equalToConstant: 1),

            actionsStackView.heightAnchor.constraint(equalToConstant: 76)
        ])
    }
    
    private func update(balance: Decimal?, symbol: String) {
        let text = NumberFormatter.cryptoAssets.holdingAmountString(balance ?? Decimal(0))
        let balanceText = text + " " + symbol
        let balanceTextReversed = symbol + " " + text

        balanceLabel.sora.text = localizationManager.isRightToLeft ? balanceTextReversed : balanceText
        balanceLabel.accessibilityLabel = AmountThreshold.spoken(balanceLabel.sora.text ?? "")
        balanceLabel.sora.alignment = localizationManager.isRightToLeft ? .left : .right
        fiatLabel.sora.alignment = localizationManager.isRightToLeft ? .left : .right
    }

    /// The dollar value under the amount. A blank line keeps the card's height while there is none.
    private func showFiat(_ value: String) {
        fiatLabel.sora.text = value.isEmpty ? " " : value
    }

    private func showFrozenFiat(_ value: String) {
        frozenFiatAmountLabel.sora.text = value.isEmpty ? " " : value
    }
}

extension TransferableCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? TransferableItem else {
            assertionFailure("Incorect type of item")
            return
        }
        transferableItem = item
        
        if item.balanceUnavailable {
            showBalanceUnavailable()
            return
        }

        update(balance: item.balance.decimalValue, symbol: item.assetInfo.symbol)
        sendButton.sora.isHidden = item.balance.decimalValue.isZero
        
        showFiat(item.fiat)
        frozenContainerView.sora.isHidden = (item.frozenAmount?.decimalValue ?? Decimal(0)).isZero
        frozenAmountLabel.sora.text = (item.frozenAmount?.stringValue ?? "") + " " + item.assetInfo.symbol
        showFrozenFiat(item.frozenFiatAmount ?? "")
    }
}

private extension TransferableCell {
    /// The balance line as the service has it now: "Balance unavailable",
    /// or the amount that was read. Runs on the main thread.
    func showBalance() {
        guard let item = transferableItem else { return }
        if item.service.balanceUnavailable {
            showBalanceUnavailable()
            return
        }
        guard let value = item.service.balanceAmount else { return }
        update(balance: value, symbol: item.assetInfo.symbol)
        sendButton.sora.isHidden = value.isZero
        // The value and the frozen part of the balance that was read; they
        // were cleared while it was unavailable, and the notice leaves the
        // small line even before a value has been worked out.
        showFiat(item.service.fiatBalanceText ?? "")
        if let frozen = item.service.publishedFrozenAmount {
            frozenContainerView.sora.isHidden = frozen.decimalValue.isZero
            frozenAmountLabel.sora.text = frozen.stringValue + " " + item.assetInfo.symbol
        }
        if let frozenFiat = item.service.frozenFiat {
            showFrozenFiat(frozenFiat)
        }
    }

    /// No amount, no value and no frozen part: none of them is known. An
    /// amount of zero next to the notice would contradict it. Nothing can
    /// be sent from a balance that is not known either. The notice takes
    /// the small line; the amount's place stays empty.
    func showBalanceUnavailable() {
        balanceLabel.sora.text = ""
        balanceLabel.accessibilityLabel = nil
        fiatLabel.sora.text = WalletUX.balanceUnavailableText
        sendButton.sora.isHidden = true
        frozenContainerView.sora.isHidden = true
        frozenAmountLabel.sora.text = ""
        frozenFiatAmountLabel.sora.text = ""
    }
}

