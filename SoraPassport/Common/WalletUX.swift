// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import AVFoundation
import BigInt
import SoraFoundation
import SoraUIKit
import UIKit

enum WalletUX {
    /// SORA Neon tokens for the theme being shown.
    static var tokens: NeonTokens { NeonTokens.current }
    static var page: UIColor { SoramitsuUI.shared.theme.palette.color(.bgPage) }
    static var surface: UIColor { SoramitsuUI.shared.theme.palette.color(.bgSurface) }
    static var accent: UIColor { SoramitsuUI.shared.theme.palette.color(.accentPrimary) }
    static var foreground: UIColor { SoramitsuUI.shared.theme.palette.color(.fgPrimary) }
    static var secondary: UIColor {
        let candidate = SoramitsuUI.shared.theme.palette.color(.fgSecondary)
        return contrast(candidate, page) >= 4.5 && contrast(candidate, surface) >= 4.5 ? candidate : foreground
    }

    static func text(_ value: String, language: String? = nil, bundle: Bundle = .main) -> String {
        func translation(_ locale: String) -> String? {
            guard let localized = R.languageBundle(locale, in: bundle) else { return nil }
            let result = localized.localizedString(forKey: value, value: value, table: "Localizable")
            return result.isEmpty || result == value ? nil : result
        }

        let selected = language ?? LocalizationManager.shared.selectedLocalization
        if let result = translation(selected) { return result }
        return selected == "en" ? value : translation("en") ?? value
    }

    static func format(_ value: String, _ arguments: CVarArg...) -> String {
        String(format: text(value), arguments: arguments)
    }

    static func decimalLimit(_ places: Int) -> String {
        switch places {
        case 0: return text("Whole numbers only")
        case 1: return text("Up to 1 decimal place")
        default: return format("Up to %d decimal places", places)
        }
    }

    /// Shown in place of an amount when the chain's answer for a balance
    /// could not be read. Never "0": the funds are not gone.
    static var balanceUnavailableText: String { text("Balance unavailable") }

    /// Shown in place of a fiat total while no price is known.
    static var priceUnavailableText: String { text("Price unavailable") }

    /// A fiat total for display. Without prices the total is unknown, not
    /// zero: a wallet that holds tokens must never read "$0" because the
    /// price service could not be reached.
    static func fiatTotalText(_ total: Decimal, pricesAvailable: Bool) -> String {
        guard pricesAvailable else { return priceUnavailableText }
        return "$" + (NumberFormatter.fiat.stringFromDecimal(total) ?? "")
    }

    /// "Prices as of 09:02" (with the date when it is not today): shown
    /// next to a total valued with the last prices PI could give, while PI
    /// cannot be read.
    static func pricesAsOfText(
        _ date: Date,
        now: Date = Date(),
        language: String? = nil,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        asOfText(
            "Prices as of %@",
            date,
            now: now,
            language: language,
            calendar: calendar,
            timeZone: timeZone
        )
    }

    /// The same for the Activity list, when the indexer cannot be read and
    /// the list is the one that was loaded last.
    static func activityAsOfText(
        _ date: Date,
        now: Date = Date(),
        language: String? = nil,
        calendar: Calendar = .current,
        timeZone: TimeZone = .current
    ) -> String {
        asOfText(
            "Activity as of %@. Newer transactions will appear when the list can be updated.",
            date,
            now: now,
            language: language,
            calendar: calendar,
            timeZone: timeZone
        )
    }

    private static func asOfText(
        _ key: String,
        _ date: Date,
        now: Date,
        language: String?,
        calendar: Calendar,
        timeZone: TimeZone
    ) -> String {
        var calendar = calendar
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(
            identifier: language ?? LocalizationManager.shared.selectedLocalization
        )
        formatter.timeZone = timeZone
        formatter.timeStyle = .short
        formatter.dateStyle = calendar.isDate(date, inSameDayAs: now) ? .none : .medium
        return String(
            format: text(key, language: language),
            formatter.string(from: date)
        )
    }

    /// The fiat value of `amount` at `price`, or no text at all when the
    /// price is not known. A missing price is never shown as "$0".
    static func fiatText(amount: Decimal, price: Decimal?, prefix: String = "$") -> String {
        guard let price else { return "" }
        return prefix + (NumberFormatter.fiat.stringFromDecimal(amount * price) ?? "")
    }

