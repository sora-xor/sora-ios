// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Combine
import CoreImage
import NexusTransferCodec
import SoraFoundation
import SoraUIKit
import UIKit

// XOR on Taira and SORA Nexus is shown on SORA2's own screens: the same view
// controllers (Receive, the Send form, Confirm sending, transaction details) and the same cards as SORA2's asset details, fed with
// the network's data. Only the network logic differs; nothing here may look
// different from the SORA2 XOR screens.

// MARK: - Presentation

enum NexusSora2Presentation {
    /// SORA2's modal presentation: a navigation controller over the blurred
    /// screen it was opened from.
    @MainActor
    static func present(
        _ root: UIViewController,
        from presenter: UIViewController,
        navigation: UINavigationController? = nil,
        completion: (() -> Void)? = nil
    ) {
        let navigationController = navigation ?? SoraNavigationController(rootViewController: root)
        navigationController.navigationBar.backgroundColor = .clear
        let container = BlurViewController()
        container.add(navigationController)
        presenter.present(container, animated: true, completion: completion)
    }

    /// SORA2's presentation of transaction details: the screen itself over
    /// the blurred one below, without a navigation bar.
    @MainActor
    static func presentDetails(_ controller: UIViewController, from presenter: UIViewController,
                               whenPulledDown: (() -> Void)? = nil) {
        let container = BlurViewController()
        container.completionHandler = whenPulledDown
        container.add(controller)
        presenter.present(container, animated: true)
    }

    static var xorAsset: AssetInfo? {
        AssetManager.networkAssets.first { $0.identifier == WalletAssetId.xor.rawValue }
    }

    static func xorImage(_ asset: AssetInfo?) -> UIImage? {
        asset?.icon.flatMap { RemoteSerializer.shared.image(with: $0) } ?? R.image.iconSora()
    }

    /// The avatar SORA2 shows before a recipient is chosen. Network addresses
    /// have no SORA2 identicon.
    static var recipientImage: UIImage? {
        UIImage(systemName: "person.crop.circle")
    }

    @MainActor
    static func showCopied(_ service: AppEventService) {
        let title = NSAttributedString(string: R.string.localizable.commonCopied(preferredLanguages: .currentLocale))
        let viewModel = AppEventViewController.ViewModel(title: title)
        service.showToasterIfNeeded(viewController: AppEventViewController(style: .custom(viewModel)))
    }

    @MainActor
    static func qrImage(_ value: String, side: CGFloat) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(value.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage, output.extent.width > 0 else { return nil }
        let scale = max(1, (side * UIScreen.main.scale / output.extent.width).rounded(.down))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let image = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: image, scale: UIScreen.main.scale, orientation: .up)
    }

    /// "1.25 XOR", or "+ 2.5 XOR" in the success colour for a transfer in,
    /// as SORA2 writes amounts in its activity. Network amounts are exact
    /// decimal strings and are shown as they are, never rounded.
    static func amountText(_ amount: String, incoming: Bool, font: FontData, alignment: NSTextAlignment) -> SoramitsuTextItem {
        let isRTL = LocalizationManager.shared.isRightToLeft
        let text = incoming
            ? (isRTL ? "XOR \(amount) +" : "+ \(amount) XOR")
            : (isRTL ? "XOR \(amount)" : "\(amount) XOR")
        return SoramitsuTextItem(text: text, fontData: font,
                                 textColor: incoming ? .statusSuccess : .fgPrimary,
                                 alignment: alignment)
    }

    static func status(of state: NexusPendingState) -> TransactionBase.Status {
        switch state {
        case .committedPendingReconciliation, .committed: return .success
        case .failedBeforeSubmission, .rejected, .expired: return .failed
        default: return .pending
        }
    }
}

// MARK: - Balance card (SORA2's TransferableCell)

enum NexusBalanceAction {
    case send
    case receive
    case faucet
}

struct NexusFaucetState: Equatable {
    var title: String
    var message: String
    var busy: Bool
    var enabled: Bool
}

final class NexusBalanceItem: NSObject {
    var balanceText: String
    /// The text is an amount ("12.5 XOR"), drawn as the card's number; otherwise it is a note
    /// ("Loading…", "Balance unavailable", "Coming soon").
    var balanceIsAmount: Bool
    var showsSend: Bool
    var receiveTitle: String
    var faucet: NexusFaucetState?
    var notes: [String]
    var actionHandler: ((NexusBalanceAction) -> Void)?
    var signingKey: NexusKeyAlgorithm?
    var chooseKey: (() -> Void)?

    init(balanceText: String,
         balanceIsAmount: Bool = true,
         showsSend: Bool = false,
         receiveTitle: String = R.string.localizable.commonReceive(preferredLanguages: .currentLocale),
         faucet: NexusFaucetState? = nil,
         notes: [String] = []) {
        self.balanceText = balanceText
        self.balanceIsAmount = balanceIsAmount
        self.showsSend = showsSend
        self.receiveTitle = receiveTitle
        self.faucet = faucet
        self.notes = notes
    }
}

extension NexusBalanceItem: SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { NexusBalanceCell.self }
    var backgroundColor: SoramitsuColor { .custom(uiColor: .clear) }
    var clipsToBounds: Bool { false }
}

/// SORA2's balance card, view for view: the "Liquid balance" title with the
/// amount at its right in the same type, a divider and the round actions. Swap is left out because
/// Polkaswap does not run on these networks; Taira adds its faucet.
final class NexusBalanceCell: SoramitsuTableViewCell {
    private var item: NexusBalanceItem?
    private let localizationManager = LocalizationManager.shared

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

