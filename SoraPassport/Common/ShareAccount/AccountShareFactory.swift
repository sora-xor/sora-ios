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

import SoraFoundation

final class AccountShareFactory: AccountShareFactoryProtocol {
    let address: String
    let assets: [WalletAsset]
    let localizationManager: LocalizationManagerProtocol

    init(address: String, assets: [WalletAsset], localizationManager: LocalizationManagerProtocol) {
        self.assets = assets
        self.address = address
        self.localizationManager = localizationManager
    }

    func createSources(for receiveInfo: ReceiveInfo, qrImage: UIImage) -> [Any] {
        let language = localizationManager.selectedLocalization
        let message: String
        if let amount = receiveInfo.amount, amount.decimalValue > 0,
           let asset = assets.first(where: { $0.identifier == receiveInfo.assetId }), !asset.symbol.isEmpty {
            let format = WalletUX.text("Please send %@ on SORA2", language: language)
            message = String(format: format, "\(amount.stringValue) \(asset.symbol)")
        } else {
            // An address alone carries no amount. Never borrow a different asset's ticker.
            message = WalletUX.text("wallet.account.share.message", language: language)
        }
        // Share extensions may keep only the first text item.
        return [qrImage, message + "\n" + address]
    }
}
