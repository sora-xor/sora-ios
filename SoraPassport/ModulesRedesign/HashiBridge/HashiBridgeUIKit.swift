// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import SoraUIKit
import UIKit

/// Every bridge string. Keys are the English text (`WalletUX.text`), translated in each locale's Localizable.strings.
enum HashiBridgeL10n {
    static var title: String { WalletUX.text("HASHI bridge") }
    static var statusTitle: String { WalletUX.text("Transfer status") }
    static var bridgeAction: String { WalletUX.text("Bridge") }
    static var toEthereum: String { WalletUX.text("SORA → Ethereum") }
    static var toSora: String { WalletUX.text("Ethereum → SORA") }
    static var paused: String { WalletUX.text("The HASHI bridge is paused. New transfers are off until the bridge signers are back.") }
    static var unreachable: String { WalletUX.text("The bridge can't be checked right now. Try again later.") }
    static var claimsStillOpen: String { WalletUX.text("Transfers already approved can still be received.") }
    static var wrongNetwork: String { WalletUX.text("The Ethereum connection is on the wrong network. Nothing was sent.") }
    static var ethereumUnreachable: String { WalletUX.text("Ethereum can't be reached right now. Try again later.") }
    /// The two cards of the form, each naming its side: "From · SORA", "To · Ethereum".
    static func from(_ network: String) -> String { WalletUX.text("From") + " · " + network }
    static func to(_ network: String) -> String { WalletUX.text("To") + " · " + network }
    static var chooseToken: String { WalletUX.text("Choose a token") }
    static var amount: String { WalletUX.text("Amount") }
    static var max: String { WalletUX.text("Max") }
    static func balance(_ value: String) -> String { WalletUX.format("Your balance: %@", value) }
    static var tokenAllowance: String { WalletUX.text("Token allowance") }
    static func allowUpTo(_ value: String) -> String { WalletUX.format("Allow up to %@", value) }
    static var resetAllowanceFirst: String { WalletUX.text("Reset to 0 first") }
    static var allowanceFor: String { WalletUX.text("Allowance for") }
    static var refusedWatched: String { WalletUX.text("Ethereum refused it for now. The app keeps checking it.") }
    static var notSentWatched: String { WalletUX.text("Not sent (watched)") }
    static var costRoseNotSent: String { WalletUX.text("The cost went up, so the app didn't send it.") }
    static var watchedUntilEraEnds: String { WalletUX.text("It's watched until it can no longer enter a block.") }
    static var recipient: String { WalletUX.text("Recipient") }
    static var toYourSoraAccount: String { WalletUX.text("To your SORA account") }
    static var soraFee: String { WalletUX.text("SORA network fee") }
    static var ethereumGas: String { WalletUX.text("Ethereum gas") }
    static var ethBalance: String { WalletUX.text("ETH balance") }
    static var youReceive: String { WalletUX.text("You receive") }
    static var ethereumAccount: String { WalletUX.text("Ethereum account") }
    static var copied: String { WalletUX.text("Copied") }
    static var noPhrase: String { WalletUX.text("This wallet has no recovery phrase, so it has no Ethereum account.") }
    static var passwordWallet: String {
        WalletUX.text("This wallet was imported with a password in its derivation path. The bridge is off for it: its Ethereum account would be protected by the recovery phrase alone, not by that password.")
    }
    /// Under the Ethereum account's address: what restores it.
    static var phraseIsBackup: String { WalletUX.text("Backed up by your recovery phrase only.") }
    /// On the raw seed and JSON export screens.
    static var exportLeavesEthereumOut: String {
        WalletUX.text("This backup does not restore the wallet's Ethereum account for the HASHI bridge. Only the recovery phrase does.")
    }
    static var heldBack: String { WalletUX.text("On hold, not failed. The app sends it when this clears:") }
    static var approvedAmountDiffers: String {
        WalletUX.text("The bridge approved a different amount than this transfer expected. You receive the amount shown here.")
    }
    static var lowEth: String { WalletUX.text("Your ETH may not cover the gas to receive on Ethereum.") }
    static var continueTitle: String { WalletUX.text("Continue") }
    static var history: String { WalletUX.text("Bridge history") }
    static var confirm: String { WalletUX.text("Confirm") }
    static var confirmTitle: String { WalletUX.text("Confirm transfer") }
    static var confirmOnEthereum: String { WalletUX.text("Confirm on Ethereum") }
    static var sentOnSora: String { WalletUX.text("Sent on SORA") }
    static var bridgeApproval: String { WalletUX.text("Bridge approval") }
    static var receiveOnEthereum: String { WalletUX.text("Receive on Ethereum") }
    static var receivedOnEthereum: String { WalletUX.text("Received on Ethereum") }
    static var approveToken: String { WalletUX.text("Approve token") }
    static var depositOnEthereum: String { WalletUX.text("Deposit on Ethereum") }
    static var waitingForBridge: String { WalletUX.text("Waiting for the bridge") }
    static var receivedOnSora: String { WalletUX.text("Received on SORA") }
    static var alreadyReceived: String { WalletUX.text("Already received") }
    static var pausedByBridge: String { WalletUX.text("Paused by the bridge") }
    static var needsOperators: String { WalletUX.text("Needs bridge operators") }
    static var speedUp: String { WalletUX.text("Speed up") }
    static var done: String { WalletUX.text("Done") }
    static var failed: String { WalletUX.text("Failed") }
    /// A step that has not begun, as VoiceOver reads it.
    static var notYet: String { WalletUX.text("Not yet") }
    static func confirmations(_ count: Int, of needed: Int) -> String {
        WalletUX.format("%@ of %@ confirmations", String(count), String(needed))
    }