    /// The card's number at the right of the title; a note in smaller type while there is no amount.
    let balanceLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        label.sora.alignment = .right
        label.sora.text = " "
        label.minimumScaleFactor = 0.6
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        label.accessibilityIdentifier = "nexus.balance"
        return label
    }()

    private let titleLine: UIStackView = {
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 8
        stack.alignment = .firstBaseline
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    private let separatorView: SoramitsuView = {
        let view = SoramitsuView()
        view.sora.backgroundColor = .fgOutline
        return view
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

    private(set) lazy var sendButton: AssetActionView = action(
        title: R.string.localizable.commonSend(preferredLanguages: .currentLocale),
        image: R.image.wallet.send(), identifier: "nexus.send", action: .send)

    private(set) lazy var receiveButton: AssetActionView = action(
        title: R.string.localizable.commonReceive(preferredLanguages: .currentLocale),
        image: R.image.wallet.receive(), identifier: "nexus.receive", action: .receive)

    private(set) lazy var faucetButton: AssetActionView = action(
        title: WalletUX.text("Get test XOR"),
        image: R.image.wallet.buy(), identifier: "taira.faucet.request", action: .faucet)

    private(set) lazy var keyButton: UIButton = {
        let button = UIButton(type: .system)
        button.accessibilityIdentifier = "nexus.key.open"
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).prioritized(.defaultHigh).isActive = true
        button.addAction(UIAction { [weak self] _ in self?.item?.chooseKey?() }, for: .touchUpInside)
        return button
    }()

    private let faucetSpinner: UIActivityIndicatorView = {
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.hidesWhenStopped = true
        spinner.isUserInteractionEnabled = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        return spinner
    }()

    let faucetStatusLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.paragraphXS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .center
        label.sora.numberOfLines = 0
        label.accessibilityIdentifier = "taira.faucet.status"
        return label
    }()

    let notesLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.paragraphXS
        label.sora.textColor = .fgSecondary
        label.sora.alignment = .center
        label.sora.numberOfLines = 0
        label.accessibilityIdentifier = "nexus.notes"
        return label
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(containerView)
        actionsStackView.addArrangedSubviews(sendButton, receiveButton, faucetButton)
        faucetButton.button.addSubview(faucetSpinner)
        transferableLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLine.addArrangedSubview(transferableLabel)
        titleLine.addArrangedSubview(balanceLabel)
        transferableContainerView.addSubview(titleLine)
        containerView.addArrangedSubviews(transferableContainerView, separatorView, actionsStackView,
                                          faucetStatusLabel, notesLabel, keyButton)
        containerView.setCustomSpacing(16, after: transferableContainerView)
        containerView.setCustomSpacing(24, after: separatorView)
        containerView.setCustomSpacing(16, after: actionsStackView)
        containerView.setCustomSpacing(8, after: faucetStatusLabel)

        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            containerView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            containerView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            containerView.topAnchor.constraint(equalTo: contentView.topAnchor),

            transferableContainerView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            transferableContainerView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),

            separatorView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            separatorView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            separatorView.heightAnchor.constraint(equalToConstant: 1),

            titleLine.leadingAnchor.constraint(equalTo: transferableContainerView.leadingAnchor),
            titleLine.trailingAnchor.constraint(equalTo: transferableContainerView.trailingAnchor),
            titleLine.topAnchor.constraint(equalTo: transferableContainerView.topAnchor),
            titleLine.bottomAnchor.constraint(equalTo: transferableContainerView.bottomAnchor),

            actionsStackView.heightAnchor.constraint(equalToConstant: 76),

            keyButton.widthAnchor.constraint(lessThanOrEqualTo: separatorView.widthAnchor),
            faucetStatusLabel.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            faucetStatusLabel.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            notesLabel.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            notesLabel.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),

            faucetSpinner.centerXAnchor.constraint(equalTo: faucetButton.button.centerXAnchor),
            faucetSpinner.centerYAnchor.constraint(equalTo: faucetButton.button.centerYAnchor),
        ])
        // The actions never run past the card's row. Where the three captions do not fit beside each other
        // ("テスト用XORを受け取る" or "Check faucet request" on a 375-point phone) the faucet's caption, the long
        // one, gets a little smaller, as a kit button's title does, instead of being cut ("テスト用XORを受け…") or
        // breaking inside a word on a second line. Where they fit, nothing changes.
        actionsStackView.widthAnchor.constraint(lessThanOrEqualTo: separatorView.widthAnchor).isActive = true
        faucetButton.titleLabel.setContentCompressionResistancePriority(.defaultHigh - 1, for: .horizontal)
        faucetButton.titleLabel.sora.numberOfLines = 1
        faucetButton.titleLabel.adjustsFontSizeToFitWidth = true
        faucetButton.titleLabel.minimumScaleFactor = 0.7
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func action(title: String, image: UIImage?, identifier: String, action: NexusBalanceAction) -> AssetActionView {
        let view = AssetActionView()
        // The label may be wider than SORA2's round button ("Get test XOR"):
        // centred, it is shown whole instead of being cut to the circle.
        view.stackView.sora.alignment = .center
        view.titleLabel.sora.text = title
        view.button.sora.leftImage = image
        view.button.sora.horizontalOffset = 16
        view.accessibilityIdentifier = identifier
        view.accessibilityLabel = title
        view.isAccessibilityElement = true
        view.accessibilityTraits = .button
        view.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.item?.actionHandler?(action)
        }
        return view
    }
}

extension NexusBalanceCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? NexusBalanceItem else {
            assertionFailure("Incorect type of item")
            return
        }
        self.item = item
        keyButton.isHidden = item.signingKey == nil
        if let key = item.signingKey {
            var config = UIButton.Configuration.plain()
            config.title = WalletUX.format("Signing key · %@", key.name)
            config.image = UIImage(systemName: "chevron.forward", withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote))
            config.imagePlacement = .trailing
            config.imagePadding = 6
            config.baseForegroundColor = Lit.lacquerText
            config.titleAlignment = .center
            keyButton.configuration = config
            keyButton.accessibilityHint = WalletUX.text("Compare signing keys for this network.")
        }
        // An amount is the title's size and colour on one line, smaller before it is cut; a note is
        // smaller and secondary and may take a second line.
        balanceLabel.sora.font = item.balanceIsAmount ? FontType.headline2 : FontType.textS
        balanceLabel.sora.textColor = item.balanceIsAmount ? .fgPrimary : .fgSecondary
        balanceLabel.sora.numberOfLines = item.balanceIsAmount ? 1 : 0
        // A truncating paragraph style would hold a note to one line whatever numberOfLines says.
        balanceLabel.sora.lineBreakMode = item.balanceIsAmount ? .byTruncatingTail : .byWordWrapping
        balanceLabel.adjustsFontSizeToFitWidth = item.balanceIsAmount
        balanceLabel.sora.text = item.balanceText
        balanceLabel.sora.alignment = localizationManager.isRightToLeft ? .left : .right
        transferableLabel.sora.alignment = localizationManager.isRightToLeft ? .right : .left
        sendButton.sora.isHidden = !item.showsSend
        receiveButton.titleLabel.sora.text = item.receiveTitle
        receiveButton.accessibilityLabel = item.receiveTitle
        if let faucet = item.faucet {
            faucetButton.sora.isHidden = false
            faucetButton.titleLabel.sora.text = faucet.title
            faucetButton.accessibilityLabel = faucet.title
            // A cooldown keeps the action tappable: the tap says when to retry.
            faucetButton.isEnabled = faucet.enabled && !faucet.busy
            faucetButton.alpha = faucet.busy ? 0.5 : 1
            faucet.busy ? faucetSpinner.startAnimating() : faucetSpinner.stopAnimating()
            faucetStatusLabel.sora.text = faucet.message
            faucetStatusLabel.sora.isHidden = faucet.message.isEmpty
        } else {
            faucetButton.sora.isHidden = true
            faucetSpinner.stopAnimating()
            faucetStatusLabel.sora.isHidden = true
        }
        let notes = item.notes.joined(separator: "\n\n")
        notesLabel.sora.text = notes
        notesLabel.sora.isHidden = notes.isEmpty
    }
}

// MARK: - Recent activity card (SORA2's RecentActivityCell)

final class NexusActivityItem: NSObject {
    /// Several movements can have the same transaction hash. Keep each
    /// receipt with the exact row that displays its amount and direction.
    struct Row {
        let content: ActivityContentViewModel
        let details: NexusActivityDetailsViewModel.Model
    }

