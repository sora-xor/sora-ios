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
import UIKit
import SoraUIKit

protocol InputAssetAmountViewProtocol: ControllerBackedProtocol, Warningable {
    func updateFirstAsset(balance: String)
    func updateFirstAsset(symbol: String, image: UIImage?)
    func updateFirstAsset(fiatText: String)
    func updateRecipientView(with address: String)
    func updateFirstAsset(state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor)
    func set(firstAmountText: String)
    func setupButton(isEnabled: Bool)
    func focusFirstField()
    /// What the form waits for; its button says it.
    func show(step: SendStep)
    /// The network fee as text, or nil while it is not known.
    func show(fee: String?)
}

extension InputAssetAmountViewProtocol {
    func show(step: SendStep) {}
    func show(fee: String?) {}
}

/// The Send form: the network where there is a choice, who to, how much, and one button. Every network
/// is sent from this one form.
final class InputAssetAmountViewController: SoramitsuViewController {

    /// The screen's content column: the networks, the recipient, the amount, the fee and a warning.
    private let stackView: LitColumnStackView = {
        let stackView = LitColumnStackView()
        stackView.backgroundColor = .clear
        stackView.spacing = 16
        stackView.topInset = 12
        stackView.bottomInset = 16
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()

    private lazy var scrollView: SoramitsuScrollView = {
        let scrollView = SoramitsuScrollView()
        scrollView.sora.keyboardDismissMode = .onDrag
        scrollView.sora.showsVerticalScrollIndicator = false
        scrollView.delegate = self
        return scrollView
    }()

    let networkPills = SendNetworkPills()

    private(set) lazy var recipientCard: SendRecipientCard = {
        let card = SendRecipientCard()
        card.onText = { [weak self] text in self?.viewModel.recipientSearch?.search(text) }
        card.onScan = { [weak self] in self?.viewModel.recipientSearch?.openQR() }
        card.onClear = { [weak self] in
            self?.viewModel.clearRecipient()
            self?.recipientCard.focus()
        }
        card.onLayoutChange = { [weak self] changes in self?.animateLayout(changes) }
        return card
    }()

    private lazy var accessoryView: InputAccessoryView = {
        let rect = CGRect(origin: .zero, size: CGSize(width: UIScreen.main.bounds.width, height: 48))
        let view = InputAccessoryView(frame: rect)
        view.delegate = viewModel
        view.variants = [ InputAccessoryVariant(displayValue: "25%", value: 0.25),
                          InputAccessoryVariant(displayValue: "50%", value: 0.5),
                          InputAccessoryVariant(displayValue: "75%", value: 0.75),
                          InputAccessoryVariant(displayValue: "100%", value: 1) ]
        return view
    }()

    public lazy var assetView: InputAssetField = {
        let field = InputAssetField()
        field.sora.assetArrow = R.image.wallet.arrow()
        field.sora.assetImage = PortfolioGlyphs.emptyTokenImage()
        // How much is the form's main line: larger than on the swap screen, smaller again before it is cut.
        field.textField.sora.font = FontType.displayM
        field.textField.sora.placeholderFont = FontType.displayM
        field.textField.adjustsFontSizeToFitWidth = true
        field.textField.minimumFontSize = 13
        field.textField.sora.placeholder = "0"
        field.sora.inputedFiatAmountText = "$0"
        field.translatesAutoresizingMaskIntoConstraints = false
        field.sora.state = .default
        field.textField.keyboardType = .decimalPad
        field.textField.inputAccessoryView = accessoryView
        field.textField.accessibilityIdentifier = "send.amount"
        field.textField.sora.addHandler(for: .editingChanged) { [weak self] in
            self?.viewModel.inputedFirstAmount = Decimal.parseLocalizedAmount(field.textField.text ?? "", locale: Locale.current) ?? 0
        }
        field.sora.assetChoiceHandler = { [weak self] in
            self?.viewModel.choiceBaseAssetButtonTapped()
        }
        // Max beside the balance takes all of it, as on the swap screen.
        field.sora.maxAccessibilityHint = WalletUX.text("Use the whole balance")
        return field
    }()

    let feeRow = SendFeeRow()

    private lazy var warningView: WarningView = {
        let view = WarningView()
        view.sora.isHidden = true
        return view
    }()

    /// Pinned above the keyboard, so the next step is never scrolled away.
    private(set) lazy var stepButton: SendStepButton = {
        let button = SendStepButton()
        button.onTap = { [weak self] step in self?.act(on: step) }
        return button
    }()

    var viewModel: InputAssetAmountViewModelProtocol
    /// The picture of a recipient without an identicon, for networks that have none.
    var recipientImage: ((String) -> UIImage?)?
    /// Told once the form has gone, however it was closed.
    var onClosed: (() -> Void)?

    private var showsKeyboardOnce = true
    private(set) var step: SendStep = .needsRecipient

    init(viewModel: InputAssetAmountViewModelProtocol) {
        self.viewModel = viewModel
        super.init()
    }

    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        setupView()
        setupConstraints()

        NotificationCenter.default.addObserver(self, selector: #selector(keyboardShown),
                                               name: UIResponder.keyboardDidShowNotification, object: nil)
        navigationItem.title = R.string.localizable.commonSend(preferredLanguages: .currentLocale)
        // Back from the review is the arrow alone: the form's title beside it only repeats it.
        navigationItem.backButtonDisplayMode = .minimal

        addCloseButton()

        if let search = viewModel.recipientSearch {
            search.view = self
            search.setupItems = { [weak self] rows in self?.showRecipients(rows) }
            search.viewDidLoad()
        }
        viewModel.viewDidLoad()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // With the recipient known the amount is what is left to say. Without one the keyboard stays
        // down: pasting, scanning or a recent recipient is what most people do next.
        guard showsKeyboardOnce else { return }
        showsKeyboardOnce = false
        if !recipientCard.address.isEmpty, viewModel.inputedFirstAmount == 0 { focusFirstField() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isLeavingWithItsCard { onClosed?() }
    }

    private func setupView() {
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        view.addSubviews(scrollView)
        scrollView.addSubview(stackView)
        view.addSubview(stepButton)

        stackView.addArrangedSubview(networkPills)
        stackView.addArrangedSubview(recipientCard)
        stackView.addArrangedSubview(assetView)
        stackView.addArrangedSubview(feeRow)
        stackView.addArrangedSubview(warningView)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: stepButton.topAnchor, constant: -8),

            // The button ends where the keyboard begins, or at the safe area's end without one.
            stepButton.leadingAnchor.constraint(equalTo: view.litColumnGuide.leadingAnchor),
            stepButton.trailingAnchor.constraint(equalTo: view.litColumnGuide.trailingAnchor),
            stepButton.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),