    /// The one-line status of a transfer (history rows and the status screen).
    static func status(_ kind: HashiBridgeStatusKind) -> String {
        switch kind {
        case .submitted: return WalletUX.text("Submitted")
        case .notSentWatched: return notSentWatched
        case .waitingConfirmations: return WalletUX.text("Waiting for confirmations")
        case .waitingSigners: return WalletUX.text("Waiting for signers")
        case .pausedByBridge: return pausedByBridge
        case .needsOperators: return needsOperators
        case .readyToClaim: return WalletUX.text("Ready to claim")
        case .claiming: return WalletUX.text("Claiming")
        case .claimed: return WalletUX.text("Claimed")
        case .alreadyClaimed: return WalletUX.text("Already claimed")
        case .approving: return WalletUX.text("Approving")
        case .waitingForOwner: return WalletUX.text("Waiting for you")
        case .receivedOnSora: return receivedOnSora
        case .failed: return failed
        }
    }

    /// Why new transfers are off, in one short line.
    static func reason(_ reason: HashiBridgeAvailability.Reason) -> String {
        switch reason {
        case .signersUnverified: return WalletUX.text("The bridge operators haven't confirmed that the signers are online.")
        case .signersDown: return WalletUX.text("Not enough bridge signers are online.")
        case .guardianHalt: return WalletUX.text("The bridge guardians have stopped the signers.")
        case .recoveryIncomplete, .legacyHalt: return WalletUX.text("The SORA network is still restoring the bridge.")
        case .bridgeNotInitialized: return WalletUX.text("The bridge is not active on the SORA network.")
        case .stalledRequest: return WalletUX.text("Earlier transfers are still waiting for signers.")
        }
    }

    private static var nothingSent: String { WalletUX.text("Something went wrong. Nothing was sent.") }