    let rows: [Row]
    var notice: String?
    /// "Show more", or nil when every transfer is already listed.
    var moreTitle: String?
    var openDetails: ((NexusActivityDetailsViewModel.Model) -> Void)?
    var openMore: (() -> Void)?
    var openNotice: (() -> Void)?

    init(rows: [Row], notice: String? = nil, moreTitle: String? = nil) {
        self.rows = rows
        self.notice = notice
        self.moreTitle = moreTitle
    }
}

extension NexusActivityItem: SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { NexusActivityCell.self }
    var backgroundColor: SoramitsuColor { .custom(uiColor: .clear) }
    var clipsToBounds: Bool { false }
}

/// SORA2's "Recent activity" card with SORA2's activity rows.
final class NexusActivityCell: SoramitsuTableViewCell {
    private var item: NexusActivityItem?
    private let localizationManager = LocalizationManager.shared

    private let titleLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.headline2
        label.sora.textColor = .fgPrimary
        label.sora.text = R.string.localizable.assetDetailsRecentActivity(preferredLanguages: .currentLocale)
        return label
    }()

    private let containerView: SoramitsuView = {
        var view = SoramitsuView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.sora.backgroundColor = .bgSurface
        view.sora.cornerRadius = .max
        return view
    }()

    private let fullStackView: SoramitsuStackView = {
        var view = SoramitsuStackView()
        view.sora.axis = .vertical
        view.sora.distribution = .fill
        return view
    }()

    private lazy var noticeControl: SoramitsuControl = {
        let control = SoramitsuControl()
        control.sora.backgroundColor = .custom(uiColor: .clear)
        control.addSubview(noticeLabel)
        control.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.item?.openNotice?()
        }
        control.accessibilityIdentifier = "nexus.activity.notice"
        return control
    }()

    let noticeLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.font = FontType.paragraphXS
        label.sora.textColor = .fgSecondary
        label.sora.numberOfLines = 0
        label.isUserInteractionEnabled = false
        return label
    }()

    private(set) lazy var moreButton: SoramitsuButton = {
        let button = SoramitsuButton(size: .small, type: .text(.primary))
        button.sora.horizontalOffset = 0
        button.sora.addHandler(for: .touchUpInside) { [weak self] in
            self?.item?.openMore?()
        }
        button.accessibilityIdentifier = "nexus.activity.more"
        return button
    }()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        contentView.addSubview(containerView)
        containerView.addSubview(fullStackView)
        fullStackView.addArrangedSubviews(titleLabel)
        fullStackView.setCustomSpacing(16, after: titleLabel)
        noticeLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            containerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 24),
            containerView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            containerView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            containerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

            fullStackView.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 24),
            fullStackView.centerYAnchor.constraint(equalTo: containerView.centerYAnchor),
            fullStackView.centerXAnchor.constraint(equalTo: containerView.centerXAnchor),
            fullStackView.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 24),

            noticeLabel.leadingAnchor.constraint(equalTo: noticeControl.leadingAnchor),
            noticeLabel.trailingAnchor.constraint(equalTo: noticeControl.trailingAnchor),
            noticeLabel.topAnchor.constraint(equalTo: noticeControl.topAnchor, constant: 8),
            noticeLabel.bottomAnchor.constraint(equalTo: noticeControl.bottomAnchor, constant: -8),

            moreButton.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func update(with item: NexusActivityItem) {
        fullStackView.arrangedSubviews.filter { $0 !== titleLabel }.forEach { subview in
            fullStackView.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        let alignment: NSTextAlignment = localizationManager.isRightToLeft ? .right : .left
        titleLabel.sora.alignment = alignment
        fullStackView.semanticContentAttribute = localizationManager.isRightToLeft ? .forceRightToLeft : .forceLeftToRight

        // Built as SORA2's RecentActivityCell builds its rows.
        let views = item.rows.map { row -> ActivityView in
            let model = row.content
            let view = ActivityView()
            view.isUserInteractionEnabled = true
            if let image = model.firstAssetImageViewModel {
                view.firstCurrencyImageView.sora.picture = .logo(image: image)
            }
            view.firstCurrencyImageView.sora.loadingPlaceholder.type = .none
            view.secondCurrencyImageView.isHidden = true
            view.oneCurrencyImageView.isHidden = false
            view.firstCurrencyHeightContstaint?.constant = 40
            view.titleLabel.sora.text = model.title
            view.titleLabel.sora.loadingPlaceholder.type = .none
            view.subtitleLabel.sora.text = model.subtitle
            view.subtitleLabel.sora.loadingPlaceholder.type = .none
            if let image = model.typeTransactionImage {
                view.transactionTypeImageView.sora.picture = .logo(image: image)
            }
            view.transactionTypeImageView.sora.loadingPlaceholder.type = .none
            view.amountUpLabel.sora.attributedText = model.firstBalanceText
            view.amountUpLabel.sora.loadingPlaceholder.type = .none
            view.amountView.sora.loadingPlaceholder.type = .none
            if let image = model.status.image {
                view.statusImageView.sora.picture = .logo(image: image)
            }
            view.statusImageView.sora.isHidden = model.status.image == nil
            view.accessibilityIdentifier = "nexus.activity.row"
            view.isAccessibilityElement = true
            view.accessibilityTraits = .button
            view.accessibilityLabel = [model.title, model.firstBalanceText.attributedString.string, model.subtitle]
                .filter { !$0.isEmpty }.joined(separator: ", ")
            view.sora.addHandler(for: .touchUpInside) { [weak self, weak view] in
                guard let self, view?.superview === self.fullStackView else { return }
                self.item?.openDetails?(row.details)
            }
            view.isRightToLeft = localizationManager.isRightToLeft
            return view
        }
        fullStackView.addArrangedSubviews(views)
        if let last = views.last {
            fullStackView.setCustomSpacing(8, after: last)
        }
        if let notice = item.notice {
            noticeLabel.sora.text = notice
            noticeLabel.sora.alignment = alignment
            fullStackView.addArrangedSubviews(noticeControl)
            fullStackView.setCustomSpacing(8, after: noticeControl)
        }
        if let moreTitle = item.moreTitle {
            moreButton.sora.attributedText = SoramitsuTextItem(text: moreTitle,
                                                               fontData: FontType.buttonM,
                                                               textColor: .accentPrimary,
                                                               alignment: alignment)
            fullStackView.addArrangedSubviews(moreButton)
        } else {
            // The card ends 24 pt below its last row, as SORA2's does above its button.
            let spacer = SoramitsuView()
            spacer.sora.backgroundColor = .custom(uiColor: .clear)
            spacer.heightAnchor.constraint(equalToConstant: 16).isActive = true
            fullStackView.addArrangedSubviews(spacer)
        }
        setNeedsLayout()
    }
}

extension NexusActivityCell: SoramitsuTableViewCellProtocol {
    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? NexusActivityItem else {
            assertionFailure("Incorect type of item")
            return
        }
        self.item = item
        update(with: item)
    }
}

// MARK: - Transaction details (SORA2's ActivityDetailsViewController)

