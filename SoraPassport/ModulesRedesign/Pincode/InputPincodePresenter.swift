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
import SoraFoundation
import SoraUIKit

enum InputMode {
    case verify
    case create
    case confirm
    
    var title: String {
        switch self {
        case .confirm: return R.string.localizable.pincodeConfirmYourPinCode(preferredLanguages: .currentLocale).capitalized
        case .create: return R.string.localizable.pincodeSetYourPinCode(preferredLanguages: .currentLocale).capitalized
        case .verify: return R.string.localizable.pincodeEnterPinCode(preferredLanguages: .currentLocale).capitalized
        }
    }
}

class InputPincodePresenter: PinSetupPresenterProtocol {
    weak var view: PinSetupViewProtocol?
    var wireframe: PinSetupWireframeProtocol!
    var interactor: LocalAuthInteractorInputProtocol!
    var isNeedUpdateTo6Symbols: Bool = false
    let formatter = DateComponentsFormatter()
    private var verificationPinLength: Int?
    private var isCheckingPin = false
    private var isLoadingPinLength = false
    private var isOwnerPinRequired = false
    private var enrollmentDecision = UUID()
    private weak var enrollmentAlert: UIAlertController?
    
    public var mode: InputMode = .verify {
        didSet {
            view?.setupTitleLabel(text: mode == .verify ? verifyTitle : mode.title)
            view?.resetTitleColor()
        }
    }

    /// Says why Face ID or Touch ID did not start this time.
    private var verifyTitle: String {
        isOwnerPinRequired ? LocalAuthInteractor.ownerPinEntryTitle : InputMode.verify.title
    }
    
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
        requestPinLength()
        mode = .verify
        if let date = interactor.getInputBlockDate(), date.timeIntervalSinceNow > 0 {
            view?.blockUserInputUntil(date: date)
            return
        }

        view?.didChangeAccessoryState(enabled: interactor.allowManualBiometryAuth)
        interactor.startAuth { [weak self] in
            self?.view?.askBiometryPermission()
        }
    }

    func cancel() {}

    func activateBiometricAuth() {
        interactor.startAuth { [weak self] in
            self?.view?.askBiometryPermission()
        }
    }

    func submit(pin: String) {
        interactor.process(pin: pin)
    }
    
    func updatePinButtonTapped() {
        mode = .create
        inputedPinCode = ""
        isCheckingPin = false
        view?.updatePinCodeSymbolsCount(with: 6)
    }
    
    func deleteButtonTapped() {
        guard !isCheckingPin, !inputedPinCode.isEmpty else { return }
        inputedPinCode = String(inputedPinCode.dropLast())
    }

    func padButtonTapped(with symbol: String) {
        if mode == .verify, verificationPinLength == nil {
            if !isLoadingPinLength { requestPinLength() }
            return
        }
        let requiredLength = mode == .verify ? verificationPinLength : 6
        guard let requiredLength, !isCheckingPin, inputedPinCode.count < requiredLength,
              symbol.count == 1, symbol.allSatisfy({ $0.isNumber }) else { return }

        inputedPinCode += symbol
        view?.setupDeleteButton(isHidden: inputedPinCode.isEmpty)
        
        if inputedPinCode.count == requiredLength, mode == .verify {
            isCheckingPin = true
            interactor.process(pin: inputedPinCode)
            return
        }
        
        if !savedPinCode.isEmpty, savedPinCode == inputedPinCode {
            // One change at a time: the entries stay as they are until it ends.
            isCheckingPin = true
            interactor.updatePin(pin: savedPinCode) {
                performWalletUI { self.wireframe.showMain(from: self.view) }
            }
            return
        }
        
        if !savedPinCode.isEmpty, savedPinCode != inputedPinCode, inputedPinCode.count == 6 {
            isCheckingPin = true
            view?.animateWrongInputError() { [weak self] _ in
                self?.isCheckingPin = false
                self?.savedPinCode = ""
                self?.inputedPinCode = ""
                self?.mode = .create
            }
            return
        }
        
        if inputedPinCode.count == 6 {
            savedPinCode = inputedPinCode
            inputedPinCode = ""
            return
        }
    }
    private func requestPinLength() {
        isLoadingPinLength = true
        view?.setupTitleLabel(text: "Checking PIN availability…")
        interactor.getPinCodeCount()
    }

}

extension InputPincodePresenter: LocalAuthInteractorOutputProtocol {

    func didEnterWrongPincode() {
        DispatchQueue.main.async { [weak self] in
            self?.view?.animateWrongInputError() { [weak self] _ in
                guard let self, self.mode == .verify else { return }
                self.inputedPinCode = ""
                self.isCheckingPin = false
                self.mode = .verify
            }
        }
    }

