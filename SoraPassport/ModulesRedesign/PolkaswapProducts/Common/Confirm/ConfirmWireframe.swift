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

import RobinHood

protocol ConfirmWireframeProtocol: AlertPresentable {
    func showActivityIndicator()
    
    func hideActivityIndicator()
    
    @MainActor
    func showActivityDetails(on controller: UIViewController?, model: Transaction, assetManager: AssetManagerProtocol, completion: (() -> Void)?)

    /// How a transfer that was handed to the network goes on. `details` is its entry in the activity.
    @MainActor
    func showSendStatus(_ status: Sora2SendStatus, on controller: UIViewController?, details: Transaction,
                        assetManager: AssetManagerProtocol, completion: (() -> Void)?)
}

extension ConfirmWireframeProtocol {
    @MainActor
    func showSendStatus(_ status: Sora2SendStatus, on controller: UIViewController?, details: Transaction,
                        assetManager: AssetManagerProtocol, completion: (() -> Void)?) {
        showActivityDetails(on: controller, model: details, assetManager: assetManager, completion: completion)
    }
}

final class ConfirmWireframe {
    var activityIndicatorWindow: UIWindow?
}

extension ConfirmWireframe: ConfirmWireframeProtocol {    
    func showActivityIndicator() {
        activityIndicatorWindow = UIWindow.makeSoraSceneWindow()
        activityIndicatorWindow?.windowLevel = UIWindow.Level.alert
        activityIndicatorWindow?.rootViewController = ActivityIndicatorViewController()
        activityIndicatorWindow?.isHidden = false
        activityIndicatorWindow?.makeKeyAndVisible()
    }
    
    func hideActivityIndicator() {
        activityIndicatorWindow?.isHidden = true
        activityIndicatorWindow = nil
    }
    
    /// The status takes the place of the form and the review in their card: there is nothing to go back to.
    @MainActor func showSendStatus(_ status: Sora2SendStatus, on controller: UIViewController?, details: Transaction,
                                   assetManager: AssetManagerProtocol, completion: (() -> Void)?) {
        guard let navigation = controller?.navigationController else {
            showActivityDetails(on: controller, model: details, assetManager: assetManager, completion: completion)
            return
        }
        let screen = SendStatusViewController(content: SendStatusContent(amount: status.amount, tokenImage: status.tokenImage,
                                                                         recipient: status.recipient))
        var tracker: Sora2SendTracker?
        if status.status == .pending, !status.transactionHash.isEmpty {
            tracker = Sora2SendTracker(hash: status.transactionHash) { [weak screen] step in screen?.show(step) }
        }
        screen.onDone = { [weak screen] in
            // The screen keeps its tracker for as long as it is there.
            _ = tracker
            screen?.dismiss(animated: true)
        }
        if !status.transactionHash.isEmpty {
            let account = SelectedWalletSettings.shared.currentAccount?.address
            screen.onDetails = { [weak screen] in
                guard let screen, let account,
                      SelectedWalletSettings.shared.currentAccount?.address == account else { return }
                // The receipt may be opened long after the final event.
                var receipt = details
                switch screen.step {
                case .succeeded: receipt.base.status = .success
                case .rejected, .expired: receipt.base.status = .failed
                default: break
                }
                self.showActivityDetails(on: screen, model: receipt, assetManager: assetManager, completion: nil)
            }
        }
        if navigation.viewIfLoaded?.window != nil, SacredSendView.moves {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            navigation.view.layer.add(fade, forKey: "send.status.replace")
        }
        navigation.setViewControllers([screen], animated: false)
        switch status.status {
        case .failed:
            screen.show(.rejected(nil))
        case .success:
            screen.show(.succeeded)
        default:
            screen.show(.sending)
            screen.show(status.isUncertain ? .checking(WalletUX.statusDetail(.submissionUnknown)) : .received)
        }
    }

    @MainActor func showActivityDetails(on controller: UIViewController?, model: Transaction, assetManager: AssetManagerProtocol, completion: (() -> Void)?) {
        guard let selectedAccount = SelectedWalletSettings.shared.currentAccount, let aseetList = assetManager.getAssetList() else { return }

        let historyService = HistoryService(operationManager: OperationManagerFacade.sharedManager,
                                            address: selectedAccount.address,
                                            assets: aseetList)
        
        let factory = ActivityDetailsViewModelFactory(assetManager: assetManager)
        let viewModel = ActivityDetailsViewModel(model: model,
                                                 wireframe: ActivityDetailsWireframe(),
                                                 assetManager: assetManager,
                                                 detailsFactory: factory,
                                                 historyService: historyService,
                                                 lpServiceFee: LPFeeService())
        viewModel.completion = completion

        let assetDetailsController = ActivityDetailsViewController(viewModel: viewModel)
        viewModel.view = assetDetailsController
        
        let containerView = BlurViewController()
        containerView.completionHandler = completion
        containerView.add(assetDetailsController)
        
        controller?.present(containerView, animated: true)
    }
}