    /// The text for an error thrown by the service or recorded on a transfer.
    // swiftlint:disable:next cyclomatic_complexity
    static func message(for error: Error) -> String {
        if error is EthereumCodingError { return message(for: HashiBridgeError.invalidRecipient) }
        guard let error = HashiBridgeError.from(error) else { return nothingSent }
        switch error {
        case .paused: return paused
        case .statusUnavailable, .contractMismatch, .rpcRejected, .malformedResponse: return unreachable
        case .ethereumUnavailable: return ethereumUnreachable
        case .wrongEthereumChain: return wrongNetwork
        case .notRegistered, .notBridgeable: return WalletUX.text("This token can't be bridged.")
        case .noEthereumAccount: return noPhrase
        case .passwordWallet: return passwordWallet
        case .payoutNotFinal: return alreadyReceived + ". " + status(.waitingConfirmations)
        case let .requestOnHold(broken): return broken ? needsOperators : pausedByBridge
        case .ambiguousAmount: return WalletUX.text("Type the amount with one decimal separator and no thousands separators.")
        case .recipientMismatch, .approvedRequestMismatch, .claimSelectionMismatch:
            return WalletUX.text("The approved transfer doesn't match this one. Nothing was sent.")
        case let .amountMismatch(expected, approved):
            return WalletUX.format("The approved amount (%@) differs from the expected amount (%@). Nothing was sent.", approved, expected)
        case let .claimWouldRevert(reason): return wouldRevert(reason)
        case .insufficientBalance: return WalletUX.text("Not enough balance.")
        case .insufficientXorForFee: return WalletUX.text("Not enough XOR for the SORA network fee.")
        case .insufficientEthForGas: return WalletUX.text("Not enough ETH for gas.")
        case .allowanceChanged: return WalletUX.text("The token approval changed. Continue to approve again.")
        case .transferLimitReached:
            return WalletUX.text("The bridge's limit for this token is reached for now. Try a smaller amount or try later.")
        case .amountHasExcessDigits: return WalletUX.text("Too many decimal places for this token.")
        case .amountNotRepresentable: return WalletUX.text("This amount can't be bridged exactly. Change the amount.")
        case .invalidAmount: return WalletUX.text("Enter an amount.")
        case .invalidRecipient: return WalletUX.text("Enter a valid Ethereum address.")
        case .recipientIsContract: return WalletUX.text("ETH can only be sent to an ordinary account.")
        case .notEnoughLockedLiquidity, .bridgeLacksTokens: return WalletUX.text("The bridge doesn't hold enough of this token right now.")
        case .tokenNotAccepted: return WalletUX.text("The bridge doesn't accept this token.")
        case let .dryRunFailed(reason), let .soraExtrinsicFailed(reason):
            return WalletUX.format("The SORA network would refuse this transfer: %@", reason)
        case .notIncluded: return transferMessage("notIncluded")
        case .nonceInUse: return WalletUX.text("A transaction for this step is still pending.")
        case .duplicateTransfer: return WalletUX.text("This transfer is already in your bridge history.")
        case .costChanged: return WalletUX.text("The cost went up. Check it and confirm again.")
        case .withheldTransferPending:
            return WalletUX.text("An earlier transfer that wasn't sent could still go through. Try again in a few minutes.")
        case .cancelled: return nothingSent
        }
    }

    private static func wouldRevert(_ reason: String?) -> String {
        WalletUX.format("Ethereum would refuse this transaction: %@", reason ?? "revert")
    }

