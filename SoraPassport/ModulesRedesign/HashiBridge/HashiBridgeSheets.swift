// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

enum HashiBridgeTokenList {
    case loading
    case loaded([HashiBridgeTokenOption])
    case failed

    var options: [HashiBridgeTokenOption] {
        if case let .loaded(options) = self { return options }
        return []
    }

    var message: String? {
        switch self {
        case .loading: return WalletUX.text("Loading…")
        case .failed: return HashiBridgeL10n.unreachable
        case let .loaded(options): return options.isEmpty ? WalletUX.text("No tokens available") : nil
        }
    }
}

/// A token HASHI can bridge: its logo as the coin Home shows, then its symbol and name.
final class HashiBridgeTokenCell: UITableViewCell {
    static let logoSize: CGFloat = 40
    private static let margin: CGFloat = 16
    private static let spacing: CGFloat = 12

    private(set) var assetId: String?
    private let logo = PortfolioTokenIconView(size: HashiBridgeTokenCell.logoSize)
    private let symbolLabel = HashiBridgeUI.label()
    private let nameLabel = HashiBridgeUI.label("", FontType.textS, .subheadline, color: PortfolioTheme.textSecondary)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let row = HashiBridgeUI.stack([logo, HashiBridgeUI.stack([symbolLabel, nameLabel], spacing: 2)],
                                      axis: .horizontal, spacing: Self.spacing, alignment: .center)
        contentView.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.margin),
            row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Self.margin),
            row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 10),
            row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -10)
        ])
        // The line between two rows starts under the text, not under the logo.
        separatorInset.left = Self.margin + Self.logoSize + Self.spacing
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Until its logo is drawn the row keeps the logo's place empty, never another token's logo.
    func show(_ option: HashiBridgeTokenOption, logoDrawn: Bool) {
        assetId = option.assetId
        symbolLabel.text = option.symbol
        nameLabel.text = option.name
        accessibilityIdentifier = "hashi.token." + option.symbol
        accessibilityLabel = option.symbol + ", " + option.name
        logo.alpha = logoDrawn ? 1 : 0
        if logoDrawn { logo.configure(.token(id: option.assetId, symbol: option.symbol, icon: option.icon)) }
    }
}

/// The tokens HASHI has registered, searchable by symbol or name.
final class HashiBridgeTokenPickerViewController: WalletTableViewController, UISearchResultsUpdating {
    var list: HashiBridgeTokenList {
        didSet { if isViewLoaded { updateSearchResults(for: search) } }
    }
    private var visible: [HashiBridgeTokenOption] = []
    /// Drawing an SVG logo can take longer than a frame, so it never happens while the list scrolls:
    /// rows have theirs drawn on this queue, and these tokens' logos are ready.
    private static let logoQueue = DispatchQueue(label: "sora.hashi.token-logos", qos: .userInitiated)
    private var drawnLogos: Set<String> = []
    private let onSelect: (HashiBridgeTokenOption) -> Void
    private let search = UISearchController(searchResultsController: nil)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let message = HashiBridgeUI.label()
    private let retry: UIButton

