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

import CoreGraphics
import UIKit
import Combine

protocol ReferrerLinkViewModelProtocol {
    var isEnabled: Bool? { get}
    var interactor: InputLinkInteractorInputProtocol? { get }
}

final class ReferrerLinkViewModel: ReferrerLinkViewModelProtocol {
    
    @Published var isEnabled: Bool?
    weak var interactor: InputLinkInteractorInputProtocol?
    var address: String = ""
    private var submittedAddress: String?
    private var completed = false

    init(isEnabled: Bool?,
         interactor: InputLinkInteractorInputProtocol?) {
        self.isEnabled = isEnabled
        self.interactor = interactor
    }
    
    func userChangeTextField(with text: String) {
        address = text.components(separatedBy: "/").last ?? ""
        isEnabled = !completed && submittedAddress == nil && interactor?.referrerId(for: address) != nil
    }

    func userTappedOnActivate() {
        guard submittedAddress == nil, !completed, isEnabled == true,
              let interactor, let peer = interactor.referrerId(for: address) else {
            isEnabled = false
            return
        }
        submittedAddress = address
        isEnabled = false
        interactor.sendSetReferrerRequest(with: peer.toHex(includePrefix: true))
    }

    func finishActivation(success: Bool) -> String? {
        guard let submittedAddress else { return nil }
        self.submittedAddress = nil
        completed = success
        isEnabled = !success && interactor?.referrerId(for: address) != nil
        return submittedAddress
    }
}

extension ReferrerLinkViewModel: CellViewModel {
    var cellReuseIdentifier: String {
        return ReferrerLinkCell.reuseIdentifier
    }
}

