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

final class AccountExportPresenter {
    weak var view: AccountExportViewProtocol?
    var wireframe: AccountExportWireframeProtocol!
    var interactor: AccountExportInteractorInputProtocol!
    private var appEventService = AppEventService()
}

extension AccountExportPresenter: AccountExportPresenterProtocol {

    func exportWith(password: String) {
        guard let url = interactor.exportToFileWith(password: password) else {
            view?.present(message: WalletAccountCapability.State.unavailable.reason,
                          title: R.string.localizable.operationErrorTitle(preferredLanguages: .currentLocale),
                          closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
                          from: view)
            return
        }
        wireframe.showShareFile(url: url, in: view)
    }
}

extension AccountExportPresenter: AccountExportInteractorOutputProtocol {}
