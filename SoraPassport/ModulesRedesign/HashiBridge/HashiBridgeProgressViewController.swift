// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import SoraUIKit
import UIKit

struct HashiBridgeStep: Equatable {
    enum Status: Equatable {
        case done
        case current
        case pending
        case failed
    }

    let title: String
    let detail: String?
    let status: Status
}

/// The owner's step on one transfer as one screen holds it: the cost that screen read and
/// showed, and the confirmation of exactly that cost.
///
/// Every status screen has its own (the same transfer can be open from the bridge's history
/// and from another entry at once). The model only remembers what its screen showed; whether
/// that still stands is decided by the service at its signing gate, so two screens can never
/// together spend more than the screen that was confirmed showed.
final class HashiBridgeProgressModel: @unchecked Sendable {
    let service: HashiBridgeServicing
    let transferId: UUID
    private let lock = NSLock()
    /// The cost on this screen's sheet, until the confirmation it is for takes it.
    private var shown: HashiBridgeActionQuote?

    init(service: HashiBridgeServicing, transferId: UUID) {
        self.service = service
        self.transferId = transferId
    }

    /// Reads what the step costs now (never signs) and keeps it as what this screen shows.
    func preview(_ action: HashiBridgeProgressAction) async throws -> HashiBridgeActionPreview {
        lock.withLock { shown = nil }
        let preview = try await service.preview(action, of: transferId)
        if case let .quote(quote) = preview { lock.withLock { shown = quote } }
        return preview
    }

    /// Called right after the owner's PIN for the sheet this screen showed: signs that step at
    /// that cost, once. A second confirmation of the same sheet takes nothing and returns nil.
    func confirm() async throws -> HashiBridgeTransfer? {
        let quote: HashiBridgeActionQuote? = lock.withLock {
            defer { shown = nil }
            return shown
        }
        guard let quote else { return nil }
        return try await service.authorized(quote)
    }
}

/// The status of one transfer: its amount, where it stands in one line, its
/// steps, the reason if it failed, and the single step the owner can take.
/// Watching never signs; a step that spends ETH shows its gas cost first and
/// then asks for the PIN.
final class HashiBridgeProgressViewController: UIViewController {
    private let service: HashiBridgeServicing
    private let transferId: UUID
    private let model: HashiBridgeProgressModel
    private let authenticator = HashiBridgeAuthenticator()
    private let content = HashiBridgeUI.stack([], spacing: 14)
    private let amountLabel = HashiBridgeUI.label("", FontType.displayS, .title2)
    private let routeLabel = HashiBridgeUI.label("", FontType.textBoldS, .subheadline, color: Lit.lacquerText)
    private let statusLabel = HashiBridgeUI.label("", FontType.headline2, .headline)
    private let stepsStack = HashiBridgeUI.stack([], spacing: 16)
    private let guidance = HashiBridgeUI.label("", FontType.textM, .body, color: PortfolioTheme.textSecondary)
    private let messageLabel = HashiBridgeUI.label("", FontType.textS, .footnote, color: PortfolioTheme.textSecondary)
    private lazy var actionButton: UIButton = WalletUX.button(HashiBridgeL10n.receiveOnEthereum, primary: true) { [weak self] in
        self?.performAction()
    }
    private var transfer: HashiBridgeTransfer?
    private var pollTask: Task<Void, Never>?
    private var action: HashiBridgeProgressAction = .none
    private var acting = false

