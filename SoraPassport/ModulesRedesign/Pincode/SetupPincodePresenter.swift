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
import SoraUIKit

class SetupPincodePresenter: PinSetupPresenterProtocol {
    weak var view: PinSetupViewProtocol?
    var interactor: PinSetupInteractorInputProtocol!
    var wireframe: PinSetupWireframeProtocol!
    var isUpdateTo6Symbols: Bool = false
    var isNeedChangePinCode: Bool = false
    var completion: (() -> Void)?
    /// The entries stay as they are while a mismatch is shown or a confirmed
    /// PIN is being saved.
    private var isBusy = false
    
    var inputedPinCode: String = "" {
        didSet {
            view?.updateInputedCircles(with: inputedPinCode.count)
            view?.setupDeleteButton(isHidden: inputedPinCode.isEmpty)
        }
    }
    
    var savedPinCode: String = "" {
        didSet {
            let setup = R.string.localizable.pincodeSetYourPinCode(preferredLanguages: .currentLocale).capitalized
            let confirm = R.string.localizable.pincodeConfirmYourPinCode(preferredLanguages: .currentLocale).capitalized
            view?.setupTitleLabel(text: savedPinCode.isEmpty ? setup : confirm)
            view?.resetTitleColor()
        }
    }

    func start() {
        view?.setupTitleLabel(text: R.string.localizable.pincodeSetYourPinCode(preferredLanguages: .currentLocale).capitalized)
        view?.didChangeAccessoryState(enabled: false)
        view?.updatePinCodeSymbolsCount(with: 6)
    }

    func activateBiometricAuth() {}

    func cancel() {}

    func submit(pin: String) {
        if isNeedChangePinCode {
            interactor.change(pin: pin)
            return
        }
        interactor.process(pin: pin)
    }
    
    func deleteButtonTapped() {
        guard !isBusy, !inputedPinCode.isEmpty else { return }
        inputedPinCode = String(inputedPinCode.dropLast())
    }

    func padButtonTapped(with symbol: String) {
        guard !isBusy, inputedPinCode.count < 6 else {
            return
        }

        inputedPinCode += symbol
        view?.setupDeleteButton(isHidden: inputedPinCode.isEmpty)
        
        if !savedPinCode.isEmpty, savedPinCode == inputedPinCode {
            isBusy = true
            if isNeedChangePinCode {
                interactor.change(pin: savedPinCode)
                return
            }
            interactor.process(pin: savedPinCode)
            return
        }
        
        if !savedPinCode.isEmpty, savedPinCode != inputedPinCode, inputedPinCode.count == 6 {
            isBusy = true
            view?.animateWrongInputError() { [weak self] _ in
                self?.isBusy = false
                self?.savedPinCode = ""
                self?.inputedPinCode = ""
            }
            return
        }
        
        if inputedPinCode.count == 6 {
            savedPinCode = inputedPinCode
            inputedPinCode = ""
            return
        }
    }
}

extension SetupPincodePresenter: PinSetupInteractorOutputProtocol {
    func didStartWaitingBiometryDecision(
        type: AvailableBiometryType,
        completionBlock: @escaping (Bool) -> Void) {

        DispatchQueue.main.async { [weak self] in
            self?.view?.didRequestBiometryUsage(biometryType: type, completionBlock: completionBlock)
        }
    }

    func didSavePin() {
        DispatchQueue.main.async {
            guard self.isUpdateTo6Symbols else {
                if self.isNeedChangePinCode {
                    self.wireframe.dismiss(from: self.view)
                } else {
                    self.wireframe.showMain(from: self.view)
                }
                return
            }

            self.completion?()
        }
    }

    func didReceiveConfigError(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isBusy = false
            self.savedPinCode = ""
            self.inputedPinCode = ""
            let locale = LocalizationManager.shared.selectedLocale
            if let failure = error as? WalletOwnerPIN.Failure, failure == .newPINPending {
                // The change is saved and the next unlock finishes it: say
                // which PIN to use, then leave as after a completed change.
                self.wireframe.present(
                    message: failure.errorDescription,
                    title: nil,
                    closeAction: R.string.localizable.commonOk(preferredLanguages: locale.rLanguages),
                    from: self.view,
                    completion: { [weak self] in self?.didSavePin() })
                return
            }
            if !self.wireframe.present(error: error, from: self.view, locale: locale) {
                self.wireframe.present(
                    message: WalletUX.text("The PIN update could not be completed. Try again. Your wallet keys are unchanged."),
                    title: R.string.localizable.operationErrorTitle(preferredLanguages: locale.rLanguages),
                    closeAction: R.string.localizable.commonOk(preferredLanguages: locale.rLanguages),
                    from: self.view)
            }
        }
    }

    func didChangeState(from: PinSetupInteractor.PinSetupState) {}
    func updatePinButtonTapped() {}
}
