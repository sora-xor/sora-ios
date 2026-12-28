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
import IrohaCrypto

protocol InputLinkInteractorInputProtocol: AnyObject {
    func sendSetReferrerRequest(with referrerAddress: String)
    func isCurrentUserAddress(with address: String) -> Bool
    func getAccountId(from address: String) -> Data?
    func referrerId(for address: String) -> Data?
}

extension InputLinkInteractorInputProtocol {
    func referrerId(for address: String) -> Data? {
        isCurrentUserAddress(with: address) ? nil : getAccountId(from: address)
    }
}

protocol InputLinkInteractorOutputProtocol: AnyObject {
    func setReferralRequestReceived(with result: Result<String, Swift.Error>)
}

final class InputLinkInteractor {
    weak var presenter: InputLinkInteractorOutputProtocol?

    private let operationManager: OperationManager
    private let operationFactory: ReferralsOperationFactoryProtocol
    private let addressFactory: SS58AddressFactory
    private let selectedAccountAddress: String
    private let isSelected: () -> Bool

    init(operationManager: OperationManager,
         operationFactory: ReferralsOperationFactoryProtocol,
         addressFactory: SS58AddressFactory,
         selectedAccountAddress: String,
         isSelected: @escaping () -> Bool = { true }) {
        self.operationManager = operationManager
        self.operationFactory = operationFactory
        self.addressFactory = addressFactory
        self.selectedAccountAddress = selectedAccountAddress
        self.isSelected = isSelected
    }
}

extension InputLinkInteractor: InputLinkInteractorInputProtocol {
    func sendSetReferrerRequest(with referrerAddress: String) {

        guard referrerAddress.utf8.count == 66, referrerAddress.hasPrefix("0x"),
              let peer = try? Data(hexStringSSF: referrerAddress), peer.count == 32,
              peer.toHex(includePrefix: true) == referrerAddress,
              let address = try? addressFactory.addressFromAccountId(data: peer, type: Chain.sora.addressType()),
              referrerId(for: address) == peer else {
            presenter?.setReferralRequestReceived(with: .failure(WalletNetworkOperationFactoryError.invalidReceiver))
            return
        }
        let operation = operationFactory.createExtrinsicSetReferrerOperation(with: referrerAddress)

        operation.completionBlock = { [weak self] in
            guard let result = operation.result else {
                self?.presenter?.setReferralRequestReceived(with: .failure(BaseOperationError.parentOperationCancelled))
                return
            }
            self?.presenter?.setReferralRequestReceived(with: result)
        }

        operationManager.enqueue(operations: [operation], in: .transient)
    }

    func getAccountId(from address: String) -> Data? {
        guard let addressType = try? addressFactory.extractAddressType(from: address),
              let accountId = try? addressFactory.accountId(fromAddress: address, type: addressType),
              accountId.count == 32,
              (try? addressFactory.addressFromAccountId(data: accountId, type: addressType)) == address else {
            return nil
        }

        return accountId
    }

    func referrerId(for address: String) -> Data? {
        let network = Chain.sora.addressType()
        guard isSelected(),
              let owner = getAccountId(from: selectedAccountAddress),
              let peer = getAccountId(from: address), owner != peer,
              (try? addressFactory.addressFromAccountId(data: owner, type: network)) == selectedAccountAddress,
              (try? addressFactory.addressFromAccountId(data: peer, type: network)) == address else { return nil }
        return peer
    }

    func isCurrentUserAddress(with address: String) -> Bool {
        guard let selectedId = getAccountId(from: selectedAccountAddress),
              let candidateId = getAccountId(from: address) else { return false }
        return selectedId == candidateId
    }
}