    init(service: HashiBridgeServicing, transferId: UUID) {
        self.service = service
        self.transferId = transferId
        model = HashiBridgeProgressModel(service: service, transferId: transferId)
        super.init(nibName: nil, bundle: nil)
        hidesBottomBarWhenPushed = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    deinit { pollTask?.cancel() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = HashiBridgeL10n.statusTitle
        view.backgroundColor = WalletUX.page
        navigationItem.largeTitleDisplayMode = .never
        _ = HashiBridgeUI.page(in: self, content: content)
        amountLabel.accessibilityIdentifier = "hashi.progress.amount"
        statusLabel.accessibilityIdentifier = "hashi.progress.status"
        messageLabel.accessibilityIdentifier = "hashi.progress.message"
        content.addArrangedSubview(HashiBridgeUI.stack([amountLabel, routeLabel, statusLabel], spacing: 4))
        guidance.accessibilityIdentifier = "hashi.progress.guidance"
        content.addArrangedSubview(guidance)
        content.addArrangedSubview(HashiBridgeUI.card(stepsStack))
        content.addArrangedSubview(messageLabel)
        actionButton.accessibilityIdentifier = "hashi.progress.action"
        content.addArrangedSubview(actionButton)
        render(service.transfers().first { $0.id == transferId })
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if !self.acting, let transfer = try? await self.service.refresh(self.transferId), !Task.isCancelled, !self.acting {
                    self.render(transfer)
                    if transfer.state.isTerminal { return }
                }
                try? await Task.sleep(nanoseconds: HashiBridgeFactory.pollNanoseconds(6))
            }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        pollTask?.cancel()
    }

    private func render(_ transfer: HashiBridgeTransfer?, message: String? = nil) {
        guard let transfer else { return }
        self.transfer = transfer
        let running = service.isRunning(transfer.id)
        amountLabel.text = HashiBridgeUI.displayAmount(of: transfer)
        amountLabel.accessibilityLabel = amountLabel.text.map(AmountThreshold.spoken)
        routeLabel.text = transfer.direction == .outgoing ? HashiBridgeL10n.toEthereum : HashiBridgeL10n.toSora
        let kind = HashiBridgeStatusKind.kind(for: transfer, isRunning: running)
        statusLabel.text = HashiBridgeL10n.status(kind)
        statusLabel.textColor = kind == .failed ? Lit.lacquerText : PortfolioTheme.textPrimary
        stepsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let now = HashiBridgeL10n.status(kind)
        for step in Self.steps(for: transfer) { stepsStack.addArrangedSubview(Self.stepView(step, now: now)) }
        let reason = message ?? HashiBridgeL10n.reason(of: transfer)
        messageLabel.text = reason
        messageLabel.isHidden = reason == nil
        messageLabel.textColor = (transfer.state == .failed || message != nil) ? Lit.lacquerText : PortfolioTheme.textSecondary
        action = Self.action(for: transfer, isRunning: running)
        guidance.text = Self.guidanceText(for: transfer, kind: kind, action: action)
        guidance.isHidden = guidance.text == nil
        switch action {
        case .none:
            actionButton.isHidden = !transfer.state.isTerminal
            WalletUX.setTitle(HashiBridgeL10n.done, on: actionButton)
        case .claim:
            actionButton.isHidden = false
            WalletUX.setTitle(HashiBridgeL10n.receiveOnEthereum, on: actionButton)
        case .continueIncoming:
            actionButton.isHidden = false
            WalletUX.setTitle(HashiBridgeL10n.continueTitle, on: actionButton)
        case .speedUp:
            actionButton.isHidden = false
            WalletUX.setTitle(HashiBridgeL10n.speedUp, on: actionButton)
        }
        actionButton.isEnabled = !acting
    }

    // MARK: The owner's step

    private func performAction() {
        guard let transfer, !acting else { return }
        guard action != .none else {
            navigationController?.popViewController(animated: true)
            return
        }
        let chosen = action
        setActing(true)
        Task { [weak self] in
            guard let self else { return }
            do {
                // What the step costs, read before anything is asked of the owner.
                switch try await self.model.preview(chosen) {
                case let .alreadyReceived(updated):
                    self.setActing(false)
                    self.render(updated)
                case let .quote(quote):
                    self.setActing(false)
                    self.confirm(chosen, quote: quote, transfer: transfer)
                }
            } catch {
                self.fail(error, transfer: transfer)
            }
        }
    }