final class NexusActivityDetailsViewModel {
    struct Model {
        var title: String
        var incoming: Bool
        var amount: String?
        var status: TransactionBase.Status
        var statusText: String
        var date: Date?
        var fee: String?
        var transactionId: String?
        var sender: String?
        var recipient: String?
        var note: String?
    }

    weak var view: ActivityDetailsViewProtocol?
    /// Runs after the screen was closed with its Close button.
    var completion: (() -> Void)?
    private(set) var items: [SoramitsuTableViewItemProtocol] = []
    let model: Model
    private let xorImage: UIImage?
    private let appEventService = AppEventService()
    private let isCurrent: @MainActor () -> Bool
    /// Opens the network's explorer; nil leaves the button out.
    private let openExplorer: (@MainActor () -> Void)?

    private let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = LocalizationManager.shared.dateFormat
        formatter.locale = !LocalizationManager.shared.isArabic ? LocalizationManager.shared.selectedLocale : nil
        return formatter
    }()

    init(model: Model, xorImage: UIImage?,
         isCurrent: @escaping @MainActor () -> Bool = { true },
         openExplorer: (@MainActor () -> Void)? = nil) {
        self.model = model
        self.xorImage = xorImage
        self.isCurrent = isCurrent
        self.openExplorer = openExplorer
    }

    static func transfer(_ item: NexusTransferHistoryItem, account: String) -> Model {
        let outgoing = item.sender == account
        let type: TransferTransaction.TransferType = outgoing ? .outcoming : .incoming
        return Model(
            title: type.detailsTitle, incoming: !outgoing, amount: item.amount.rawValue,
            status: .success, statusText: TransactionBase.Status.success.title,
            date: Date(timeIntervalSince1970: TimeInterval(item.timestampMilliseconds) / 1000),
            fee: nil, transactionId: item.transactionHash,
            sender: item.sender, recipient: item.receiver, note: nil)
    }

    static func pending(_ row: NexusPortfolioPresentationPolicy.PendingRow) -> Model {
        let item = row.transaction
        let isRecovery = row.kind == .assetRecovery
        return Model(
            title: isRecovery ? WalletUX.text("Pending asset recovery")
                : TransferTransaction.TransferType.outcoming.detailsTitle,
            incoming: false,
            amount: isRecovery ? nil : item.amount.rawValue,
            status: NexusSora2Presentation.status(of: item.state),
            statusText: WalletUX.status(item.state),
            date: item.updatedAt,
            fee: isRecovery ? nil : item.fee.rawValue,
            transactionId: item.hash,
            sender: item.sender, recipient: item.receiver,
            note: isRecovery
                ? WalletUX.format("%@ units · Pending asset recovery", item.amount.rawValue) + "\n\n" + WalletUX.statusDetail(item.state)
                : WalletUX.statusDetail(item.state))
    }

    private func detailText(_ text: String, color: SoramitsuColor = .fgPrimary) -> SoramitsuTextItem {
        SoramitsuTextItem(text: text, fontData: FontType.textS, textColor: color, alignment: .right)
    }

    private func makeItems() -> [SoramitsuTableViewItemProtocol] {
        var items: [SoramitsuTableViewItemProtocol] = []

        var headerDetails = [DetailViewModel(
            title: R.string.localizable.walletTxDetailsStatus(preferredLanguages: .currentLocale),
            statusAssetImage: model.status.image,
            seal: model.status.seal,
            assetAmountText: detailText(model.statusText, color: model.status.color))]
        if let date = model.date {
            headerDetails.append(DetailViewModel(
                title: R.string.localizable.transactionDate(preferredLanguages: .currentLocale),
                assetAmountText: detailText(dateFormatter.string(from: date))))
        }
        if let fee = model.fee {
            headerDetails.append(DetailViewModel(
                title: R.string.localizable.networkFee(preferredLanguages: .currentLocale),
                assetAmountText: detailText("\(fee) XOR")))
        }
        let amount = model.amount.map {
            NexusSora2Presentation.amountText($0, incoming: model.incoming, font: FontType.headline3, alignment: .center)
                .attributedString
        } ?? NSAttributedString(string: "")
        let type: TransferTransaction.TransferType = model.incoming ? .incoming : .outcoming
        items.append(HeaderActivityDetailsItem(typeText: model.title,
                                               typeTransactionImage: type.image,
                                               firstAssetImageViewModel: xorImage,
                                               firstBalanceText: amount,
                                               details: headerDetails))
        items.append(SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)))

        var details: [ActivityDetailViewModel] = []
        if let transactionId = model.transactionId, !transactionId.isEmpty {
            details.append(ActivityDetailViewModel(title: WalletUX.text("Transaction ID"), value: transactionId))
        }
        if let recipient = model.recipient {
            details.append(ActivityDetailViewModel(
                title: R.string.localizable.commonRecipient(preferredLanguages: .currentLocale), value: recipient))
        }
        if let sender = model.sender {
            details.append(ActivityDetailViewModel(
                title: R.string.localizable.commonSender(preferredLanguages: .currentLocale), value: sender))
        }
        if !details.isEmpty {
            let detailsItem = ActivityDetailsItem(detailViewModels: details)
            detailsItem.copyToClipboardHander = { [weak self] value in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent() else { return }
                    UIPasteboard.general.string = value
                    NexusSora2Presentation.showCopied(self.appEventService)
                }
            }
            items.append(detailsItem)
            items.append(SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)))
        }
        if let note = model.note {
            items.append(WalletInlineNoticeItem(note))
            items.append(SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)))
        }
        if let openExplorer {
            let title = SoramitsuTextItem(text: WalletUX.text("Open explorer"), fontData: FontType.buttonM,
                                          textColor: .accentTertiary, alignment: .center)
            items.append(SoramitsuButtonItem(title: title, buttonBackgroudColor: .bgSurface, handler: {
                Task { @MainActor in openExplorer() }
            }))
            items.append(SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)))
        }
        let closeTitle = SoramitsuTextItem(text: R.string.localizable.commonClose(preferredLanguages: .currentLocale),
                                           fontData: FontType.buttonM, textColor: .accentTertiary, alignment: .center)
        items.append(SoramitsuButtonItem(title: closeTitle, buttonBackgroudColor: .bgSurface, handler: { [weak self] in
            self?.dismiss()
        }))
        return items
    }
}

extension NexusActivityDetailsViewModel: ActivityDetailsViewModelProtocol {
    func updateContent(completion: ([SoramitsuTableViewItemProtocol]) -> Void) {
        items = makeItems()
        completion(items)
    }

    func dismiss() {
        view?.controller.dismiss(animated: true, completion: completion)
    }
}

// MARK: - Receive (SORA2's ReceiveViewController)

final class NexusReceiveViewModel: ReceiveViewModelProtocol {
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    weak var view: ReceiveViewProtocol?
    let address: String
    let name: String
    let notice: String?
    private let avatar: UIImage?
    private var isCurrent: @MainActor () -> Bool
    private(set) var item: ReceiveItem?

    init(address: String, name: String, notice: String?, avatar: UIImage?,
         isCurrent: @escaping @MainActor () -> Bool) {
        self.address = address
        self.name = name
        self.notice = notice
        self.avatar = avatar
        self.isCurrent = isCurrent
    }