    init(list: HashiBridgeTokenList, onRetry: @escaping () -> Void, onSelect: @escaping (HashiBridgeTokenOption) -> Void) {
        self.list = list
        retry = WalletUX.button("Retry", action: onRetry)
        self.onSelect = onSelect
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = HashiBridgeL10n.chooseToken
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.presentingViewController?.dismiss(animated: true)
        })
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        tableView.register(HashiBridgeTokenCell.self, forCellReuseIdentifier: "token")
        message.textAlignment = .center
        retry.accessibilityIdentifier = "hashi.tokens.retry"
        let status = HashiBridgeUI.stack([spinner, message, retry], spacing: 16, alignment: .center)
        let background = UIView()
        background.addSubview(status)
        tableView.backgroundView = background
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: background.layoutMarginsGuide.leadingAnchor, constant: 16),
            status.trailingAnchor.constraint(equalTo: background.layoutMarginsGuide.trailingAnchor, constant: -16),
            status.centerYAnchor.constraint(equalTo: background.safeAreaLayoutGuide.centerYAnchor)
        ])
        updateSearchResults(for: search)
    }

    func updateSearchResults(for searchController: UISearchController) {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let options = list.options
        visible = query.isEmpty ? options : options.filter {
            $0.symbol.lowercased().contains(query) || $0.name.lowercased().contains(query)
        }
        if case .loading = list {
            spinner.startAnimating()
            message.accessibilityIdentifier = "hashi.tokens.loading"
            retry.isHidden = true
        } else {
            spinner.stopAnimating()
            message.accessibilityIdentifier = "hashi.tokens.message"
            retry.isHidden = !options.isEmpty
        }
        message.text = list.message ?? R.string.localizable.searchEmptyState(preferredLanguages: .currentLocale)
        tableView.backgroundView?.isHidden = !visible.isEmpty
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visible.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "token", for: indexPath)
        guard let cell = cell as? HashiBridgeTokenCell else { return cell }
        let option = visible[indexPath.row]
        let drawn = drawnLogos.contains(option.assetId)
        cell.show(option, logoDrawn: drawn)
        if !drawn { drawLogo(of: option, for: cell) }
        return cell
    }

    private func drawLogo(of option: HashiBridgeTokenOption, for cell: HashiBridgeTokenCell) {
        Self.logoQueue.async { [weak self, weak cell] in
            _ = PortfolioIconCache.image(for: option.icon, size: HashiBridgeTokenCell.logoSize)
            DispatchQueue.main.async {
                self?.drawnLogos.insert(option.assetId)
                // The row may show another token by now.
                guard let cell, cell.assetId == option.assetId else { return }
                cell.show(option, logoDrawn: true)
            }
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let option = visible[indexPath.row]
        // While searching, dismissing from the table closes just the search controller.
        presentingViewController?.dismiss(animated: true) { [onSelect] in onSelect(option) }
    }
}

/// The last look before the PIN: what leaves, where it goes, what it costs.
final class HashiBridgeConfirmViewController: UIViewController {
    private let sheetTitle: String
    private let heading: String
    private let rows: [(String, String)]
    private let warning: String?
    private let confirmEnabled: Bool
    private let onConfirm: () -> Void

    init(title: String = HashiBridgeL10n.confirmTitle, heading: String, rows: [(String, String)], warning: String? = nil,
         confirmEnabled: Bool = true, onConfirm: @escaping () -> Void) {
        sheetTitle = title
        self.heading = heading
        self.rows = rows
        self.warning = warning
        self.confirmEnabled = confirmEnabled
        self.onConfirm = onConfirm
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = LitSheetGlassView.detents([.medium(), .large()])
            sheet.preferredCornerRadius = LitSheetGlassView.sheetRadius
            sheet.prefersGrabberVisible = true
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        LitSheetGlassView.lay(in: view)
        view.accessibilityIdentifier = "hashi.confirm.sheet"
        let title = HashiBridgeUI.label(sheetTitle, FontType.headline1, .title2)
        title.accessibilityTraits = .header
        let subtitle = HashiBridgeUI.label(heading, FontType.textBoldS, .subheadline, color: Lit.lacquerText)
        let details = HashiBridgeUI.stack(rows.map { HashiBridgeUI.row($0.0, $0.1) }, spacing: 10)
        let confirm = WalletUX.button(HashiBridgeL10n.confirm, primary: true) { [weak self] in
            guard let self else { return }
            let action = self.onConfirm
            self.dismiss(animated: true) { action() }
        }
        confirm.accessibilityIdentifier = "hashi.confirm"
        confirm.isEnabled = confirmEnabled
        var views: [UIView] = [title, subtitle, HashiBridgeUI.card(details)]
        if let warning {
            let label = HashiBridgeUI.label(warning, FontType.textS, .footnote, color: Lit.lacquerText)
            label.accessibilityIdentifier = "hashi.confirm.warning"
            views.append(label)
        }
        views.append(confirm)
        // The sheet scrolls: at the largest text sizes its rows are taller than a medium sheet.
        let content = HashiBridgeUI.stack(views, spacing: 16)
        content.isLayoutMarginsRelativeArrangement = true
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 28, leading: 16, bottom: 16, trailing: 16)
        let scroll = UIScrollView()
        scroll.alwaysBounceVertical = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.frameLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.frameLayoutGuide.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor)
        ])
    }
}