    private func confirm(_ chosen: HashiBridgeProgressAction, quote: HashiBridgeActionQuote, transfer: HashiBridgeTransfer) {
        let heading: String
        switch chosen {
        case .claim: heading = HashiBridgeL10n.receiveOnEthereum
        case .continueIncoming: heading = HashiBridgeL10n.depositOnEthereum
        case .speedUp: heading = HashiBridgeL10n.speedUp
        case .none: return
        }
        let recipient = transfer.direction == .outgoing ? transfer.recipient : transfer.soraAccount
        var rows = [
            (HashiBridgeL10n.amount, HashiBridgeUI.exactDisplayAmount(of: transfer)),
            // In full before the PIN: a shortened address leaves room for a look-alike.
            (HashiBridgeL10n.recipient, recipient)
        ]
        // A claim of another amount than the transfer expected: what the bridge approved, which is what is received.
        if let approved = quote.approvedPayout {
            rows.append((HashiBridgeL10n.youReceive,
                         HashiBridgeUI.exactAmount(approved, decimals: transfer.ethDecimals ?? 18, symbol: transfer.symbol)))
        }
        // A deposit lists every token approval the PIN signs first (a speed-up of an approval, the one it signs
        // again), in the token's own decimals, and the contract it is for.
        if let decimals = quote.tokenDecimals ?? transfer.ethDecimals {
            rows += HashiBridgeUI.approvalRows(quote.approvals, decimals: decimals, symbol: transfer.symbol)
        }
        rows += [
            (HashiBridgeL10n.ethereumGas, "≤ " + HashiBridgeUI.cost(quote.maximumGasCost)),
            (HashiBridgeL10n.ethBalance, HashiBridgeUI.amount(quote.ethBalance, decimals: 18, symbol: "ETH"))
        ]
        let sheet = HashiBridgeConfirmViewController(
            title: HashiBridgeL10n.confirmOnEthereum, heading: heading, rows: rows,
            warning: !quote.canPay ? HashiBridgeL10n.message(for: HashiBridgeError.insufficientEthForGas)
                : quote.approvedPayout != nil ? HashiBridgeL10n.approvedAmountDiffers : nil,
            confirmEnabled: quote.canPay
        ) { [weak self] in
            self?.authorize(transfer: transfer)
        }
        present(sheet, animated: true)
    }

    /// The PIN, then exactly what the sheet showed. Whether that cost still stands (another
    /// screen may have confirmed or sped up the same transfer meanwhile) is the service's call.
    private func authorize(transfer: HashiBridgeTransfer) {
        authenticator.authorize { [weak self] authorized in
            guard authorized, let self, !self.acting else { return }
            self.setActing(true)
            Task { [weak self] in
                guard let self else { return }
                do {
                    let next = try await self.model.confirm()
                    self.setActing(false)
                    self.render(next ?? self.service.transfers().first { $0.id == transfer.id } ?? transfer)
                } catch {
                    self.fail(error, transfer: transfer)
                }
            }
        }
    }

    private func setActing(_ value: Bool) {
        acting = value
        actionButton.isEnabled = !value
    }

    private func fail(_ error: Error, transfer: HashiBridgeTransfer) {
        setActing(false)
        render(service.transfers().first { $0.id == transfer.id } ?? transfer, message: HashiBridgeL10n.message(for: error))
        UIAccessibility.post(notification: .announcement, argument: messageLabel.text)
    }

    // MARK: Model

    nonisolated static func action(for transfer: HashiBridgeTransfer, isRunning: Bool, now: Date = Date()) -> HashiBridgeProgressAction {
        // A withdrawal the bridge froze or marked broken is not received until that is lifted: no Claim button.
        if transfer.direction == .outgoing, transfer.state == .readyToClaim { return transfer.bridgeStatus == nil ? .claim : .none }
        if transfer.direction == .incoming, transfer.state == .approveSubmitted, transfer.activeSend == nil, !isRunning {
            return .continueIncoming
        }
        // Not for a send that is already in a block and only waits to be final.
        if let pending = transfer.activeSend, pending.minedBlock == nil, now.timeIntervalSince(transfer.updatedAt) > 600, !isRunning {
            return .speedUp
        }
        return .none
    }

