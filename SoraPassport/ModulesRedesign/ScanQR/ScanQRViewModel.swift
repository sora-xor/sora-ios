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
import RobinHood
import SoraFoundation
import SoraUIKit
import AVFoundation
import Photos
import IrohaCrypto
import SSFUtils

enum ImageGalleryError: Error {
    case accessDeniedPreviously
    case accessDeniedNow
    case accessRestricted
    case unknownAuthorizationStatus
}

protocol ScanQRViewModelProtocol {
    func prepareAppearance()
    func handleAppearance()
    func prepareDismiss()
    func handleDismiss()
    func activateImport()
}

struct ScanQRResult {
    let firstName: String
    var receiverInfo: ReceiveInfo?
}

private final class IrohaConnectOrInvoiceMatcher: WalletQRMatcherProtocol {
    let invoiceMatcher: InvoiceScanMatcher

    init(invoiceMatcher: InvoiceScanMatcher) {
        self.invoiceMatcher = invoiceMatcher
    }

    func match(code: String) -> Bool {
        if let url = URL(string: code),
           IrohaConnectCoordinator.shared.canHandle(url) {
            return true
        }
        return invoiceMatcher.match(code: code)
    }
}

struct ScanQRPhotoAccess {
    var status: () -> PHAuthorizationStatus
    var request: (@escaping (PHAuthorizationStatus) -> Void) -> Void

    static var live: ScanQRPhotoAccess {
        .init(status: { PHPhotoLibrary.authorizationStatus() },
              request: { PHPhotoLibrary.requestAuthorization($0) })
    }
}

final class ScanQRViewModel: NSObject {
    enum ScanState {
        case initializing(accessRequested: Bool)
        case inactive
        case active
        case processing(receiverInfo: ReceiveInfo, operation: CancellableCall)
        case failed(code: String)
    }
    
    weak var view: ScanQRViewProtocol?

    private(set) var networkService: WalletServiceProtocol

    private let qrScanService: WalletQRCaptureServiceProtocol
    private let qrCoderFactory: WalletQRCoderFactoryProtocol
    private let localSearchEngine: InvoiceLocalSearchEngineProtocol?
    private(set) var scanState: ScanState = .initializing(accessRequested: false)
    private let completion: ((ScanQRResult) -> Void)?
    private let wireframe: ScanQRWireframeProtocol
    private let qrEncoder: WalletQREncoderProtocol
    private let sharingFactory: AccountShareFactoryProtocol
    private let assetManager: AssetManagerProtocol?
    private let assetsProvider: AssetProviderProtocol?
    private let networkFacade: WalletNetworkOperationFactoryProtocol?
    private let providerFactory: BalanceProviderFactory
    private let feeProvider: FeeProviderProtocol
    private let marketCapService: MarketCapServiceProtocol
    private var isOpeningIrohaConnect = false
    private var activeLookupID: UUID?
    private var hasCaptureSession = false
    private let photoAccess: ScanQRPhotoAccess
    private var photoPermissionRequest: UUID?
    private var photoExtractionRequest: UUID?
    
    
    var qrExtractionService: WalletQRExtractionServiceProtocol?
    private let isGeneratedQRCodeScreenShown: Bool
    private let walletAddress = SelectedWalletSettings.shared.currentAccount?.address

    init(networkService: WalletServiceProtocol,
         localSearchEngine: InvoiceLocalSearchEngineProtocol?,
         qrScanServiceFactory: WalletQRCaptureServiceFactoryProtocol,
         qrCoderFactory: WalletQRCoderFactoryProtocol,
         wireframe: ScanQRWireframeProtocol = ScanQRWireframe(),
         qrEncoder: WalletQREncoderProtocol,
         sharingFactory: AccountShareFactoryProtocol,
         assetManager: AssetManagerProtocol?,
         assetsProvider: AssetProviderProtocol?,
         networkFacade: WalletNetworkOperationFactoryProtocol?,
         isGeneratedQRCodeScreenShown: Bool,
         providerFactory: BalanceProviderFactory,
         feeProvider: FeeProviderProtocol,
         marketCapService: MarketCapServiceProtocol,
         completion: ((ScanQRResult) -> Void)?,
         photoAccess: ScanQRPhotoAccess = .live) {
        self.networkService = networkService
        self.photoAccess = photoAccess
        self.localSearchEngine = localSearchEngine
        self.qrExtractionService = WalletQRExtractionService(processingQueue: .global())
        self.completion = completion
        self.qrCoderFactory = qrCoderFactory
        self.wireframe = wireframe
        self.qrEncoder = qrEncoder
        self.sharingFactory = sharingFactory
        self.assetManager = assetManager
        self.assetsProvider = assetsProvider
        self.networkFacade = networkFacade
        self.isGeneratedQRCodeScreenShown = isGeneratedQRCodeScreenShown
        self.providerFactory = providerFactory
        self.feeProvider = feeProvider
        self.marketCapService = marketCapService

        let qrDecoder = qrCoderFactory.createDecoder()
        let invoiceMatcher = InvoiceScanMatcher(decoder: qrDecoder)
        let contentMatcher = IrohaConnectOrInvoiceMatcher(
            invoiceMatcher: invoiceMatcher
        )

        self.qrScanService = qrScanServiceFactory.createService(with: contentMatcher,
                                                                delegate: nil,
                                                                delegateQueue: nil)

        super.init()
        self.qrScanService.delegate = self
    }
    
