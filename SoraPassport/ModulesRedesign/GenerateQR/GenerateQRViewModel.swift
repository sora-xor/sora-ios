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
import IrohaCrypto
import SoraUIKit

import RobinHood

enum GenerateQRMode {
    case receive
    case request
}

protocol GenerateQRViewModelProtocol {
    var setupSwicherView: ((SwitcherViewModel) -> Void)? { get set }
    var setupReceiveView: ((ReceiveQRViewModel) -> Void)? { get set }
    var setupRequestView: ((InputSendInfoViewModel) -> Void)? { get set }
    var updateContent: ((GenerateQRMode) -> Void)? { get set }
    var showShareContent: (([Any]) -> Void)? { get set }
    var closeHadler: (() -> Void)? { get }
    func viewDidLoad()
}

final class GenerateQRViewModel {
    var setupReceiveView: ((ReceiveQRViewModel) -> Void)?
    var setupSwicherView: ((SwitcherViewModel) -> Void)?
    var setupRequestView: ((InputSendInfoViewModel) -> Void)?
    var updateContent: ((GenerateQRMode) -> Void)?
    var showShareContent: (([Any]) -> Void)?
    var closeHadler: (() -> Void)?
    var scanCompletion: ((ScanQRResult) -> Void)?
    
    weak var view: GenerateQRViewProtocol?
    var wireframe: GenerateQRWireframeProtocol?
    private var qrService: WalletQRServiceProtocol
    private var sharingFactory: AccountShareFactoryProtocol
    private var accountId: String
    private var address: String
    private var username: String
    private let qrEncoder: WalletQREncoderProtocol
    private var networkFacade: WalletNetworkOperationFactoryProtocol?
    private let providerFactory: BalanceProviderFactory
    private let feeProvider: FeeProviderProtocol
    
    private var mode: GenerateQRMode = .receive {
        didSet(oldValue) {
            guard oldValue != mode else { return }
            requestModel.isSelected = mode == .request
            reveiveModel.isSelected = mode == .receive
            setupSwicherView?(swicherViewModel)
            updateContent?(mode)
        }
    }
    
    private lazy var reveiveModel: SwitcherButtonViewModel = {
        var reveiveModel = SwitcherButtonViewModel(title: R.string.localizable.commonReceive(preferredLanguages: .currentLocale),
                                                   isSelected: true)
        reveiveModel.actionBlock = { [weak self] in
            self?.mode = .receive
        }
        return reveiveModel
    }()
    
    private lazy var requestModel: SwitcherButtonViewModel = {
        var requestModel = SwitcherButtonViewModel(title: R.string.localizable.commonRequest(preferredLanguages: .currentLocale),
                                                isSelected: false)
        requestModel.actionBlock = { [weak self] in
            self?.mode = .request
        }
        return requestModel
    }()
    
    private lazy var swicherViewModel = SwitcherViewModel(buttonViewModels: [ reveiveModel, requestModel ])
    
    private lazy var requestViewModel = InputSendInfoViewModel(address: address,
                                                               accountId: accountId,
                                                               username: username,
                                                               fiatService: fiatService,
                                                               assetManager: assetManager,
                                                               assetsProvider: assetsProvider,
                                                               wireframe: wireframe,
                                                               qrEncoder: qrEncoder,
                                                               sharingFactory: sharingFactory,
                                                               marketCapService: marketCapService,
                                                               isCurrent: { [weak self] in self?.isCurrent == true })

    private var generationID: UUID?
    private var generationOperation: Operation?
    private var scanID: UUID?
    private var currentImage: UIImage?
    private var isCurrent: Bool {
        SelectedWalletSettings.shared.currentAccount?.address == address
    }
    private let fiatService: FiatServiceProtocol?
    private let assetManager: AssetManagerProtocol?
    private let assetsProvider: AssetProviderProtocol?
    private let isScanQRShown: Bool
    private let marketCapService: MarketCapServiceProtocol
    
