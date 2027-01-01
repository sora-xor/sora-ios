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
import IrohaCrypto
import RobinHood
import SSFUtils
import Combine
import SSFStorageQueryKitFixed

protocol UserFarmsServiceProtocol: Actor {
    var userFarms: AnyPublisher<[UserFarm], Never> { get }
    func subscribeUserFarms(to baseAssetId: String, targetAssetId: String) async throws
}

actor UserFarmsService {
    var userFarms: AnyPublisher<[UserFarm], Never> {
        userFarmsSubject.eraseToAnyPublisher()
    }
    
    let userFarmsSubject = PassthroughSubject<[UserFarm], Never>()
    
    weak var poolsService: PoolsServiceInputProtocol?
    private let operationManager = OperationManager()
    
    private let selectedAccount: () -> AccountItem?
    private let connection: () -> JSONRPCEngine?
    private let runtimeOperation: () -> BaseOperation<RuntimeCoderFactoryProtocol>?
    private struct Subscription {
        let engine: JSONRPCEngine
        let identifier: UInt16
        let worker: Task<Void, Never>

        func cancel() {
            worker.cancel()
            engine.cancelForIdentifier(identifier)
        }
    }

    private var subscription: Subscription?

    init(selectedAccount: @escaping () -> AccountItem? = { SelectedWalletSettings.shared.currentAccount },
         connection: @escaping () -> JSONRPCEngine? = {
             ChainRegistryFacade.sharedRegistry.getConnection(for: Chain.sora.genesisHash())
         },
         runtimeOperation: @escaping () -> BaseOperation<RuntimeCoderFactoryProtocol>? = {
             ChainRegistryFacade.sharedRegistry.getRuntimeProvider(for: Chain.sora.genesisHash())?.fetchCoderFactoryOperation()
         }) {
        self.selectedAccount = selectedAccount
        self.connection = connection
        self.runtimeOperation = runtimeOperation
    }

    deinit {
        subscription?.cancel()
    }
}

extension UserFarmsService: UserFarmsServiceProtocol {
    func subscribeUserFarms(to baseAssetId: String, targetAssetId: String) async throws {
        try Task.checkCancellation()
        // The publisher represents the current screen's account and pair.
        subscription?.cancel()
        subscription = nil
        guard let account = selectedAccount(),
              let accountId = try? SS58AddressFactory().accountId(
                  fromAddress: account.address, type: account.networkType
              ) else { return }
        let key = try StorageKeyFactory().demeterFarmingUserInfo(identifier: accountId)
        guard let engine = connection() else { throw ChainRegistryError.connectionUnavailable }

        // Each value replaces the whole farm list. Decode in arrival order and
        // keep at most the latest waiting snapshot while the runtime is busy.
        let (updates, feed) = AsyncStream<StorageNotification.Change>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let identifier = try engine.subscribe(
            RPCMethod.storageSubscribe,
            params: [[key.toHex(includePrefix: true)]],
            updateClosure: { (update: StorageSubscriptionUpdate) in
                let notification = StorageNotification(update.params.result, longestKey: key.count) { $0 == key }
                if let change = notification?.changes.first { feed.yield(change) }
            },
            failureClosure: { _, unsubscribed in
                if unsubscribed { feed.finish() }
            }
        )
        let address = account.address
        let worker = Task { [weak self] in
            for await change in updates {
                guard !Task.isCancelled else { return }
                await self?.publishUserFarms(
                    change.value, address: address, baseAssetId: baseAssetId, targetAssetId: targetAssetId
                )
            }
        }
        subscription = Subscription(engine: engine, identifier: identifier, worker: worker)
    }

    private func publishUserFarms(_ data: Data?, address: String, baseAssetId: String, targetAssetId: String) async {
        guard selectedAccount()?.address == address,
              let rows = try? await decodeUserFarms(data),
              !Task.isCancelled, selectedAccount()?.address == address else { return }
        let farms = rows.compactMap { row -> UserFarm? in
            guard row.isFarm, row.baseAsset.value == baseAssetId, row.poolAsset.value == targetAssetId else {
                return nil
            }
            return UserFarm(
                id: "\(baseAssetId)-\(targetAssetId)-\(row.rewardAsset.value)",
                baseAssetId: baseAssetId,
                poolAssetId: targetAssetId,
                rewardAssetId: row.rewardAsset.value,
                isFarm: true,
                pooledTokens: Decimal.fromSubstrateAmount(row.pooledTokens, precision: 18) ?? .zero,
                rewards: Decimal.fromSubstrateAmount(row.rewards, precision: 18) ?? .zero
            )
        }
        userFarmsSubject.send(farms)
    }

    private func decodeUserFarms(_ data: Data?) async throws -> [UserFarmInfo] {
        guard let factory = runtimeOperation() else { throw ChainRegistryError.runtimeMetadaUnavailable }
        let decode = StorageFallbackDecodingOperation<[UserFarmInfo]>(path: .demeterFarmingUserInfo, data: data)
        decode.addDependency(factory)
        decode.configurationBlock = {
            do {
                decode.codingFactory = try factory.extractNoCancellableResultData()
            } catch {
                decode.result = .failure(error)
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            decode.completionBlock = {
                continuation.resume(with: Result { try decode.extractNoCancellableResultData() ?? [] })
            }
            operationManager.enqueue(operations: [factory, decode], in: .transient)
        }
    }
}
