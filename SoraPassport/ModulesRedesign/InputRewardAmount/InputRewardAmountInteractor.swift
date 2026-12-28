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

import BigInt
import RobinHood

protocol InputRewardAmountInteractorInputProtocol: AnyObject {
    func getBalance()

    func sendReferralBalanceRequest(with type: InputRewardAmountType, decimalBalance: Decimal)
}

protocol InputRewardAmountInteractorOutputProtocol: AnyObject {
    func received(_ balance: Decimal)
    /// The balance could not be read. It is not known, so it is not zero either.
    func balanceUnavailable()
    func referralBalanceOperationReceived(with result: Result<String, Error>)
}

final class InputRewardAmountInteractor {
    weak var presenter: InputRewardAmountInteractorOutputProtocol?

    private var networkFacade: WalletNetworkOperationFactoryProtocol?
    private let operationFactory: ReferralsOperationFactoryProtocol
    private let feeAsset: AssetInfo
    private let isSelected: () -> Bool

    init(networkFacade: WalletNetworkOperationFactoryProtocol,
         operationFactory: ReferralsOperationFactoryProtocol,
         feeAsset: AssetInfo,
         isSelected: @escaping () -> Bool = { true }) {
        self.networkFacade = networkFacade
        self.operationFactory = operationFactory
        self.feeAsset = feeAsset
        self.isSelected = isSelected
    }
}

extension InputRewardAmountInteractor: InputRewardAmountInteractorInputProtocol {
    func getBalance() {
        guard let operation = networkFacade?.fetchBalanceOperation([feeAsset.identifier]) else {
            presenter?.balanceUnavailable()
            return
        }
        operation.targetOperation.completionBlock = { [weak self] in
            let balances = try? operation.targetOperation.extractResultData()
            if let balance = (balances ?? nil)?.first, !balance.isUnavailable {
                self?.presenter?.received(balance.balance.decimalValue)
            } else {
                self?.presenter?.balanceUnavailable()
            }
        }
        OperationManagerFacade.sharedManager.enqueue(operations: operation.allOperations, in: .transient)
    }

    func sendReferralBalanceRequest(with type: InputRewardAmountType, decimalBalance: Decimal) {
        guard isSelected(), feeAsset.precision == 18,
              let balance = decimalBalance.exactTransferUnits(precision: 18) else {
            presenter?.referralBalanceOperationReceived(
                with: .failure(WalletNetworkOperationFactoryError.invalidAmount)
            )
            return
        }

        let operation = type == .unbond
            ? operationFactory.createExtrinsicUnreserveReferralBalanceOperation(with: balance)
            : operationFactory.createExtrinsicReserveReferralBalanceOperation(with: balance)

        operation.completionBlock = { [weak self] in
            guard let result = operation.result else {
                self?.presenter?.referralBalanceOperationReceived(with: .failure(BaseOperationError.parentOperationCancelled))
                return
            }
            self?.presenter?.referralBalanceOperationReceived(with: result)
        }

        OperationManagerFacade.sharedManager.enqueue(operations: [operation], in: .transient)
    }
}
