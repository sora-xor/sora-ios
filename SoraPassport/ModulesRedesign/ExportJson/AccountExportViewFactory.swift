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
import IrohaCrypto
import SoraKeystore
import RobinHood
import SoraFoundation

final class AccountExportViewFactory: AccountExportViewFactoryProtocol {
    static func createView(accounts: [AccountItem]) -> AccountExportViewProtocol? {
        let view = AccountExportViewController()
        let presenter = AccountExportPresenter()
        let fileStore = AccountExportFileStore()
        let interactor = AccountExportInteractor(
            keystore: Keychain(),
            settings: SettingsManager.shared,
            accounts: accounts,
            fileStore: fileStore
        )

        let wireframe = AccountExportWireframe(localizationManager: LocalizationManager.shared, fileStore: fileStore)
        wireframe.onShared = {
            accounts.forEach { ApplicationConfig.shared.updateAvailableBackupedAccounts(account: $0) }
        }

        view.localizationManager = LocalizationManager.shared
        view.presenter = presenter
        presenter.view = view
        presenter.interactor = interactor
        presenter.wireframe = wireframe
        interactor.presenter = presenter

        return view
    }
}