    init(
        qrService: WalletQRServiceProtocol,
        sharingFactory: AccountShareFactoryProtocol,
        accountId: String,
        address: String,
        username: String,
        fiatService: FiatServiceProtocol?,
        assetManager: AssetManagerProtocol?,
        assetsProvider: AssetProviderProtocol?,
        qrEncoder: WalletQREncoderProtocol,
        networkFacade: WalletNetworkOperationFactoryProtocol?,
        providerFactory: BalanceProviderFactory,
        feeProvider: FeeProviderProtocol,
        marketCapService: MarketCapServiceProtocol,
        isScanQRShown: Bool = true
    ) {
        self.qrService = qrService
        self.sharingFactory = sharingFactory
        self.accountId = accountId
        self.address = address
        self.username = username
        self.fiatService = fiatService
        self.assetManager = assetManager
        self.assetsProvider = assetsProvider
        self.qrEncoder = qrEncoder
        self.networkFacade = networkFacade
        self.feeProvider = feeProvider
        self.providerFactory = providerFactory
        self.isScanQRShown = isScanQRShown
        self.marketCapService = marketCapService
    }

    deinit {
        generationOperation?.cancel()
    }
}

extension GenerateQRViewModel: GenerateQRViewModelProtocol {
    func viewDidLoad() {
        requestViewModel.viewDidLoad()
        generateQR()
        setupSwicherView?(swicherViewModel)
        setupRequestView?(requestViewModel)
    }
    
    func scanQRCodeButtonTapped() {
        if isScanQRShown {
            view?.controller.dismiss(animated: true)
            return
        }
        
        guard let controller = view?.controller,
              let assetManager = assetManager,
              let networkFacade = networkFacade,
              let account = SelectedWalletSettings.shared.currentAccount,
              account.isSelected, account.address == address else {
            return
        }

        let id = UUID()
        scanID = id
        let completion: (ScanQRResult) -> Void = { [weak self] result in
            self?.handle(result, from: account, id: id)
        }
        
        wireframe?.showScanQR(on: controller,
                              networkFacade: networkFacade,
                              assetManager: assetManager,
                              qrEncoder: qrEncoder,
                              sharingFactory: sharingFactory,
                              assetsProvider: assetsProvider,
                              providerFactory: providerFactory,
                              feeProvider: feeProvider,
                              marketCapService: marketCapService,
                              scanCompletion: completion)
    }
}

private extension GenerateQRViewModel {
    func generateQR() {
        guard let receiveInfo = createGenerateQRInfo() else { return }
        // Invalidate before cancellation: an operation may complete while cancelling.
        let requestID = UUID()
        generationID = requestID
        generationOperation?.cancel()
        generationOperation = nil
        let size = UIScreen.main.bounds.width - 112
        let qrSize = CGSize(width: size, height: size)
        currentImage = nil
        publishReceive(isGenerating: true)
        do {
            generationOperation = try qrService.generate(from: receiveInfo, qrSize: qrSize, runIn: .main) { [weak self] result in
                // A service may complete synchronously, or after a newer request.
                DispatchQueue.main.async { [weak self] in
                    guard let self, generationID == requestID else { return }
                    generationID = nil
                    generationOperation = nil
                    currentImage = try? result?.get()
                    publishReceive(isGenerating: false)
                }
            }
        } catch {
            generationID = nil
            publishReceive(isGenerating: false)
        }
    }

    func publishReceive(isGenerating: Bool) {
        var model = ReceiveQRViewModel(name: username, address: address, qrImage: currentImage, isGenerating: isGenerating)
        if let image = currentImage {
            model.shareHandler = { [weak self, weak image] in
                guard let self, let image, image === currentImage, isCurrent else { return }
                share()
            }
        }
        if !isGenerating, currentImage == nil {
            model.retryHandler = { [weak self] in
                guard let self, isCurrent, generationID == nil, currentImage == nil else { return }
                generateQR()
            }
        }
        model.scanQRHandler = { [weak self] in self?.scanQRCodeButtonTapped() }
        model.accountTapHandler = { [weak self] in
            guard let self, isCurrent else { return }
            UIPasteboard.general.string = address
            view?.didCopyAddress(address)
        }
        setupReceiveView?(model)
    }

    func createGenerateQRInfo() -> ReceiveInfo? {
        return ReceiveInfo(accountId: accountId,
                           assetId: WalletAssetId.xor.rawValue,
                           amount: nil,
                           details: "")
    }

    func share() {
        guard let qrImage = currentImage, let receiveInfo = createGenerateQRInfo() else { return }
        let sources = sharingFactory.createSources(for: receiveInfo, qrImage: qrImage)
        showShareContent?(sources)
    }
    