    /// The same for a balance row, where a value below one cent reads
    /// "<$0.01" and a real zero reads "$0".
    static func balanceFiatText(amount: Decimal, price: Decimal?) -> String {
        guard let price else { return "" }
        return (amount * price).priceText()
    }

    /// Use the asset ID for local artwork. Different tokens can share the same symbol.
    static func amountFieldIcon(for asset: AssetInfo) -> UIImage? {
        PortfolioIconCache.image(for: asset.icon, size: 28) ?? fallbackIcon(for: asset.assetId)
    }

    static func fallbackIcon(for assetID: String) -> UIImage? {
        switch assetID {
        case WalletAssetId.xor.rawValue: return R.image.soraLogoBig()
        case WalletAssetId.pswap.rawValue: return PortfolioGlyphs.polkaswapMark
        default: return UIImage(systemName: "circle.hexagongrid.fill")
        }
    }

    /// The balance written beside an amount field: "0.468 ($0.51)", or the amount alone while its price is
    /// not known. A positive balance below the smallest step written reads "<0.001" and a value below one
    /// cent "<$0.01": never a zero, which would say that nothing is held. Zero stays "0 ($0)".
    static func heldBalanceText(_ balance: Decimal, price: Decimal?) -> String {
        let amount = NumberFormatter.polkaswapBalance.holdingAmountString(balance)
        let value = balanceFiatText(amount: balance, price: price)
        return value.isEmpty ? amount : "\(amount) (\(value))"
    }

    /// How long a wallet total without prices waits before asking again:
    /// 20 s, then twice as long each time, up to 5 minutes. The price
    /// service applies its own backoff, so asking is cheap.
    static func priceRetryDelay(afterFailures failures: Int) -> TimeInterval {
        min(300, 20 * pow(2, Double(max(0, min(failures, 8)))))
    }

    static func contrast(_ first: UIColor, _ second: UIColor) -> CGFloat {
        func luminance(_ color: UIColor) -> CGFloat {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return 0 }
            func linear(_ value: CGFloat) -> CGFloat {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }
        let firstLuminance = luminance(first), secondLuminance = luminance(second)
        return (max(firstLuminance, secondLuminance) + 0.05) / (min(firstLuminance, secondLuminance) + 0.05)
    }

    static func readableAttributedText(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { color, range, _ in
            guard let color = color as? UIColor,
                  contrast(color, page) < 4.5 || contrast(color, surface) < 4.5 else { return }
            result.addAttribute(.foregroundColor, value: foreground, range: range)
        }
        return result
    }

    /// Presentation uses the same exact decimal arithmetic as send validation.
    static func total(amount: PIQuantity, fee: PIQuantity) -> String? {
        guard let amount = NexusExactDecimal(amount.rawValue), let fee = NexusExactDecimal(fee.rawValue),
              amount.unscaled >= 0, fee.unscaled >= 0 else { return nil }
        let sum = amount + fee
        let digits = String(sum.unscaled)
        guard sum.scale > 0 else { return digits }
        let padded = String(repeating: "0", count: max(0, sum.scale + 1 - digits.count)) + digits
        let point = padded.index(padded.endIndex, offsetBy: -sum.scale)
        return String(padded[..<point]) + "." + String(padded[point...])
    }