    /// Retained copy and share callbacks must stop working as soon as this
    /// address is replaced, even during the dismissal animation.
    @MainActor
    func invalidateAddress() {
        isCurrent = { false }
    }

    func viewDidLoad() {
        Task { @MainActor [weak self] in
            guard let self, isCurrent() else { return }
            let side = UIScreen.main.bounds.width - 112
            let textOnly = address.count > 160
            let qrImage = textOnly ? nil : NexusSora2Presentation.qrImage(address, side: side)
            let item = ReceiveItem(name: name, address: address, qrImage: qrImage,
                                   avatar: avatar, notice: notice)
            if textOnly {
                item.showFullAddress = { [weak self] in
                    Task { @MainActor [weak self] in self?.showFullAddress() }
                }
            }
            item.shareHandler = { [weak self] in
                Task { @MainActor [weak self] in self?.share(qrImage) }
            }
            item.accountTapHandler = { [weak self] in
                Task { @MainActor [weak self] in self?.copy() }
            }
            self.item = item
            setupItems?([item])
        }
    }

    @MainActor
    func copy() {
        guard isCurrent() else { return }
        UIPasteboard.general.string = address
        view?.didCopyAddress(address)
    }

    @MainActor
    private func showFullAddress() {
        guard isCurrent(), let controller = view?.controller else { return }
        let page = UIViewController()
        page.title = name
        let text = UITextView()
        text.isEditable = false
        text.isSelectable = true
        text.text = address
        text.textContainer.lineBreakMode = .byCharWrapping
        text.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .regular))
        text.adjustsFontForContentSizeCategory = true
        text.textColor = Lit.ink
        text.backgroundColor = .clear
        text.textContainerInset = UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        text.translatesAutoresizingMaskIntoConstraints = false
        page.view.addSubview(text)
        let guide = page.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: guide.topAnchor), text.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            text.leadingAnchor.constraint(equalTo: guide.leadingAnchor), text.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])
        page.addCloseButton()
        NexusSora2Presentation.present(page, from: controller)
    }

    @MainActor
    private func share(_ qrImage: UIImage?) {
        guard isCurrent(), let controller = view?.controller else { return }
        let sources: [Any] = [address] + (qrImage.map { [$0] } ?? [])
        controller.present(UIActivityViewController(activityItems: sources, applicationActivities: nil), animated: true)
    }
}

// MARK: - Recipient (the Send form's recipient card)

final class NexusRecipientSearchViewModel: ContactsViewModelProtocol {
    var setupItems: (([SendRecipientRow]) -> Void)?
    weak var view: ContactsViewProtocol?
    var completion: ((String) -> Void)?
    /// An address of another network the wallet can send on: what the form can do about it.
    var otherNetworkNote: ((String) -> SendRecipientNote?)?
    /// Addresses this wallet sent to on this network, newest first. Who sent it something is not listed.
    var recents: [String] = [] {
        didSet { if recents != oldValue { showMatches() } }
    }
    static let maximumRecentRows = 5

    private let ownAddress: String
    private let isValid: (String) -> Bool
    private let actions = SendRecipientActions()
    // No filter while explaining an own address or offering another network.
    private var pattern: String? = ""
    private(set) var items: [SendRecipientRow] = []

    init(ownAddress: String, isValid: @escaping (String) -> Bool) {
        self.ownAddress = ownAddress
        self.isValid = isValid
    }

    private func showMatches() {
        guard let pattern else { return }
        var seen = Set<String>()
        let matches = recents.filter {
            $0 != ownAddress && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                (pattern.isEmpty || $0.range(of: pattern, options: .caseInsensitive) != nil) &&
                seen.insert($0).inserted
        }
        if matches.isEmpty && !pattern.isEmpty {
            show([.note(SendRecipientNote(
                text: R.string.localizable.addressNotFound1(preferredLanguages: .currentLocale), isError: true))])
        } else {
            show(rows(matches))
        }
    }

    private func rows(_ addresses: [String]) -> [SendRecipientRow] {
        addresses.prefix(Self.maximumRecentRows).map { address in
            .choice(SendRecipientChoice(address: address, name: nil,
                                        image: NexusSora2Presentation.recipientImage) { [weak self] in
                self?.select(address)
            })
        }
    }

    func viewDidLoad() {
        showMatches()
    }

    func search(_ pattern: String) {
        actions.cancelScan()
        let address = Self.address(in: pattern)
        guard !address.isEmpty else {
            self.pattern = ""
            showMatches()
            return
        }
        // A whole valid address is the recipient: there is nothing to pick.
        if isValid(address) {
            select(address)
            return
        }
        if let note = otherNetworkNote?(address) {
            self.pattern = nil
            show([.note(note)])
            return
        }
        self.pattern = address
        showMatches()
    }

    func openQR() {
        guard let controller = view?.controller else { return }
        let scanner = WalletAddressScanner(completion: actions.scan { [weak self] value in
            guard let self else { return }
            let address = Self.address(in: value)
            if self.isValid(address) {
                self.select(address)
            } else {
                (self.view?.controller as? InputAssetAmountViewController)?.recipientCard.setText(address)
            }
        })
        controller.present(UINavigationController(rootViewController: scanner), animated: true)
    }