    private func handleQRService(error: Error) {
        if let captureError = error as? WalletQRCaptureServiceError {
            handleQRCaptureService(error: captureError)
            return
        }

        if let extractionError = error as? WalletQRExtractionServiceError {
            handleQRExtractionService(error: extractionError)
            return
        }

        if let imageGalleryError = error as? ImageGalleryError {
            handleImageGallery(error: imageGalleryError)
        }
    }

    private func handleQRCaptureService(error: WalletQRCaptureServiceError) {
        guard case .initializing(let alreadyAskedAccess) = scanState, !alreadyAskedAccess else {
            return
        }

        scanState = .initializing(accessRequested: true)
        view?.showCameraUnavailable()

        switch error {
        case .deviceAccessRestricted: break
        case .deviceAccessDeniedPreviously:
            let message = L10n.InvoiceScan.Error.cameraRestrictedPreviously
            let title = L10n.InvoiceScan.Error.cameraTitle
            view?.askOpenApplicationSettings(with: message, title: title, from: view, locale: Locale.current)
        default:
            break
        }
    }

    private func handleQRExtractionService(error: WalletQRExtractionServiceError) {
        let message = L10n.InvoiceScan.Error.extractFail
        view?.presentAlert(title: message)
    }

    private func handleImageGallery(error: ImageGalleryError) {
        view?.showPhotoAccess(false)
        switch error {
        case .accessRestricted: break
        case .accessDeniedPreviously:
            let message = L10n.InvoiceScan.Error.galleryRestrictedPreviously
            let title = L10n.InvoiceScan.Error.galleryTitle
            view?.askOpenApplicationSettings(with: message, title: title, from: view, locale: Locale.current)
        default:
            break
        }
    }

    private func handleReceived(captureSession: AVCaptureSession) {
        if case .initializing = scanState {
            hasCaptureSession = true
            scanState = .active

            view?.didReceive(session: captureSession)
        }
    }

    private func handleMatched(receiverInfo: ReceiveInfo) {
        switch scanState {
        case .processing(let previous, let operation) where previous != receiverInfo:
            activeLookupID = nil
            scanState = .active
            operation.cancel()
        case .active:
            break
        default:
            return
        }

        if isOwnAccount(receiverInfo.accountId) {
            let message = L10n.InvoiceScan.Error.match
            view?.presentAlert(title: message)
            return
        }

        performProcessing(of: receiverInfo)
    }

    private func isOwnAccount(_ identifier: String) -> Bool {
        guard let current = SelectedWalletSettings.shared.currentAccount else { return false }
        if identifier == current.identifier { return true }
        // WalletQRDecoder supplies the account bytes as hex, while the wallet uses SS58.
        guard let accountId = try? Data(hexStringSSF: identifier), accountId.count == 32 else { return false }
        return current.publicKeyData.matchPublicKeyToAccountId(accountId)
    }

    private func handleFailedMatching(for code: String) {
        let message = L10n.InvoiceScan.Error.extractFail
        view?.presentAlert(title: message)
    }

    @discardableResult
    private func handleIrohaConnect(code: String) -> Bool {
        guard
            !isOpeningIrohaConnect,
            let url = URL(string: code),
            IrohaConnectCoordinator.shared.canHandle(url)
        else {
            return isOpeningIrohaConnect
        }
        guard
            let controller = view?.controller,
            let window = controller.viewIfLoaded?.window
        else {
            return false
        }

        isOpeningIrohaConnect = true
        scanState = .inactive
        qrScanService.stop()
        controller.dismiss(animated: true) {
            IrohaConnectCoordinator.shared.handle(url, in: window)
        }
        return true
    }