            scrollView.contentLayoutGuide.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            stackView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor)
        ])
    }

    /// What is being typed in stays in view: on a short phone the keyboard and the button leave little room.
    @objc private func keyboardShown() {
        let card: UIView
        if assetView.textField.isFirstResponder {
            card = assetView
        } else if recipientCard.textField.isFirstResponder {
            card = recipientCard
        } else {
            return
        }
        view.layoutIfNeeded()
        let frame = card.convert(card.bounds, to: scrollView)
        // A card taller than the room shows its top, where its field is.
        let room = scrollView.bounds.height - scrollView.adjustedContentInset.top
        scrollView.scrollRectToVisible(CGRect(x: 0, y: frame.minY - 8, width: 1, height: min(frame.height + 16, room)),
                                       animated: LitMotion.allowed)
    }

    private func animateLayout(_ changes: @escaping () -> Void) {
        guard view.window != nil, LitMotion.allowed else {
            changes()
            return
        }
        UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction]) { [self] in
            changes()
            view.layoutIfNeeded()
        }
    }

    private func showRecipients(_ rows: [SendRecipientRow]) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.showRecipients(rows) }
            return
        }
        recipientCard.show(rows: rows)
    }

    private func act(on step: SendStep) {
        switch step {
        case .needsRecipient: recipientCard.focus()
        case .needsAmount: focusFirstField()
        case .ready: viewModel.reviewButtonTapped()
        case .blocked: viewModel.retryChecks()
        case .checking, .notEnough, .balanceUnavailable, .reviewing: break
        }
    }

    /// While the review is prepared nothing of what it is prepared from can change.
    private func setLocked(_ locked: Bool) {
        recipientCard.isUserInteractionEnabled = !locked
        assetView.isUserInteractionEnabled = !locked
        networkPills.isLocked = locked
        if locked { view.endEditing(true) }
    }
}

extension InputAssetAmountViewController: ContactsViewProtocol {
    func show(error: String) {
        recipientCard.show(error: error)
    }
}

extension InputAssetAmountViewController: InputAssetAmountViewProtocol {

    func updateFirstAsset(balance: String) {
        // "Balance unavailable" says what it is already, and there is nothing for Max to take.
        let isReadable = balance != WalletUX.balanceUnavailableText && balance != WalletUX.text("Loading…")
        assetView.sora.balanceTitle = isReadable ? R.string.localizable.commonBalance(preferredLanguages: .currentLocale) : nil
        assetView.sora.maxTitle = isReadable
            ? R.string.localizable.commonMax(preferredLanguages: .currentLocale).uppercased() : nil
        assetView.sora.fullFiatText = balance
        // Max and the balance itself take all of it, less the fee when the token pays fees.
        if assetView.sora.balanceTapHandler == nil {
            assetView.sora.balanceTapHandler = { [weak self] in self?.viewModel.didSelect(variant: 1) }
        }
    }

    func updateFirstAsset(symbol: String, image: UIImage?) {
        assetView.sora.assetSymbol = symbol
        assetView.sora.assetImage = image
    }

    func updateFirstAsset(fiatText: String) {
        assetView.sora.inputedFiatAmountText = fiatText
    }

    func set(firstAmountText: String) {
        DispatchQueue.main.async {
            self.assetView.textField.sora.text = firstAmountText == "0" ? "" : firstAmountText
        }
    }

    func setupButton(isEnabled: Bool) {
        // The step says everything there is to say; a model without steps only turns the button on and off.
        guard !viewModel.reportsSteps else { return }
        show(step: isEnabled ? .ready : .needsAmount)
    }

    func show(step: SendStep) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.show(step: step) }
            return
        }
        self.step = step
        loadViewIfNeeded()
        stepButton.show(step)
        setLocked(step == .reviewing)
    }

    func show(fee: String?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.show(fee: fee) }
            return
        }
        feeRow.show(fee)
    }

    func focusFirstField() {
        assetView.textField.becomeFirstResponder()
    }

    func updateFirstAsset(state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor) {
        DispatchQueue.main.async {
            self.assetView.sora.state = state
            self.assetView.textField.sora.textColor = amountColor
            self.assetView.inputedFiatAmountLabel.sora.textColor = fiatColor
        }
    }

    func updateRecipientView(with address: String) {
        recipientCard.show(address: address, name: viewModel.recipientSearch?.name(for: address),
                           image: address.isEmpty ? nil : recipientImage?(address))
    }

    func updateWarinignView(model: WarningViewModel) {
        DispatchQueue.main.async {
            self.warningView.setupView(with: model)
        }
    }
}