    /// An address or QR code from before Taira's new addresses still names its owner's key.
    /// The form takes the address that key has now, and shows it in the review.
    private static func address(in text: String) -> String {
        IrohaAddressCodec.current(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func select(_ address: String) {
        actions.cancelScan()
        guard address != ownAddress else {
            pattern = nil
            show([])
            view?.show(error: R.string.localizable.invoiceScanErrorMatch(preferredLanguages: .currentLocale))
            return
        }
        pattern = ""
        showMatches()
        completion?(address)
    }

    private func show(_ items: [SendRecipientRow]) {
        self.items = actions.bind(items)
        setupItems?(self.items)
    }
}

// MARK: - The Send form on these networks

final class NexusInputAmountViewModel: InputAssetAmountViewModelProtocol {
    /// What is known about sending on the network.
    enum Checks: Equatable {
        case checking
        case ready
        /// Sending is off for now, and why.
        case blocked(String)
    }

    weak var view: InputAssetAmountViewController?
    var inputedFirstAmount: Decimal = 0 {
        didSet {
            if inputedFirstAmount != oldValue { view?.show(fee: nil) }
            if !isApplyingPreset { isMaximum = false }
            updateButton()
        }
    }
    private(set) var recipient = ""
    private(set) var balance: String?
    private(set) var checks: Checks
    /// The amount is all of the balance: the review takes the fee off it.
    private(set) var isMaximum = false
    private var isApplyingPreset = false
    var isBusy = false {
        didSet { updateButton() }
    }
    /// Once a send may have reached the network, this screen sends nothing more.
    var isLocked = false {
        didSet { updateButton() }
    }
    var onReview: ((String, String) -> Void)?
    var onRetryChecks: (() -> Void)?
    var recipientSearch: ContactsViewModelProtocol?
    var reportsSteps: Bool { true }
    /// The warning the screen shows, if any.
    private(set) var warning: String?
    private let xorImage: UIImage?

    private let maximumScale: Int

    init(balance: String?, xorImage: UIImage?, networkId: NetworkId) {
        self.maximumScale = NexusAmountPolicy.maximumScale(for: networkId)
        self.balance = balance
        self.checks = balance == nil ? .checking : .ready
        self.xorImage = xorImage
    }

    func viewDidLoad() {
        guard let view else { return }
        view.recipientImage = { _ in NexusSora2Presentation.recipientImage }
        view.updateFirstAsset(symbol: "XOR", image: xorImage)
        view.assetView.sora.assetArrow = nil
        view.updateFirstAsset(fiatText: "")
        showBalance()
        show(recipient: recipient)
        if case let .blocked(reason) = checks { showWarning(reason) }
        updateButton()
    }

    func update(balance: String) {
        self.balance = balance
        showBalance()
        updateButton()
    }

    /// What the network's checks found. A form already filled in stays filled in.
    func set(checks: Checks, balance: String?) {
        let wasBlocked: Bool
        if case .blocked = self.checks { wasBlocked = true } else { wasBlocked = false }
        self.checks = checks
        // A balance read before stays up while it is read again.
        self.balance = balance ?? (checks == .checking ? self.balance : nil)
        showBalance()
        if case let .blocked(reason) = checks {
            showWarning(reason)
        } else if wasBlocked {
            hideWarning()
        }
        updateButton()
    }

    private func showBalance() {
        if let balance {
            view?.updateFirstAsset(balance: SendAmountText.grouped(balance))
        } else {
            view?.updateFirstAsset(balance: checks == .checking ? WalletUX.text("Loading…") : WalletUX.balanceUnavailableText)
        }
    }

    func set(recipient: String) {
        if self.recipient != recipient { view?.show(fee: nil) }
        self.recipient = recipient
        show(recipient: recipient)
        if case .blocked = checks {} else { hideWarning() }
        updateButton()
        if !recipient.isEmpty { view?.focusFirstField() }
    }

    /// Only a lossless parse of the visible field can be reviewed. Remove insignificant
    /// trailing zeros so the network counts only the decimals required by the amount.
    var amountText: String {
        guard let text = view?.assetView.textField.text,
              let amount = Decimal.parseLocalizedAmount(text, locale: .current),
              amount == inputedFirstAmount else { return "" }
        return amount.stringWithPointSeparator
    }

    func choiceBaseAssetButtonTapped() {}

    func clearRecipient() {
        guard !isBusy, !isLocked else { return }
        set(recipient: "")
    }

    func retryChecks() {
        onRetryChecks?()
    }

    func reviewButtonTapped() {
        guard !isBusy, !isLocked, checks == .ready else { return }
        let amount = amountText
        guard !recipient.isEmpty, !amount.isEmpty else {
            showWarning(WalletUX.text("Enter a recipient address and the amount you want to send."))
            return
        }
        guard step == .ready else { return }
        hideWarning()
        view?.show(fee: nil)
        onReview?(recipient, amount)
    }

    func didSelect(variant: Decimal) {
        guard !isBusy, !isLocked, !variant.isNaN, variant > 0, variant <= 1, let balance,
              let total = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX")), total > 0 else { return }
        let value = total * variant
        isApplyingPreset = true
        set(amount: value.rounded(with: maximumScale, mode: .down))
        isApplyingPreset = false
        isMaximum = variant == 1
    }

    func set(amount: Decimal) {
        // Preserve the draft across networks, even when the new network requires fewer decimals.
        view?.assetView.textField.sora.text = amount.transactionInputText
        inputedFirstAmount = amount
    }

    /// The review took the fee off all of the balance: the form shows what will be sent.
    func settleMaximum(amount: String) {
        guard let value = Decimal(string: amount, locale: Locale(identifier: "en_US_POSIX")) else { return }
        isApplyingPreset = true
        set(amount: value)
        isApplyingPreset = false
    }

    func showWarning(_ message: String) {
        warning = message
        view?.updateWarinignView(model: WarningViewModel(
            descriptionText: message, isHidden: false,
            containterBackgroundColor: .statusErrorContainer, contentColor: .statusError))
    }

    func hideWarning() {
        warning = nil
        view?.updateWarinignView(model: WarningViewModel(
            descriptionText: "", isHidden: true,
            containterBackgroundColor: .statusErrorContainer, contentColor: .statusError))
    }

    private func show(recipient: String) {
        view?.updateRecipientView(with: recipient)
    }

    private var exceedsPrecision: Bool {
        !inputedFirstAmount.isNaN && -inputedFirstAmount.exponent > maximumScale
    }

    /// What the form waits for now, in the order a person fills it in.
    var step: SendStep {
        if isBusy { return .reviewing }
        if isLocked { return .balanceUnavailable }
        switch checks {
        case .blocked: return .blocked
        case .checking: return .checking
        case .ready: break
        }
        if recipient.isEmpty { return .needsRecipient }
        if inputedFirstAmount.isNaN || inputedFirstAmount <= 0 { return .needsAmount }
        if exceedsPrecision { return .invalidPrecision }
        guard let balance, let held = Decimal(string: balance, locale: Locale(identifier: "en_US_POSIX")) else {
            return .balanceUnavailable
        }
        return inputedFirstAmount > held ? .notEnough("XOR") : .ready
    }

    private func updateButton() {
        let hint = exceedsPrecision ? WalletUX.decimalLimit(maximumScale) : ""
        view?.updateFirstAsset(fiatText: hint)
        view?.assetView.inputedFiatAmountLabel.sora.textColor = exceedsPrecision ? .statusError : .fgSecondary
        view?.show(step: step)
    }
}

// MARK: - Confirm sending (SORA2's ConfirmViewController)

final class NexusConfirmSendViewModel: ConfirmViewModelProtocol {
    var setupItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    var reloadItems: (([SoramitsuTableViewItemProtocol]) -> Void)?
    weak var view: ConfirmViewProtocol?
    let prepared: NexusPreparedTransfer
    let total: String
    var onConfirm: ((NexusPreparedTransfer) -> Void)?
    private let network: String
    private let xorAsset: AssetInfo?
    private(set) var items: [SoramitsuTableViewItemProtocol] = []
    private(set) var confirmItem: SoramitsuButtonItem?
    private(set) var notice: String?
    var isBusy = false {
        didSet { render() }
    }
    /// A confirmation is used once: after it was tapped, or after the send
    /// failed or may have started, it never sends again.
    private(set) var isUsed = false

    var title: String? { R.string.localizable.confirmSending(preferredLanguages: .currentLocale) }
    var imageName: String? { nil }
    var keepsConfirmInReach: Bool { true }

    init(prepared: NexusPreparedTransfer, total: String, network: String, xorAsset: AssetInfo?) {
        self.prepared = prepared
        self.total = total
        self.network = network
        self.xorAsset = xorAsset
    }

    func viewDidLoad() {
        render()
    }

    func show(notice: String) {
        self.notice = notice
        render()
    }

    func confirm() {
        guard !isBusy, !isUsed else { return }
        isUsed = true
        render()
        onConfirm?(prepared)
    }

    func markUsed() {
        isUsed = true
        render()
    }

    private func detail(_ title: String, _ value: String) -> DetailViewModel {
        DetailViewModel(title: title, assetAmountText: SoramitsuTextItem(text: value, fontData: FontType.textS,
                                                                         textColor: .fgPrimary, alignment: .right))
    }

    private func render() {
        let amount = SendAmountText.grouped(prepared.request.amount.rawValue)
        let review = SendReviewItem(imageViewModel: WalletSvgImageViewModel(reviewing: xorAsset, id: WalletAssetId.xor.rawValue),
                                    symbol: "XOR",
                                    amount: amount,
                                    fiat: "",
                                    recipient: prepared.canonicalReceiver,
                                    recipientImage: NexusSora2Presentation.recipientImage)
        let details = ConfirmDetailsItem(detailViewModels: [
            detail(WalletUX.text("Network"), network),
            detail(R.string.localizable.networkFee(preferredLanguages: .currentLocale), "\(SendAmountText.grouped(prepared.quote.fee.rawValue)) XOR"),
            detail(WalletUX.text("Total including fee"), "\(SendAmountText.grouped(total)) XOR")
        ])
        let enabled = !isBusy && !isUsed
        // The button says what it does.
        let buttonText = SoramitsuTextItem(text: WalletUX.format("Send %@", "\(amount) XOR"),
                                           fontData: FontType.buttonM,
                                           textColor: enabled ? .bgSurface : .fgSecondary,
                                           alignment: .center)
        let button = SoramitsuButtonItem(title: buttonText, isEnable: enabled) { [weak self] in
            self?.confirm()
        }
        confirmItem = button
        var items: [SoramitsuTableViewItemProtocol] = [
            review,
            SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear)),
            details,
            SoramitsuTableViewSpacerItem(space: 16, color: .custom(uiColor: .clear))
        ]
        if let notice {
            items.append(WalletInlineNoticeItem(notice))
        }
        items.append(button)
        self.items = items
        setupItems?(items)
    }
}