    static func font(_ style: UIFont.TextStyle = .body) -> UIFont {
        let base = style == .title2 ? FontType.headline1.font :
            (style == .headline ? FontType.headline2.font : FontType.textM.font)
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base)
    }

    static func label(_ text: String = "", style: UIFont.TextStyle = .body) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = font(style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = foreground
        return label
    }

    /// Button font: Sora SemiBold 16, scaled with Dynamic Type up to 26 pt.
    static var buttonFont: UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: FontType.buttonM.font, maximumPointSize: 26)
    }

    /// `primary` is the neon CTA; otherwise a glass secondary button.
    static func button(_ title: String, primary: Bool = false, action: @escaping () -> Void) -> UIButton {
        button(title, style: primary ? .primary : .secondary, action: action)
    }

    static func button(_ title: String, style: WalletButtonStyle, action: @escaping () -> Void) -> UIButton {
        let button = WalletNeonButton(style: style)
        // Only the configuration title: callers update it later through
        // `configuration?.title`, which a `setTitle(_:for:)` value would override.
        button.configuration?.title = text(title)
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    /// Sets a fixed title on a configuration button and in its state table,
    /// so `title(for: .normal)` reads it back.
    static func setTitle(_ title: String, on button: UIButton) {
        button.setTitle(title, for: .normal)
        if button.configuration != nil {
            button.configuration?.title = title
        }
    }

    static func sendError(_ error: Error) -> String {
        if let failure = error as? TairaKeyAdmission.Failure { return failure.localizedDescription }
        guard let error = error as? NexusToriiError else {
            return text("This send could not be completed. Check Activity before starting another transfer.")
        }
        switch error {
        case .insufficientBalance:
            return text("You need enough XOR for both the amount and the network fee. Reduce the amount or receive more XOR.")
        case .quoteExpired:
            return text("Quote expired. Review the transfer again.")
        case .quoteChanged:
            return text("The network fee changed. Edit this send and review the updated fee.")
        case .wrongWalletOrNetwork:
            return text("Your account or network changed. Close this screen and start from the account you want to use.")
        case .ambiguousSubmission, .confirmationAlreadySubmitted, .transactionHashMismatch:
            return text("The send may already be processing. Check Activity before starting another transfer.")
        case .sendsDisabled, .nativeBridgeUnavailable, .finalizedHeadUnavailable:
            return text("Sending is unavailable on this network right now. You can still receive funds and check Activity.")
        default:
            return text("This network is unavailable. Check your connection and try refreshing your balance.")
        }
    }

    static func sendOutcomeNeedsChecking(_ error: Error, submissionMayHaveStarted: Bool? = nil) -> Bool {
        if let error = error as? NexusToriiError, case .confirmationAlreadySubmitted = error { return true }
        if let submissionMayHaveStarted { return submissionMayHaveStarted }
        if error is TairaKeyAdmission.Failure { return false }
        guard let error = error as? NexusToriiError else { return true }
        switch error {
        case .insufficientBalance, .quoteChanged, .quoteExpired, .wrongWalletOrNetwork,
             .nativeBridgeUnavailable, .finalizedHeadUnavailable, .sendsDisabled:
            return false
        default:
            // Transport/response errors may be rethrown after submission.
            // Their error type cannot prove that nothing was sent.
            return true
        }
    }

    static func status(_ state: NexusPendingState) -> String {
        switch state {
        case .signing: return text("Awaiting signature")
        case .failedBeforeSubmission: return text("Not sent")
        case .submitting: return text("Sending")
        case .submissionUnknown: return text("Checking send status")
        case .submitted, .approved: return text("Awaiting confirmation")
        // It is in a block: that state only ever becomes `committed`. What is
        // still missing are read-backs for the journal.
        case .committedPendingReconciliation, .committed: return text("Completed")
        case .rejected: return text("Rejected by network")
        case .expired: return text("Expired")
        }
    }

    static func statusDetail(_ state: NexusPendingState) -> String {
        switch state {
        case .committedPendingReconciliation, .committed: return text("Your transfer is complete.")
        case .failedBeforeSubmission: return text("Nothing was sent. You can edit the details and review a new send.")
        case .rejected: return text("The network rejected this transfer. Check Activity for details before trying again.")
        case .expired: return text("This transfer expired. Check Activity before reviewing a new send.")
        default: return text("Your wallet is checking this transfer. Follow its progress in Activity; do not send it again.")
        }
    }
}

/// Shared native table treatment for portfolio and market destinations:
/// the aurora behind, glass rows (no blur in cells), Neon dividers.
class WalletTableViewController: UITableViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        // The page is the aurora behind the rows, or on a popup the popup's own glass.
        view.backgroundColor = .clear
        view.tintColor = WalletUX.tokens.cyan
        tableView.backgroundView = AuroraView(style: .standard)
        tableView.separatorColor = WalletUX.tokens.divider
        tableView.estimatedRowHeight = 72
        tableView.rowHeight = UITableView.automaticDimension
    }

    override func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        var background = tableView.style == .plain ? UIBackgroundConfiguration.listPlainCell()
                                                   : UIBackgroundConfiguration.listGroupedCell()
        background.backgroundColor = tableView.isOnGlassSheet ? Lit.milk : WalletUX.tokens.glassSolid
        cell.backgroundConfiguration = background
        cell.tintColor = WalletUX.tokens.cyan
        if var content = cell.contentConfiguration as? UIListContentConfiguration {
            content.textProperties.color = WalletUX.foreground
            content.textProperties.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: FontType.textM.font)
            content.secondaryTextProperties.color = WalletUX.secondary
            content.secondaryTextProperties.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: FontType.textS.font)
            cell.contentConfiguration = content
        } else {
            cell.textLabel?.textColor = WalletUX.foreground
            cell.textLabel?.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: FontType.textM.font)
            cell.detailTextLabel?.textColor = WalletUX.secondary
            cell.textLabel?.adjustsFontForContentSizeCategory = true
            cell.detailTextLabel?.adjustsFontForContentSizeCategory = true
        }
    }
}

