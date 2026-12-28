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

import BigInt
import SoraUIKit

protocol InputRewardAmountPresenterOutput: AnyObject {
    func updateReferral(balance: Decimal)
    func showAlert(withSuccess isSuccess: Bool)
    func showTransactionDetails(from controller: UIViewController?,
                                result: Result<String, Swift.Error>,
                                fee: Decimal,
                                amount: Decimal,
                                type: ReferralBondTransaction.ReferralTransactionType,
                                completion: (() -> Void)?)
}

/// XOR reserves use 18 decimal places. Count and multiply in whole units,
/// and refuse a result that cannot be displayed and submitted exactly.
enum ReferralAmounts {
    static func units(_ value: Decimal, precision: Int16 = 18) -> BigUInt? {
        guard !value.isNaN, value >= 0 else { return nil }
        if value == 0 { return 0 }
        return value.exactTransferUnits(precision: precision)
    }

    static func display(_ raw: BigUInt, precision: Int16 = 18) -> Decimal? {
        guard raw.bitWidth <= 128 else { return nil }
        if raw == 0 { return 0 }
        guard let result = Decimal.fromSubstrateAmount(raw, precision: precision),
              units(result, precision: precision) == raw else { return nil }
        return result
    }

    static func available(reserved: Decimal, price: Decimal) -> Decimal {
        guard let balance = units(reserved), let cost = units(price), cost > 0 else { return 0 }
        return display(balance / cost, precision: 0) ?? 0
    }

    static func amount(_ count: Decimal, price: Decimal) -> Decimal? {
        guard let n = units(count, precision: 0), let cost = units(price), cost > 0 else { return nil }
        return display(n * cost)
    }

    static func step(_ count: Decimal, increment: Bool) -> Decimal? {
        guard let n = units(count, precision: 0), increment || n > 0 else { return nil }
        return display(increment ? n + 1 : n - 1, precision: 0)
    }

    static func parsedCount(_ text: String) -> Decimal {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return 0 }
        let digits = text.drop(while: { $0 == "0" })
        guard digits.count <= 39, let count = BigUInt(String(digits)) else { return 0 }
        return display(count, precision: 0) ?? 0
    }

    struct Review {
        let amount: Decimal
        let closingReserve: Decimal
    }

    static func review(bond: Bool, count: Decimal, price: Decimal, fee: Decimal,
                       free: Decimal, reserved: Decimal) -> Review? {
        guard let n = units(count, precision: 0), n > 0,
              let cost = units(price), cost > 0,
              let charge = units(fee), charge > 0,
              let balance = units(free), balance >= charge,
              let reserve = units(reserved) else { return nil }
        let principal = n * cost
        guard let amount = display(principal) else { return nil }
        let spendable = balance - charge
        if bond {
            guard principal <= spendable, let closing = display(reserve + principal) else { return nil }
            return Review(amount: amount, closingReserve: closing)
        }
        guard principal <= reserve, (spendable + principal).bitWidth <= 128,
              let closing = display(reserve - principal) else { return nil }
        return Review(amount: amount, closingReserve: closing)
    }
}

final class InputRewardAmountPresenter: InvitationsCellDelegate {
    weak var view: InputRewardAmountViewInput?
    weak var output: InputRewardAmountPresenterOutput?
    private let fee: Decimal
    private let invitationPrice: Decimal
    private var previousBondedAmount: Decimal
    private var currentBondedAmount: Decimal
    private var type: InputRewardAmountType
    private var interactor: InputRewardAmountInteractorInputProtocol
    private let feeAsset: AssetInfo
    weak var viewModel: InvitationsViewModel?

    private var items: [CellViewModel] = []
    /// Nil until the balance is read. The button then reads it again.
    private var currentBalance: Decimal?
    private var currentInvitationCount: Decimal = 0
    private var pending: ReferralAmounts.Review?
    private var completed = false

    init(fee: Decimal,
         invitationPrice: Decimal,
         previousBondedAmount: Decimal,
         type: InputRewardAmountType,
         interactor: InputRewardAmountInteractorInputProtocol,
         feeAsset: AssetInfo) {
        self.fee = fee
        self.invitationPrice = invitationPrice
        self.previousBondedAmount = previousBondedAmount
        let count = type == .unbond ? ReferralAmounts.available(reserved: previousBondedAmount, price: invitationPrice) : 0
        self.currentInvitationCount = count
        self.currentBondedAmount = ReferralAmounts.amount(count, price: invitationPrice) ?? 0
        self.type = type
        self.interactor = interactor
        self.feeAsset = feeAsset
    }
}