    private func performProcessing(of receiverInfo: ReceiveInfo) {
        if let searchData = localSearchEngine?.searchByAccountId(receiverInfo.accountId),
           searchData.accountId == receiverInfo.accountId {
            guard searchData.firstName != SelectedWalletSettings.shared.currentAccount?.identifier else {
                let message = L10n.InvoiceScan.Error.match
                view?.presentAlert(title: message)
                return
            }
            scanState = .active

            completeTransferFoundAccount(searchData, receiverInfo: receiverInfo)
        } else {
            let lookupID = UUID()
            activeLookupID = lookupID
            let operation = networkService.search(for: receiverInfo.accountId,
                                                  runCompletionIn: .main) { [weak self] result in
                // Queue even a synchronous callback until its operation has been
                // published, and bind it to this scan rather than the next one.
                DispatchQueue.main.async {
                    guard let self, self.activeLookupID == lookupID else { return }
                    self.activeLookupID = nil
                    guard let result else {
                        self.handleProcessing(error: WalletNetworkOperationFactoryError.invalidContext)
                        return
                    }
                    switch result {
                    case let .success(searchResult):
                        self.handleProcessing(searchResult: searchResult ?? [])
                    case let .failure(error):
                        self.handleProcessing(error: error)
                    }
                }
            }

            scanState = .processing(receiverInfo: receiverInfo, operation: operation)
        }
    }

    private func handleProcessing(searchResult: [SearchData]) {
        guard case .processing(let receiverInfo, _) = scanState else {
            return
        }

        scanState = .active

        // Contact search also returns partial addresses and matching names.
        guard let foundAccount = searchResult.first(where: { $0.accountId == receiverInfo.accountId }) else {
            let message = L10n.InvoiceScan.Error.userNotFound
            view?.presentAlert(title: message)
            return
        }
        
        guard foundAccount.firstName != SelectedWalletSettings.shared.currentAccount?.identifier else {
            let message = L10n.InvoiceScan.Error.match
            view?.presentAlert(title: message)
            return
        }

        completeTransferFoundAccount(foundAccount, receiverInfo: receiverInfo)
    }

    private func completeTransferFoundAccount(_ foundAccount: SearchData, receiverInfo: ReceiveInfo) {
        activeLookupID = nil
        scanState = .inactive
        view?.controller.dismiss(animated: true, completion: { [weak self] in
            self?.completion?(ScanQRResult(firstName: foundAccount.firstName, receiverInfo: receiverInfo))
        })
    }

    private func handleProcessing(error: Error) {
        guard case .processing = scanState else {
            return
        }

        scanState = .active

        if let contentConvertible = error as? WalletErrorContentConvertible {
            view?.presentAlert(title: contentConvertible.toErrorContent(for: .current).title)
        } else {
            let message = L10n.InvoiceScan.Error.noInternet
            view?.presentAlert(title: message)
        }

    }
    
    func presentImageGallery(from view: ControllerBackedProtocol?) {
        guard photoPermissionRequest == nil else { return }
        let photoAuthorizationStatus = photoAccess.status()
        switch photoAuthorizationStatus {
        case .notDetermined:
            let request = UUID()
            photoPermissionRequest = request
            photoAccess.request({ [weak self, weak view] (newStatus) in
                DispatchQueue.main.async {
                    guard let self, self.photoPermissionRequest == request else { return }
                    self.photoPermissionRequest = nil
                    if newStatus == .authorized || newStatus == .limited {
                        self.presentGallery(from: view)
                    } else {
                        self.didFail(with: ImageGalleryError.accessDeniedNow)
                    }
                }
            })
        case .restricted:
            didFail(with: ImageGalleryError.accessRestricted)
        case .denied:
            didFail(with: ImageGalleryError.accessDeniedPreviously)
        default:
            presentGallery(from: view)
        }
    }
    
    private func presentGallery(from view: ControllerBackedProtocol?) {
        self.view?.showPhotoAccess(true)
        let imagePicker = UIImagePickerController()
        imagePicker.sourceType = .photoLibrary
        imagePicker.delegate = self

        view?.controller.present(imagePicker,
                                 animated: true,
                                 completion: nil)
    }
    