    /// The text for a transfer's recorded error code.
    // swiftlint:disable:next cyclomatic_complexity
    static func transferMessage(_ code: String) -> String {
        switch code {
        case "notIncluded": return WalletUX.text("The transfer didn't enter a block. Nothing was spent.")
        case "bridgeFailed": return WalletUX.text("The bridge marked this transfer failed. Check your SORA balance.")
        case "claimReverted", "receiptMismatch": return WalletUX.text("The Ethereum transaction failed. You can try again.")
        case "replaced": return WalletUX.text("Replaced by another transaction. You can try again.")
        case "approveReverted": return WalletUX.text("The approval failed. Nothing was deposited.")
        case "depositReverted": return WalletUX.text("The deposit failed. Your tokens stayed on Ethereum.")
        case "code:paused": return paused
        case "code:wrongEthereumChain": return wrongNetwork
        case "code:ethereumUnavailable": return ethereumUnreachable
        case "code:unreachable": return unreachable
        case "code:insufficientBalance": return message(for: HashiBridgeError.insufficientBalance)
        case "code:insufficientXorForFee": return message(for: HashiBridgeError.insufficientXorForFee)
        case "code:transferLimitReached": return message(for: HashiBridgeError.transferLimitReached)
        case "code:amountHasExcessDigits": return message(for: HashiBridgeError.amountHasExcessDigits)
        case "code:insufficientEthForGas": return message(for: HashiBridgeError.insufficientEthForGas)
        case "code:noEthereumAccount": return noPhrase
        case "code:passwordWallet": return passwordWallet
        case "code:notRegistered": return message(for: HashiBridgeError.notRegistered)
        case "code:tokenNotAccepted": return message(for: HashiBridgeError.tokenNotAccepted)
        case "code:bridgeLacksTokens": return message(for: HashiBridgeError.bridgeLacksTokens)
        case "code:allowanceChanged": return message(for: HashiBridgeError.allowanceChanged)
        case "code:costChanged": return message(for: HashiBridgeError.costChanged)
        default:
            if code.hasPrefix(HashiBridgeTransfer.holdPrefix) {
                // Held back, with why: the reason reads as it would on a new transfer.
                return heldBack + " " + transferMessage("code:" + String(code.dropFirst(HashiBridgeTransfer.holdPrefix.count)))
            }
            if code.hasPrefix("code:ethereumRefused:") { return wouldRevert(String(code.dropFirst("code:ethereumRefused:".count))) }
            if code.hasPrefix("code:dryRunFailed:") {
                return message(for: HashiBridgeError.dryRunFailed(String(code.dropFirst("code:dryRunFailed:".count))))
            }
            if code.hasPrefix("code:") { return nothingSent }
            if code.hasPrefix("notSent") { return WalletUX.text("Not sent. Nothing left your wallet.") }
            return WalletUX.format("The SORA network refused the transfer: %@", code)
        }
    }

    /// The reason shown under a transfer: its recorded error, with the bridge's own error names when it gave any.
    static func reason(of transfer: HashiBridgeTransfer) -> String? {
        guard let code = transfer.error else { return nil }
        if transfer.isWithheld {
            // Signed but not sent by the app: why, and that it is followed until it can no longer go through
            // (not "confirm again": no other transfer starts until then).
            let why = code == "code:costChanged" ? costRoseNotSent : transferMessage(code)
            return why + " " + watchedUntilEraEnds
        }
        if transfer.hasRefusalNote, transfer.activeSend != nil {
            // Refused, and still watched (its signed bytes are offered again): nothing is final yet, also for a
            // step of an incoming run. A send that was let go is no longer there, and then "not sent" is true.
            return refusedWatched
        }
        let text = transferMessage(code)
        guard code == "bridgeFailed", let errors = transfer.bridgeErrors, !errors.isEmpty else { return text }
        return text + " (" + errors + ")"
    }
}

/// What the Ethereum account card shows. Until the wallet has been looked at again (`nil`: the screen is
/// reloading), no address is shown or offered to copy, and no balance.
struct HashiBridgeAccountDisplay: Equatable {
    let address: String
    /// The text is a sentence (it wraps at words); otherwise an address, which wraps at any character and is
    /// always shown in full.
    let wraps: Bool
    let balance: String?
    let canCopy: Bool
    /// Under an address: what restores this account (the recovery phrase; no raw seed or JSON export does).
    var backupNote: String?