    func handle(_ result: ScanQRResult, from account: AccountItem, id: UUID) {
        guard scanID == id, let fiatService = fiatService,
              let assetsProvider = assetsProvider,
              let assetManager = assetManager,
              let networkFacade = networkFacade else { return }

        // Consume each scan or retry once. Starting another scan also supersedes a pending fee.
        let requestID = UUID()
        scanID = requestID
        func senderIsCurrent() -> Bool {
            guard let current = SelectedWalletSettings.shared.currentAccount else { return false }
            return current.isSelected && WalletCredentialRepair.sameIdentity(current, account)
        }
        if let amount = result.receiverInfo?.amount {
            let assetId = result.receiverInfo?.assetId ?? WalletAssetId.xor.rawValue
            Task { @MainActor [weak self] in
                guard self?.scanID == requestID else { return }
                @MainActor func explain(_ message: String) {
                    self?.wireframe?.showScanIssue(on: self?.view?.controller, message: message)
                }
                let walletChanged = WalletUX.text("Wallet changed. Scan the code again.")
                guard senderIsCurrent() else { return explain(walletChanged) }
                guard let asset = assetManager.assetInfo(for: assetId),
                      asset.assetId == assetId,
                      let precision = Int16(exactly: asset.precision) else {
                    return explain(WalletUX.text("This token is unavailable."))
                }
                guard !amount.decimalValue.isNaN, amount.decimalValue > 0 else {
                    return explain(WalletUX.text("Ask for a new QR code with a positive amount."))
                }
                guard amount.decimalValue.exactTransferUnits(precision: precision) != nil else {
                    return explain(WalletUX.format("Invalid %@ amount. %@", asset.symbol, WalletUX.decimalLimit(Int(precision))))
                }
                let reviewedRecipient = result.firstName
                let reviewedAmount = amount
                let addressFactory = SS58AddressFactory()
                guard let source = try? addressFactory.accountId(fromAddress: account.address, type: account.addressType).toHex(),
                      let destination = try? addressFactory.accountId(fromAddress: reviewedRecipient, type: account.addressType).toHex() else {
                    return explain(WalletUX.text("Check the address and scan again."))
                }
                do {
                    let info = TransferInfo(
                        source: source,
                        destination: destination,
                        amount: reviewedAmount,
                        asset: assetId,
                        details: "",
                        fees: [],
                        context: [
                            TransactionContextKeys.sourcePrecision: String(precision),
                            TransactionContextKeys.transactionType:
                                TransactionType.outgoing.rawValue
                        ]
                    )
                    let exactFee = try await networkFacade
                        .estimateTransferFee(for: info)
                    guard let self, self.scanID == requestID else { return }
                    try Task.checkCancellation()
                    guard exactFee > 0 else {
                        throw WalletNetworkOperationFactoryError.invalidFee
                    }
                    guard senderIsCurrent() else { return explain(walletChanged) }
                    guard let current = assetManager.assetInfo(for: assetId),
                          current.assetId == assetId, current.precision == asset.precision else {
                        return explain(WalletUX.text("This token is unavailable."))
                    }
                    self.wireframe?.showConfirmSendingAsset(
                        on: self.view?.controller,
                        assetId: assetId,
                        walletService: WalletService(
                            operationFactory: networkFacade
                        ),
                        assetManager: assetManager,
                        fiatService: fiatService,
                        recipientAddress: reviewedRecipient,
                        firstAssetAmount: reviewedAmount.decimalValue,
                        reviewedPrecision: precision,
                        fee: exactFee,
                        assetsProvider: assetsProvider
                    )
                } catch {
                    guard let self, self.scanID == requestID, !Task.isCancelled else { return }
                    guard senderIsCurrent() else { return explain(walletChanged) }
                    self.wireframe?.showFeeEstimationError(
                        on: self.view?.controller,
                        retry: { [weak self] in
                            self?.handle(result, from: account, id: requestID)
                        }
                    )
                }
            }
            return
        }
        guard senderIsCurrent() else { return }
        wireframe?.showSend(on: view?.controller,
                            selectedTokenId: result.receiverInfo?.assetId ?? WalletAssetId.xor.rawValue,
                            selectedAddress: result.firstName,
                            fiatService: fiatService,
                            assetManager: assetManager,
                            providerFactory: providerFactory,
                            networkFacade: networkFacade,
                            assetsProvider: assetsProvider,
                            qrEncoder: qrEncoder,
                            sharingFactory: sharingFactory,
                            marketCapService: marketCapService)
    }
}
