// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import SoraUIKit
import UIKit

/// The HASHI bridge: SORA ⇄ Ethereum for the wallet's SORA account and its
/// own Ethereum account (m/44'/60'/0'/0/0 of the same phrase).
final class HashiBridgeViewController: UIViewController {
    private let service: HashiBridgeServicing
    private var initialAssetId: String?
    /// From the More menu the screen opens with the token picker.
    private var opensWithPicker: Bool
    private let authenticator = HashiBridgeAuthenticator()

    private let content = HashiBridgeUI.stack([], spacing: 12)
    private let bannerLabel = HashiBridgeUI.label("", FontType.textBoldS, .subheadline, color: Lit.lacquerText)
    private let bannerReason = HashiBridgeUI.label("", FontType.textS, .footnote)
    private let bannerDetail = HashiBridgeUI.label("", FontType.textS, .footnote, color: PortfolioTheme.textSecondary)
    private lazy var bannerCard = HashiBridgeUI.card(HashiBridgeUI.stack([bannerLabel, bannerReason, bannerDetail], spacing: 4), inset: 16)
    private let fromTitle = HashiBridgeUI.label("", FontType.textBoldS, .subheadline, color: PortfolioTheme.textSecondary)
    private let toTitle = HashiBridgeUI.label("", FontType.textBoldS, .subheadline, color: PortfolioTheme.textSecondary)
    private let receiveLabel = HashiBridgeUI.label("—", FontType.displayS, .title2)
    /// Between the two cards, as on Polkaswap's bridge page: swaps where the tokens leave and where they arrive.
    private let directionButton = UIButton(type: .system)
    private let tokenButton = UIButton(type: .system)
    private let amountField = UITextField()
    private let maxButton = UIButton(type: .system)
    private let balanceLabel = HashiBridgeUI.label("", FontType.textS, .footnote, color: PortfolioTheme.textSecondary)
    private let recipientTitle = HashiBridgeUI.label(HashiBridgeL10n.recipient, FontType.textS, .subheadline, color: PortfolioTheme.textSecondary)
    private let recipientField = HashiBridgeAddressField()
    private let recipientNote = HashiBridgeUI.label("", FontType.textS, .footnote, color: PortfolioTheme.textSecondary)
    private let feesStack = HashiBridgeUI.stack([], spacing: 8)
    private let accountAddress = HashiBridgeUI.label("", FontType.textBoldS, .subheadline)
    private let accountBalance = HashiBridgeUI.label("", FontType.textS, .footnote, color: PortfolioTheme.textSecondary)
    private let accountBackupNote = HashiBridgeUI.label("", FontType.textS, .footnote, color: PortfolioTheme.textSecondary)
    private let copyButton = UIButton(type: .system)
    private let errorLabel = HashiBridgeUI.label("", FontType.textS, .footnote, color: HashiBridgeUI.reasonText)
    private lazy var continueButton: UIButton = WalletUX.button(HashiBridgeL10n.continueTitle, primary: true) { [weak self] in
        self?.continueTapped()
    }
    private let historyStack = HashiBridgeUI.stack([], spacing: 8)
    /// The rows the history shows now: it is built again only when one of them changes.
    private var historyShown: [HashiBridgeHistoryRow] = []
    private let historyTitle = HashiBridgeUI.label(HashiBridgeL10n.history, FontType.headline2, .headline)

    private var overview: HashiBridgeOverview?
    private weak var tokenPicker: HashiBridgeTokenPickerViewController?
    private var tokenList: HashiBridgeTokenList = .loading {
        didSet {
            tokenPicker?.list = tokenList
            if selected == nil { balanceLabel.text = tokenList.message }
        }
    }
    private var selected: HashiBridgeTokenOption?
    private var token: HashiBridgeToken?
    private var sourceBalance: BigUInt?
    private var isOutgoing = true
    private var loadTask: Task<Void, Never>?
    private var tokenTask: Task<Void, Never>?
    private var quoteTask: Task<Void, Never>?
    private(set) var maxTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var outgoingQuote: HashiBridgeOutgoingQuote?
    private var incomingQuote: HashiBridgeIncomingQuote?
    private var starting = false
    /// What the message line says now.
    private var shownError: Error?