final class WalletInlineNoticeItem: NSObject, SoramitsuTableViewItemProtocol {
    let message: String
    init(_ message: String) { self.message = message }
    var cellType: AnyClass { WalletInlineNoticeCell.self }
}

final class WalletInlineNoticeCell: SoramitsuTableViewCell, SoramitsuTableViewCellProtocol {
    private let label = WalletUX.label()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        label.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -24),
            label.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12),
            label.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -12)
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        label.text = (item as? WalletInlineNoticeItem)?.message
    }
}

/// QR scanning only fills the draft. Network/address admission still happens at review.
final class WalletAddressScanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "sora.wallet.qr-camera")
    private let completion: (String) -> Void
    private let requestCameraAccess: (@escaping (Bool) -> Void) -> Void
    private let makeCameraInput: () -> AVCaptureDeviceInput?
    private var preview: AVCaptureVideoPreviewLayer?
    private var received = false
    init(
        requestCameraAccess: @escaping (@escaping (Bool) -> Void) -> Void = { AVCaptureDevice.requestAccess(for: .video, completionHandler: $0) },
        makeCameraInput: @escaping () -> AVCaptureDeviceInput? = {
            AVCaptureDevice.default(for: .video).flatMap { try? AVCaptureDeviceInput(device: $0) }
        },
        completion: @escaping (String) -> Void
    ) {
        self.requestCameraAccess = requestCameraAccess
        self.makeCameraInput = makeCameraInput
        self.completion = completion
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func viewDidLoad() {
        super.viewDidLoad()
        title = WalletUX.text("Scan receive address")
        view.backgroundColor = WalletUX.page
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        requestCameraAccess { [weak self] allowed in
            DispatchQueue.main.async {
                guard let self, self.view.window != nil else { return }
                allowed ? self.startCamera() : self.showUnavailable()
            }
        }
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        onceItLeaves { [queue, session] in queue.async { session.stopRunning() } }
    }
    private func startCamera() {
        guard let input = makeCameraInput(), session.canAddInput(input) else {
            showUnavailable(); return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { showUnavailable(); return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview)
        self.preview = preview
        view.setNeedsLayout()
        queue.async { [session] in session.startRunning() }
    }
    private func showUnavailable() {
        let label = WalletUX.label(WalletUX.text("Camera access is unavailable. Close this screen to paste the address, or enable Camera in Settings."))
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
    }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        acceptScannedAddress((metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue)
    }
    func acceptScannedAddress(_ value: String?) {
        guard !received, let value else { return }
        received = true
        dismiss(animated: true) { [completion] in completion(value) }
    }
}

// MARK: - SORA Neon buttons

/// Spec §7.1. One `.primary` (or `.safe`) per screen.
enum WalletButtonStyle {
    /// Neon CTA: `cta.primary` gradient, ink label in dark, `glow.primary`.
    case primary
    /// Outlined, as the classic secondary button: clear, with a SORA red
    /// border and label.
    case secondary
    /// Text: `accent.cyan` label.
    case tertiary
    /// Safe Mode CTA (recovery, backup, upgrade): mint-to-cyan, static glow,
    /// never pulses, never red.
    case safe
}

/// A `UIButton.Configuration` button in the SORA Neon styles. Re-styles on
/// theme changes and for disabled, pressed and reduced-effects states.
final class WalletNeonButton: UIButton {
    var neonStyle: WalletButtonStyle {
        didSet {
            if neonStyle != oldValue { setNeedsUpdateConfiguration() }
        }
    }
    private var glowSpec: GlowSpec?
    /// Whether the button is cut glass, which touches the surface along its far edge.
    private var castsContactShadow = false
    /// MINIMAL tier: a ring in the glow colour instead of the glow.
    private var ring: NeonRingLayer?

    init(style: WalletButtonStyle) {
        neonStyle = style
        super.init(frame: .zero)
        var configuration: UIButton.Configuration = style == .tertiary ? .plain() : .filled()
        configuration.cornerStyle = .fixed
        configuration.titleAlignment = .center
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 15, leading: 20, bottom: 15, trailing: 20)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = WalletUX.buttonFont
            return attributes
        }
        self.configuration = configuration
        configurationUpdateHandler = { button in
            (button as? WalletNeonButton)?.applyNeonStyle()
        }
        titleLabel?.numberOfLines = 0
        titleLabel?.textAlignment = .center
        titleLabel?.adjustsFontForContentSizeCategory = true
        // A screen's button is as tall as the kit's main button on every screen (these were 52).
        let minimumHeight = heightAnchor.constraint(
            greaterThanOrEqualToConstant: style == .tertiary ? 44 : LayoutCanvas.primaryButtonHeight)
        // Hidden arranged buttons must be able to collapse to zero height.
        minimumHeight.priority = UILayoutPriority(999)
        minimumHeight.isActive = true
        layer.masksToBounds = false
        // A sheet over the screen dims tint; the glass keeps its white title rather than turning maroon.
        tintAdjustmentMode = .normal
        SoramitsuUI.updates.addObserver(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    private func applyNeonStyle() {
        guard var configuration else { return }
        let tokens = WalletUX.tokens
        let fx = FxPolicy.current
        var background = configuration.background
        background.customView = nil
        background.cornerRadius = Lit.controlRadius
        background.strokeWidth = 0
        background.strokeColor = nil
        glowSpec = nil
        switch neonStyle {
        case .primary, .safe:
            if isEnabled {
                let fill = LitCutGlassFill()
                fill.apply(neonStyle == .safe ? tokens.ctaSafe : tokens.ctaPrimary)
                fill.isPressed = isHighlighted
                background.customView = fill
                background.backgroundColor = .clear
                configuration.baseBackgroundColor = .clear
                configuration.baseForegroundColor = tokens.onAccent
                glowSpec = neonStyle == .safe ? tokens.glowSafe : tokens.glowPrimary
            } else {
                background.backgroundColor = tokens.ctaDisabled
                configuration.baseBackgroundColor = tokens.ctaDisabled
                configuration.baseForegroundColor = tokens.textDisabled
            }
        case .secondary:
            let fill = isHighlighted ? tokens.brandRed.withAlphaComponent(0.10) : .clear
            background.backgroundColor = fill
            configuration.baseBackgroundColor = fill
            background.strokeColor = isEnabled ? tokens.brandRed : tokens.textDisabled
            background.strokeWidth = fx.highContrast ? 2 : 1
            configuration.baseForegroundColor = isEnabled ? tokens.brandRed : tokens.textDisabled
        case .tertiary:
            background.backgroundColor = isHighlighted ? tokens.cyan.withAlphaComponent(0.10) : .clear
            configuration.baseForegroundColor = isEnabled ? tokens.link : tokens.textDisabled
        }
        configuration.background = background
        self.configuration = configuration
        castsContactShadow = isEnabled && (neonStyle == .primary || neonStyle == .safe)
        applyGlow(fx: fx)
        updateContactShadow()
        if !fx.reduceMotion, neonStyle != .tertiary {
            let scale: CGFloat = isHighlighted ? 0.98 : 1
            UIView.animate(withDuration: isHighlighted ? NeonMotion.press : NeonMotion.fast, delay: 0,
                           options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.transform = CGAffineTransform(scaleX: scale, y: scale)
            }
        }
    }

    private func updateContactShadow() {
        guard castsContactShadow, bounds.height > 0 else {
            layer.shadowOpacity = 0
            return
        }
        layer.shadowColor = UIColor(litHex: 0x33140D).cgColor
        layer.shadowOpacity = isHighlighted ? 0.20 : 0.30
        layer.shadowRadius = isHighlighted ? 1.2 : 2.5
        layer.shadowOffset = isHighlighted ? CGSize(width: 0.3, height: 0.7) : CGSize(width: 0.7, height: 1.6)
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: Lit.controlRadius).cgPath
    }

    /// The classic design draws no glow at any tier.
    private func applyGlow(fx: FxPolicy) {
        layer.shadowOpacity = 0
        ring?.removeFromSuperlayer()
        ring = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateContactShadow()
        ring?.layout(around: bounds, cornerRadius: Lit.controlRadius)
    }

    /// Whether the button sits in a cell is only known once it is in a window.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, glowSpec != nil { setNeedsUpdateConfiguration() }
    }
}

