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

import SSFUtils
import RobinHood
import sorawallet
import SSFStorageQueryKitFixed

protocol PoolsServiceInputProtocol: AnyObject {
    func loadAccountPools()
    func getAccountPools() -> [PoolInfo]
    func updatePools(_ pools: [PoolInfo])
    func getPool(by id: String) -> PoolInfo?
    func getPool(by baseAssetId: String, targetAssetId: String) async -> PoolInfo?
    func loadPool(by baseAssetId: String, targetAssetId: String) async -> PoolInfo?
    func loadPairState(baseAssetId: String, targetAssetId: String) async throws -> PoolNetworkState
    func loadPools(currentAsset: AssetInfo) -> [PoolInfo]
    func loadTargetPools(for baseAssetId: String) -> [PoolInfo]
    func appendDelegate(delegate: PoolsServiceOutput)
}

struct PoolNetworkState: Equatable, Sendable {
    let isPresented: Bool
    let isEnabled: Bool

    var liquidityAction: LiquidityPairAction {
        switch (isPresented, isEnabled) {
        case (false, false):
            return .registerInitializeAndDeposit
        case (false, true):
            return .initializeAndDeposit
        case (true, true):
            return .deposit
        case (true, false):
            return .reject
        }
    }
}

enum LiquidityPairAction: Equatable, Sendable {
    case registerInitializeAndDeposit
    case initializeAndDeposit
    case deposit
    case reject
}

protocol PoolsServiceOutput: AnyObject {
    func loaded(pools: [PoolInfo])
}

protocol AccountPoolDetailsProviding: AnyObject {
    var address: String { get }
    var accountSettings: WalletAccountSettingsProtocol { get }
    /// The account's pools quoted in these assets, one base asset after the other.
    func getAccountPoolsDetails(baseAssetIds: [String]) throws -> CompoundOperationWrapper<[PoolDetails]>
    func getPoolDetails(baseAsset: String, targetAsset: String) async throws -> PoolDetails
}

extension WalletNetworkFacade: AccountPoolDetailsProviding {}

final class AccountPoolsService {
    
    private struct PoolPair: Hashable {
        let base: String
        let target: String
    }

    private enum RefreshError: Error {
        case duplicatePool
        case accountChanged
    }

    struct PoolsChanges {
        let newOrUpdatedItems: [PoolInfo]
        let removedItems: [PoolInfo]
        var replacedIds: [String: String] = [:]
    }

    var outputs: [WeakWrapper] = []
    var networkFacade: WalletNetworkOperationFactoryProtocol?
    var polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol?
    let operationManager: OperationManagerProtocol
    
    var subscriptionIds: [UInt16] = []
    var subscriptionUpdates: [String: String] = [:]
    private let config: ApplicationConfigProtocol
    private let poolRepository: AnyDataProviderRepository<PoolInfo>
    private var currentPools: [PoolInfo] = []
    private var polkaswapOperationFactory: PolkaswapNetworkOperationFactoryProtocol
    private var loadOperations: [Operation] = []
    private var loadGeneration = UUID()
    private var subscriptionGeneration = UUID()
    private var subscribedKeys = Set<String>()
    private let detailsProvider: AccountPoolDetailsProviding?
    private let runtimeService: RuntimeCodingServiceProtocol?
    private let preferences: UserDefaults
    private let knownBaseAssetIds: () -> [String]
    private let chainBaseAssetIds: () async -> [String]?
    private let dexRetryDelay: (Int) -> TimeInterval
    private var dexTask: Task<Void, Never>?
    /// The base assets the latest read of the account's pools asked for.
    private var readBaseAssetIds = Set<String>()
    private let dexIdProvider: (String) async -> UInt32?
    
    /// The pools of every wallet, each wallet's in the order chosen for them. A pool's id belongs to one wallet.
    var currentOrder: [String] {
        get {
            return preferences.array(forKey: Self.orderKey) as? [String] ?? []
        }
        set {
            preferences.set(newValue, forKey: Self.orderKey)
        }
    }
    private static let orderKey = "poolsOrder"
    