// MARK: - Send flow

/// Sends XOR on a network through SORA2's send screens: the form, the review, then how it went. Form and
/// review share one draft; going back from the review drops its quote.
@MainActor
final class NexusSendFlow {
    var onReview: ((String, String) -> Void)?
    var onConfirm: ((NexusPreparedTransfer) -> Void)?
    /// The flow closed after a result: show the network's activity.
    var onActivity: (() -> Void)?

    let network: String
    private let configuration: NexusNetworkConfiguration
    private let ownAddress: String
    private let xorAsset: AssetInfo?
    private let xorImage: UIImage?
    private(set) var completed = false
    private(set) var busy = false
    let amountViewModel: NexusInputAmountViewModel
    let recipientViewModel: NexusRecipientSearchViewModel
    private(set) var amountController: InputAssetAmountViewController?
    private(set) var confirmViewModel: NexusConfirmSendViewModel?
    private(set) var resultViewModel: NexusActivityDetailsViewModel?
    /// The screen a confirmed send is followed on. Nil until Confirm.
    private(set) var statusController: SendStatusViewController?
    private(set) var pendingTransactionID: UUID?
    private(set) weak var container: UIViewController?
    private(set) weak var navigation: UINavigationController?

    /// `balance` nil: the network is still being checked, and the form says so.
    init(network: String, balance: String?, configuration: NexusNetworkConfiguration,
         ownAddress: String, xorAsset: AssetInfo?) {
        self.network = network
        self.configuration = configuration
        self.ownAddress = ownAddress
        self.xorAsset = xorAsset
        let image = NexusSora2Presentation.xorImage(xorAsset)
        self.xorImage = image
        self.amountViewModel = NexusInputAmountViewModel(balance: balance, xorImage: image,
                                                        networkId: configuration.networkId)
        self.recipientViewModel = NexusRecipientSearchViewModel(ownAddress: ownAddress) { address in
            (try? configuration.validate(address: address)) != nil
        }
        amountViewModel.recipientSearch = recipientViewModel
        amountViewModel.onReview = { [weak self] receiver, amount in
            self?.review(receiver: receiver, amount: amount)
        }
        recipientViewModel.completion = { [weak self] address in
            guard let self, !self.busy, !self.completed else { return }
            self.amountViewModel.set(recipient: address)
        }
    }

    var isPresented: Bool { container?.presentingViewController != nil }

    /// Opens the form over the network's page.
    func present(from presenter: UIViewController) {
        let navigation = makeNavigation()
        guard let controller = amountController else { return }
        NexusSora2Presentation.present(controller, from: presenter, navigation: navigation)
        container = navigation.parent
    }

    /// The form in a navigation controller, which the caller keeps.
    func makeNavigation() -> UINavigationController {
        let controller = makeForm()
        let navigation = UINavigationController(rootViewController: controller)
        navigation.addCustomTransitioning()
        self.navigation = navigation
        return navigation
    }

    /// The form alone, for a Send card that shows another network's form as well.
    func makeForm() -> InputAssetAmountViewController {
        let controller = InputAssetAmountViewController(viewModel: amountViewModel)
        amountViewModel.view = controller
        amountController = controller
        return controller
    }

    /// The form now stands in `navigation`, in a card that was opened for it or for another network's form.
    func attach(to navigation: UINavigationController) {
        self.navigation = navigation
        container = navigation.parent
    }

    private func review(receiver: String, amount: String) {
        guard !busy, !completed else { return }
        onReview?(receiver, amount)
    }

    func setBusy(_ busy: Bool) {
        self.busy = busy
        amountViewModel.isBusy = busy
        confirmViewModel?.isBusy = busy
        // A new form can reuse the card while a previous review is finishing.
        if statusController == nil, amountController?.navigationController !== navigation { return }
        container?.isModalInPresentation = busy
        if statusController == nil {
            // Only the form was locked for review. Another screen may now be on top.
            amountController?.navigationItem.rightBarButtonItem?.isEnabled = !busy
            amountController?.navigationItem.hidesBackButton = busy
        }
    }