    static func of(_ overview: HashiBridgeOverview?) -> HashiBridgeAccountDisplay {
        guard let overview else { return HashiBridgeAccountDisplay(address: "—", wraps: true, balance: nil, canCopy: false) }
        guard let address = overview.ethereumAccount else {
            let why = overview.passwordProtected ? HashiBridgeL10n.passwordWallet : overview.hasPhrase ? "—" : HashiBridgeL10n.noPhrase
            return HashiBridgeAccountDisplay(address: why, wraps: true, balance: nil, canCopy: false)
        }
        return HashiBridgeAccountDisplay(address: address.checksummed, wraps: false,
                                         balance: overview.ethBalance.map { HashiBridgeUI.amount($0, decimals: 18, symbol: "ETH") },
                                         canCopy: true, backupNote: HashiBridgeL10n.phraseIsBackup)
    }
}

enum HashiBridgeUI {
    /// The red of a reason in small type on the page (why Continue is off, what went wrong): the deeper
    /// lacquer, so it stays readable over the page's lighter and darker parts (the brighter text red only
    /// nearly reached 4.5:1 there).
    static var reasonText: UIColor { Lit.lacquerDeep }

    /// Bridge text grows with every Dynamic Type size, the accessibility sizes included (no cap): amounts,
    /// fees, addresses and statuses must stay readable at the size the owner reads at.
    static func label(_ text: String = "", _ font: FontData = FontType.textM, _ style: UIFont.TextStyle = .body,
                      color: UIColor? = nil, lines: Int = 0) -> UILabel {
        let label = UILabel.portfolio(font, style, color: color, lines: lines)
        label.text = text
        return label
    }