    /// Reflect the action offered by the service. Never prompt a second send while a request is watched.
    nonisolated static func guidanceText(for transfer: HashiBridgeTransfer, kind: HashiBridgeStatusKind,
                                         action: HashiBridgeProgressAction) -> String? {
        switch kind {
        case .pausedByBridge, .needsOperators:
            return WalletUX.text("The bridge must resume before this transfer can proceed. Do not send again.")
        case .failed:
            // The reason on the same page already says whether to try again. Only the bridge's own failure leaves it open.
            guard transfer.error == nil || transfer.error == "bridgeFailed" else { return nil }
            return WalletUX.text("Check the transfer details before taking further action. Do not send again.")
        case .notSentWatched:
            return transfer.error == nil ? HashiBridgeL10n.watchedUntilEraEnds : nil
        case .claimed, .alreadyClaimed, .receivedOnSora:
            return WalletUX.text("Transfer complete. No further action needed.")
        case .readyToClaim where action == .claim:
            return WalletUX.text("Review the Ethereum fee and confirm the claim to receive your tokens.")
        case .waitingForOwner where action == .continueIncoming:
            return WalletUX.text("Review the next Ethereum transaction to continue the deposit.")
        case .waitingSigners:
            return transfer.direction == .outgoing
                ? WalletUX.text("Bridge signers are reviewing the transfer. Once approved, you can claim it on Ethereum.")
                : WalletUX.text("Waiting for the bridge to credit the SORA account. No action needed.")
        case .submitted, .waitingConfirmations, .claiming, .approving:
            return transfer.state == .soraSubmitted
                ? WalletUX.text("Waiting for SORA to confirm the transfer. No action needed yet.")
                : WalletUX.text("Waiting for Ethereum confirmation. Do not start a new transfer.")
        default:
            return WalletUX.text("Check the transfer details before taking further action. Do not send again.")
        }
    }

    nonisolated static func statusText(_ transfer: HashiBridgeTransfer, isRunning: Bool = false) -> String {
        HashiBridgeL10n.status(HashiBridgeStatusKind.kind(for: transfer, isRunning: isRunning))
    }

    // swiftlint:disable:next function_body_length
    nonisolated static func steps(for transfer: HashiBridgeTransfer) -> [HashiBridgeStep] {
        func status(done: Bool, current: Bool) -> HashiBridgeStep.Status {
            if done { return .done }
            if current { return transfer.state == .failed ? .failed : .current }
            return .pending
        }
        var bridgeNote: String?
        if transfer.bridgeStatus == HashiBridgeRequestStatus.frozen.rawValue {
            bridgeNote = HashiBridgeL10n.pausedByBridge
        } else if transfer.bridgeStatus == HashiBridgeRequestStatus.broken.rawValue {
            bridgeNote = [HashiBridgeL10n.needsOperators, transfer.bridgeErrors].compactMap { $0 }.joined(separator: ": ")
        }
        let state = transfer.state
        if transfer.direction == .outgoing {
            let included = transfer.requestHash != nil
            let approved = [.readyToClaim, .claimSubmitted, .done].contains(state)
            let failedBeforeInclusion = state == .failed && !included
            return [
                // Not "Sent on SORA" for a transfer the app signed but did not send.
                HashiBridgeStep(title: transfer.isWithheld ? HashiBridgeL10n.notSentWatched : HashiBridgeL10n.sentOnSora,
                                detail: transfer.soraTxHash.map(HashiBridgeUI.short),
                                status: status(done: included, current: state == .soraSubmitted || failedBeforeInclusion)),
                HashiBridgeStep(title: HashiBridgeL10n.bridgeApproval, detail: bridgeNote,
                                status: status(done: approved, current: included && !approved)),
                HashiBridgeStep(title: HashiBridgeL10n.receiveOnEthereum, detail: transfer.ethTxHash.map(HashiBridgeUI.short),
                                status: status(done: state == .done, current: state == .readyToClaim || state == .claimSubmitted)),
                HashiBridgeStep(title: transfer.alreadyReceived ? HashiBridgeL10n.alreadyReceived : HashiBridgeL10n.receivedOnEthereum,
                                detail: nil, status: state == .done ? .done : .pending)
            ]
        }
        let approvals = transfer.ethereumSends.filter { $0.intent == .approve || $0.intent == .approveZero }
        let depositSent = transfer.ethereumSends.contains { $0.intent == .deposit }
        let deposited = transfer.ethereumSends.contains { $0.intent == .deposit && $0.outcome == .succeeded }
        let failedAtApproval = state == .failed && !depositSent
        var steps: [HashiBridgeStep] = []
        if !approvals.isEmpty || !transfer.pendingApprovals.isEmpty {
            steps.append(HashiBridgeStep(title: HashiBridgeL10n.approveToken, detail: approvals.last?.attempts.last.map { HashiBridgeUI.short($0.hash) },
                                         status: status(done: depositSent || (state == .approveSubmitted && transfer.pendingApprovals.isEmpty),
                                                        current: (state == .approveSubmitted && !transfer.pendingApprovals.isEmpty) || failedAtApproval)))
        }
        steps.append(HashiBridgeStep(title: HashiBridgeL10n.depositOnEthereum, detail: transfer.ethTxHash.map(HashiBridgeUI.short),
                                     status: status(done: deposited, current: state == .depositSubmitted
                                                    || (state == .approveSubmitted && transfer.pendingApprovals.isEmpty)
                                                    || (state == .failed && depositSent && !deposited))))
        var waitingNote = bridgeNote
        if waitingNote == nil, state == .depositConfirmed, let count = transfer.ethereumConfirmations {
            waitingNote = HashiBridgeL10n.confirmations(count, of: HashiBridgeContract.depositConfirmations)
        }
        steps.append(HashiBridgeStep(title: HashiBridgeL10n.waitingForBridge, detail: waitingNote,
                                     status: status(done: state == .done, current: state == .depositConfirmed || state == .waitingSora
                                                    || (state == .failed && deposited))))
        steps.append(HashiBridgeStep(title: HashiBridgeL10n.receivedOnSora, detail: nil, status: state == .done ? .done : .pending))
        return steps
    }