    init(service: HashiBridgeServicing, initialAssetId: String? = nil, opensWithPicker: Bool = false) {
        self.service = service
        self.initialAssetId = initialAssetId
        self.opensWithPicker = opensWithPicker && initialAssetId == nil
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit {
        loadTask?.cancel()
        tokenTask?.cancel()
        maxTask?.cancel()
        quoteTask?.cancel()
        watchTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = HashiBridgeL10n.title
        view.backgroundColor = WalletUX.page
        navigationItem.largeTitleDisplayMode = .never
        if navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
                self?.dismiss(animated: true)
            })
        }
        _ = HashiBridgeUI.page(in: self, content: content)
        buildForm()
        EventCenter.shared.add(observer: self, dispatchIn: .main)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Re-read on every open: the bridge's state and the contracts.
        reload()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if opensWithPicker { chooseToken() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        maxTask?.cancel()
        watchTask?.cancel()
    }

    // MARK: Layout

    private func buildForm() {
        bannerCard.isHidden = true
        bannerCard.accessibilityIdentifier = "hashi.banner"
        bannerLabel.accessibilityIdentifier = "hashi.banner.title"
        bannerReason.accessibilityIdentifier = "hashi.banner.reason"
        content.addArrangedSubview(bannerCard)

        tokenButton.contentHorizontalAlignment = .leading
        tokenButton.titleLabel?.font = PortfolioTheme.font(FontType.headline2, .headline)
        tokenButton.titleLabel?.adjustsFontForContentSizeCategory = true
        tokenButton.titleLabel?.numberOfLines = 0
        tokenButton.setTitleColor(PortfolioTheme.textPrimary, for: .normal)
        tokenButton.tintColor = Lit.lacquerText
        tokenButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        tokenButton.semanticContentAttribute = .forceRightToLeft
        tokenButton.setTitle(HashiBridgeL10n.chooseToken, for: .normal)
        tokenButton.accessibilityIdentifier = "hashi.token"
        tokenButton.addAction(UIAction { [weak self] _ in self?.chooseToken() }, for: .touchUpInside)

        amountField.placeholder = "0"
        amountField.keyboardType = .decimalPad
        amountField.font = PortfolioTheme.font(FontType.displayS, .title2)
        amountField.textColor = PortfolioTheme.textPrimary
        amountField.adjustsFontForContentSizeCategory = true
        amountField.accessibilityLabel = HashiBridgeL10n.amount
        amountField.accessibilityIdentifier = "hashi.amount"
        amountField.addAction(UIAction { [weak self] _ in self?.inputChanged() }, for: .editingChanged)
        maxButton.setTitle(HashiBridgeL10n.max, for: .normal)
        maxButton.tintColor = Lit.lacquerText
        maxButton.titleLabel?.font = PortfolioTheme.font(FontType.textBoldS, .subheadline)
        maxButton.titleLabel?.adjustsFontForContentSizeCategory = true
        maxButton.accessibilityIdentifier = "hashi.max"
        maxButton.addAction(UIAction { [weak self] _ in self?.fillMax() }, for: .touchUpInside)
        maxButton.setContentHuggingPriority(.required, for: .horizontal)
        maxButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let amountLine = HashiBridgeUI.stack([amountField, maxButton], axis: .horizontal, spacing: 8, alignment: .center)
        content.addArrangedSubview(HashiBridgeUI.card(HashiBridgeUI.stack([fromTitle, tokenButton, amountLine, balanceLabel], spacing: 8)))
        content.addArrangedSubview(makeDirectionRow())

        recipientField.placeholder = "0x…"
        recipientField.accessibilityLabel = HashiBridgeL10n.recipient
        recipientField.accessibilityIdentifier = "hashi.recipient"
        recipientField.onChange = { [weak self] in self?.inputChanged() }
        content.addArrangedSubview(HashiBridgeUI.card(HashiBridgeUI.stack([toTitle, receiveLabel, recipientTitle, recipientField,
                                                                                recipientNote], spacing: 6)))

        content.addArrangedSubview(HashiBridgeUI.card(feesStack))

        copyButton.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        copyButton.tintColor = Lit.lacquerText
        copyButton.accessibilityLabel = HashiBridgeL10n.copied
        copyButton.accessibilityIdentifier = "hashi.account.copy"
        accountAddress.accessibilityIdentifier = "hashi.account.address"
        accountBalance.accessibilityIdentifier = "hashi.account.balance"
        copyButton.addAction(UIAction { [weak self] _ in self?.copyAccount() }, for: .touchUpInside)
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let accountTitle = HashiBridgeUI.label(HashiBridgeL10n.ethereumAccount, FontType.textS, .subheadline, color: PortfolioTheme.textSecondary)
        let addressLine = HashiBridgeUI.stack([accountAddress, copyButton], axis: .horizontal, spacing: 8, alignment: .center)
        accountBackupNote.accessibilityIdentifier = "hashi.account.backup"
        accountBackupNote.isHidden = true
        content.addArrangedSubview(HashiBridgeUI.card(HashiBridgeUI.stack([accountTitle, addressLine, accountBalance, accountBackupNote],
                                                                         spacing: 4)))

        errorLabel.accessibilityIdentifier = "hashi.error"
        errorLabel.isHidden = true
        content.addArrangedSubview(errorLabel)
        continueButton.accessibilityIdentifier = "hashi.continue"
        content.addArrangedSubview(continueButton)
        content.setCustomSpacing(28, after: continueButton)
        historyTitle.accessibilityTraits = .header
        historyTitle.accessibilityIdentifier = "hashi.history"
        content.addArrangedSubview(historyTitle)
        content.addArrangedSubview(historyStack)
        setDirection(outgoing: true)
    }

    private func makeDirectionRow() -> UIView {
        let disc = GlassView()
        disc.shape = .rounded(24)
        disc.isUserInteractionEnabled = false
        let arrows = UIImageView(image: UIImage(systemName: "arrow.up.arrow.down",
                                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)))
        arrows.tintColor = Lit.lacquerText
        arrows.contentMode = .center
        let row = UIView()
        for (view, parent) in [(directionButton, row), (disc, directionButton), (arrows, directionButton)] as [(UIView, UIView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
        }
        NSLayoutConstraint.activate([
            directionButton.widthAnchor.constraint(equalToConstant: 48),
            directionButton.heightAnchor.constraint(equalToConstant: 48),
            directionButton.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            directionButton.topAnchor.constraint(equalTo: row.topAnchor),
            directionButton.bottomAnchor.constraint(equalTo: row.bottomAnchor)
        ] + [disc, arrows].flatMap { view in [
            view.leadingAnchor.constraint(equalTo: directionButton.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: directionButton.trailingAnchor),
            view.topAnchor.constraint(equalTo: directionButton.topAnchor),
            view.bottomAnchor.constraint(equalTo: directionButton.bottomAnchor)
        ] })
        directionButton.accessibilityIdentifier = "hashi.direction"
        directionButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.setDirection(outgoing: !self.isOutgoing)
            UIAccessibility.post(notification: .announcement, argument: self.directionButton.accessibilityLabel)
        }, for: .touchUpInside)
        return row
    }

    // MARK: Loading

    private func reload() {
        loadTask?.cancel()
        loadTokensIfNeeded()
        renderHistory()
        // Until the wallet has been looked at again, no address is shown or offered (nor a transfer started),
        // and no balance of the one shown before.
        overview = nil
        showAccount(.of(nil))
        if !isOutgoing, selected != nil {
            sourceBalance = nil
            balanceLabel.text = nil
            balanceLabel.accessibilityLabel = nil
        }
        updateContinue()
        loadTask = Task { [weak self, service] in
            let overview = await service.overview()
            guard let self, !Task.isCancelled else { return }
            self.overview = overview
            self.applyOverview()
            self.renderHistory()
            self.watchUnfinished()
            if !self.isOutgoing { await self.loadBalance() }
        }
    }

    /// The registry can answer while the bridge status and Ethereum account are still being checked.
    /// An early tap and the automatic picker from More both follow this same request.
    private func loadTokensIfNeeded() {
        guard tokenList.options.isEmpty, tokenTask == nil else { return }
        tokenList = .loading
        tokenTask = Task { [weak self, service] in
            do {
                let options = try await service.tokenOptions().sorted { $0.symbol < $1.symbol }
                guard let self, !Task.isCancelled else { return }
                self.tokenTask = nil
                self.tokenList = .loaded(options)
                if let wanted = self.initialAssetId, let option = options.first(where: { $0.assetId == wanted }) {
                    self.initialAssetId = nil
                    await self.select(option)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.tokenTask = nil
                self.tokenList = .failed
            }
        }
    }

    /// Follows unfinished transfers while the screen is open; never signs.
    private func watchUnfinished() {
        watchTask?.cancel()
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let unfinished = self.service.transfers().filter { !$0.state.isTerminal }
                guard !unfinished.isEmpty else { return }
                for transfer in unfinished {
                    _ = try? await self.service.refresh(transfer.id)
                    if Task.isCancelled { return }
                }
                self.renderHistory()
                try? await Task.sleep(nanoseconds: HashiBridgeFactory.pollNanoseconds(12))
            }
        }
    }

    private func applyOverview() {
        guard let overview else { return }
        bannerCard.isHidden = false
        bannerReason.isHidden = true
        bannerDetail.isHidden = true
        switch (overview.status, overview.ethereum) {
        case (.unavailable, _):
            bannerLabel.text = HashiBridgeL10n.unreachable
        case let (.paused(reasons), _):
            bannerLabel.text = HashiBridgeL10n.paused
            if let first = reasons.first {
                bannerReason.text = HashiBridgeL10n.reason(first)
                bannerReason.isHidden = false
            }
            bannerDetail.text = HashiBridgeL10n.claimsStillOpen
            bannerDetail.isHidden = false
        case (.open, .wrongChain):
            bannerLabel.text = HashiBridgeL10n.wrongNetwork
        case (.open, .unreachable):
            bannerLabel.text = HashiBridgeL10n.ethereumUnreachable
        case (.open, .ready):
            bannerCard.isHidden = true
        }
        showAccount(.of(overview))
        if let address = overview.ethereumAccount, isOutgoing, recipientField.text?.isEmpty ?? true {
            recipientField.text = address.checksummed
        }
        updateContinue()
        // An amount whose cost could not be read while the account was not known yet (the screen reloads when
        // the PIN screen closes, so a start answered "the cost went up" meanwhile) is priced now. The message
        // on screen stays until the new cost is in.
        if outgoingQuote == nil, incomingQuote == nil, !starting, !(amountField.text ?? "").isEmpty { requote() }
    }

    private func showAccount(_ display: HashiBridgeAccountDisplay) {
        accountAddress.text = display.address
        // The whole address, wrapped at any character when it does not fit on one line: never cut short.
        accountAddress.numberOfLines = 0
        accountAddress.lineBreakMode = display.wraps ? .byWordWrapping : .byCharWrapping
        accountAddress.accessibilityValue = display.canCopy ? display.address : nil
        accountBalance.text = display.balance
        accountBalance.accessibilityLabel = display.balance.map(AmountThreshold.spoken)
        accountBackupNote.text = display.backupNote
        accountBackupNote.isHidden = display.backupNote == nil
        copyButton.isHidden = !display.canCopy
    }

    private func select(_ option: HashiBridgeTokenOption) async {
        maxTask?.cancel()
        selected = option
        token = nil
        sourceBalance = nil
        // The quote of the token before is gone at once: Continue never confirms it for this one.
        quoteTask?.cancel()
        outgoingQuote = nil
        incomingQuote = nil
        renderFees()
        tokenButton.setTitle(option.symbol, for: .normal)
        balanceLabel.text = nil
        updateContinue()
        do {
            let token = try await service.resolve(option)
            guard selected == option else { return }
            self.token = token
            await loadBalance()
            guard selected == option else { return }
        } catch {
            guard selected == option else { return }
            showError(error)
            return
        }
        inputChanged()
    }

    private func loadBalance() async {
        guard let option = selected, let token else { return }
        let outgoing = isOutgoing
        let balance: BigUInt?
        if outgoing {
            balance = try? await service.soraBalance(option)
        } else {
            guard overview?.ethereumAccount != nil else { return }
            balance = try? await service.ethereumBalance(token)
        }
        guard !Task.isCancelled, selected == option, isOutgoing == outgoing else { return }
        sourceBalance = balance
        balanceLabel.text = balance.map {
            HashiBridgeL10n.balance(HashiBridgeUI.amount($0, decimals: outgoing ? option.precision : token.ethDecimals, symbol: option.symbol))
        }
        balanceLabel.accessibilityLabel = balanceLabel.text.map(AmountThreshold.spoken)
    }

    // MARK: Input

    private func setDirection(outgoing: Bool) {
        maxTask?.cancel()
        isOutgoing = outgoing
        fromTitle.text = HashiBridgeL10n.from(outgoing ? "SORA" : "Ethereum")
        toTitle.text = HashiBridgeL10n.to(outgoing ? "Ethereum" : "SORA")
        directionButton.accessibilityLabel = outgoing ? HashiBridgeL10n.toEthereum : HashiBridgeL10n.toSora
        recipientField.isHidden = !outgoing
        recipientNote.text = outgoing ? nil : HashiBridgeL10n.toYourSoraAccount
        recipientNote.isHidden = outgoing
        if outgoing, let address = overview?.ethereumAccount, recipientField.text?.isEmpty ?? true {
            recipientField.text = address.checksummed
        }
        quoteTask?.cancel()
        outgoingQuote = nil
        incomingQuote = nil
        balanceLabel.text = tokenList.message
        balanceLabel.accessibilityLabel = nil
        sourceBalance = nil
        renderFees()
        updateContinue()
        Task { await loadBalance(); inputChanged() }
    }

    private var amountDecimals: Int? {
        guard let option = selected, let token else { return nil }
        return isOutgoing
            ? HashiBridgeAmountRule.outgoingDecimals(kind: token.kind, soraPrecision: option.precision, ethDecimals: token.ethDecimals)
            : token.ethDecimals
    }

    /// The most that can go: the balance less the fee the same asset pays.
    private func fillMax() {
        guard isOutgoing || overview?.ethereumAccount != nil else { return }
        guard let decimals = amountDecimals, let option = selected, let token else { return }
        let outgoing = isOutgoing
        maxTask?.cancel()
        quoteTask?.cancel()
        outgoingQuote = nil
        incomingQuote = nil
        renderFees()
        updateContinue()
        maxTask = Task { [weak self, service] in
            guard !Task.isCancelled else { return }
            do {
                let maximum = try await service.maximumAmount(option: option, outgoing: outgoing)
                guard !Task.isCancelled, let self, self.selected == option, self.isOutgoing == outgoing else { return }
                let precision = outgoing ? option.precision : token.ethDecimals
                // With this phone's decimal separator: what Max writes reads back as the same amount.
                self.maxTask = nil
                self.amountField.text = HashiBridgeAmountRule.fieldText(maximum, decimals: precision, maximumFractionDigits: decimals)
                self.inputChanged()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.maxTask = nil
                self.showError(error)
                self.requote()
            }
        }
    }

    private func copyAccount() {
        guard let address = overview?.ethereumAccount else { return }
        UIPasteboard.general.string = address.checksummed
        UIAccessibility.post(notification: .announcement, argument: HashiBridgeL10n.copied)
    }

    private func chooseToken() {
        guard presentedViewController == nil else { return }
        opensWithPicker = false
        let picker = HashiBridgeTokenPickerViewController(list: tokenList, onRetry: { [weak self] in
            self?.reload()
        }) { [weak self] option in
            Task { await self?.select(option) }
        }
        tokenPicker = picker
        NexusSora2Presentation.present(picker, from: self)
    }

    private func showError(_ error: Error?) {
        shownError = error
        errorLabel.text = error.map(HashiBridgeL10n.message(for:))
        errorLabel.isHidden = error == nil
        if let text = errorLabel.text, error != nil { UIAccessibility.post(notification: .announcement, argument: text) }
    }

    private func inputChanged() {
        maxTask?.cancel()
        showError(nil)
        requote()
    }

    /// Reads the cost of what is typed (never signs); the message on screen stays until the answer.
    private func requote() {
        outgoingQuote = nil
        incomingQuote = nil
        quoteTask?.cancel()
        renderFees()
        updateContinue()
        guard let option = selected, let decimals = amountDecimals, let text = amountField.text, !text.isEmpty else { return }
        guard let amount = HashiBridgeAmountRule.parse(text, decimals: decimals) else {
            // "1,234" could be 1.234 or 1234: it is not guessed (a paste from another language's notation).
            showError(HashiBridgeAmountRule.isAmbiguous(text) ? HashiBridgeError.ambiguousAmount : HashiBridgeError.amountHasExcessDigits)
            return
        }
        guard !amount.isZero, overview?.ethereumAccount != nil else { return }
        let outgoing = isOutgoing
        let recipientText = recipientField.text ?? ""
        quoteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let self, !Task.isCancelled else { return }
            do {
                if outgoing {
                    // Typed in SORA units: the field carries the SORA precision's digits.
                    let soraAmount = amount * HashiBridgeAmountRule.pow10(option.precision - decimals)
                    let recipient = try EthereumAddress(string: recipientText)
                    let quote = try await self.service.quoteOutgoing(option: option, amount: soraAmount, recipient: recipient)
                    // Kept only for what is still on screen: the same token, direction and recipient.
                    guard !Task.isCancelled, self.selected == option, self.isOutgoing,
                          self.recipientField.text == recipientText else { return }
                    self.outgoingQuote = quote
                } else {
                    let quote = try await self.service.quoteIncoming(option: option, ethAmount: amount)
                    guard !Task.isCancelled, self.selected == option, !self.isOutgoing else { return }
                    self.incomingQuote = quote
                }
                // A message about an earlier answer goes once the cost is in, except "the cost went up", which says
                // why a new cost is shown.
                if let shown = self.shownError, HashiBridgeError.from(shown) != .costChanged { self.showError(nil) }
            } catch {
                guard !Task.isCancelled else { return }
                self.showError(error)
            }
            self.renderFees()
            self.updateContinue()
        }
    }

    private func renderFees() {
        feesStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        renderReceived()
        if let quote = outgoingQuote {
            feesStack.addArrangedSubview(HashiBridgeUI.row(HashiBridgeL10n.soraFee, HashiBridgeUI.cost(quote.soraFee, symbol: "XOR")))
            if let cost = quote.claimCost {
                feesStack.addArrangedSubview(HashiBridgeUI.row(HashiBridgeL10n.ethereumGas, "≈ " + HashiBridgeUI.cost(cost)))
            }
            if quote.lowEthForClaim {
                feesStack.addArrangedSubview(HashiBridgeUI.label(HashiBridgeL10n.lowEth, FontType.textS, .footnote, color: PortfolioTheme.warning))
            }
        } else if let quote = incomingQuote {
            feesStack.addArrangedSubview(HashiBridgeUI.row(HashiBridgeL10n.ethereumGas, "≤ " + HashiBridgeUI.cost(quote.maximumGasCost)))
        } else {
            feesStack.addArrangedSubview(HashiBridgeUI.row(isOutgoing ? HashiBridgeL10n.soraFee : HashiBridgeL10n.ethereumGas, "—"))
        }
    }

    /// What arrives on the other side, in the To card; a dash until its cost has been read.
    private func renderReceived() {
        let received: String?
        if let quote = outgoingQuote {
            received = "≈ " + HashiBridgeUI.amount(quote.ethAmount, decimals: quote.token.ethDecimals, symbol: quote.option.symbol)
        } else if let quote = incomingQuote {
            received = "≈ " + HashiBridgeUI.amount(quote.soraAmount, decimals: quote.option.precision, symbol: quote.option.symbol)
        } else {
            received = nil
        }
        receiveLabel.text = received ?? "—"
        receiveLabel.accessibilityIdentifier = "hashi.receive"
        receiveLabel.accessibilityLabel = HashiBridgeL10n.youReceive
        receiveLabel.accessibilityValue = received.map(AmountThreshold.spoken)
    }

    private func updateContinue() {
        let open = overview?.allowsNewTransfers == true
        maxButton.isEnabled = isOutgoing || overview?.ethereumAccount != nil
        continueButton.isEnabled = open && !starting && (isOutgoing ? outgoingQuote != nil : incomingQuote != nil)
    }

    // MARK: Confirm and start

    private func continueTapped() {
        view.endEditing(true)
        guard overview?.allowsNewTransfers == true, !starting else { return }
        var rows: [(String, String)]
        // The quote shown is the quote signed: it is captured here, not read again after the PIN.
        let outgoing = isOutgoing ? outgoingQuote : nil
        let incoming = isOutgoing ? nil : incomingQuote
        if let quote = outgoing {
            rows = [
                (HashiBridgeL10n.amount, HashiBridgeUI.exactAmount(quote.amount, decimals: quote.option.precision, symbol: quote.option.symbol)),
                // In full before the PIN: a shortened address leaves room for a look-alike.
                (HashiBridgeL10n.recipient, quote.recipient.checksummed),
                (HashiBridgeL10n.soraFee, HashiBridgeUI.cost(quote.soraFee, symbol: "XOR"))
            ]
            if let cost = quote.claimCost {
                rows.append((HashiBridgeL10n.ethereumGas, "≈ " + HashiBridgeUI.cost(cost)))
            }
        } else if let quote = incoming {
            rows = [
                (HashiBridgeL10n.amount, HashiBridgeUI.exactAmount(quote.ethAmount, decimals: quote.token.ethDecimals, symbol: quote.option.symbol)),
                (HashiBridgeL10n.recipient, quote.soraRecipient)
            ]
            // Every token approval the PIN signs before the deposit, and the contract it is for.
            rows += HashiBridgeUI.approvalRows(quote.approvals, decimals: quote.token.ethDecimals, symbol: quote.option.symbol)
            rows += [
                (HashiBridgeL10n.ethereumGas, "≤ " + HashiBridgeUI.cost(quote.maximumGasCost)),
                (HashiBridgeL10n.ethBalance, HashiBridgeUI.amount(quote.ethBalance, decimals: 18, symbol: "ETH"))
            ]
        } else { return }
        let confirm = HashiBridgeConfirmViewController(
            heading: outgoing != nil ? HashiBridgeL10n.toEthereum : HashiBridgeL10n.toSora, rows: rows,
            warning: outgoing?.lowEthForClaim == true ? HashiBridgeL10n.lowEth : nil
        ) { [weak self] in
            self?.authorizeAndStart(outgoing: outgoing, incoming: incoming)
        }
        present(confirm, animated: true)
    }

    private func authorizeAndStart(outgoing: HashiBridgeOutgoingQuote?, incoming: HashiBridgeIncomingQuote?) {
        authenticator.authorize { [weak self] authorized in
            // One start per confirmation: a second tap while the first is being sent does nothing.
            guard authorized, let self, !self.starting else { return }
            self.starting = true
            self.updateContinue()
            Task { [weak self] in
                guard let self else { return }
                do {
                    let transfer: HashiBridgeTransfer
                    if let outgoing {
                        transfer = try await self.service.authorizedStartOutgoing(outgoing)
                    } else if let incoming {
                        // The approvals and the deposit run in this session; a restart waits for the owner.
                        transfer = try await self.service.authorizedStartIncoming(incoming)
                    } else {
                        self.starting = false
                        return
                    }
                    self.starting = false
                    self.amountField.text = nil
                    self.inputChanged()
                    self.renderHistory()
                    self.openProgress(transfer.id)
                } catch {
                    self.starting = false
                    self.showError(error)
                    if HashiBridgeError.from(error) == .costChanged {
                        // The cost rose after the sheet was shown and nothing was sent: the new cost is read and
                        // shown (now, or when the account is known again), and the owner confirms again.
                        self.requote()
                    }
                    self.renderHistory()
                    self.updateContinue()
                }
            }
        }
    }

    private func openProgress(_ id: UUID) {
        navigationController?.pushViewController(HashiBridgeProgressViewController(service: service, transferId: id), animated: true)
    }

    // MARK: History

    /// Shows the history. The rows are built again only when one of them changed (a status, an amount, a
    /// transfer added): rebuilding them on every look at the chain would move VoiceOver off the row it reads,
    /// and a tap could land on a row being replaced. Returns whether the rows were built again.
    @discardableResult
    func renderHistory() -> Bool {
        let transfers = service.transfers()
        let rows = HashiBridgeHistoryRow.rows(for: transfers) { [service] in service.isRunning($0) }
        historyTitle.isHidden = transfers.isEmpty
        guard rows != historyShown || historyStack.arrangedSubviews.count != rows.count else { return false }
        historyShown = rows
        historyStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for row in rows {
            let button = UIButton(type: .system)
            var configuration = UIButton.Configuration.plain()
            configuration.contentInsets = .zero
            button.configuration = configuration
            let route = row.route
            let amount = row.amount
            let status = row.status
            let transferId = row.id
            // The token amount is the big line; where it goes and how it stands sit under it.
            let amountLabel = HashiBridgeUI.label(amount, FontType.headline2, .headline)
            let routeLabel = HashiBridgeUI.label(route, FontType.textS, .footnote, color: PortfolioTheme.textSecondary)
            let statusLabel = HashiBridgeUI.label(status, FontType.textBoldS, .subheadline,
                                                  color: row.emphasized ? Lit.lacquerText : nil)
            let lines = HashiBridgeUI.stack([amountLabel, statusLabel, routeLabel], spacing: 2)
            lines.isUserInteractionEnabled = false
            let card = HashiBridgeUI.card(lines, inset: 16)
            card.isUserInteractionEnabled = false
            button.addSubview(card)
            card.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                card.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                card.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                card.topAnchor.constraint(equalTo: button.topAnchor),
                card.bottomAnchor.constraint(equalTo: button.bottomAnchor)
            ])
            button.accessibilityLabel = [AmountThreshold.spoken(amount), status, route].joined(separator: ", ")
            button.accessibilityIdentifier = "hashi.history." + transferId.uuidString
            button.addAction(UIAction { [weak self] _ in self?.openProgress(transferId) }, for: .touchUpInside)
            historyStack.addArrangedSubview(button)
        }
        return true
    }
}

