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
import SoraFoundation
import SoraUIKit

import RobinHood

protocol ConfirmPassphraseViewModelProtocol {
    func setup()
}

final class ConfirmPassphraseViewModel {
    var setupItem: (([SoramitsuTableViewItemProtocol]) -> Void)?

    var wireframe: ConfirmPassphraseWireframeProtocol?
    var items: [SoramitsuTableViewItemProtocol] = []
    weak var view: ConfirmPassphraseViewProtocol?
    var currentStage: Int = 0
    var numbersItem: WordNumberItem?
    var quiz: Quiz?
    let mnemonic: [String]
    var interactor: AccountConfirmInteractorInputProtocol!
    
    init(mnemonic: [String]) {
        self.mnemonic = mnemonic
    }
}

extension ConfirmPassphraseViewModel: ConfirmPassphraseViewModelProtocol {
    func setup() {
        currentStage = 0
        numbersItem = nil
        let quiz = Quiz(words: mnemonic)
        self.quiz = quiz
        guard let variants = quiz.quizArray.first, let index = quiz.correctAnswers.first else {
            view?.setup(items: [])
            return
        }

        let numbersItem = WordNumberItem()
        numbersItem.variants = variants
        numbersItem.index = index
        numbersItem.tryHandler = { [weak self, weak numbersItem] variant in
            guard let self, let numbersItem, self.numbersItem === numbersItem,
                  let quiz = self.quiz, quiz.correctAnswers.indices.contains(self.currentStage) else { return }
            let correctVariant = self.mnemonic[quiz.correctAnswers[self.currentStage] - 1]
            if variant == correctVariant {
                self.currentStage += 1

                if self.currentStage < quiz.quizArray.count {
                    numbersItem.variants = quiz.quizArray[self.currentStage]
                    numbersItem.index = quiz.correctAnswers[self.currentStage]
                }

                numbersItem.currentStage = self.currentStage
                self.view?.update(items: [numbersItem])
                
                if self.currentStage == quiz.correctAnswers.count {
                    self.interactor.skipConfirmation()
                }
            } else {
                self.showErrorAlert(with: self.mnemonic)
            }
        }
        
        self.numbersItem = numbersItem
        view?.setup(items: [numbersItem])
    }
}

extension ConfirmPassphraseViewModel: AccountConfirmInteractorOutputProtocol {
    func didReceive(words: [String], afterConfirmationFail: Bool) {
        
    }

    @MainActor
    func didCompleteConfirmation(for account: AccountItem) {
        wireframe?.proceed(on: view?.controller)
    }

    /// Saving the confirmed wallet failed: the Keychain or the database
    /// refused a write, and nothing of it was kept. Offer to save it again,
    /// or to go through the check once more.
    func didReceive(error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let languages = LocalizationManager.shared.selectedLocale.rLanguages
            let retry = AlertPresentableAction(title: WalletUX.text("Try again")) { [weak self] in
                self?.interactor.skipConfirmation()
            }
            let restart = AlertPresentableAction(
                title: R.string.localizable.commonCancel(preferredLanguages: languages)
            ) { [weak self] in
                self?.setup()
            }
            let message = (error as? LocalizedError)?.errorDescription ?? WalletUX.text(
                "The wallet could not be saved on this iPhone. Your recovery phrase is unchanged. Try again.")
            let viewModel = AlertPresentableViewModel(
                title: R.string.localizable.operationErrorTitle(preferredLanguages: languages),
                message: message, actions: [retry, restart], closeAction: nil)
            self.wireframe?.present(viewModel: viewModel, style: .alert, from: self.view)
        }
    }
}

private extension ConfirmPassphraseViewModel {
    func showErrorAlert(with words: [String]) {
        let title = R.string.localizable.passphraseConfirmationErrorTitle(preferredLanguages: .currentLocale)
        let message = R.string.localizable.passphraseConfirmationErrorMessage(preferredLanguages: .currentLocale)
        let closeActionText = R.string.localizable.commonOk(preferredLanguages: .currentLocale)
        
        let closeAction = AlertPresentableAction(title: closeActionText) { [weak self] in
            guard let self = self, let item = self.numbersItem else { return }
            self.currentStage = 0
            let quiz = Quiz(words: words)
            self.quiz = quiz
            self.numbersItem?.variants = quiz.quizArray[self.currentStage]
            self.numbersItem?.index = quiz.correctAnswers[self.currentStage]
            self.numbersItem?.currentStage = self.currentStage
            self.view?.update(items: [item])
        }
        
        let viewModel = AlertPresentableViewModel(title: title, message: message, actions: [closeAction], closeAction: nil)
        wireframe?.present(viewModel: viewModel, style: .alert, from: view)
    }
}