    private func didCompleteImageSelection(with selectedImages: [UIImage]) {
        if let image = selectedImages.first {
            let qrDecoder = qrCoderFactory.createDecoder()
            let invoiceMatcher = InvoiceScanMatcher(decoder: qrDecoder)
            let matcher = IrohaConnectOrInvoiceMatcher(
                invoiceMatcher: invoiceMatcher
            )

            let request = UUID()
            photoExtractionRequest = request
            qrExtractionService?.extract(from: image,
                                         using: matcher,
                                         dispatchCompletionIn: .main) { [weak self] result in
                // A gallery extraction can finish after its scanner was closed.
                // Such a result must not open a connection or present an alert.
                guard let self, self.photoExtractionRequest == request else { return }
                self.photoExtractionRequest = nil
                switch result {
                case let .success(code):
                    if self.handleIrohaConnect(code: code) == true {
                        return
                    }
                    if let recieverInfo = invoiceMatcher.receiverInfo {
                        self.handleMatched(receiverInfo: recieverInfo)
                    } else {
                        self.handleFailedMatching(for: code)
                    }
                case .failure(let error):
                    self.handleQRService(error: error)
                }
            }
        }
    }

    private func didFail(with error: Error) {
        handleQRService(error: error)
    }
}

extension ScanQRViewModel: WalletQRCaptureServiceDelegate {
    func qrCapture(service: WalletQRCaptureServiceProtocol, didSetup captureSession: AVCaptureSession) {
        DispatchQueue.main.async {
            self.handleReceived(captureSession: captureSession)
        }
    }

    func qrCapture(service: WalletQRCaptureServiceProtocol, didMatch code: String) {
        DispatchQueue.main.async {
            switch self.scanState {
            case .active, .processing: break
            default: return
            }
            if self.handleIrohaConnect(code: code) {
                return
            }
            // The capture queue can match a later frame before this callback runs.
            // Decode the code delivered with this event using a separate decoder.
            guard let receiverInfo = try? self.qrCoderFactory.createDecoder().decode(data: Data(code.utf8)) else {
                self.handleFailedMatching(for: code)
                return
            }
            self.handleMatched(receiverInfo: receiverInfo)
        }
    }

    func qrCapture(service: WalletQRCaptureServiceProtocol, didFailMatching code: String) {
        DispatchQueue.main.async {
            switch self.scanState {
            case .active, .processing: break
            default: return
            }
            if self.handleIrohaConnect(code: code) {
                return
            }
            self.handleFailedMatching(for: code)
        }
    }

    func qrCapture(service: WalletQRCaptureServiceProtocol, didReceive error: Error) {
        DispatchQueue.main.async {
            self.handleQRService(error: error)
        }
    }
}

extension ScanQRViewModel: ScanQRViewModelProtocol {
    func prepareAppearance() {
        if !hasCaptureSession, case .inactive = scanState {
            scanState = .initializing(accessRequested: false)
        }
        qrScanService.start()
    }

    func handleAppearance() {
        if case .inactive = scanState {
            scanState = .active
        }
    }

    func prepareDismiss() {
        photoPermissionRequest = nil
        photoExtractionRequest = nil
        activeLookupID = nil
        if case .processing(_, let operation) = scanState {
            operation.cancel()
        }

        scanState = .inactive
    }

    func handleDismiss() {
        qrScanService.stop()
    }

    func activateImport() {
        if qrExtractionService != nil {
            presentImageGallery(from: view)
        }
    }
    
    @MainActor
    func showMyQrCode() {
        if isGeneratedQRCodeScreenShown {
            view?.controller.dismiss(animated: true)
            return
        }

        guard let currentAccount = SelectedWalletSettings.shared.currentAccount,
              currentAccount.address == walletAddress else { return }
        let accountId = try? SS58AddressFactory().accountId(fromAddress: currentAccount.identifier,
                                                            type: currentAccount.addressType).toHex(includePrefix: true)
        wireframe.showGenerateQR(
            on: view?.controller,
            accountId: accountId ?? "",
            address: currentAccount.address,
            username: currentAccount.username,
            qrEncoder: qrEncoder,
            sharingFactory: sharingFactory,
            assetManager: assetManager,
            assetsProvider: assetsProvider,
            networkFacade: networkFacade,
            providerFactory: providerFactory,
            feeProvider: feeProvider,
            marketCapService: marketCapService
        ) { [weak self] in
            self?.qrScanService.start()
        }
    }
}

extension ScanQRViewModel: UIImagePickerControllerDelegate & UINavigationControllerDelegate {
    @objc func imagePickerController(_ picker: UIImagePickerController,
                                     didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {

        if let originalImage = info[UIImagePickerController.InfoKey.originalImage] as? UIImage {
            didCompleteImageSelection(with: [originalImage])
        } else {
            didCompleteImageSelection(with: [])
        }

        picker.presentingViewController?.dismiss(animated: true, completion: nil)
    }

    @objc func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        didCompleteImageSelection(with: [])
        picker.presentingViewController?.dismiss(animated: true, completion: nil)
    }
}