    static func stack(_ views: [UIView], axis: NSLayoutConstraint.Axis = .vertical, spacing: CGFloat = 12,
                      alignment: UIStackView.Alignment = .fill) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = axis
        stack.spacing = spacing
        stack.alignment = alignment
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    /// A frosted sheet holding `content` with the design's 20 pt insets.
    static func card(_ content: UIView, inset: CGFloat = 20) -> GlassView {
        let card = GlassView()
        card.shape = .rounded(Lit.sheetRadius)
        content.translatesAutoresizingMaskIntoConstraints = false
        card.contentView.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: card.contentView.leadingAnchor, constant: inset),
            content.trailingAnchor.constraint(equalTo: card.contentView.trailingAnchor, constant: -inset),
            content.topAnchor.constraint(equalTo: card.contentView.topAnchor, constant: inset),
            content.bottomAnchor.constraint(equalTo: card.contentView.bottomAnchor, constant: -inset)
        ])
        return card
    }

    /// Title on the left, value on the right, wrapping under it when long.
    /// At the accessibility text sizes the value goes under the title instead.
    static func row(_ title: String, _ value: String, valueColor: UIColor? = nil) -> UIStackView {
        let titleLabel = label(title, FontType.textS, .subheadline, color: PortfolioTheme.textSecondary)
        let valueLabel = label(value, FontType.textBoldS, .subheadline, color: valueColor)
        let stacked = UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
        let row: UIStackView
        if stacked {
            row = stack([titleLabel, valueLabel], axis: .vertical, spacing: 2, alignment: .fill)
        } else {
            valueLabel.textAlignment = .right
            titleLabel.setContentHuggingPriority(.required, for: .horizontal)
            titleLabel.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
            row = stack([titleLabel, valueLabel], axis: .horizontal, spacing: 12, alignment: .firstBaseline)
        }
        row.isAccessibilityElement = true
        row.accessibilityLabel = title
        row.accessibilityValue = AmountThreshold.spoken(value)
        return row
    }

    /// The token approvals a deposit signs first, as the confirm sheet lists them: each change of the
    /// allowance, then the contract it is for, in full (what is signed is what is read).
    static func approvalRows(_ approvals: [BigUInt], decimals: Int, symbol: String) -> [(String, String)] {
        guard !approvals.isEmpty else { return [] }
        let changes = approvals.map { value -> (String, String) in
            (HashiBridgeL10n.tokenAllowance, value.isZero ? HashiBridgeL10n.resetAllowanceFirst
                : HashiBridgeL10n.allowUpTo(exactAmount(value, decimals: decimals, symbol: symbol)))
        }
        return changes + [(HashiBridgeL10n.allowanceFor, HashiBridgeContract.bridge.checksummed)]
    }

    /// The transfer's amount as its owner typed it: in the units of the side it left from.
    static func displayAmount(of transfer: HashiBridgeTransfer) -> String {
        if transfer.direction == .incoming, let decimals = transfer.ethDecimals, let value = BigUInt(transfer.ethAmount) {
            return amount(value, decimals: decimals, symbol: transfer.symbol)
        }
        guard let value = BigUInt(transfer.amount) else { return transfer.symbol }
        return amount(value, decimals: transfer.soraPrecision ?? 18, symbol: transfer.symbol)
    }

    static func short(_ value: String) -> String {
        guard value.count > 16 else { return value }
        return String(value.prefix(8)) + "…" + String(value.suffix(6))
    }

    /// Six decimals at most. A holding too small for them reads "<0.000001", never "0", which
    /// would say there is nothing (VoiceOver says "less than").
    static func amount(_ value: BigUInt, decimals: Int, symbol: String) -> String {
        if !value.isZero, decimals > 6, value < HashiBridgeAmountRule.pow10(decimals - 6) {
            return AmountThreshold.written(step: "0.000001") + " " + symbol
        }
        return HashiBridgeAmountRule.format(value, decimals: decimals, maximumFractionDigits: 6) + " " + symbol
    }

    /// Every digit, for the confirm sheet: what is signed is what is read.
    static func exactAmount(_ value: BigUInt, decimals: Int, symbol: String) -> String {
        HashiBridgeAmountRule.format(value, decimals: decimals, maximumFractionDigits: decimals) + " " + symbol
    }

    /// A fee or a maximum cost at six decimals, rounded up (never shown lower than it is).
    static func cost(_ value: BigUInt, decimals: Int = 18, symbol: String = "ETH") -> String {
        let unit = HashiBridgeAmountRule.pow10(decimals - 6)
        return amount((value + unit - 1) / unit * unit, decimals: decimals, symbol: symbol)
    }

    /// A transfer's amount with every digit (confirm sheets).
    static func exactDisplayAmount(of transfer: HashiBridgeTransfer) -> String {
        if transfer.direction == .incoming, let decimals = transfer.ethDecimals, let value = BigUInt(transfer.ethAmount) {
            return exactAmount(value, decimals: decimals, symbol: transfer.symbol)
        }
        guard let value = BigUInt(transfer.amount) else { return transfer.symbol }
        return exactAmount(value, decimals: transfer.soraPrecision ?? 18, symbol: transfer.symbol)
    }

    static func page(in controller: UIViewController, content: UIStackView) -> UIScrollView {
        let aurora = AuroraView(style: .standard)
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = true
        scroll.keyboardDismissMode = .interactive
        [aurora, scroll].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            controller.view.addSubview($0)
        }
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 16, bottom: 32, trailing: 16)
        scroll.addSubview(content)
        let fill = scroll.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor)
        fill.priority = .required - 1
        NSLayoutConstraint.activate([
            aurora.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            aurora.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            aurora.topAnchor.constraint(equalTo: controller.view.topAnchor),
            aurora.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.topAnchor),
            // The page ends where the keyboard begins, so Continue can be scrolled into view above it (the
            // amount's decimal pad has no key that closes it). iOS can leave the keyboard guide without a
            // position after a sheet closes, so the guide only ever shortens the page: with an equal constraint
            // the page then had no height and showed nothing.
            fill,
            scroll.bottomAnchor.constraint(lessThanOrEqualTo: controller.view.keyboardLayoutGuide.topAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])
        if #available(iOS 17.0, *) {
            // With no keyboard up the page still reaches the bottom edge, under the home indicator, as before.
            controller.view.keyboardLayoutGuide.usesBottomSafeArea = false
        }
        WalletDisplay.pinReadable(content, inScroll: scroll, margin: 0)
        return scroll
    }
}