extension HashiBridgeViewController: EventVisitorProtocol {
    nonisolated func processWalletAssetListArrived(event _: WalletAssetListArrived) {
        Task { @MainActor [weak self] in
            // The first catalog can arrive while tokenOptions is still filtering out unnamed assets.
            await self?.tokenTask?.value
            guard let self, case .loaded = self.tokenList else { return }
            self.loadTokensIfNeeded()
        }
    }
}

/// One row of the bridge's history as it is shown: two rows that compare equal look and read the same.
struct HashiBridgeHistoryRow: Equatable {
    let id: UUID
    let amount: String
    let status: String
    let route: String
    /// Shown in the red of an action or a failure (ready to claim, failed).
    let emphasized: Bool

    /// Every unfinished transfer (each may need its owner's step), then the latest 30 finished ones.
    static func rows(for transfers: [HashiBridgeTransfer], isRunning: (UUID) -> Bool) -> [HashiBridgeHistoryRow] {
        let finished = Set(transfers.filter(\.state.isTerminal).prefix(30).map(\.id))
        return transfers.filter { !$0.state.isTerminal || finished.contains($0.id) }.map { transfer in
            let kind = HashiBridgeStatusKind.kind(for: transfer, isRunning: isRunning(transfer.id))
            return HashiBridgeHistoryRow(
                id: transfer.id, amount: HashiBridgeUI.displayAmount(of: transfer), status: HashiBridgeL10n.status(kind),
                route: transfer.direction == .outgoing ? HashiBridgeL10n.toEthereum : HashiBridgeL10n.toSora,
                emphasized: kind == .failed || kind == .readyToClaim)
        }
    }
}