    init(
        operationManager: OperationManagerProtocol,
        networkFacade: WalletNetworkOperationFactoryProtocol?,
        polkaswapNetworkFacade: PolkaswapNetworkOperationFactoryProtocol?,
        config: ApplicationConfigProtocol,
        poolRepository: AnyDataProviderRepository<PoolInfo>? = nil,
        detailsProvider: AccountPoolDetailsProviding? = nil,
        runtimeService: RuntimeCodingServiceProtocol? = ChainRegistryFacade.sharedRegistry.getRuntimeProvider(for: Chain.sora.genesisHash()),
        polkaswapOperationFactory: PolkaswapNetworkOperationFactoryProtocol? = nil,
        preferences: UserDefaults = .standard,
        knownBaseAssetIds: @escaping () -> [String] = { DexInfoService.shared.knownDexes.map(\.baseAssetId) },
        chainBaseAssetIds: @escaping () async -> [String]? = { await DexInfoService.shared.chainBaseAssetIds() },
        dexRetryDelay: @escaping (Int) -> TimeInterval = {
            max(DexInfoService.retryInterval, WalletUX.priceRetryDelay(afterFailures: $0))
        },
        dexIdProvider: @escaping (String) async -> UInt32? = { await DexInfoService.shared.dexId(forBaseAssetId: $0) },
        startAutomatically: Bool = true
    ) {
        self.operationManager = operationManager
        self.networkFacade = networkFacade
        self.polkaswapNetworkFacade = polkaswapNetworkFacade
        self.config = config
        
        self.detailsProvider = detailsProvider ?? (networkFacade as? AccountPoolDetailsProviding)
        self.runtimeService = runtimeService
        self.preferences = preferences
        self.knownBaseAssetIds = knownBaseAssetIds
        self.chainBaseAssetIds = chainBaseAssetIds
        self.dexRetryDelay = dexRetryDelay
        self.dexIdProvider = dexIdProvider
        self.polkaswapOperationFactory = polkaswapOperationFactory ?? polkaswapNetworkFacade ?? PolkaswapNetworkOperationFactory(engine: ChainRegistryFacade.sharedRegistry.getConnection(for: Chain.sora.genesisHash())!)
        
        self.poolRepository = poolRepository ?? AnyDataProviderRepository(PoolRepositoryFactory().createRepository())
        
        if startAutomatically { setup() }
    }
    
    deinit {
        dexTask?.cancel()
        loadOperations.forEach { $0.cancel() }
        unsubscribePoolsReserves()
    }

    func setup() {
        unsubscribePoolsReserves()
        knownBaseAssetIds().forEach { subscribeAccountPool(baseAssetId: $0) }
        loadAccountPools()
        followChainDexes()
    }

    /// Follows the account's pools on every DEX of the chain (KUSD and VXOR beside XOR and
    /// XSTUSD). XOR and XSTUSD pools do not wait for the chain's DEX list, and a failed read
    /// of it changes nothing for them; it is repeated until the list is known. Reading it
    /// early also lets the liquidity screens find these DEXes without waiting.
    private func followChainDexes() {
        dexTask?.cancel()
        dexTask = Task { @MainActor [weak self, chainBaseAssetIds, dexRetryDelay] in
            var baseAssetIds = await chainBaseAssetIds()
            var failures = 0
            while baseAssetIds == nil {
                try? await Task.sleep(nanoseconds: UInt64(dexRetryDelay(failures) * 1_000_000_000))
                guard !Task.isCancelled else { return }
                failures += 1
                baseAssetIds = await chainBaseAssetIds()
            }
            guard !Task.isCancelled, let self else { return }
            baseAssetIds?.forEach { self.subscribeAccountPool(baseAssetId: $0) }
        }
    }
    
