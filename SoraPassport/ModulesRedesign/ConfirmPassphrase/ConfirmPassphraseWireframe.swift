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

protocol ConfirmPassphraseWireframeProtocol: AlertPresentable {
    @MainActor
    func proceed(on controller: UIViewController?)
}

final class ConfirmPassphraseWireframe: ConfirmPassphraseWireframeProtocol {
    var endAddingBlock: (() -> Void)?
    var isNeedSetupName: Bool = true
    
    @MainActor func proceed(on controller: UIViewController?) {
        if endAddingBlock != nil {
            guard
                !isNeedSetupName,
                let setupNameView = SetupAccountNameViewFactory.createViewForCreationImport(endAddingBlock: endAddingBlock)?.controller,
                let navigationController = controller?.navigationController?.topModalViewController.children.first as? UINavigationController
            else {
                controller?.navigationController?.dismiss(animated: true, completion: endAddingBlock)
                return
            }

            navigationController.setViewControllers([setupNameView], animated: true)
            return
        }
        
        let view = PinViewFactory.createRedesignPinSetupView()
        
        let containerView = BlurViewController()
        containerView.isClosable = false
        containerView.modalPresentationStyle = .overFullScreen
        containerView.add(view?.controller)
        
        controller?.present(containerView, animated: true)
    }
}
