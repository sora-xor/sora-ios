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

import UIKit


protocol MainTabBarViewProtocol: ControllerBackedProtocol {
    var middleButtonHadler: (() -> Void)? { get set }
    func didReplaceView(for newView: UIViewController, for index: Int)
}

protocol MainTabBarPresenterProtocol: AnyObject {
    func setup()
}

protocol MainTabBarInteractorInputProtocol: AnyObject {
    func setup()
//    func configureNotifications()
//    func configureDeepLink()
//
//    func searchPendingDeepLink()
//    func resolvePendingDeepLink()
}

protocol MainTabBarInteractorOutputProtocol: AnyObject {
//    func didReceive(deepLink: DeepLinkProtocol)
    func didReloadSelectedAccount()
    func didReloadSelectedNetwork()
    func didUpdateWalletInfo()
    func didRequestImportAccount()
    func didRequestMigration(with service: MigrationServiceProtocol)
    func didEndMigration()
    func didEndTransaction()
    func didUserChange()
    func didLanguageChange()
    /// The wallet's first asset list has arrived, or may have arrived while
    /// nobody was listening.
    func didReceiveWalletAssetList()
    /// Wallets on this iPhone made from a 3-, 6- or 9-word phrase that were
    /// never warned (`WalletShortPhraseWarning`). Sent on the main queue.
    func didFindUnwarnedShortPhraseWallets(_ wallets: [AccountItem])
}

extension MainTabBarInteractorOutputProtocol {
    func didFindUnwarnedShortPhraseWallets(_ wallets: [AccountItem]) {}
}

protocol MainTabBarWireframeProtocol: AlertPresentable, AuthorizationAccessible {
    var walletContext: CommonWalletContextProtocol { get set }

    func showNewWalletView(on view: MainTabBarViewProtocol?)
    func reloadWalletContent()

    func presentAccountImport(on view: MainTabBarViewProtocol?)
    @MainActor
    func presentClaim(on view: MainTabBarViewProtocol?, with service: MigrationServiceProtocol)
    func removeClaim(on view: MainTabBarViewProtocol?)
    
    func showTransactionSuccess(on view: MainTabBarViewProtocol?)
    @MainActor
    func recreateWalletViewController(on view: MainTabBarViewProtocol?)
    @MainActor
    func rebuildWalletForArrivedAssetListIfNeeded(on view: MainTabBarViewProtocol?)
    func presentShortPhraseWarnings(for wallets: [AccountItem], on view: MainTabBarViewProtocol?)
}

extension MainTabBarWireframeProtocol {
    func presentShortPhraseWarnings(for wallets: [AccountItem], on view: MainTabBarViewProtocol?) {
        WalletShortPhraseWarning.presentInTurn(wallets, from: view?.controller)
    }
}

protocol MainTabBarViewFactoryProtocol: AnyObject {
    @MainActor
    static func createView() -> MainTabBarViewProtocol?
    static func reloadWalletView(on view: MainTabBarViewProtocol,
                                 wireframe: MainTabBarWireframeProtocol)
}