    func blockUserInputUntil(date: Date) {
        DispatchQueue.main.async { [weak self] in
            // The typed PIN was not checked; once the wait ends the keypad
            // takes a new one.
            self?.inputedPinCode = ""
            self?.isCheckingPin = false
            self?.view?.blockUserInputUntil(date: date)
        }
    }

    func reachedLastChancePinInput() {
        DispatchQueue.main.async { [weak self] in
            self?.view?.showLastChanceAlert()
        }
    }

    func didChangeState(from state: LocalAuthInteractor.LocalAuthState) {}
    
    func didCompleteAuth() {
        DispatchQueue.main.async {
            guard self.isNeedUpdateTo6Symbols else {
                self.wireframe.showMain(from: self.view)
                return
            }

            self.mode = .create
            self.view?.showUpdatePinRequestView()
        }
    }

    /// The PIN could not be checked for a reason other than a wrong PIN: the
    /// Keychain refused a read or a write just now. Nothing was changed. Say
    /// so and keep the keypad working, so the same PIN can be typed again.
    func didUnexpectedFail() {
        DispatchQueue.main.async { [weak self] in
            // A late answer about the current PIN has nothing to say about a
            // new one being entered or saved.
            guard let self, self.mode == .verify else { return }
            self.inputedPinCode = ""
            self.isCheckingPin = false
            self.isLoadingPinLength = false
            let locale = LocalizationManager.shared.selectedLocale
            self.wireframe.present(
                message: WalletUX.text("The PIN could not be checked just now. Your wallet keys are unchanged. Try again."),
                title: R.string.localizable.operationErrorTitle(preferredLanguages: locale.rLanguages),
                closeAction: R.string.localizable.commonOk(preferredLanguages: locale.rLanguages),
                from: self.view)
            self.view?.setupTitleLabel(text: self.verificationPinLength == nil
                ? "PIN unavailable. Unlock your iPhone, then tap a number to retry." : self.verifyTitle)
        }
    }

    /// The upgrade to six digits could not be finished. Never leave both entries
    /// full and the keypad silent: a saved change is in effect, so say which PIN
    /// to use and open the wallet; otherwise say so and start over from the
    /// current PIN.
    func didFailPinUpdate(_ error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.savedPinCode = ""
            self.inputedPinCode = ""
            let locale = LocalizationManager.shared.selectedLocale
            let close = R.string.localizable.commonOk(preferredLanguages: locale.rLanguages)
            let failure = error as? WalletOwnerPIN.Failure
            if failure == .newPINPending {
                self.wireframe.present(
                    message: failure?.errorDescription, title: nil, closeAction: close, from: self.view,
                    completion: { [weak self] in
                        performWalletUI { [weak self] in self?.wireframe.showMain(from: self?.view) }
                    })
                return
            }
            self.wireframe.present(
                message: failure?.errorDescription
                    ?? WalletUX.text("The PIN update could not be completed. Try again. Your wallet keys are unchanged."),
                title: R.string.localizable.operationErrorTitle(preferredLanguages: locale.rLanguages),
                closeAction: close, from: self.view)
            self.isCheckingPin = false
            self.verificationPinLength = nil
            self.start()
        }
    }

    func setupPinCodeSymbols(with count: Int) {
        isLoadingPinLength = false
        guard mode == .verify else { return }
        guard count == 4 || count == 6 else {
            verificationPinLength = nil
            view?.setupTitleLabel(text: "PIN unavailable. Unlock your iPhone, then tap a number to retry.")
            return
        }
        view?.setupTitleLabel(text: verifyTitle)
        verificationPinLength = count
        isNeedUpdateTo6Symbols = count == 4
        view?.updatePinCodeSymbolsCount(with: count)
    }

    func didRequireOwnerPinEntry() {
        isOwnerPinRequired = true
        view?.didChangeAccessoryState(enabled: false)
        guard mode == .verify, verificationPinLength != nil, !isCheckingPin else { return }
        view?.setupTitleLabel(text: verifyTitle)
    }

    func didRequireEnrollmentDecision(type: AvailableBiometryType, completion: @escaping (Bool) -> Void) {
        let decision = UUID()
        enrollmentDecision = decision
        DispatchQueue.main.async { [weak self] in
            guard let self, self.enrollmentDecision == decision else { return }
            self.enrollmentAlert = self.view?.askToKeepChangedBiometry(type: type, completion: completion)
        }
    }

    func didInvalidatePendingPin() {
        enrollmentDecision = UUID()
        enrollmentAlert?.dismiss(animated: false)
        enrollmentAlert = nil
        inputedPinCode = ""
        isCheckingPin = false
    }
}
