// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraKeystore
import SoraUIKit
import UIKit

/// The selected wallet's network accounts that this build and the user's
/// settings show: SORA2 always, SORA Nexus with the Nexus portfolio, Taira
/// also with the Taira switch. The same gates as the Networks screen.
@MainActor
enum WalletNetworkAccounts {
    static func selectedWallet() -> [NetworkAccount] {
        let settings = SettingsManager.shared
        guard
            let walletId = SelectedWalletSettings.shared.currentAccount?.address,
            let snapshot = try? WalletNetworkStore().load(),
            snapshot.wallets.contains(where: { $0.id == walletId })
        else {
            return []
        }
        return snapshot.accounts.filter { account in
            guard account.walletId == walletId else {
                return false
            }
            switch account.networkId {
            case .sora2:
                return true
            case .minamoto:
                return settings.nexusEnabled
            case .taira:
                return settings.nexusEnabled && settings.isTairaEnabled &&
                    NexusNetworkAdmissionPolicy.current.isTairaAdmitted
            }
        }
    }

    /// Whether this wallet can start a send on `networkId` now. SORA2's own
    /// send flow checks the account itself.
    static func canSend(on networkId: NetworkId) -> Bool {
        guard networkId != .sora2 else {
            return true
        }
        let settings = SettingsManager.shared
        let access = NexusPortfolioPresentationPolicy.networkDetailAccess(
            networkId: networkId,
            nexusEnabled: settings.nexusEnabled,
            tairaEnabled: settings.isTairaEnabled,
            tairaAdmitted: NexusNetworkAdmissionPolicy.current.isTairaAdmitted,
            mutationCoordinatorAvailable: NexusTransactionRuntime.shared.coordinator != nil
        )
        return access.mutationSurfaceAvailable && settings.nexusSendsEnabled(for: networkId)
    }

    nonisolated static func shortAddress(_ value: String) -> String {
        guard value.count > 24 else {
            return value
        }
        return "\(value.prefix(10))…\(value.suffix(8))"
    }
}

/// "Main", "Testnet" or "Coming soon" next to a network's name.
final class WalletNetworkTagView: UIView {
    private let label = UILabel()

    init(networkTag: WalletNetworkTag) {
        super.init(frame: .zero)
        let color: UIColor
        switch networkTag {
        case .main:
            color = WalletUX.accent
        case .testnet:
            color = PortfolioTheme.warning
        case .comingSoon:
            color = WalletUX.secondary
        }
        label.text = networkTag.title
        label.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .semibold))
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = color.withAlphaComponent(0.14)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
        isAccessibilityElement = true
        accessibilityLabel = networkTag.title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    /// Accessory views are laid out by frame, not by constraints.
    func sizeToContent() {
        frame.size = systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }
}

/// The main network comes first. A network that has not launched yet can
/// still offer its address, but has no balance to display.
struct WalletNetworkChoiceRow: Equatable {
    let choice: WalletNetworkChoice
    var title: String { choice.network.name }
    var address: String { WalletNetworkAccounts.shortAddress(choice.account.address) }
    var balance: String? { choice.network.isLive ? choice.balance.map { "\($0) XOR" } : nil }
    var reason: String? { choice.network.isLive ? choice.unavailableReason : nil }
    var tag: WalletNetworkTag? { choice.tag }
    var isAvailable: Bool { choice.isAvailable }
    var identifier: String { "wallet.network-choice.\(choice.network.id.rawValue)" }

    init(_ choice: WalletNetworkChoice) {
        self.choice = choice
    }
}

final class WalletNetworkChoicesItem: NSObject {
    let rows: [WalletNetworkChoiceRow]
    let footer: String
    var onPick: ((WalletNetworkChoiceRow) -> Void)?

    init(rows: [WalletNetworkChoiceRow], footer: String) {
        self.rows = rows
        self.footer = footer
    }
}

extension WalletNetworkChoicesItem: SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { WalletNetworkChoicesCell.self }
    var backgroundColor: SoramitsuColor { .custom(uiColor: .clear) }
}

final class WalletNetworkChoiceControl: UIControl {
    let name = UILabel()
    let tagLabel = UILabel()
    let balance = UILabel()
    let address = UILabel()
    let reason = UILabel()
    let badge = UIImageView()
    private let header = UIStackView()
    private let spacer = UIView()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.forward"))