    func subscribeAccountPool(baseAssetId: String) {
        let identity = "account:" + baseAssetId
        guard let engine = polkaswapNetworkFacade?.engine,
              !subscribedKeys.contains(identity) else { return }
        let generation = subscriptionGeneration
        do {
            guard let accountId = detailsProvider?.address.accountId,
                  let baseAssetIdData = try? Data(hexStringSSF: baseAssetId) else { return }
            let storageKey = try StorageKeyFactory()
                .accountPoolsKeyForId(accountId, baseAssetId: baseAssetIdData)
                .toHex(includePrefix: true)
            
            let updateClosure: (JSONRPCSubscriptionUpdate<StorageUpdate>) -> Void = { [weak self] update in
                Task { @MainActor [weak self] in
                    guard let self, self.subscriptionGeneration == generation,
                          let assetIds = try? await self.decodeCodes(with: update),
                          self.subscriptionGeneration == generation else { return }
                    assetIds.forEach { targetAssetId in
                        self.subscribePoolReserves(baseAsset: baseAssetId, targetAsset: targetAssetId)
                    }
                    // Pools on a DEX that was not known when the pools were read.
                    if !assetIds.isEmpty, !self.readBaseAssetIds.contains(baseAssetId) {
                        self.loadAccountPools()
                    }
                }
            }
            
            let subscriptionId = try engine.subscribe(RPCMethod.storageSubscribe,
                                                                              params: [[storageKey]],
                                                                              updateClosure: updateClosure,
                                                                              failureClosure: { _, _ in })
            subscriptionIds.append(subscriptionId)
            subscribedKeys.insert(identity)
        } catch {
            print("Account-pools storage subscription failed")
        }
    }
    
    private func decodeCodes(with update: JSONRPCSubscriptionUpdate<StorageUpdate>) async throws -> [String] {
        guard let runtimeService else { throw BaseOperationError.unexpectedDependentResult }
        let fetchCoderFactoryOperation = runtimeService.fetchCoderFactoryOperation()
        
        let decodingOperation = StorageFallbackDecodingListOperation<[AssetId]>(path: .userPools)
        decodingOperation.addDependency(fetchCoderFactoryOperation)
        decodingOperation.configurationBlock = {
            do {
                decodingOperation.codingFactory = try fetchCoderFactoryOperation.extractNoCancellableResultData()
                decodingOperation.dataList = StorageUpdateData(update: update.params.result).changes.map(\.value)
            } catch {
                decodingOperation.result = .failure(error)
            }
        }
        return try await withCheckedThrowingContinuation { continuetion in
            decodingOperation.completionBlock = {
                do {
                    guard let result = try decodingOperation.extractNoCancellableResultData().first, let result else {
                        continuetion.resume(returning: [])
                        return
                    }
                    
                    let assetIds = result.map { $0.value }
                    continuetion.resume(returning: assetIds)
                } catch {
                    print("Account-pools storage decoding failed")
                    continuetion.resume(throwing: error)
                }
            }
            operationManager.enqueue(operations: [fetchCoderFactoryOperation, decodingOperation], in: .transient)
        }
    }
    
    func subscribePoolReserves(baseAsset: String, targetAsset: String) {
        let identity = "reserves:" + baseAsset + ":" + targetAsset
        guard let engine = polkaswapNetworkFacade?.engine,
              !subscribedKeys.contains(identity) else { return }
        let generation = subscriptionGeneration
        do {
            let storageKey = try StorageKeyFactory()
                .poolReservesKey(baseAssetId: Data.sora(hex: baseAsset), targetAssetId: Data.sora(hex: targetAsset))
                .toHex(includePrefix: true)
            
            let updateClosure: (JSONRPCSubscriptionUpdate<StorageUpdate>) -> Void = { [weak self] update in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.subscriptionGeneration == generation else { return }
                    let blockHash = update.params.result.blockHash
                    guard let previous = self.subscriptionUpdates[identity] else {
                        self.subscriptionUpdates[identity] = blockHash
                        return
                    }
                    guard previous != blockHash else { return }
                    self.subscriptionUpdates[identity] = blockHash
                    self.loadAccountPools()
                }
            }

            let subscriptionId = try engine.subscribe(RPCMethod.storageSubscribe,
                                                                              params: [[storageKey]],
                                                                              updateClosure: updateClosure,
                                                                              failureClosure: { _, _ in })
            subscriptionIds.append(subscriptionId)
            subscribedKeys.insert(identity)
        } catch {
            print("Account-pools storage subscription failed")
        }
    }
    
    func unsubscribePoolsReserves() {
        subscriptionGeneration = UUID()
        subscribedKeys.removeAll()
        subscriptionIds.forEach({
            polkaswapNetworkFacade?.engine.cancelForIdentifier($0)
        })
        subscriptionIds = []
        subscriptionUpdates = [:]
    }
}

