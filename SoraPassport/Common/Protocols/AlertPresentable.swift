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

struct AlertPresentableAction {
    enum Style {
        case normal
        case destructive
        case cancel
    }

    var title: String
    var handler: (() -> Void)?
    var style: Style

    init(title: String, style: Style = .normal, handler: @escaping () -> Void) {
        self.title = title
        self.handler = handler
        self.style = style
    }

    init(title: String, style: Style = .normal) {
        self.title = title
        self.style = style
    }
}

struct AlertPresentableViewModel {
    let title: String?
    let message: String?
    let actions: [AlertPresentableAction]
    let closeAction: String?
}

protocol AlertPresentable: AnyObject {
    func present(message: String?, title: String?,
                 closeAction: String?,
                 from view: ControllerBackedProtocol?)
    
    func present(message: String?, title: String?,
                 closeAction: String?,
                 from view: ControllerBackedProtocol?,
                 completion: @escaping () -> Void)

    func present(viewModel: AlertPresentableViewModel,
                 style: UIAlertController.Style,
                 from view: ControllerBackedProtocol?)
}

extension AlertPresentableAction.Style {
    var uialertStyle: UIAlertAction.Style {
        switch self {
        case .normal:
            return .default
        case .cancel:
            return .cancel
        case .destructive:
            return .destructive
        }
    }
}

extension AlertPresentable {
    func present(message: String?, title: String?,
                 closeAction: String?,
                 from view: ControllerBackedProtocol?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.present(message: message, title: title, closeAction: closeAction, from: view)
            }
            return
        }

        var currentController = view?.controller

        if currentController == nil {
            currentController = UIApplication.shared.delegate?.window??.rootViewController
        }

        guard let controller = currentController else {
            return
        }

        UIAlertController.present(message: message,
                                  title: title,
                                  closeAction: closeAction,
                                  with: controller)
    }
    
    func present(message: String?, title: String?,
                 closeAction: String?,
                 from view: ControllerBackedProtocol?,
                 completion: @escaping () -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.present(message: message, title: title, closeAction: closeAction, from: view, completion: completion)
            }
            return
        }

        var currentController = view?.controller

        if currentController == nil {
            currentController = UIApplication.shared.delegate?.window??.rootViewController
        }

        guard let controller = currentController else {
            return
        }

        UIAlertController.present(message: message,
                                  title: title,
                                  closeAction: closeAction,
                                  with: controller,
                                  completion: completion)
    }

    func present(viewModel: AlertPresentableViewModel,
                 style: UIAlertController.Style,
                 from view: ControllerBackedProtocol?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async {
                self.present(viewModel: viewModel, style: style, from: view)
            }
            return
        }

        var currentController = view?.controller

        if currentController == nil {
            currentController = UIApplication.shared.delegate?.window??.rootViewController
        }

        guard let controller = currentController else {
            return
        }

        let alertView = UIAlertController(title: viewModel.title,
                                          message: viewModel.message,
                                          preferredStyle: style)

        viewModel.actions.forEach { action in
            let alertAction = UIAlertAction(title: action.title, style: action.style.uialertStyle) { _ in
                action.handler?()
            }

            alertView.addAction(alertAction)
        }

        if let closeAction = viewModel.closeAction {
            let action = UIAlertAction(title: closeAction,
                                       style: .cancel,
                                       handler: nil)
            alertView.addAction(action)
        }

        controller.present(alertView, animated: true, completion: nil)
    }
}

extension UIAlertController {
    public nonisolated static func present(
        message: String?, title: String?, closeAction: String?,
        with presenter: UIViewController, completion: (() -> Void)? = nil
    ) {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                showMessage(message, title: title, closeAction: closeAction, from: presenter, completion: completion)
            }
        } else {
            DispatchQueue.main.async {
                showMessage(message, title: title, closeAction: closeAction, from: presenter, completion: completion)
            }
        }
    }

    @MainActor
    private static func showMessage(
        _ message: String?, title: String?, closeAction: String?,
        from presenter: UIViewController, completion: (() -> Void)?
    ) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: closeAction, style: .cancel) { _ in completion?() })
        presenter.present(alert, animated: true)
    }
}