extension InputRewardAmountPresenter: InputRewardAmountViewOutput {
    func willMove() {
        interactor.getBalance()
        view?.setupTitle(with: type.screenTitle)
    }
}

extension InputRewardAmountPresenter: InputRewardAmountViewDelegate {

}

extension InputRewardAmountPresenter: InputRewardAmountInteractorOutputProtocol {
    func received(_ balance: Decimal) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.received(balance) }
            return
        }
        self.currentBalance = balance
        showInput(balance: (NumberFormatter.cryptoAssets.stringFromDecimal(balance) ?? "") + " \(feeAsset.symbol)",
                  buttonTitle: type.buttonTitle, isEnabled: review(currentInvitationCount) != nil)
    }

    func balanceUnavailable() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.balanceUnavailable() }
            return
        }
        currentBalance = nil
        showInput(balance: " " + WalletUX.text("Unavailable"), buttonTitle: WalletUX.text("Try again"), isEnabled: true)
    }

    private func showInput(balance: String, buttonTitle: String, isEnabled: Bool) {
        let feeAmount = "\(invitationPrice) \(feeAsset.symbol)"
        let item = InvitationsViewModel(title: type.title,
                                        description: type.descriptionText(with: feeAmount) ,
                                        fee: fee,
                                        invitationPrice: invitationPrice,
                                        feeSymbol: feeAsset.symbol,
                                        balance: balance,
                                        bondedAmount: currentBondedAmount,
                                        buttonTitle: buttonTitle,
                                        isEnabled: isEnabled,
                                        delegate: self)
        
        items = [item]
        
        viewModel = item
        view?.setup(with: items)
    }

    func referralBalanceOperationReceived(with result: Result<String, Error>) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let submitted = self.pending else { return }
            self.pending = nil
            if case .success = result {
                self.completed = true
                self.output?.updateReferral(balance: submitted.closingReserve)
            }
            self.viewModel?.isEnabled = self.review(self.currentInvitationCount) != nil
            self.output?.showTransactionDetails(from: self.view?.controller,
                                                result: result,
                                                fee: self.fee,
                                                amount: submitted.amount,
                                                type: self.type != .bond ? .unbond : .bond,
                                                completion: {
                self.view?.pop()
            })
        }
    }
}

extension InputRewardAmountPresenter: ButtonCellDelegate {
    func buttonTapped() {
        guard currentBalance != nil else {
            guard viewModel?.isEnabled == true else { return }
            viewModel?.isEnabled = false
            interactor.getBalance()
            return
        }
        guard viewModel?.isEnabled == true, let terms = review(currentInvitationCount) else { return }
        pending = terms
        viewModel?.isEnabled = false
        interactor.sendReferralBalanceRequest(with: type, decimalBalance: terms.amount)
    }

    func isMinusEnabled(_ currentInvitationCount: Decimal) -> Bool {
        ReferralAmounts.step(currentInvitationCount, increment: false) != nil
    }

    func isPlusEnabled(_ currentInvitationCount: Decimal) -> Bool {
        guard let next = ReferralAmounts.step(currentInvitationCount, increment: true) else { return false }
        return review(next) != nil
    }

    func userChanged(_ currentInvitationCount: Decimal) {
        guard let viewModel else { return }
        self.currentInvitationCount = currentInvitationCount
        currentBondedAmount = ReferralAmounts.amount(currentInvitationCount, price: invitationPrice) ?? 0
        viewModel.bondedAmount = currentBondedAmount
        guard currentBalance != nil else { return }
        viewModel.isEnabled = review(currentInvitationCount) != nil
    }

    func networkFeeInfoButtonTapped() {
        present(message: R.string.localizable.polkaswapNetworkFeeInfo(preferredLanguages: .currentLocale),
                title: R.string.localizable.networkFee(preferredLanguages: .currentLocale),
                closeAction: R.string.localizable.commonOk(preferredLanguages: .currentLocale),
                from: view
        )
    }

    private func review(_ count: Decimal) -> ReferralAmounts.Review? {
        guard !completed, pending == nil, feeAsset.precision == 18, let currentBalance else { return nil }
        return ReferralAmounts.review(bond: type == .bond, count: count, price: invitationPrice,
                                      fee: fee, free: currentBalance, reserved: previousBondedAmount)
    }
}
