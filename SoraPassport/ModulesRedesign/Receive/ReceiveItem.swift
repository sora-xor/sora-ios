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

final class ReceiveItem: NSObject {
    
    let name: String
    let address: String
    let qrImage: UIImage?
    let isGenerating: Bool
    var showFullAddress: (() -> Void)?
    let sendAssetViewModel: SendAssetViewModel?
    /// Shown instead of the address's identicon, for addresses of networks
    /// that have none.
    let avatar: UIImage?
    /// A line under the account, such as which network the address is for.
    let notice: String?
    var shareHandler: (() -> Void)?
    var retryHandler: (() -> Void)?
    var accountTapHandler: (() -> Void)?
    
    init(name: String, address: String, qrImage: UIImage?, sendAssetViewModel: SendAssetViewModel? = nil,
         avatar: UIImage? = nil, notice: String? = nil, isGenerating: Bool = false) {
        self.address = address
        self.qrImage = qrImage
        self.isGenerating = isGenerating
        self.name = name
        self.sendAssetViewModel = sendAssetViewModel
        self.avatar = avatar
        self.notice = notice
    }

}

extension ReceiveItem: SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { ReceiveCell.self }

    var backgroundColor: SoramitsuColor { .custom(uiColor: .clear) }

    var clipsToBounds: Bool { false }
}