    /// How VoiceOver reads where a step stands, in the app's language: done, not yet, failed, or for the step
    /// under way the transfer's own status line ("Waiting for signers").
    nonisolated static func spokenStatus(_ status: HashiBridgeStep.Status, now: String) -> String {
        switch status {
        case .done: return HashiBridgeL10n.done
        case .current: return now
        case .pending: return HashiBridgeL10n.notYet
        case .failed: return HashiBridgeL10n.failed
        }
    }

    private static func stepView(_ step: HashiBridgeStep, now: String) -> UIView {
        let symbol: String
        let color: UIColor
        switch step.status {
        case .done: symbol = "checkmark.circle.fill"; color = Lit.lacquerText
        case .current: symbol = "circle.dotted"; color = Lit.lacquerText
        case .pending: symbol = "circle"; color = PortfolioTheme.textTertiary
        case .failed: symbol = "xmark.circle.fill"; color = Lit.lacquerDeep
        }
        let icon = UIImageView(image: UIImage(systemName: symbol))
        icon.tintColor = color
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        if step.status == .current, !UIAccessibility.isReduceMotionEnabled, !HashiBridgeFactory.isFixture {
            let spin = CABasicAnimation(keyPath: "transform.rotation")
            spin.toValue = CGFloat.pi * 2
            spin.duration = 2.4
            spin.repeatCount = .infinity
            icon.layer.add(spin, forKey: "spin")
        }
        let title = HashiBridgeUI.label(step.title, step.status == .current ? FontType.textBoldS : FontType.textS, .subheadline,
                                        color: step.status == .pending ? PortfolioTheme.textSecondary : nil)
        var texts: [UIView] = [title]
        if let detail = step.detail {
            texts.append(HashiBridgeUI.label(detail, FontType.textS, .footnote, color: PortfolioTheme.textSecondary))
        }
        let row = HashiBridgeUI.stack([icon, HashiBridgeUI.stack(texts, spacing: 2)], axis: .horizontal, spacing: 12, alignment: .top)
        row.isAccessibilityElement = true
        row.accessibilityLabel = [step.title, step.detail].compactMap { $0 }.joined(separator: ", ")
        row.accessibilityValue = spokenStatus(step.status, now: now)
        return row
    }
}