    init(_ row: WalletNetworkChoiceRow) {
        super.init(frame: .zero)
        badge.image = PortfolioBadges.network(PortfolioNetwork(row.choice.network.id), size: 36)
        badge.contentMode = .scaleAspectFit
        chevron.contentMode = .scaleAspectFit
        chevron.tintColor = Lit.inkTertiary
        chevron.isHidden = !row.isAvailable
        name.text = row.title
        tagLabel.text = row.tag?.title
        balance.text = row.balance
        address.text = row.address
        address.semanticContentAttribute = .forceLeftToRight
        reason.text = row.reason
        func style(
            _ label: UILabel, _ font: UIFont, _ textStyle: UIFont.TextStyle, _ color: UIColor, maximum: CGFloat = 24
        ) {
            label.font = UIFontMetrics(forTextStyle: textStyle).scaledFont(for: font, maximumPointSize: maximum)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = color
            label.numberOfLines = 0
            label.lineBreakMode = .byWordWrapping
            label.isHidden = label.text?.isEmpty != false
        }
        style(name, FontType.textBoldM.font, .body, WalletUX.foreground, maximum: 28)
        let color = row.tag == .testnet ? PortfolioTheme.warning : row.tag == .main ? Lit.lacquerText : WalletUX.secondary
        style(tagLabel, FontType.textBoldXS.font, .caption1, color)
        style(balance, FontType.textBoldS.font, .subheadline, WalletUX.foreground, maximum: 28)
        style(address, .monospacedSystemFont(ofSize: 13, weight: .regular), .footnote, WalletUX.secondary, maximum: 21)
        style(reason, FontType.textS.font, .footnote, WalletUX.secondary)
        address.lineBreakMode = .byCharWrapping
        balance.lineBreakMode = .byCharWrapping

        [name, tagLabel, spacer, balance].forEach(header.addArrangedSubview)
        let text = UIStackView(arrangedSubviews: [header, address, reason])
        text.axis = .vertical
        text.spacing = 4
        let line = UIStackView(arrangedSubviews: [badge, text, chevron])
        line.alignment = .center
        line.spacing = 12
        line.isUserInteractionEnabled = false
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        chevron.widthAnchor.constraint(equalToConstant: 12).isActive = row.isAvailable
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 36), badge.heightAnchor.constraint(equalToConstant: 36),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.topAnchor.constraint(equalTo: topAnchor, constant: 15),
            line.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -15)
        ])
        isEnabled = row.isAvailable
        isAccessibilityElement = true
        accessibilityIdentifier = row.identifier
        accessibilityTraits = row.isAvailable ? .button : [.button, .notEnabled]
        accessibilityLabel = [row.title, row.tag?.title].compactMap { $0 }.joined(separator: ", ")
        accessibilityValue = [row.balance.map(AmountThreshold.spoken), row.choice.account.address, row.reason]
            .compactMap { $0 }.joined(separator: ", ")
        arrange(for: 0)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? Lit.ink.withAlphaComponent(0.05) : .clear }
    }

    /// Reserve the badge and disclosure arrow first. A long balance or a
    /// localized tag moves to its own line instead of truncating the name.
    func arrange(for width: CGFloat) {
        let room = max(0, width - 48 - (chevron.isHidden ? 0 : 24))
        let labels = [name, tagLabel, balance].filter { !$0.isHidden }
        let widths = labels.map { label in
            ceil(((label.text ?? "") as NSString).size(withAttributes: [.font: label.font as Any]).width)
        }
        let stacked = name.font.pointSize >= 24 || widths.reduce(0, +) + CGFloat(labels.count) * 6 > room
        // Give multiline labels a stable wrapping width before the table
        // measures them. A stacked header can still have single-line values.
        for (label, textWidth) in zip(labels, widths) {
            let wraps = textWidth > room
            label.numberOfLines = wraps ? 0 : 1
            label.preferredMaxLayoutWidth = wraps ? room : 0
        }
        address.preferredMaxLayoutWidth = room
        reason.preferredMaxLayoutWidth = room
        balance.textAlignment = stacked ? .natural : .right
        let axis: NSLayoutConstraint.Axis = stacked ? .vertical : .horizontal
        let alignment: UIStackView.Alignment = stacked ? .fill : .firstBaseline
        let spacing: CGFloat = stacked ? 3 : 6
        if header.axis != axis {
            header.rearranging {
                header.axis = axis
                header.alignment = alignment
                header.spacing = spacing
            }
        } else {
            header.alignment = alignment
            header.spacing = spacing
        }
        spacer.isHidden = stacked
    }
}