    /// An error of the draft or the review: the draft stays as it is.
    func showError(_ message: String) {
        setBusy(false)
        if let confirm = confirmViewModel, navigation?.topViewController is ConfirmViewController {
            confirm.show(notice: message)
        } else {
            amountViewModel.showWarning(message)
        }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    /// Nothing was sent: back to the draft, which needs a new review.
    func showUnsentError(_ message: String) {
        setBusy(false)
        amountController?.show(fee: nil)
        returnToDraft()
        amountViewModel.showWarning(message)
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    func showReview(_ transfer: NexusPreparedTransfer) {
        guard let total = WalletUX.total(amount: transfer.request.amount, fee: transfer.quote.fee) else {
            showUnsentError(WalletUX.text("The send total could not be verified. Review a new quote."))
            return
        }
        setBusy(false)
        guard !completed else { return }
        amountViewModel.update(balance: transfer.availableBalance.rawValue)
        if amountViewModel.isMaximum { amountViewModel.settleMaximum(amount: transfer.request.amount.rawValue) }
        amountController?.show(fee: "\(SendAmountText.grouped(transfer.quote.fee.rawValue)) XOR")
        let viewModel = NexusConfirmSendViewModel(prepared: transfer, total: total, network: network, xorAsset: xorAsset)
        viewModel.onConfirm = { [weak self, weak viewModel] prepared in
            guard let self, !self.busy, !self.completed,
                  let viewModel, self.confirmViewModel === viewModel,
                  let controller = viewModel.view?.controller,
                  self.navigation?.topViewController === controller else { return }
            self.onConfirm?(prepared)
        }
        let controller = ConfirmViewController(viewModel: viewModel)
        viewModel.view = controller
        confirmViewModel = viewModel
        amountController?.view.endEditing(true)
        navigation?.pushViewController(controller, animated: true)
        UIAccessibility.post(notification: .screenChanged, argument: controller.view)
    }

    /// Follows the confirmed send on its status screen, which takes the
    /// place of the form and the review: there is nothing to go back to. The
    /// card cannot be pulled away until the transfer has left the phone.
    func showSending(_ prepared: NexusPreparedTransfer) {
        guard statusController == nil, !completed else { return }
        let controller = SendStatusViewController(content: SendStatusContent(
            amount: "\(prepared.request.amount.rawValue) XOR",
            tokenImage: SacredPlanet.image(diameter: 120),
            recipient: prepared.canonicalReceiver))
        controller.onDone = { [weak self] in self?.close() }
        controller.onClose = { [weak self] in self?.close() }
        statusController = controller
        amountController?.view.endEditing(true)
        replaceScreens(with: controller)
        setBusy(true)
        (container as? BlurViewController)?.isClosable = false
        // Pulled away while it is still on its way: the list shows the rest.
        (container as? BlurViewController)?.completionHandler = { [weak self] in self?.onActivity?() }
    }

    /// The send came a step further.
    func show(_ step: NexusSendStep) {
        switch step {
        case .signing:
            statusController?.show(.signing)
        case let .sending(id):
            pendingTransactionID = id
            statusController?.show(.sending)
            // From here on it goes its way whether or not anyone looks.
            releaseCard()
        case .received:
            statusController?.show(.received)
        case .checking:
            statusController?.show(.checking(WalletUX.statusDetail(.submissionUnknown)))
        case let .applied(transaction):
            showResult(transaction)
        }
    }

    private func replaceScreens(with controller: UIViewController) {
        guard let navigation else { return }
        if navigation.viewIfLoaded?.window != nil, SacredSendView.moves {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            navigation.view.layer.add(fade, forKey: "nexus.send.replace")
        }
        navigation.setViewControllers([controller], animated: false)
    }

    private func releaseCard() {
        container?.isModalInPresentation = false
        (container as? BlurViewController)?.isClosable = true
    }

    private func close() {
        container?.dismiss(animated: true) { [weak self] in
            self?.onActivity?()
        }
    }

    func showResult(_ transaction: NexusPendingTransaction) {
        guard !completed else { return }
        setBusy(false)
        if transaction.state == .failedBeforeSubmission {
            showUnsentError(WalletUX.statusDetail(transaction.state))
            return
        }
        finish(with: Self.details(of: transaction), step: Self.statusStep(of: transaction.state))
    }

    /// A send that nobody could find was found after all.
    func showLateEnd(_ transaction: NexusPendingTransaction) {
        guard transaction.id == pendingTransactionID, completed, let statusController,
              statusController.step.isEnd, !statusController.step.isFinal,
              Self.statusStep(of: transaction.state).isFinal
        else { return }
        finish(with: Self.details(of: transaction), step: Self.statusStep(of: transaction.state))
    }

    private static func details(of transaction: NexusPendingTransaction) -> NexusActivityDetailsViewModel.Model {
        let step = statusStep(of: transaction.state)
        return NexusActivityDetailsViewModel.Model(
            // "Sent" is the word for success.
            title: step == .succeeded
                ? TransferTransaction.TransferType.outcoming.detailsTitle : WalletUX.status(transaction.state),
            incoming: false, amount: transaction.amount.rawValue,
            status: NexusSora2Presentation.status(of: transaction.state),
            statusText: WalletUX.status(transaction.state), date: transaction.updatedAt,
            fee: transaction.fee.rawValue, transactionId: transaction.hash,
            sender: transaction.sender, recipient: transaction.receiver,
            note: WalletUX.statusDetail(transaction.state))
    }

    private static func statusStep(of state: NexusPendingState) -> SendStatusStep {
        switch state {
        case .committedPendingReconciliation, .committed: return .succeeded
        case .rejected, .failedBeforeSubmission: return .rejected(WalletUX.statusDetail(state))
        case .expired: return .expired(WalletUX.statusDetail(state))
        case .signing, .submitting, .submissionUnknown, .submitted, .approved:
            return .unknown(WalletUX.statusDetail(state))
        }
    }

    /// The send may already be processing: only its activity is offered.
    func showUncertainSubmission(_ message: String) {
        guard !completed else { return }
        setBusy(false)
        let prepared = confirmViewModel?.prepared
        finish(with: NexusActivityDetailsViewModel.Model(
            title: WalletUX.status(.submissionUnknown),
            incoming: false, amount: prepared?.request.amount.rawValue,
            status: .pending, statusText: WalletUX.status(.submissionUnknown), date: Date(),
            fee: prepared?.quote.fee.rawValue, transactionId: nil,
            sender: nil, recipient: prepared?.canonicalReceiver,
            note: message),
            step: .unknown(message))
    }

    /// The status screen shows how it ended, and keeps the transaction's
    /// details one tap away. A flow without one shows them at once.
    private func finish(with model: NexusActivityDetailsViewModel.Model, step: SendStatusStep) {
        completed = true
        amountViewModel.isLocked = true
        confirmViewModel?.markUsed()
        let viewModel = NexusActivityDetailsViewModel(model: model, xorImage: xorImage)
        resultViewModel = viewModel
        if let statusController {
            statusController.onDetails = { [weak self, weak statusController] in
                guard let self, let statusController else { return }
                let details = ActivityDetailsViewController(viewModel: viewModel)
                viewModel.view = details
                NexusSora2Presentation.presentDetails(details, from: statusController)
            }
            statusController.show(step)
            return
        }
        viewModel.completion = { [weak self] in self?.close() }
        let controller = ActivityDetailsViewController(viewModel: viewModel)
        viewModel.view = controller
        if let top = navigation?.topViewController {
            NexusSora2Presentation.presentDetails(controller, from: top, whenPulledDown: viewModel.completion)
        }
        UIAccessibility.post(notification: .screenChanged, argument: controller.view)
    }

    private func returnToDraft() {
        guard !completed else { return }
        confirmViewModel?.markUsed()
        confirmViewModel = nil
        if statusController != nil, let amountController {
            statusController = nil
            replaceScreens(with: amountController)
            releaseCard()
            return
        }
        if let amountController, navigation?.topViewController !== amountController {
            navigation?.popToViewController(amountController, animated: true)
        }
    }
}