extension WalletNeonButton: SoramitsuObserver {
    func styleDidChange(options: UpdateOptions) {
        if options.contains(.palette) || options.contains(.effects) { setNeedsUpdateConfiguration() }
    }
}

// MARK: - Safe Mode kit (spec §7.17, §9.4)

/// Building blocks for recovery, upgrade and other safety screens: the safe
/// aurora (cyan and mint, no red), a shield emblem, calm type and Safe
/// Mode buttons. Everything follows the app theme.
enum WalletSafeMode {
    /// Safe aurora behind a screen's content.
    static func installBackdrop(in view: UIView) {
        view.backgroundColor = WalletUX.page
        let aurora = AuroraView(style: .safe)
        aurora.frame = view.bounds
        aurora.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.insertSubview(aurora, at: 0)
    }

    /// A glass circle with a mint ring and shield, and a static mint glow.
    static func shieldEmblem(size: CGFloat = 72) -> UIView {
        let tokens = WalletUX.tokens
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.isAccessibilityElement = false
        let glow = GlowHostView()
        glow.shape = .capsule
        let disc = GlassView()
        disc.shape = .capsule
        disc.fill = .strong
        disc.border = .safe
        let icon = UIImageView(image: UIImage(systemName: "checkmark.shield",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: size * 0.42,
                                                                                             weight: .semibold)))
        icon.tintColor = tokens.success
        icon.contentMode = .center
        [glow, disc, icon].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview($0)
            NSLayoutConstraint.activate([
                $0.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                $0.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                $0.widthAnchor.constraint(equalToConstant: size),
                $0.heightAnchor.constraint(equalToConstant: size)
            ])
        }
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: size),
            container.heightAnchor.constraint(equalToConstant: size)
        ])
        glow.configure(tokens.glowSafe)
        return container
    }

    /// Puts `content` in a vertical scroll view over the safe area (spec
    /// §9.4: "The panel scrolls"). Content that fits is centred. Taller
    /// content (large text sizes, small screens) starts at the top and every
    /// part of it, including the last action, can be scrolled into view.
    ///
    /// The content is centred in the scroll view's content area, never on
    /// its frame: frame-relative constraints are solved again on every
    /// scroll and would drag the content along with the offset.
    @discardableResult
    static func installScrollingContent(
        _ content: UIView,
        in view: UIView,
        insets: NSDirectionalEdgeInsets = NSDirectionalEdgeInsets(top: 32, leading: 24, bottom: 24, trailing: 24)
    ) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollView.addSubview(content)
        let area = scrollView.contentLayoutGuide
        let visible = scrollView.frameLayoutGuide
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: insets.leading),
            content.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -insets.trailing),
            content.widthAnchor.constraint(equalTo: visible.widthAnchor, constant: -(insets.leading + insets.trailing)),
            content.topAnchor.constraint(greaterThanOrEqualTo: area.topAnchor, constant: insets.top),
            content.bottomAnchor.constraint(lessThanOrEqualTo: area.bottomAnchor, constant: -insets.bottom),
            content.centerYAnchor.constraint(equalTo: area.centerYAnchor),
            // At least one screen tall (so short content is centred), and
            // otherwise as short as the content allows.
            area.heightAnchor.constraint(greaterThanOrEqualTo: visible.heightAnchor),
            area.heightAnchor.constraint(equalTo: visible.heightAnchor).prioritized(UILayoutPriority(249)),
        ])
        return scrollView
    }

    /// Wraps the emblem so it sits centred in a vertical stack.
    static func centered(_ view: UIView) -> UIView {
        let row = UIView()
        row.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: row.centerXAnchor),
            view.topAnchor.constraint(equalTo: row.topAnchor, constant: 8),
            view.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -8)
        ])
        return row
    }

    /// Safe Mode title: `headline1`, `text.primary`, scales with Dynamic Type.
    static func title(_ label: UILabel, _ text: String) {
        label.text = text
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: FontType.headline1.font)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = WalletUX.tokens.textPrimary
        label.accessibilityTraits.insert(.header)
    }

    /// Body copy: `paragraphM`, `text.secondary`.
    static func body(_ label: UILabel, alignment: NSTextAlignment = .center) {
        label.numberOfLines = 0
        label.textAlignment = alignment
        label.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: FontType.paragraphM.font)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = WalletUX.tokens.textSecondary
    }

    /// Small status or detail line: `textS`, `text.secondary`.
    static func detail(_ label: UILabel, alignment: NSTextAlignment = .center) {
        label.numberOfLines = 0
        label.textAlignment = alignment
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: FontType.textS.font)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = WalletUX.tokens.textSecondary
    }

    /// Technical details (codes, versions): platform monospace, tertiary.
    static func technical(_ label: UILabel) {
        label.numberOfLines = 0
        label.textAlignment = .natural
        label.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: FontType.mono.font)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = WalletUX.tokens.textTertiary
    }

    /// A Safe Mode button replacing a plain system button. Keeps the title
    /// set through `setTitle(_:for:)` (and tests that read it).
    static func button(_ style: WalletButtonStyle, title: String) -> WalletNeonButton {
        let button = WalletNeonButton(style: style)
        WalletUX.setTitle(title, on: button)
        return button
    }
}

