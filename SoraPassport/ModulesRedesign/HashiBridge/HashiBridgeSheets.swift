// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// The tokens HASHI has registered, searchable by symbol or name.
final class HashiBridgeTokenPickerViewController: WalletTableViewController, UISearchResultsUpdating {
    private let options: [HashiBridgeTokenOption]
    private var visible: [HashiBridgeTokenOption]
    private let onSelect: (HashiBridgeTokenOption) -> Void
    private let search = UISearchController(searchResultsController: nil)

    init(options: [HashiBridgeTokenOption], onSelect: @escaping (HashiBridgeTokenOption) -> Void) {
        self.options = options
        visible = options
        self.onSelect = onSelect
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = HashiBridgeL10n.chooseToken
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "token")
    }

    func updateSearchResults(for searchController: UISearchController) {
        let query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        visible = query.isEmpty ? options : options.filter {
            $0.symbol.lowercased().contains(query) || $0.name.lowercased().contains(query)
        }
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { visible.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "token", for: indexPath)
        let option = visible[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = option.symbol
        content.secondaryText = option.name
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "hashi.token." + option.symbol
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let option = visible[indexPath.row]
        dismiss(animated: true) { [onSelect] in onSelect(option) }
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
