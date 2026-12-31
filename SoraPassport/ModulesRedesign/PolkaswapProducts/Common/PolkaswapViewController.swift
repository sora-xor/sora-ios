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

protocol LiquidityViewProtocol: ControllerBackedProtocol, Warningable {
    func update(details: [DetailViewModel])
    func updateFirstAsset(balance: String)
    func updateSecondAsset(balance: String)
    func updateFirstAsset(symbol: String, image: UIImage?)
    func updateSecondAsset(symbol: String, image: UIImage?)
    func updateFirstAsset(fiatText: String)
    func updateSecondAsset(fiatText: String)
    func updateFirstAsset(state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor)
    func updateSecondAsset(state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor)
    func update(slippageTolerance: String)
    func update(selectedMarket: String)
    func updateMiddleButton(isEnabled: Bool)
    func set(firstAmountText: String)
    func set(secondAmountText: String)
    func setupButton(isEnabled: Bool)
    func setAccessoryView(isHidden: Bool)
    func setupMarketButton(isLoadingState: Bool)
    func focus(field: FocusedField)
    func update(isNeedLoadingState: Bool)
    func updateReviewButton(title: String)
    func updateFirstLiquidityWarinignView(model: WarningViewModel)
    /// Why Review cannot be used, written above it and read by VoiceOver; nil while it can.
    /// `isWaiting`: the screen waits for the node, not the owner. `isProblem`: typing will not fix it.
    /// `isRenewal`: the same swap is being quoted again (a new block), nothing the owner did changed.
    func updateReviewHint(_ text: String?, isWaiting: Bool, isProblem: Bool, isRenewal: Bool)
}

extension LiquidityViewProtocol {
    func updateReviewHint(_ text: String?, isWaiting: Bool, isProblem: Bool, isRenewal: Bool) {}
}

final class PolkaswapViewController: SoramitsuViewController {

    private enum Layout {
        /// Between Review and the bottom of the screen, or the keyboard.
        static let barBottom: CGFloat = 12
        static let barTop: CGFloat = 8
    }
    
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

