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
import SoraUIKit

enum CloseButtonPosition {
    case left
    case right
}

extension UIViewController {
    
    func addCloseButton(position: CloseButtonPosition = .right) {
        let closeButton = UIBarButtonItem(image: R.image.wallet.cross(),
                                     style: .plain,
                                     target: self,
                                     action: #selector(close))
        closeButton.accessibilityLabel = R.string.localizable.commonClose(preferredLanguages: nil)
        
        switch position {
        case .right: navigationItem.rightBarButtonItem = closeButton
        case .left:  navigationItem.leftBarButtonItem = closeButton
        }
    }
    
    
    @objc
    func close() {
        dismiss(animated: true)
    }
    
    @objc
    func backward() {
        guard let navigationController = self.navigationController else { return }
        navigationController.popViewController(animated: true)
    }
}

extension UIViewController {
    /// Whether this screen is leaving because the card it is on is, and not by a push or a pop on that card.
    var isLeavingWithItsCard: Bool {
        sequence(first: self, next: { $0.parent }).contains { $0.isBeingDismissed }
    }

    /// For `viewWillDisappear`: what must happen only if this screen really leaves. A card pulled down a
    /// little and let go says it will disappear and then stays, so a leave under a finger is waited out.
    func onceItLeaves(_ work: @escaping () -> Void) {
        guard let transition = transitionCoordinator, transition.initiallyInteractive else {
            work()
            return
        }
        transition.animate(alongsideTransition: nil) { context in
            if !context.isCancelled { work() }
        }
    }
}

// Closing by pulling a list down past its top is the card's own (`BlurViewController`).
extension SoramitsuViewController: @retroactive UIScrollViewDelegate {}
