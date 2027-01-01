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

protocol GenerateQRViewProtocol: ControllerBackedProtocol {
    func didCopyAddress(_ address: String)
}

extension GenerateQRViewProtocol {
    func didCopyAddress(_ address: String) {}
}

final class GenerateQRViewController: SoramitsuViewController {

    private let scrollView: SoramitsuScrollView = {
        let scrollView = SoramitsuScrollView()
        scrollView.sora.keyboardDismissMode = .onDrag
        scrollView.sora.showsVerticalScrollIndicator = false
        scrollView.sora.cancelsTouchesOnDragging = true
        return scrollView
    }()
    
    private let switcherView = SwitcherView()
    
    private let inputSendInfoView: InputSendInfoView = {
        let view = InputSendInfoView()
        view.isHidden = true
        return view
    }()
    
    private var receiveView: ReceiveQRView = {
        let view = ReceiveQRView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        return view
    }()

    private var mode = GenerateQRMode.receive
    var viewModel: GenerateQRViewModelProtocol

    init(viewModel: GenerateQRViewModelProtocol) {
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
        addCloseButton()

        navigationItem.title = WalletUX.format("%@ address", "SORA2")

        viewModel.setupReceiveView = { [weak self] viewModel in
            DispatchQueue.main.async {
                self?.receiveView.viewModel = viewModel
                self?.receiveView.isHidden = self?.mode == .request
            }
        }
        
        viewModel.setupSwicherView = { [weak self] viewModel in
            DispatchQueue.main.async {
                self?.switcherView.viewModel = viewModel
            }
        }
        
        viewModel.setupRequestView = { [weak self] viewModel in
            DispatchQueue.main.async {
                self?.inputSendInfoView.viewModel = viewModel
            }
        }

        viewModel.updateContent = { [weak self] mode in
            DispatchQueue.main.async {
                self?.mode = mode
                self?.receiveView.isHidden = mode == .request
                self?.scrollView.isHidden = mode == .request
                self?.inputSendInfoView.isHidden = mode == .receive
                
                if mode == .receive {
                    self?.view.endEditing(true)
                } else {
                    self?.inputSendInfoView.focusAmount()
                }
            }
        }
        
        viewModel.showShareContent = { [weak self] sources in
            DispatchQueue.main.async {
                let activityController = UIActivityViewController(activityItems: sources, applicationActivities: nil)
                guard let self else { return }
                activityController.popoverPresentationController?.sourceView = self.receiveView.shareButton
                activityController.popoverPresentationController?.sourceRect = self.receiveView.shareButton.bounds
                self.present(activityController, animated: true)
            }
        }
        
        viewModel.viewDidLoad()
    }
    
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        var owner: UIViewController? = self
        while let current = owner {
            if current.isBeingDismissed || current.isMovingFromParent {
                let close = viewModel.closeHadler
                if let coordinator = transitionCoordinator {
                    coordinator.animate(alongsideTransition: nil) { context in
                        if !context.isCancelled { close?() }
                    }
                } else {
                    close?()
                }
                return
            }
            owner = current.parent
        }
    }

    private func setupView() {
        soramitsuView.sora.backgroundColor = .custom(uiColor: .clear)

        view.addSubviews(switcherView, scrollView, inputSendInfoView)
        scrollView.addSubview(receiveView)
        navigationItem.backButtonDisplayMode = .minimal
    }

    private lazy var switcherTop = switcherView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8)
    private lazy var cardTop = scrollView.topAnchor.constraint(equalTo: switcherView.bottomAnchor, constant: 12)

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        // Preserve the QR quiet zone and full button height on a short screen.
        let short = WalletDisplay.canvas(for: view).size.height < 600
        let top: CGFloat = short ? 4 : 8
        let gap: CGFloat = short ? 4 : 12
        if switcherTop.constant != top { switcherTop.constant = top }
        if cardTop.constant != gap { cardTop.constant = gap }
    }

    private func setupConstraints() {
        // Keep both tabs reachable when the QR or the wallet address needs to scroll.
        NSLayoutConstraint.activate([
            switcherTop,
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            cardTop,
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            receiveView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            receiveView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            inputSendInfoView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            inputSendInfoView.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        ])
        WalletDisplay.pinReadable(switcherView, width: view.widthAnchor, centerX: view.centerXAnchor, margin: LayoutCanvas.pageMargin)
        WalletDisplay.pinReadable(receiveView, inScroll: scrollView, margin: LayoutCanvas.pageMargin)
        WalletDisplay.pinReadable(inputSendInfoView, width: view.widthAnchor, centerX: view.centerXAnchor, margin: LayoutCanvas.pageMargin)
    }
}

extension GenerateQRViewController: GenerateQRViewProtocol {
    func didCopyAddress(_ address: String) {
        receiveView.addressCopied(address)
    }
}