    private lazy var containerView: ScrollableContainerView = {
        let view = ScrollableContainerView()
        view.stackView.topInset = 16
        view.stackView.bottomInset = 16
        view.stackView.spacing = 12
        view.scrollView.keyboardDismissMode = .onDrag
        view.scrollView.showsVerticalScrollIndicator = false
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private lazy var assetsView: InputAssetsView = {
        let view = InputAssetsView()
        view.middleButton.glyphView.image = viewModel.isSwap
            ? UIImage(systemName: "arrow.up.arrow.down", withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))
            : viewModel.actionButtonImage
        view.middleButton.accessibilityIdentifier = "swap.switch"
        if viewModel.isSwap {
            view.middleButton.accessibilityLabel = WalletUX.text("Switch the token you pay with the token you receive")
        } else {
            // Between the two tokens of a pool the mark is a plus sign, not a button.
            view.middleButton.isAccessibilityElement = false
        }
        view.middleButton.addTarget(self, action: #selector(middleButtonTapped), for: .touchUpInside)
            
        let balanceTitle = R.string.localizable.commonBalance(preferredLanguages: .currentLocale)
        let maxTitle = R.string.localizable.commonMax(preferredLanguages: .currentLocale).uppercased()
        let chooseToken = R.string.localizable.chooseToken(preferredLanguages: .currentLocale)
            .replacingOccurrences(of: "\n", with: " ")
        
        view.firstAsset.sora.assetSymbol = chooseToken
        view.firstAsset.sora.fieldTitle = viewModel.firstFieldEmptyStateFullFiatText
        view.firstAsset.sora.balanceTitle = balanceTitle
        view.firstAsset.sora.maxTitle = maxTitle
        // On a pool screen Max may take the pool share rather than the balance shown: no hint that says otherwise.
        let maxHint = viewModel.isSwap ? WalletUX.text("Use the whole balance") : nil
        view.firstAsset.sora.maxAccessibilityHint = maxHint
        view.firstAsset.sora.assetChoiceAccessibilityHint = chooseToken
        view.firstAsset.sora.text = ""
        view.firstAsset.sora.assetImage = PortfolioGlyphs.emptyTokenImage()
        view.firstAsset.textField.inputAccessoryView = accessoryView
        view.firstAsset.textField.accessibilityIdentifier = "swap.first.amount"
        view.firstAsset.tokenPad.accessibilityIdentifier = "swap.first.token"
        view.firstAsset.maxButton.accessibilityIdentifier = "swap.first.max"
        view.firstAsset.sora.assetChoiceHandler = { [weak self] in
            self?.viewModel.choiсeBaseAssetButtonTapped()
        }
        view.firstAsset.textField.sora.addHandler(for: .editingDidBegin) { [weak self] in
            self?.viewModel.focusedField = .one
            self?.showFocusedField()
        }
        view.firstAsset.textField.sora.addHandler(for: .editingChanged) { [weak self] in
            self?.reviewLiquidity.sora.isEnabled = false
            self?.viewModel.focusedField = .one
            self?.viewModel.inputedFirstAmount = Self.amount(in: self?.assetsView.firstAsset.textField)
            self?.viewModel.recalculate(field: .one)
        }
        
        view.secondAsset.sora.assetSymbol = chooseToken
        view.secondAsset.sora.fieldTitle = viewModel.secondFieldEmptyStateFullFiatText
        view.secondAsset.sora.balanceTitle = balanceTitle
        view.secondAsset.sora.maxTitle = maxTitle
        view.secondAsset.sora.maxAccessibilityHint = maxHint
        view.secondAsset.sora.assetChoiceAccessibilityHint = chooseToken
        view.secondAsset.sora.text = ""
        view.secondAsset.sora.assetImage = PortfolioGlyphs.emptyTokenImage()
        view.secondAsset.textField.inputAccessoryView = accessoryView
        view.secondAsset.textField.accessibilityIdentifier = "swap.second.amount"
        view.secondAsset.tokenPad.accessibilityIdentifier = "swap.second.token"
        view.secondAsset.maxButton.accessibilityIdentifier = "swap.second.max"
        view.secondAsset.sora.assetChoiceHandler = { [weak self] in
            self?.viewModel.choiсeTargetAssetButtonTapped()
        }
        view.secondAsset.textField.sora.addHandler(for: .editingDidBegin) { [weak self] in
            self?.viewModel.focusedField = .two
            self?.showFocusedField()
        }
        view.secondAsset.textField.sora.addHandler(for: .editingChanged) { [weak self] in
            self?.reviewLiquidity.sora.isEnabled = false
            self?.viewModel.focusedField = .two
            self?.viewModel.inputedSecondAmount = Self.amount(in: self?.assetsView.secondAsset.textField)
            self?.viewModel.recalculate(field: .two)
        }
        return view
    }()
    
    private lazy var optionsView: OptionsView = {
        let view = OptionsView()
        view.showsMarket = viewModel.isSwap
        view.slipageButton.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.viewModel.changeSlippageTolerance()
        }
        view.marketButton.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.viewModel.changeMarket()
        }
        return view
    }()
    
    private lazy var warningView: WarningView = {
        let view = WarningView()
        view.sora.isHidden = true
        return view
    }()
    
    private lazy var reviewLiquidity: SoramitsuButton = {
        let button = SoramitsuButton()
        button.sora.horizontalOffset = LayoutCanvas.pageMargin
        button.sora.title = R.string.localizable.review(preferredLanguages: .currentLocale)
        button.sora.cornerRadius = .large
        button.sora.backgroundColor = .additionalPolkaswap
        button.sora.material = .glass
        button.sora.isEnabled = false
        button.accessibilityIdentifier = "swap.review"
        button.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.viewModel.reviewButtonTapped()
        }
        return button
    }()

    /// Above the pinned action so a changing hint cannot shift its tap target.
    private lazy var reviewHintLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.textS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .center
        label.sora.numberOfLines = 0
        label.sora.dynamicTextStyle = .footnote
        label.sora.dynamicTextMaximumPointSize = 24
        label.accessibilityIdentifier = "swap.review.hint"
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    /// Review and its hint, kept at the bottom of the screen and above the keyboard: the cards and the
    /// swap's details scroll in the room above it.
    private lazy var actionBar: UIStackView = {
        reviewHintLabel.isHidden = true
        let bar = UIStackView(arrangedSubviews: [reviewHintLabel, reviewLiquidity])
        bar.axis = .vertical
        bar.alignment = .fill
        bar.spacing = 6
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.accessibilityIdentifier = "swap.action-bar"
        return bar
    }()

    private let quoteDetails = SwapQuoteDetailsView()
    private let summaryLayout = ReviewSummaryLayout()
    private let quoteSummary: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 8
        stack.accessibilityIdentifier = "swap.quote-summary"
        return stack
    }()

    private var actionBarBottom: NSLayoutConstraint?
    private var reviewHint: String?
    /// "Getting a quote…" for a renewal, waiting out its grace: a quote renewed on a new block is in within a
    /// moment, and the line above Review stays as it was meanwhile.
    private var pendingReviewHint: DispatchWorkItem?
    static let waitingHintGrace: TimeInterval = 1.0
    
    private lazy var firstLiquidityWarningView: WarningView = {
        let view = WarningView()
        view.sora.isHidden = true
        return view
    }()

    var viewModel: LiquidityViewModelProtocol

    init(viewModel: LiquidityViewModelProtocol) {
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
        addObservers()
        
        updateNavigationLogo()
        SoramitsuUI.updates.addObserver(self)
        
        if let title = viewModel.title {
            navigationItem.title = title
        }

        navigationItem.backButtonDisplayMode = .minimal
        addCloseButton()
        
        if !viewModel.isSwap {
            navigationItem.leftBarButtonItem = UIBarButtonItem(image: R.image.wallet.info24(),
                                                               style: .plain,
                                                               target: self,
                                                               action: #selector(infoTapped))
            navigationItem.leftBarButtonItem?.tintColor = SoramitsuUI.shared.theme.palette.color(.fgSecondary)
        }

        viewModel.viewDidLoad()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        prepareQuoteRows()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        summaryLayout.update(quoteSummary, after: warningView, in: containerView.stackView,
                             scroll: containerView.scrollView, bar: actionBar) { [weak self] in
            self?.showFocusedField()
        }
    }

    // The scroll view sizes its content before individual rows receive layoutSubviews.
    private func prepareQuoteRows() {
        let width = LayoutCanvas.columnWidth(forWidth: view.bounds.width)
        optionsView.prepare(forWidth: width)
        for case let row as DetailView in containerView.stackView.arrangedSubviews + quoteSummary.arrangedSubviews {
            row.prepareTransactionRow(forWidth: width)
        }
        quoteDetails.prepareRows(forWidth: width)
    }

    private func updateNavigationLogo() {
        guard let imageName = viewModel.imageName else { return }
        if imageName.lowercased().contains("polkaswap") {
            // The flower in SORA red and the name in ink: the brand asset's pink flower is not the app's colour.
            if !(navigationItem.titleView is PolkaswapTitleView) { navigationItem.titleView = PolkaswapTitleView() }
            return
        }
        // The app appearance can differ from the system's trait collection.
        // Resolve the brand asset against the chosen app theme explicitly.
        let traits = UITraitCollection(userInterfaceStyle: SoramitsuUI.shared.theme == .dark ? .dark : .light)
        let logo = UIImage(named: imageName, in: nil, compatibleWith: traits)
        if let imageView = navigationItem.titleView as? UIImageView {
            imageView.image = logo
        } else {
            navigationItem.titleView = UIImageView(image: logo)
        }
    }
    
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        viewModel.viewWillAppear()
    }
    
    @objc
    func infoTapped() {
        viewModel.infoButtonTapped()
    }

    @objc
    private func middleButtonTapped() {
        viewModel.middleButtonActionHandler?()

        if viewModel.isSwap {
            rotateAnimation()
        }
    }

    private func setupView() {
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        view.addSubview(containerView)
        view.addSubview(actionBar)

        // The cards, the swap's settings and the warnings fill the column and scroll; the swap's details
        // follow them once there is a quote. Review stands under all of it, at the bottom of the screen.
        containerView.addArrangedSubview(assetsView)
        containerView.addArrangedSubview(optionsView)
        containerView.addArrangedSubview(firstLiquidityWarningView)
        containerView.addArrangedSubview(warningView)
    }

    private func setupConstraints() {
        // At the bottom of the screen, less its safe area; a keyboard lifts it by what it covers.
        let aboveKeyboard = view.bottomAnchor.constraint(equalTo: actionBar.bottomAnchor, constant: Layout.barBottom)
        aboveKeyboard.priority = UILayoutPriority(999)
        actionBarBottom = aboveKeyboard
        let hintLine = reviewHintLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 16)
        // Below required: the line is hidden, and made zero high by its stack, on the pool screens.
        hintLine.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            containerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            containerView.topAnchor.constraint(equalTo: view.topAnchor),
            containerView.bottomAnchor.constraint(equalTo: actionBar.topAnchor, constant: -Layout.barTop),

            actionBar.leadingAnchor.constraint(equalTo: view.litColumnGuide.leadingAnchor),
            actionBar.trailingAnchor.constraint(equalTo: view.litColumnGuide.trailingAnchor),
            actionBar.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor,
                                              constant: -Layout.barBottom),
            aboveKeyboard,
            hintLine
        ])
    }

    private func rotateAnimation() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        // Keep both amounts legible while the direction changes.
        assetsView.middleButton.turnGlyph()
    }

    private func addObservers() {
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(keyboardWillShow),
                                               name: UIResponder.keyboardWillShowNotification,
                                               object: nil)

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(keyboardWillHide),
                                               name: UIResponder.keyboardWillHideNotification,
                                               object: nil)
        // A keyboard that is moved, docked or undocked changes what it covers without showing or hiding.
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(keyboardWillShow),
                                               name: UIResponder.keyboardWillChangeFrameNotification,
                                               object: nil)
    }
    
    /// How much of this screen's bottom the keyboard covers; Review stands that far up.
    private(set) var keyboardCover: CGFloat = 0 {
        didSet {
            guard keyboardCover != oldValue else { return }
            actionBarBottom?.constant = Layout.barBottom + keyboardCover
        }
    }

    @objc
    private func keyboardWillShow(_ notification:Notification) {
        guard let frame = (notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
        // Only what the keyboard covers of this screen: a floating or split keyboard on an iPad covers
        // less than its own height, or nothing. The frame is in the screen's coordinates, which are not the
        // window's when the window does not start at the screen's corner.
        let screen: UICoordinateSpace = view.window?.screen.coordinateSpace ?? UIScreen.main.coordinateSpace
        let covered = view.convert(frame, from: screen).intersection(view.bounds)
        // Only a keyboard standing on the bottom edge lifts Review; one floating above it covers no bottom.
        let isDocked = !covered.isNull && covered.maxY >= view.bounds.maxY - 1
        keyboardCover = isDocked ? view.bounds.maxY - covered.minY : 0
        layoutWithKeyboard(notification)
        showFocusedField()
    }

    @objc
    private func keyboardWillHide(_ notification:Notification) {
        guard notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] is NSValue else { return }
        keyboardCover = 0
        layoutWithKeyboard(notification)
    }

    /// Review moves with the keyboard, in the keyboard's own time.
    private func layoutWithKeyboard(_ notification: Notification) {
        guard isViewLoaded, view.window != nil else { return }
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0
        guard duration > 0, UIView.areAnimationsEnabled else {
            view.layoutIfNeeded()
            return
        }
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.view.layoutIfNeeded()
        }
    }

    /// Keep the token and fiat estimate with the active amount whenever the whole card fits.
    private func showFocusedField() {
        let card: InputAssetField
        if assetsView.firstAsset.textField.isFirstResponder {
            card = assetsView.firstAsset
        } else if assetsView.secondAsset.textField.isFirstResponder {
            card = assetsView.secondAsset
        } else {
            return
        }
        DispatchQueue.main.async { [weak self, weak card] in
            guard let self, let card, card.window != nil, card.textField.isFirstResponder else { return }
            let scrollView = self.containerView.scrollView
            scrollView.layoutIfNeeded()
            let room = scrollView.bounds.inset(by: scrollView.adjustedContentInset).height
            let frame = card.bounds.height <= room
                ? card.convert(card.bounds, to: scrollView)
                : card.textField.convert(card.textField.bounds, to: scrollView).insetBy(dx: 0, dy: -8)
            scrollView.scrollRectToVisible(frame, animated: UIView.areAnimationsEnabled)
        }
    }
}