final class WalletNetworkChoicesCell: SoramitsuTableViewCell, SoramitsuTableViewCellProtocol {
    private let stackView = UIStackView()
    private let footerLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let card = SoramitsuView()
        card.sora.material = .glass
        card.sora.cornerRadius = .max
        card.layer.cornerCurve = .continuous
        card.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(card)
        stackView.axis = .vertical
        stackView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stackView)
        footerLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: FontType.textS.font, maximumPointSize: 24)
        footerLabel.adjustsFontForContentSizeCategory = true
        footerLabel.textColor = WalletUX.secondary
        footerLabel.numberOfLines = 0
        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(footerLabel)
        let bottom = footerLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16)
        bottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            stackView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stackView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stackView.topAnchor.constraint(equalTo: card.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            footerLabel.leadingAnchor.constraint(equalTo: stackView.leadingAnchor),
            footerLabel.trailingAnchor.constraint(equalTo: stackView.trailingAnchor),
            footerLabel.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 12), bottom
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func willMeasure(forWidth width: CGFloat) {
        footerLabel.preferredMaxLayoutWidth = max(0, width - 64)
        for case let control as WalletNetworkChoiceControl in stackView.arrangedSubviews {
            control.arrange(for: width - 64)
        }
    }

    func set(item: SoramitsuTableViewItemProtocol, context: SoramitsuTableViewContext?) {
        guard let item = item as? WalletNetworkChoicesItem else { return }
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, row) in item.rows.enumerated() {
            if index > 0 {
                let rule = UIView()
                rule.backgroundColor = Lit.rule
                rule.heightAnchor.constraint(equalToConstant: 1).isActive = true
                stackView.addArrangedSubview(rule)
            }
            let control = WalletNetworkChoiceControl(row)
            control.addAction(UIAction { [weak item] _ in
                guard row.isAvailable else { return }
                item?.onPick?(row)
            }, for: .touchUpInside)
            stackView.addArrangedSubview(control)
        }
        footerLabel.text = item.footer
        willMeasure(forWidth: bounds.width)
    }
}

@MainActor
final class WalletNetworkPickerViewController: SoramitsuViewController {
    private let choices: [WalletNetworkChoice]
    private var isPicking = false
    private let onPick: @MainActor (WalletNetworkChoice) -> Void
    private(set) var item: WalletNetworkChoicesItem?

    private(set) lazy var tableView: SoramitsuTableView = {
        let tableView = SoramitsuTableView()
        tableView.sora.backgroundColor = .custom(uiColor: .clear)
        tableView.sora.estimatedRowHeight = UITableView.automaticDimension
        tableView.sora.context = SoramitsuTableViewContext(scrollView: tableView, viewController: self)
        tableView.sectionHeaderHeight = .zero
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 30, right: 0)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        return tableView
    }()

    init(
        choices: [WalletNetworkChoice],
        onPick: @escaping @MainActor (WalletNetworkChoice) -> Void
    ) {
        self.choices = choices
        self.onPick = onPick
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    static func present(
        choices: [WalletNetworkChoice],
        from source: UIViewController,
        onPick: @escaping @MainActor (WalletNetworkChoice) -> Void
    ) {
        let picker = WalletNetworkPickerViewController(choices: choices, onPick: onPick)
        let navigation = UINavigationController(rootViewController: picker)
        navigation.addCustomTransitioning()
        NexusSora2Presentation.present(picker, from: source, navigation: navigation)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = WalletUX.text("Receive on")
        navigationItem.title = title
        addCloseButton()
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        view.addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        tableView.accessibilityIdentifier = "wallet.network-picker.receive"
        let item = WalletNetworkChoicesItem(
            rows: choices.map(WalletNetworkChoiceRow.init),
            footer: WalletUX.text("Each network has its own address. Share the address of the network the sender uses."))
        item.onPick = { [weak self] row in self?.pick(row.choice) }
        self.item = item
        tableView.sora.sections = [SoramitsuTableViewSection(rows: [item])]
    }

    func pick(_ choice: WalletNetworkChoice) {
        guard !isPicking, choice.isAvailable, choices.contains(choice) else { return }
        isPicking = true
        let onPick = onPick
        dismiss(animated: true) {
            Task { @MainActor in onPick(choice) }
        }
    }
}