extension AccountPoolsService: PoolsServiceInputProtocol {
    func appendDelegate(delegate: PoolsServiceOutput) {
        outputs.removeAll { $0.target == nil }
        guard !outputs.contains(where: { $0.target === delegate }) else { return }
        outputs.append(WeakWrapper(target: delegate))
    }
    
    func getPool(by id: String) -> PoolInfo? {
        return currentPools.first { $0.poolId == id }
    }
    
    func getPool(by baseAssetId: String, targetAssetId: String) async -> PoolInfo? {
        if let localPool = currentPools.first(where: { $0.targetAssetId == targetAssetId && $0.baseAssetId == baseAssetId }) {
            return localPool
        }
        
        return await loadPool(by: baseAssetId, targetAssetId: targetAssetId)
    }
    
    func loadPool(by baseAssetId: String, targetAssetId: String) async -> PoolInfo? {
        guard let poolDetails = try? await detailsProvider?.getPoolDetails(
            baseAsset: baseAssetId,
            targetAsset: targetAssetId
        ) else { return nil }
        
        return PoolInfo(
            baseAssetId: poolDetails.baseAsset,
            targetAssetId: poolDetails.targetAsset,
            poolId: "",
            isFavorite: false,
            accountId: "",
            yourPoolShare: poolDetails.yourPoolShare,
            baseAssetPooledByAccount: poolDetails.baseAssetPooledByAccount,
            targetAssetPooledByAccount: poolDetails.targetAssetPooledByAccount,
            baseAssetPooledTotal: poolDetails.baseAssetPooledTotal,
            targetAssetPooledTotal: poolDetails.targetAssetPooledTotal,
            totalIssuances: poolDetails.totalIssuances,
            baseAssetReserves: poolDetails.baseAssetReserves,
            targetAssetReserves: poolDetails.targetAssetReserves,
            accountPoolBalance: poolDetails.accountPoolBalance,
            farms: poolDetails.farms
        )
    }

    func loadPairState(baseAssetId: String, targetAssetId: String) async throws -> PoolNetworkState {
        async let isPresented = loadPairPresence(
            baseAssetId: baseAssetId,
            targetAssetId: targetAssetId
        )
        async let isEnabled = loadPairAvailability(
            baseAssetId: baseAssetId,
            targetAssetId: targetAssetId
        )

        let state = try await (isPresented, isEnabled)
        return PoolNetworkState(isPresented: state.0, isEnabled: state.1)
    }
    
    func loadPools(currentAsset: AssetInfo) -> [PoolInfo] {
        return currentPools.filter { $0.baseAssetId == currentAsset.assetId || $0.targetAssetId == currentAsset.assetId }
    }
    
    func loadTargetPools(for baseAssetId: String) -> [PoolInfo] {
        return currentPools.filter { $0.baseAssetId == baseAssetId }
    }
    
    func getAccountPools() -> [PoolInfo] {
        guard currentPools.count > 1 else { return currentPools }
        return Self.sortedPools(currentPools, order: currentOrder)
    }
    
    func loadAccountPools() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let generation = UUID()
            loadGeneration = generation
            loadOperations.forEach { $0.cancel() }
            guard let detailsProvider else { return }
            let accountId = detailsProvider.accountSettings.accountId
            var bases = Set<String>()
            var baseAssetIds = knownBaseAssetIds().filter { bases.insert($0).inserted }
            readBaseAssetIds = bases
            let fetchOperation = poolRepository.fetchAllOperation(with: RepositoryFetchOptions())
            loadOperations = [fetchOperation]
            guard let localPools = try? await result(of: fetchOperation), loadGeneration == generation else { return }

            // A pool missing from this read is removed below, so every base asset of a saved
            // pool is read as well, also while the chain's DEX list is not known.
            guard detailsProvider.accountSettings.accountId == accountId else { return }
            let savedPools = localPools.filter { $0.accountId == accountId }
            for pool in savedPools where readBaseAssetIds.insert(pool.baseAssetId).inserted {
                baseAssetIds.append(pool.baseAssetId)
                subscribeAccountPool(baseAssetId: pool.baseAssetId)
            }
            guard let fetchRemotePoolsOperation = try? detailsProvider.getAccountPoolsDetails(baseAssetIds: baseAssetIds) else { return }