extension PolkaswapViewController: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        updateNavigationLogo()
    }
}

extension PolkaswapViewController: LiquidityViewProtocol {
    func update(details: [DetailViewModel]) {
        containerView.stackView.arrangedSubviews.compactMap { $0 as? DetailView }.forEach { $0.removeFromSuperview() }
        quoteSummary.arrangedSubviews.forEach { $0.removeFromSuperview() }
        quoteDetails.removeFromSuperview()
        let hasQuote = viewModel.isSwap && details.contains { $0.swapRole == .limit }
        if hasQuote {
            if quoteSummary.superview == nil { containerView.addArrangedSubview(quoteSummary) }
        } else {
            quoteSummary.removeFromSuperview()
        }
        for model in details where !model.isSecondaryQuoteDetail {
            let row = DetailView(transaction: model)
            // The limit and the fee stay above the keyboard. A third row there would cover the amount received.
            if hasQuote, model.swapRole != .impact {
                quoteSummary.addArrangedSubview(row)
            } else {
                containerView.addArrangedSubview(row)
            }
        }
        let secondary = details.filter(\.isSecondaryQuoteDetail)
        quoteDetails.set(secondary)
        if !secondary.isEmpty { containerView.addArrangedSubview(quoteDetails) }
        prepareQuoteRows()
        viewIfLoaded?.setNeedsLayout()
    }