extension NSLayoutConstraint {
    /// The same constraint with another priority (for inline activation).
    func prioritized(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}

/// Covers an editable secret without discarding the user's in-progress import.
/// The normal app lock remains responsible for authentication after backgrounding.
final class WalletSensitiveScreenShield {
    private weak var controller: UIViewController?
    private let cover = UIView()
    private var observers: [NSObjectProtocol] = []

    init(controller: UIViewController) {
        self.controller = controller
        cover.accessibilityIdentifier = "wallet-secret-capture-shield"
        cover.accessibilityViewIsModal = true
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let label = UILabel()
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.text = "SORA\n\n" + R.string.localizable.screenshotAlertText(preferredLanguages: .currentLocale)
        label.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cover.leadingAnchor, constant: 24),
            label.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -24),
            label.centerYAnchor.constraint(equalTo: cover.centerYAnchor)
        ])
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification,
            object: nil, queue: .main) { [weak self] _ in self?.show() })
        for name in [UIApplication.didBecomeActiveNotification, UIScreen.capturedDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() })
        }
        refresh()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver); cover.removeFromSuperview() }

    func refresh() {
        guard let controller else { return }
        let captured = controller.view.window?.windowScene?.screen.isCaptured ?? UIScreen.main.isCaptured
        if captured || UIApplication.shared.applicationState != .active { show() }
        else { cover.removeFromSuperview() }
    }

    private func show() {
        guard let view = controller?.viewIfLoaded else { return }
        view.endEditing(true)
        cover.backgroundColor = WalletUX.page
        (cover.subviews.first as? UILabel)?.textColor = WalletUX.foreground
        cover.frame = view.bounds
        if cover.superview == nil { view.addSubview(cover) }
        view.bringSubviewToFront(cover)
        cover.layoutIfNeeded()
    }
}

