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

final class ProductListViewController: SoramitsuViewController {

    private let searchController = UISearchController(searchResultsController: nil)
    private var lastQuery = ""

    private lazy var tableView: SoramitsuTableView = {
        let tableView = SoramitsuTableView(type: .plain)
        tableView.sora.backgroundColor = .custom(uiColor: Lit.milk)
        tableView.layer.borderWidth = 1
        tableView.layer.borderColor = UIColor.white.withAlphaComponent(0.8).cgColor
        tableView.sectionHeaderHeight = 0
        tableView.sora.cornerMask = .all
        tableView.sora.cornerRadius = .extraLarge
        tableView.sora.estimatedRowHeight = UITableView.automaticDimension
        tableView.sectionHeaderHeight = .zero
        tableView.keyboardDismissMode = .onDrag
        if viewModel.mode == .selection {
            tableView.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0)
            tableView.sora.estimatedRowHeight = 66
            tableView.separatorStyle = .singleLine
            tableView.separatorColor = Lit.rule
            tableView.separatorInset = UIEdgeInsets(top: 0, left: 64, bottom: 0, right: 16)
            tableView.tableFooterView = UIView()
        } else {
            tableView.contentInset = UIEdgeInsets(top: 16, left: 0, bottom: 16, right: 0)
        }
        tableView.scrollViewDelegate = self
        return tableView
    }()
    
    private lazy var emptyStateLabel: SoramitsuLabel = {
        let label = SoramitsuLabel()
        label.sora.attributedText = SoramitsuTextItem(text: R.string.localizable.searchEmptyState(preferredLanguages: .currentLocale),
                                                      fontData: FontType.textM,
                                                      textColor: .fgPrimary,
                                                      alignment: .center)
        label.sora.numberOfLines = 0
        label.sora.isHidden = true
        return label
    }()

    private lazy var clearSearchButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle(WalletUX.text("Clear search"), for: .normal)
        button.titleLabel?.font = WalletUX.buttonFont
        button.tintColor = Lit.lacquerText
        button.addTarget(self, action: #selector(clearSearch), for: .touchUpInside)
        let tapHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        tapHeight.priority = .defaultHigh
        tapHeight.isActive = true
        button.isHidden = true
        return button
    }()

    private lazy var emptyState = UIStackView(arrangedSubviews: [emptyStateLabel, clearSearchButton])

    var viewModel: Produtable

    init(viewModel: Produtable) {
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

        searchController.searchBar.placeholder = viewModel.searchBarPlaceholder
        searchController.searchResultsUpdater = self
        searchController.delegate = self
        searchController.obscuresBackgroundDuringPresentation = false
        if viewModel.mode == .selection {
            definesPresentationContext = true
            searchController.searchBar.autocorrectionType = .no
            searchController.searchBar.autocapitalizationType = .none
            searchController.searchBar.spellCheckingType = .no
        }

        navigationItem.searchController = searchController
        navigationItem.hidesSearchBarWhenScrolling = false

        navigationItem.title = viewModel.navigationTitle

        viewModel.reloadItems = { [weak self] item in
            UIView.performWithoutAnimation {
                self?.tableView.reloadItems(items: item)
            }
        }

        viewModel.setupItems = { [weak self] items in
            // Keep the tappable rows in sync with each search edit.
            if Thread.isMainThread, self?.viewModel.mode == .selection {
                self?.show(items)
            } else {
                DispatchQueue.main.async { self?.show(items) }
            }
        }

        viewModel.setupNavigationBar = { [weak self] mode in
            guard let self = self else {
                return
            }
                
            self.navigationItem.rightBarButtonItem = mode == .edit ? nil : UIBarButtonItem(image: R.image.wallet.cross(),
                                                                                           style: .plain,
                                                                                           target: self,
                                                                                          action: #selector(self.crossButtonTapped))
            self.navigationItem.rightBarButtonItem?.accessibilityLabel = R.string.localizable.commonClose(preferredLanguages: .currentLocale)

            if mode == .edit || mode == .view {
                let button = UIBarButtonItem(title: mode == .edit ? R.string.localizable.commonDone(preferredLanguages: .currentLocale) : R.string.localizable.commonEdit(preferredLanguages: .currentLocale),
                                             style: .plain,
                                             target: self,
                                             action: mode == .edit ? #selector(self.doneTapped) : #selector(self.editTapped) )
                // Styled by the bar appearance (`NeonChrome`): no red text on bars.
                self.navigationItem.leftBarButtonItem = button
            } else {
                self.navigationItem.leftBarButtonItem = nil
            }
        }
        
        viewModel.dismiss = { [weak self] isNeedForce in
            DispatchQueue.main.async {
                if self?.presentedViewController == nil || isNeedForce {
                    guard let self else { return }
                    let presenter = self.presentingViewController
                    self.searchController.isActive = false
                    (presenter ?? self).dismiss(animated: true)
                }
            }
        }
        
        viewModel.viewDidLoad()
    }

    @objc
    func editTapped() {
        viewModel.mode = .edit
        tableView.dragInteractionEnabled = true
    }

    @objc
    func doneTapped() {
        viewModel.mode = .view
        tableView.dragInteractionEnabled = false
    }
    
    @objc
    func crossButtonTapped() {
        viewModel.viewdismissed()
        self.dismiss(animated: true)
    }

    private func setupView() {
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        view.addSubview(tableView)
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        emptyState.axis = .vertical
        view.addSubview(emptyState)
    }

    private func show(_ items: [SoramitsuTableViewItemProtocol]) {
        UIView.performWithoutAnimation {
            tableView.sora.sections = [SoramitsuTableViewSection(rows: items)]
            updateEmptyState(hasRows: !items.isEmpty)
            if viewModel.mode == .selection, lastQuery != viewModel.searchText {
                lastQuery = viewModel.searchText
                tableView.setContentOffset(CGPoint(x: 0, y: -tableView.adjustedContentInset.top), animated: false)
            }
        }
    }

    private func updateEmptyState(hasRows: Bool) {
        let picking = viewModel.mode == .selection
        let filtering = viewModel.isActiveSearch && !viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        emptyStateLabel.sora.isHidden = hasRows || (!picking && !viewModel.isActiveSearch)
        clearSearchButton.isHidden = hasRows || !picking || !filtering
        if picking && !hasRows {
            emptyStateLabel.sora.attributedText = SoramitsuTextItem(
                text: filtering ? R.string.localizable.searchEmptyState(preferredLanguages: .currentLocale)
                                : WalletUX.text("No tokens available"),
                fontData: FontType.textM, textColor: .fgPrimary, alignment: .center)
        }
    }

    @objc private func clearSearch() {
        searchController.searchBar.text = ""
        viewModel.searchText = ""
        searchController.searchBar.becomeFirstResponder()
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            // The list is a card: it stands in the content column (on an iPad it ran from edge to edge
            // with its rows in the middle of it).
            tableView.leadingAnchor.constraint(equalTo: view.litColumnGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.litColumnGuide.trailingAnchor),
            // It ends at the keyboard while a search is typed: under the keyboard its last rows could not
            // be scrolled into view. With no keyboard the guide's top is the safe area's bottom.
            tableView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),

            emptyState.leadingAnchor.constraint(equalTo: tableView.leadingAnchor, constant: 16),
            emptyState.trailingAnchor.constraint(equalTo: tableView.trailingAnchor, constant: -16),
            emptyState.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
        ])
    }
}

extension ProductListViewController: UISearchResultsUpdating {
    func updateSearchResults(for searchController: UISearchController) {
        viewModel.searchText = searchController.searchBar.text ?? ""
    }
}

extension ProductListViewController: UISearchControllerDelegate {
    func willPresentSearchController(_ searchController: UISearchController) {
        viewModel.isActiveSearch = true
    }

    func willDismissSearchController(_ searchController: UISearchController) {
        viewModel.isActiveSearch = false
    }
}