    func updateFirstAsset(balance: String) {
        DispatchQueue.main.async {
            self.showBalance(balance, in: self.assetsView.firstAsset, field: .one)
        }
    }
    
    func updateSecondAsset(balance: String) {
        DispatchQueue.main.async {
            self.showBalance(balance, in: self.assetsView.secondAsset, field: .two)
        }
    }

    private func showBalance(_ text: String, in card: InputAssetField, field: FocusedField) {
        let unavailable = text == WalletUX.balanceUnavailableText
        card.sora.balanceTitle = unavailable ? nil : R.string.localizable.commonBalance(preferredLanguages: .currentLocale)
        card.sora.fullFiatText = text
        if unavailable || text == "…" || text.isEmpty || (field == .two && viewModel.isSwap) {
            card.sora.balanceTapHandler = nil
        } else if card.sora.balanceTapHandler == nil {
            card.sora.balanceTapHandler = { [weak self] in self?.useWholeBalance(of: field) }
        }
    }

    /// "Max" beside a balance: all of it, less the fee when the token pays fees.
    private func useWholeBalance(of field: FocusedField) {
        // Beside a balance of nothing, Max does nothing at all: not even make that field the fixed one.
        guard viewModel.canUseWholeBalance(of: field) else { return }
        viewModel.focusedField = field
        viewModel.didSelect(variant: 1)
        // A swap quotes the amount Max entered by itself; after a balance of nothing (Max enters nothing) a
        // keystroke's recalculation would make the empty field the fixed one and clear the other amount.
        if !viewModel.isSwap { viewModel.recalculate(field: field) }
    }