/// What a backup screen may put on the clipboard. The recovery phrase and the raw seed never go
/// there: wallet-stealing malware on a compromised phone reads the clipboard (MoldyRoost and the
/// iOS exploit kits it serves, Confiant 2026-11-20). A derivation path may be copied, unless it
/// carries a password (the part after `///`).
enum WalletSecretCopy {
    static func allowsCopying(derivationPath path: String) -> Bool {
        !path.isEmpty && !path.contains("///")
    }
}

/// An amount too small to write with the digits a row uses: "<0.001", never "0", which would say the
/// holding is empty. The sign and the number are one left-to-right isolate, so in a right-to-left
/// line ("XOR <0.001" in Arabic) the sign stays in front of its number. VoiceOver says "less than".
enum AmountThreshold {
    static let start = "\u{2066}<"
    static let end = "\u{2069}"

    /// "<0.001" for the smallest step as the row's own formatter writes it.
    static func written(step: String) -> String {
        start + step + end
    }

    /// `text` with its thresholds as VoiceOver should say them: "less than 0.001 XOR", each of them
    /// (a pool of two tiny amounts has two). Other text is returned as it is.
    static func spoken(_ text: String) -> String {
        var spoken = ""
        var rest = Substring(text)
        while let open = rest.range(of: start),
              let close = rest.range(of: end, range: open.upperBound..<rest.endIndex) {
            spoken += rest[..<open.lowerBound]
            spoken += WalletUX.format("less than %@", String(rest[open.upperBound..<close.lowerBound]))
            rest = rest[close.upperBound...]
        }
        return spoken + rest
    }
}
