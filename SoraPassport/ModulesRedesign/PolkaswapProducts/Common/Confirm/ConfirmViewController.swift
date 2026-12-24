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

protocol ConfirmViewProtocol: ControllerBackedProtocol {
    func dismiss(competion: (() -> Void)?)
}

final class ConfirmViewController: SoramitsuViewController {

    private lazy var tableView: SoramitsuTableView = {
        let tableView = SoramitsuTableView()
        tableView.sora.backgroundColor = .custom(uiColor: .clear)
        tableView.sora.estimatedRowHeight = UITableView.automaticDimension
        tableView.sora.context = SoramitsuTableViewContext(scrollView: tableView, viewController: self)
        tableView.sectionHeaderHeight = .zero
        tableView.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 30, right: 0)
        tableView.sora.cancelsTouchesOnDragging = true
        return tableView
    }()

    /// The button that sends stays in reach below the rows, however long they are: a review's `confirmItem`
    /// is taken out of the table and stands here.
    private(set) lazy var confirmButton: SoramitsuButton = {
        let button = SoramitsuButton()
        button.sora.horizontalOffset = LayoutCanvas.pageMargin
        button.sora.cornerRadius = .large
        button.sora.material = .glass
        button.sora.backgroundColor = .additionalPolkaswap
        button.sora.isHidden = true
        button.sora.addHandler(for: .touchUpInside) { [weak self] in
            guard let item = self?.confirmItem, item.isEnable else { return }
            item.handler?()
        }
        return button
    }()
    private var confirmItem: SoramitsuButtonItem?
    private var sendReview: SendReviewItem?
    private var lastButtonWidth: CGFloat = 0
    private lazy var tableEndsAtScreen = tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor)
    private lazy var tableEndsAtButton = tableView.bottomAnchor.constraint(equalTo: confirmButton.topAnchor, constant: -8)

    var viewModel: ConfirmViewModelProtocol

    init(viewModel: ConfirmViewModelProtocol) {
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
        
        if viewModel.imageName == "Wallet/polkaswapLogo" {
            navigationItem.titleView = PolkaswapTitleView()
            tableView.contentInset.top = 12
        } else if let imageName = viewModel.imageName {
            navigationItem.titleView = UIImageView(image: UIImage(named: imageName))
        }
        
        if let title = viewModel.title {
            navigationItem.title = title
        }

        addCloseButton()

        viewModel.setupItems = { [weak self] items in
            DispatchQueue.main.async {
                self?.show(items)
            }
        }
        
        viewModel.reloadItems = { [weak self] items in
            DispatchQueue.main.async {
                guard let self else { return }
                guard let pinned = self.confirmItem else {
                    self.tableView.reloadItems(items: items)
                    return
                }
                if items.contains(where: { ($0 as? SoramitsuButtonItem) === pinned }) {
                    self.configureButton(pinned)
                }
                self.tableView.reloadItems(items: items.filter { !($0 is SoramitsuButtonItem) })
            }
        }
        
        viewModel.viewDidLoad()
    }

    override func viewWillDisappear(_ animated: Bool) {
        // Leaving takes the right to sign away for good: not for a card that was only pulled a little.
        onceItLeaves { [viewModel] in viewModel.viewWillDisappear() }
        super.viewWillDisappear(animated)
    }

    private func setupView() {
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        view.addSubview(tableView)
        view.addSubview(confirmButton)
    }

    private func show(_ items: [SoramitsuTableViewItemProtocol]) {
        var rows = items
        let pinned = viewModel.keepsConfirmInReach ? rows.last as? SoramitsuButtonItem : nil
        if pinned != nil { rows.removeLast() }
        sendReview = rows.first as? SendReviewItem
        confirmItem = pinned
        confirmButton.sora.isHidden = pinned == nil
        if let pinned { configureButton(pinned) }
        tableEndsAtScreen.isActive = false
        tableEndsAtButton.isActive = false
        (pinned == nil ? tableEndsAtScreen : tableEndsAtButton).isActive = true
        tableView.sora.sections = [ SoramitsuTableViewSection(rows: rows) ]
    }

    private func configureButton(_ item: SoramitsuButtonItem) {
        confirmButton.sora.isEnabled = item.isEnable
        if item.isEnable { confirmButton.sora.backgroundColor = item.buttonBackgroudColor ?? .accentPrimary }
        updateButtonTitle(item)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let confirmItem, lastButtonWidth != confirmButton.bounds.width {
            updateButtonTitle(confirmItem)
        }
    }

    private func updateButtonTitle(_ item: SoramitsuButtonItem) {
        lastButtonWidth = confirmButton.bounds.width
        let room = lastButtonWidth - 2 * LayoutCanvas.pageMargin
        let full = item.title.attributedString
        var title = full
        // Never put an ellipsis inside the amount on an action that sends funds.
        // The review and the spoken button label retain the full amount at every width.
        if let review = sendReview, room > 0, full.size().width * 0.85 > room,
           full.string == WalletUX.format("Send %@", "\(review.amount) \(review.symbol)") {
            let short = SoramitsuTextItem(text: WalletUX.format("Send %@", review.symbol), attributes: item.title.attributes)
            if short.attributedString.size().width * 0.85 > room {
                short.text = R.string.localizable.commonSend(preferredLanguages: .currentLocale)
            }
            title = short.attributedString
        }
        confirmButton.sora.attributedText = title
        confirmButton.accessibilityLabel = full.string
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tableEndsAtScreen,

            confirmButton.leadingAnchor.constraint(equalTo: view.litColumnGuide.leadingAnchor),
            confirmButton.trailingAnchor.constraint(equalTo: view.litColumnGuide.trailingAnchor),
            confirmButton.heightAnchor.constraint(greaterThanOrEqualToConstant: LayoutCanvas.primaryButtonHeight),
            confirmButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])
    }
}

extension ConfirmViewController: ConfirmViewProtocol {
    
    func dismiss(competion: (() -> Void)?) {
        dismiss(animated: true, completion: competion)
    }
}