            let processingOperation: BaseOperation<PoolsChanges> = ClosureOperation {
                let remotePoolDetails = try fetchRemotePoolsOperation.targetOperation.extractNoCancellableResultData()
                guard detailsProvider.accountSettings.accountId == accountId else { throw RefreshError.accountChanged }
                let savedByPair = Dictionary(savedPools.lazy.map {
                    (PoolPair(base: $0.baseAssetId, target: $0.targetAssetId), $0)
                }, uniquingKeysWith: { first, _ in first })
                var remoteIds = Set<String>(minimumCapacity: remotePoolDetails.count)
                var replacedIds = [String: String]()
                let remotePoolInfo = try remotePoolDetails.map { poolDetail -> PoolInfo in
                    let identity = [accountId, poolDetail.baseAsset, poolDetail.targetAsset].joined(separator: "\0")
                    let poolId = try Data(identity.utf8).blake2b32().toHex()
                    // A repeated pool would be counted twice on screen but
                    // persisted once. Keep the last good list in that case.
                    guard remoteIds.insert(poolId).inserted else { throw RefreshError.duplicatePool }
                    let previous = savedByPair[PoolPair(base: poolDetail.baseAsset, target: poolDetail.targetAsset)]
                    if let previous, previous.poolId != poolId { replacedIds[previous.poolId] = poolId }
                    
                    return PoolInfo(baseAssetId: poolDetail.baseAsset,
                                    targetAssetId: poolDetail.targetAsset,
                                    poolId: poolId,
                                    isFavorite: previous?.isFavorite ?? true,
                                    accountId: accountId,
                                    yourPoolShare: poolDetail.yourPoolShare,
                                    baseAssetPooledByAccount: poolDetail.baseAssetPooledByAccount,
                                    targetAssetPooledByAccount: poolDetail.targetAssetPooledByAccount,
                                    baseAssetPooledTotal: poolDetail.baseAssetPooledTotal,
                                    targetAssetPooledTotal: poolDetail.targetAssetPooledTotal,
                                    totalIssuances: poolDetail.totalIssuances,
                                    baseAssetReserves: poolDetail.baseAssetReserves,
                                    targetAssetReserves: poolDetail.targetAssetReserves,
                                    accountPoolBalance: poolDetail.accountPoolBalance,
                                    farms: poolDetail.farms)
                }.sorted { $0.isFavorite && !$1.isFavorite }
                
                let newOrUpdatedItems = remotePoolInfo
                // The saved pools of the other wallets are not part of this read, and stay.
                let removedItems = savedPools.filter { !remoteIds.contains($0.poolId) }
                
                return PoolsChanges(newOrUpdatedItems: newOrUpdatedItems, removedItems: removedItems, replacedIds: replacedIds)
            }

            let localSaveOperation = poolRepository.saveOperation({
                let changes = try processingOperation.extractNoCancellableResultData()
                return changes.newOrUpdatedItems
            }, {
                let changes = try processingOperation.extractNoCancellableResultData()
                return changes.removedItems.map(\.poolId)
            })
            
