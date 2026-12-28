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

protocol ReceiveViewProtocol: ControllerBackedProtocol {
    func didCopyAddress(_ address: String)
}

extension ReceiveViewProtocol {
    func didCopyAddress(_ address: String) {}
}

final class ReceiveViewController: SoramitsuViewController {

    private lazy var tableView: SoramitsuTableView = {
        let tableView = SoramitsuTableView()
        tableView.sora.backgroundColor = .custom(uiColor: .clear)
        tableView.sora.estimatedRowHeight = UITableView.automaticDimension
        tableView.sora.context = SoramitsuTableViewContext(scrollView: tableView, viewController: self)
        tableView.sectionHeaderHeight = .zero
        tableView.contentInset = UIEdgeInsets(top: 12, left: 0, bottom: 30, right: 0)
        return tableView
    }()

    var viewModel: ReceiveViewModelProtocol

    init(viewModel: ReceiveViewModelProtocol) {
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

        navigationItem.title = R.string.localizable.commonReceive(preferredLanguages: .currentLocale)
        
        addCloseButton()

        viewModel.setupItems = { [weak self] items in
            DispatchQueue.main.async {
                let request = (items.first as? ReceiveItem)?.sendAssetViewModel != nil
                self?.navigationItem.title = request ? WalletUX.text("Payment request")
                    : R.string.localizable.commonReceive(preferredLanguages: .currentLocale)
                self?.tableView.sora.sections = [ SoramitsuTableViewSection(rows: items) ]
            }
        }
        
        viewModel.reloadItems = { [weak self] items in
            DispatchQueue.main.async {
                self?.tableView.reloadItems(items: items)
            }
        }
        
        viewModel.viewDidLoad()
    }

    private func setupView() {
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)
        view.addSubview(tableView)
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    override func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        // Both SORA and Nexus present their native share sheet through this screen.
        if let activity = controller as? UIActivityViewController, let popover = activity.popoverPresentationController {
            let anchor = visibleCard?.shareButton ?? view
            popover.sourceView = anchor
            popover.sourceRect = anchor?.bounds ?? .zero
        }
        super.present(controller, animated: animated, completion: completion)
    }
}

extension ReceiveViewController: ReceiveViewProtocol {
    private var visibleCard: ReceiveQRView? {
        (tableView.visibleCells.first as? ReceiveCell)?.card
    }

    func didCopyAddress(_ address: String) {
        visibleCard?.addressCopied(address)
    }
}
