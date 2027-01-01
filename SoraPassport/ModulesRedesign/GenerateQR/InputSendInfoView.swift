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
import UIKit
import Combine

final class InputSendInfoView: SoramitsuView {
    
    private var cancellables: Set<AnyCancellable> = []
    private let input: PassthroughSubject<InputSendInfoViewModel.Input, Never> = .init()
    
    var viewModel: InputSendInfoViewModel? {
        didSet {
            cancellables.removeAll()
            if viewModel !== oldValue {
                let amount = viewModel?.inputedAmount ?? 0
                assetView.textField.sora.text = amount > 0 ? amount.transactionInputText : ""
            }
            updateAmountState()
            updateWallet()
            guard let viewModel = viewModel else { return }
            let output = viewModel.transform(input: input.eraseToAnyPublisher())
            output
                .receive(on: DispatchQueue.main)
                .sink { event in }
                .store(in: &cancellables)
            
            viewModel.$assetSymbol
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self = self else { return }
                    self.assetView.sora.assetSymbol = viewModel.assetSymbol ?? self.selectToken
                    self.updateAmountTitle()
                    self.updateAmountState()
                }
                .store(in: &cancellables)
            
            viewModel.$assetImage
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self = self else { return }
                    self.assetView.sora.assetImage = viewModel.assetImage ?? PortfolioGlyphs.emptyTokenImage()
                }
                .store(in: &cancellables)
            
            viewModel.$inputedFiatAmountText
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self = self else { return }
                    self.updateAmountState()
                }
                .store(in: &cancellables)
            
            viewModel.$state
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    guard let self = self else { return }
                    self.assetView.sora.state = viewModel.state ?? .default
                }
                .store(in: &cancellables)
            
            viewModel.$address.combineLatest(viewModel.$username)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.updateAmountState()
                    self?.updateWallet()
                }
                .store(in: &cancellables)
        }
    }

    private let selectToken = R.string.localizable.chooseToken(preferredLanguages: .currentLocale)
        .replacingOccurrences(of: "\n", with: " ")
    private let scrollView = UIScrollView()
    let recipientView = RecipientAddressView()

    private func updateWallet() {
        recipientView.show(name: viewModel?.username, address: viewModel?.address)
    }

    public lazy var assetView: InputAssetField = {
        let field = InputAssetField()
        // A payment request can exceed the receiving wallet's current balance.
        field.sora.fullFiatText = nil
        field.textField.accessibilityIdentifier = "request.amount"
        field.sora.assetChoiceAccessibilityHint = selectToken
        field.sora.assetArrow = R.image.wallet.arrow()
        field.sora.assetImage = PortfolioGlyphs.emptyTokenImage()
        field.textField.sora.placeholder = "0"
        field.sora.inputedFiatAmountText = ""
        field.textField.sora.textColor = .fgPrimary
        field.inputedFiatAmountLabel.sora.textColor = .fgSecondary
        field.translatesAutoresizingMaskIntoConstraints = false
        field.sora.state = .default
        field.textField.keyboardType = .decimalPad
        field.textField.sora.addHandler(for: .editingChanged) { [weak self, weak field] in
            let text = field?.textField.text ?? ""
            // Keep the existing comma and point shortcuts alongside the local keyboard separator.
            let locale = Locale.current
            let separator = locale.decimalSeparator ?? "."
            let normalized = text.replacingOccurrences(of: ",", with: separator)
                .replacingOccurrences(of: ".", with: separator)
            self?.viewModel?.inputedAmount = Decimal.parseLocalizedAmount(normalized, locale: locale) ?? 0
            self?.updateAmountState()
        }
        field.sora.assetChoiceHandler = { [weak self] in
            self?.input.send(.choiseAsset)
        }
        return field
    }()
    
    private(set) lazy var createRequestButton: SoramitsuButton = {
        let button = SoramitsuButton()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.sora.isEnabled = false
        button.accessibilityIdentifier = "request.create"
        button.sora.horizontalOffset = LayoutCanvas.pageMargin
        button.sora.title = R.string.localizable.commonCreateQrRequest(preferredLanguages: .currentLocale)
        button.sora.material = .glass
        button.sora.cornerRadius = .large
        button.sora.backgroundColor = .accentPrimary
        button.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.input.send(.createQr)
        }
        return button
    }()
    
    override init(frame: CGRect = .zero) {
        super.init(frame: frame)
        sora.clipsToBounds = false
        setupSubviews()
        setupConstraints()
        updateAmountTitle()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateAmountTitle()
        }
    }

    private func updateAmountTitle() {
        let title = R.string.localizable.amount(preferredLanguages: .currentLocale)
        // The token stacks below the amount at accessibility sizes. Keep the field's
        // spoken description without adding another line above the keyboard.
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            assetView.sora.fieldTitle = nil
            assetView.textField.accessibilityLabel = [title, assetView.sora.assetSymbol]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        } else {
            assetView.sora.fieldTitle = title
        }
    }
    
    private func updateAmountState() {
        let hint = viewModel?.precisionHint
        let detail = hint ?? viewModel?.inputedFiatAmountText
        assetView.sora.inputedFiatAmountText = detail
        assetView.inputedFiatAmountLabel.isHidden = detail?.isEmpty ?? true
        assetView.inputedFiatAmountLabel.sora.textColor = hint == nil ? .fgSecondary : .statusError
        createRequestButton.sora.isEnabled = viewModel?.canCreateRequest == true
    }

    func focusAmount() {
        scrollView.setContentOffset(.zero, animated: false)
        assetView.textField.becomeFirstResponder()
    }

    private func setupSubviews() {
        translatesAutoresizingMaskIntoConstraints = false
        sora.backgroundColor = .custom(uiColor: .clear)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.keyboardDismissMode = .onDrag
        // A short form must still accept the swipe that dismisses the decimal pad.
        scrollView.alwaysBounceVertical = true
        scrollView.showsVerticalScrollIndicator = false
        addSubview(scrollView)
        scrollView.addSubview(assetView)
        scrollView.addSubview(recipientView)
        addSubview(createRequestButton)
    }

    private func setupConstraints() {
        let content = scrollView.contentLayoutGuide
        NSLayoutConstraint.activate([
            // Wider than the cards by the page's margins, so that it does not cut their shadows off.
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: -LayoutCanvas.pageMargin),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: LayoutCanvas.pageMargin),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: createRequestButton.topAnchor, constant: -8),
            content.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            assetView.topAnchor.constraint(equalTo: content.topAnchor),
            assetView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: LayoutCanvas.pageMargin),
            assetView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -LayoutCanvas.pageMargin),
            recipientView.topAnchor.constraint(equalTo: assetView.bottomAnchor, constant: 12),
            recipientView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: LayoutCanvas.pageMargin),
            recipientView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -LayoutCanvas.pageMargin),
            recipientView.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            createRequestButton.leadingAnchor.constraint(equalTo: leadingAnchor),
            createRequestButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            createRequestButton.heightAnchor.constraint(greaterThanOrEqualToConstant: LayoutCanvas.primaryButtonHeight),
            createRequestButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12)
        ])
    }
}
