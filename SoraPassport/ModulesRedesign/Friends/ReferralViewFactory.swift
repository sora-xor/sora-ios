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

import SoraUI
import IrohaCrypto
import SoraKeystore
import CoreGraphics
import SSFUtils


protocol ReferralViewFactoryProtocol {
    static func createReferrerView(with referrer: String) -> UIViewController
    static func createInputLinkView(with delegate: InputLinkPresenterOutput) -> UIViewController?
    static func createInputRewardAmountView(with fee: Decimal,
                                            invitationPrice: Decimal,
                                            bondedAmount: Decimal,
                                            type: InputRewardAmountType,
                                            walletContext: CommonWalletContextProtocol,
                                            delegate: InputRewardAmountPresenterOutput) -> UIViewController?
    static func createActivityDetailsView(assetManager: AssetManagerProtocol, model: Transaction, completion: (() -> Void)?) -> UIViewController?
}

struct ReferralAssemblyDependencies {
    var settings: SettingsManagerProtocol
    var keystore: KeystoreProtocol
    var connection: () -> JSONRPCEngine?
    var runtime: () -> RuntimeProviderProtocol?
    var selectedAccount: () -> AccountItem?
    var assetManager: () -> AssetManagerProtocol

    static var app: ReferralAssemblyDependencies {
        .init(settings: SettingsManager.shared, keystore: Keychain(),
              connection: { ChainRegistryFacade.sharedRegistry.getConnection(for: Chain.sora.genesisHash()) },
              runtime: { ChainRegistryFacade.sharedRegistry.getRuntimeProvider(for: Chain.sora.genesisHash()) },
              selectedAccount: { SelectedWalletSettings.shared.currentAccount },
              assetManager: { ChainRegistryFacade.sharedRegistry.getAssetManager(for: Chain.sora.genesisHash()) })
    }
}

final class ReferralViewFactory: ReferralViewFactoryProtocol {
    static func createReferrerView(with referrer: String) -> UIViewController {
        let presenter = YourReferrerPresenter(referrer: referrer)
        let view = YourReferrerViewController(presenter: presenter)
        presenter.view = view
        return view
    }

    static func createInputLinkView(with delegate: InputLinkPresenterOutput) -> UIViewController? {
        createInputLinkView(with: delegate, dependencies: .app)
    }

    static func createInputLinkView(with delegate: InputLinkPresenterOutput,
                                    dependencies: ReferralAssemblyDependencies) -> UIViewController? {
        let settings = dependencies.settings
        let keychain = dependencies.keystore
        guard let engine = dependencies.connection(),
              let runtimeRegistry = dependencies.runtime(),
              let selectedAccount = dependencies.selectedAccount() else { return nil }


        let operationFactory = ReferralsOperationFactory(settings: settings,
                                                         keychain: keychain,
                                                         engine: engine, runtimeRegistry: runtimeRegistry,
                                                         selectedAccount: selectedAccount)

        let interactor = InputLinkInteractor(operationManager: OperationManagerFacade.sharedManager,
                                             operationFactory: operationFactory,
                                             addressFactory: SS58AddressFactory(),
                                             selectedAccountAddress: selectedAccount.address,
                                             isSelected: { dependencies.selectedAccount()?.address == selectedAccount.address })

        let presenter = InputLinkPresenter()
        presenter.interactor = interactor
        presenter.output = delegate

        interactor.presenter = presenter

        let view = InputLinkViewController(presenter: presenter)
        presenter.view = view

        return view
    }

    static func createInputRewardAmountView(with fee: Decimal,
                                            invitationPrice: Decimal,
                                            bondedAmount: Decimal,
                                            type: InputRewardAmountType,
                                            walletContext: CommonWalletContextProtocol,
                                            delegate: InputRewardAmountPresenterOutput) -> UIViewController? {
        createInputRewardAmountView(with: fee, invitationPrice: invitationPrice, bondedAmount: bondedAmount, type: type,
                                   walletContext: walletContext, delegate: delegate, dependencies: .app)
    }

    static func createInputRewardAmountView(with fee: Decimal,
                                            invitationPrice: Decimal,
                                            bondedAmount: Decimal,
                                            type: InputRewardAmountType,
                                            walletContext: CommonWalletContextProtocol,
                                            delegate: InputRewardAmountPresenterOutput,
                                            dependencies: ReferralAssemblyDependencies) -> UIViewController? {
        let settings = dependencies.settings
        let keychain = dependencies.keystore
        let assetManager = dependencies.assetManager()

        guard let engine = dependencies.connection(),
              let runtimeRegistry = dependencies.runtime(),
              let selectedAccount = dependencies.selectedAccount(),
              let feeAsset = assetManager.getAssetList()?.first(where: { $0.isFeeAsset }) else { return nil }
        let operationFactory = ReferralsOperationFactory(settings: settings,
                                                         keychain: keychain,
                                                         engine: engine, runtimeRegistry: runtimeRegistry,
                                                         selectedAccount: selectedAccount)

        let interactor = InputRewardAmountInteractor(networkFacade: walletContext.networkOperationFactory,
                                                     operationFactory: operationFactory,
                                                     feeAsset: feeAsset,
                                                     isSelected: { dependencies.selectedAccount()?.address == selectedAccount.address })

        let presenter = InputRewardAmountPresenter(fee: fee,
                                                   invitationPrice: invitationPrice,
                                                   previousBondedAmount: bondedAmount,
                                                   type: type,
                                                   interactor: interactor,
                                                   feeAsset: feeAsset)
        presenter.output = delegate
        interactor.presenter = presenter

        let view = InputRewardAmountViewController(presenter: presenter)
        presenter.view = view
        
        return view
    }
    
    static func createActivityDetailsView(assetManager: AssetManagerProtocol, model: Transaction, completion: (() -> Void)?) -> UIViewController? {
        guard let selectedAccount = SelectedWalletSettings.shared.currentAccount,
              let assetList = assetManager.getAssetList()
        else { return nil }
        
        let historyService = HistoryService(operationManager: OperationManagerFacade.sharedManager,
                                            address: selectedAccount.address,
                                            assets: assetList)
        
        let factory = ActivityDetailsViewModelFactory(assetManager: assetManager)
        let viewModel = ActivityDetailsViewModel(model: model,
                                                 wireframe: ActivityDetailsWireframe(),
                                                 assetManager: assetManager,
                                                 detailsFactory: factory,
                                                 historyService: historyService,
                                                 lpServiceFee: LPFeeService())
        viewModel.completion = completion
        
        let view = ActivityDetailsViewController(viewModel: viewModel)
        viewModel.view = view
        
        return view
    }
}