            fetchRemotePoolsOperation.allOperations.forEach { operation in
                processingOperation.addDependency(operation)
            }
            localSaveOperation.addDependency(processingOperation)
            localSaveOperation.completionBlock = { [weak self, weak localSaveOperation] in
                guard case .success = localSaveOperation?.result,
                      let changes = try? processingOperation.extractNoCancellableResultData() else { return }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loadGeneration == generation,
                          self.detailsProvider?.accountSettings.accountId == accountId else { return }
                    let remotePools = changes.newOrUpdatedItems
                    let poolIds = remotePools.map(\.poolId)
                    let previousOrder = self.currentOrder
                    var order = previousOrder.map { changes.replacedIds[$0] ?? $0 }
                    if Set(order).isDisjoint(with: poolIds) { order += poolIds }
                    if order != previousOrder { self.currentOrder = order }
                    let sortedPools = Self.sortedPools(remotePools, order: order)
                    self.currentPools = sortedPools
                    self.outputs.forEach { ($0.target as? PoolsServiceOutput)?.loaded(pools: sortedPools) }
                }
            }

            loadOperations = fetchRemotePoolsOperation.allOperations + [processingOperation, localSaveOperation]
            operationManager.enqueue(
                operations: loadOperations,
                in: .transient
            )
        }
    }
    
    func updatePools(_ pools: [PoolInfo]) {
        loadGeneration = UUID()
        loadOperations.forEach { $0.cancel() }
        // The other wallets' pools are saved, and ordered, beside this wallet's.
        let poolIds = pools.sorted { $0.isFavorite && !$1.isFavorite }.map { $0.poolId }
        let selected = Set(poolIds)
        let removedIds = Set(currentPools.lazy.map(\.poolId)).subtracting(selected)
        let previousOrder = currentOrder
        let order = poolIds + previousOrder.filter { !selected.contains($0) && !removedIds.contains($0) }
        if order != previousOrder { currentOrder = order }

        let localSaveOperation = poolRepository.saveOperation({ pools }, { Array(removedIds) })

        currentPools = pools
        operationManager.enqueue(operations: [localSaveOperation], in: .transient)
    }
}

extension AccountPoolsService {
    /// Deletes the pools saved for a wallet that was removed, and their order.
    static func forgetSavedPools(
        accountId: String,
        repository: AnyDataProviderRepository<PoolInfo> = AnyDataProviderRepository(PoolRepositoryFactory().createRepository()),
        operationManager: OperationManagerProtocol = OperationManagerFacade.sharedManager,
        preferences: UserDefaults = .standard
    ) {
        let saved = repository.fetchAllOperation(with: RepositoryFetchOptions())
        let removal = repository.saveOperation({ [] }, {
            let poolIds = Set(try saved.extractNoCancellableResultData().lazy.filter { $0.accountId == accountId }.map(\.poolId))
            let order = preferences.array(forKey: orderKey) as? [String] ?? []
            if !poolIds.isDisjoint(with: order) {
                preferences.set(order.filter { !poolIds.contains($0) }, forKey: orderKey)
            }
            return Array(poolIds)
        })
        removal.addDependency(saved)
        operationManager.enqueue(operations: [saved, removal], in: .transient)
    }

    private func result<T>(of operation: BaseOperation<T>) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            operation.completionBlock = {
                do {
                    continuation.resume(returning: try operation.extractResultData(
                        throwing: BaseOperationError.parentOperationCancelled
                    ))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            operationManager.enqueue(operations: [operation], in: .transient)
        }
    }

    private func loadPairPresence(baseAssetId: String, targetAssetId: String) async throws -> Bool {
        let operation = try polkaswapOperationFactory.poolReserves(
            baseAsset: baseAssetId,
            targetAsset: targetAssetId
        )

        return try await withCheckedThrowingContinuation { continuation in
            operation.completionBlock = {
                do {
                    let reserves = try operation.extractResultData()
                    continuation.resume(returning: reserves?.underlyingValue != nil)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            operationManager.enqueue(operations: [operation], in: .transient)
        }
    }

    private func loadPairAvailability(baseAssetId: String, targetAssetId: String) async throws -> Bool {
        // A pair can only be enabled on the DEX whose base asset this is.
        guard let dexId = await dexIdProvider(baseAssetId) else {
            return false
        }
        let operation = polkaswapOperationFactory.isPairEnabled(
            dexId: dexId,
            assetId: baseAssetId,
            tokenAddress: targetAssetId
        )
        return try await result(of: operation)
    }

    /// Read the preference once per sort. First occurrence wins for a
    /// repeated saved ID, and unseen pools follow in identifier order.
    private static func sortedPools(_ pools: [PoolInfo], order: [String]) -> [PoolInfo] {
        guard pools.count > 1 else { return pools }
        let rank = Dictionary(order.enumerated().lazy.map { ($0.element, $0.offset) },
                              uniquingKeysWith: { first, _ in first })
        return pools.sorted {
            let left = rank[$0.poolId] ?? Int.max
            let right = rank[$1.poolId] ?? Int.max
            return left != right ? left < right : $0.poolId < $1.poolId
        }
    }
}
