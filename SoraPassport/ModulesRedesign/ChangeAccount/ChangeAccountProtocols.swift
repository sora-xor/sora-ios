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

protocol ChangeAccountViewProtocol: ControllerBackedProtocol {
    var presenter: ChangeAccountPresenterProtocol? { get set }
    
    func update(with accountViewModels: [AccountMenuItem])
    func setSwitchingAccount(_ switching: Bool)
    func showAccountSwitchError()
}

protocol ChangeAccountPresenterProtocol: AnyObject {
    var view: ChangeAccountViewProtocol? { get set }
    
    func reload()
    func selectItem(at index: Int)
    func editItem(at index: Int)
    func onAction()
    func set(mode: ChangeAccountViewController.Mode)
    func endUpdating()
}

protocol ChangeAccountWireframeProtocol: AnyObject {
    @MainActor
    func showStart(from view: UIViewController, completion: @escaping () -> Void)
    func showEdit(account: AccountItem, from controller: UIViewController)
    @MainActor
    func showExportAccounts(accounts: [AccountItem], from controller: UIViewController)
    func showSignUp(from view: UIViewController, completion: @escaping () -> Void)
    func showAccountRestore(from view: UIViewController, completion: @escaping () -> Void)
}

protocol ChangeAccountViewFactoryProtocol: AnyObject {
    static func changeAccountViewController(with completion: @escaping () -> Void) -> ChangeAccountViewProtocol?
}