/// Where an Ethereum address is typed: it wraps instead of cutting the address off (a one-line field hides
/// its end, and at the accessibility text sizes most of it), and its text grows with Dynamic Type.
final class HashiBridgeAddressField: UITextView, UITextViewDelegate {
    /// Called after every edit the owner makes (not when the text is set in code).
    var onChange: (() -> Void)?
    private let placeholderLabel = HashiBridgeUI.label("", FontType.textM, .body, color: PortfolioTheme.textTertiary)

    var placeholder: String? {
        get { placeholderLabel.text }
        set { placeholderLabel.text = newValue }
    }

    override var text: String! {
        didSet { placeholderLabel.isHidden = !(text ?? "").isEmpty }
    }

    init() {
        super.init(frame: .zero, textContainer: nil)
        delegate = self
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        textContainer.lineBreakMode = .byCharWrapping
        font = PortfolioTheme.font(FontType.textM, .body)
        adjustsFontForContentSizeCategory = true
        textColor = PortfolioTheme.textPrimary
        autocapitalizationType = .none
        autocorrectionType = .no
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        returnKeyType = .done
        placeholderLabel.isAccessibilityElement = false
        addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor),
            placeholderLabel.widthAnchor.constraint(equalTo: widthAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// One line of text: Return ends the entry, and a pasted address loses its line breaks.
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
        guard replacement.contains(where: \.isNewline) else { return true }
        if replacement.allSatisfy(\.isNewline) {
            textView.resignFirstResponder()
            return false
        }
        let current = textView.text ?? ""
        guard let bounds = Range(range, in: current) else { return false }
        textView.text = current.replacingCharacters(in: bounds, with: replacement.filter { !$0.isNewline })
        textViewDidChange(textView)
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        placeholderLabel.isHidden = !(textView.text ?? "").isEmpty
        onChange?()
    }
}

/// HASHI is "bridge": an arched bridge, drawn as a template so it takes the red of the action pads.
enum HashiBridgeGlyph {
    static func image(size: CGFloat = 24) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: size, height: size))
        let image = renderer.image { _ in
            let unit = size / 24
            let path = UIBezierPath()
            path.lineWidth = 2 * unit
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            // Deck.
            path.move(to: CGPoint(x: 2 * unit, y: 15 * unit))
            path.addLine(to: CGPoint(x: 22 * unit, y: 15 * unit))
            // Arch.
            path.move(to: CGPoint(x: 3 * unit, y: 15 * unit))
            path.addQuadCurve(to: CGPoint(x: 21 * unit, y: 15 * unit), controlPoint: CGPoint(x: 12 * unit, y: 3 * unit))
            // Hangers and piers.
            for x in [7.5, 12.0, 16.5] {
                let top = x == 12 ? 9.0 : 11.2
                path.move(to: CGPoint(x: x * unit, y: top * unit))
                path.addLine(to: CGPoint(x: x * unit, y: 15 * unit))
            }
            path.move(to: CGPoint(x: 5 * unit, y: 15 * unit))
            path.addLine(to: CGPoint(x: 5 * unit, y: 20 * unit))
            path.move(to: CGPoint(x: 19 * unit, y: 15 * unit))
            path.addLine(to: CGPoint(x: 19 * unit, y: 20 * unit))
            UIColor.black.setStroke()
            path.stroke()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }
}

/// Approves a bridge step with the app PIN, or Face ID / Touch ID the owner approved with it.
final class HashiBridgeAuthenticator: AuthorizationPresentable {
    @MainActor func authorize(_ completion: @escaping (Bool) -> Void) {
        authorize(animated: true, cancellable: true, inView: nil, with: completion)
    }
}