    /// A lone zero as the screen writes it, in the digits of any language ("0", "٠"): shown as an empty field.
    static func isZeroText(_ text: String) -> Bool {
        text.count == 1 && text.unicodeScalars.allSatisfy { CharacterSet.decimalDigits.contains($0) }
            && text.first?.wholeNumberValue == 0
    }

    /// The amount a field shows, as typed or as the screen wrote it.
    static func amount(in field: UITextField?) -> Decimal {
        amount(from: field?.text ?? "", locale: Locale.current, pasted: (field as? SoramitsuTextField)?.isPasting ?? false)
    }

    /// An amount as typed, or as the screen writes one: with the language's thousands separators ("1,234.5",
    /// "1.234,5"). Separators are read past only where they stand between thousands, so a pasted "0.25" in German
    /// (where "." groups thousands) is not read as 25; anything else that does not read exactly is no amount.
    ///
    /// `pasted`: the text came from a paste. A pasted "1.234" where "." groups thousands (or "1,234" where ","
    /// does) may have been written where the same mark is the decimal point, a thousand times less: with no
    /// decimal separator beside it to settle which, it is no amount (as before thousands separators were read).
    static func amount(from text: String, locale: Locale) -> Decimal { amount(from: text, locale: locale, pasted: false) }

    static func amount(from text: String, locale: Locale, pasted: Bool) -> Decimal {
        if let exact = Decimal.parseLocalizedAmount(text, locale: locale) { return exact }
        guard let grouping = locale.groupingSeparator, !grouping.isEmpty, text.contains(grouping) else { return 0 }
        let parts = text.components(separatedBy: locale.decimalSeparator ?? ".")
        guard parts.count <= 2 else { return 0 }
        if pasted, parts.count == 1, grouping == "." || grouping == "," { return 0 }
        let groups = parts[0].components(separatedBy: grouping)
        guard groups.count > 1, let head = groups.first, (1...3).contains(head.count), !head.hasPrefix("0"),
              groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return 0 }
        return Decimal.parseLocalizedAmount(text.replacingOccurrences(of: grouping, with: ""), locale: locale) ?? 0
    }
    
    func updateFirstAsset(symbol: String, image: UIImage?) {
        DispatchQueue.main.async {
            self.assetsView.firstAsset.sora.assetSymbol = symbol
            self.assetsView.firstAsset.sora.assetImage = image
        }
    }
    
    func updateSecondAsset(symbol: String, image: UIImage?) {
        DispatchQueue.main.async {
            self.assetsView.secondAsset.sora.assetSymbol = symbol
            self.assetsView.secondAsset.sora.assetImage = image
        }
    }
    
    func updateFirstAsset(fiatText: String) {
        DispatchQueue.main.async {
            self.assetsView.firstAsset.sora.inputedFiatAmountText = fiatText
        }
    }
    
    func updateSecondAsset(fiatText: String) {
        DispatchQueue.main.async {
            self.assetsView.secondAsset.sora.inputedFiatAmountText = fiatText
        }
    }
    
    func update(slippageTolerance: String) {
        DispatchQueue.main.async {
            self.optionsView.slipageButton.sora.title = slippageTolerance
            self.viewIfLoaded?.setNeedsLayout()
        }
    }
    
    func update(selectedMarket: String) {
        DispatchQueue.main.async {
            self.optionsView.marketButton.sora.title = selectedMarket
            self.viewIfLoaded?.setNeedsLayout()
        }
    }
    
    func set(firstAmountText: String) {
        DispatchQueue.main.async {
            self.assetsView.firstAsset.textField.sora.text = Self.isZeroText(firstAmountText) ? "" : firstAmountText
        }
    }
    
    func set(secondAmountText: String) {
        DispatchQueue.main.async {
            self.assetsView.secondAsset.textField.sora.text = Self.isZeroText(secondAmountText) ? "" : secondAmountText
        }
    }
    
    func setupButton(isEnabled: Bool) {
        DispatchQueue.main.async {
            self.reviewLiquidity.sora.isEnabled = isEnabled
            if isEnabled {
                self.reviewLiquidity.sora.backgroundColor = .additionalPolkaswap
            }
        }
    }
    
    func updateReviewHint(_ text: String?, isWaiting: Bool, isProblem: Bool, isRenewal: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingReviewHint?.cancel()
            self.pendingReviewHint = nil
            // Waiting for a quote the owner asked for is said at once. Waiting for the same swap quoted again on
            // a new block is said only if it lasts: the line keeps what it said until then.
            if isWaiting, isRenewal {
                let work = DispatchWorkItem { [weak self] in
                    self?.pendingReviewHint = nil
                    self?.showReviewHint(text, isWaiting: true, isProblem: false)
                }
                self.pendingReviewHint = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.waitingHintGrace, execute: work)
                return
            }
            self.showReviewHint(text, isWaiting: isWaiting, isProblem: isProblem)
        }
    }

    private func showReviewHint(_ text: String?, isWaiting: Bool, isProblem: Bool) {
        let changed = text != reviewHint
        reviewHint = text
        reviewHintLabel.sora.textColor = isProblem ? .statusError : .fgSecondary
        reviewHintLabel.sora.text = text ?? ""
        reviewHintLabel.isHidden = text?.isEmpty ?? true
        reviewHintLabel.isAccessibilityElement = text != nil
        // The dimmed button says why when VoiceOver lands on it, and a reason that is not just
        // "waiting" is spoken when it appears.
        reviewLiquidity.accessibilityHint = text
        if changed, let text, !isWaiting, view.window != nil, UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: text)
        }
    }

    func focus(field: FocusedField) {
        DispatchQueue.main.async {
            if field == .one {
                self.assetsView.firstAsset.textField.becomeFirstResponder()
            } else {
                self.assetsView.secondAsset.textField.becomeFirstResponder()
            }
        }
        
    }
    
    func updateFirstAsset(state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor) {
        DispatchQueue.main.async {
            self.assetsView.firstAsset.sora.state = state
            self.assetsView.firstAsset.textField.sora.textColor = amountColor
            self.assetsView.firstAsset.inputedFiatAmountLabel.sora.textColor = fiatColor
        }
    }
    
    func updateSecondAsset(state: InputFieldState, amountColor: SoramitsuColor, fiatColor: SoramitsuColor) {
        DispatchQueue.main.async {
            self.assetsView.secondAsset.sora.state = state
            self.assetsView.secondAsset.textField.sora.textColor = amountColor
            self.assetsView.secondAsset.inputedFiatAmountLabel.sora.textColor = fiatColor
        }
    }
    
    func update(isNeedLoadingState: Bool) {
        DispatchQueue.main.async {
            self.reviewLiquidity.sora.loadingPlaceholder.type = isNeedLoadingState ? .shimmer : .none
        }
    }
    
    func updateMiddleButton(isEnabled: Bool) {
        DispatchQueue.main.async {
            self.assetsView.middleButton.isEnabled = isEnabled
        }
    }
    
    func setupMarketButton(isLoadingState: Bool) {
        DispatchQueue.main.async {
            self.optionsView.marketButton.sora.loadingPlaceholder.type = isLoadingState ? .shimmer : .none
        }
        
    }
    
    func setAccessoryView(isHidden: Bool) {
        DispatchQueue.main.async {
            self.accessoryView.isHidden = isHidden
        }
    }

    func updateReviewButton(title: String) {
        DispatchQueue.main.async {
            self.reviewLiquidity.sora.title = title
        }
    }
    
    func updateWarinignView(model: WarningViewModel) {
        DispatchQueue.main.async {
            self.warningView.setupView(with: model)
        }
    }
    
    func updateFirstLiquidityWarinignView(model: WarningViewModel) {
        DispatchQueue.main.async {
            self.firstLiquidityWarningView.setupView(with: model)
        }
    }
}

/// The Polkaswap flower in SORA red beside the name, for the navigation bar of the Polkaswap screens.
final class PolkaswapTitleView: UIStackView {
    init() {
        super.init(frame: .zero)
        axis = .horizontal
        alignment = .center
        spacing = 6
        let flower = UIImageView(image: PortfolioGlyphs.flowerImage(size: 20))
        flower.widthAnchor.constraint(equalToConstant: 20).isActive = true
        flower.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let name = UILabel()
        name.text = "Polkaswap"
        name.font = .systemFont(ofSize: 17, weight: .semibold)
        name.textColor = SoramitsuUI.shared.theme.palette.color(.fgPrimary)
        addArrangedSubview(flower)
        addArrangedSubview(name)
        isAccessibilityElement = true
        accessibilityLabel = "Polkaswap"
        accessibilityTraits = .header
        // A slow turn of the flower when the screen opens.
        if !UIAccessibility.isReduceMotionEnabled {
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = -CGFloat.pi / 3
            turn.toValue = 0
            turn.duration = 0.9
            turn.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            flower.layer.add(turn, forKey: "turn")
        }
    }

    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
