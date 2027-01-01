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

enum DemeterFarmingServiceError: Error {
    case unavailable
}

protocol DemeterFarmingServiceProtocol: AnyObject {
    func getUserFarmInfos(baseAssetId: String?, targetAssetId: String?) async -> [UserFarm]
    func loadUserFarmInfos(
        baseAssetId: String?,
        targetAssetId: String?,
        accountId: Data
    ) async throws -> [UserFarm]
    
    /// Every farm on the chain, also the ended ones (`Farm.isRemoved`): an account can still have a stake
    /// in those. A screen that offers farms leaves them out.
    func getAllFarms() async throws -> [Farm]
    func getFarm(with id: String) -> Farm?
    
    func getFarmDetails(baseAssetId: String, poolAssetId: String, rewardAssetId: String) async throws -> [Farm]
    
    func getSingleSidedXorFarmedPools(completion: @escaping ([UserFarmInfo]) -> Void)
}

final class DemeterFarmingService {
    weak var poolsService: PoolsServiceInputProtocol?
    private let runtimeOperation: () -> BaseOperation<RuntimeCoderFactoryProtocol>?
    private let operationFactory: DemeterFarmingOperationFactory
    private let operationManager = OperationManager()
    private let fiatService: FiatServiceProtocol
    private let assetManager: AssetManagerProtocol
    // All readers share one load. Only a completed, nonempty catalog is cached.
    private final class CatalogRequest {
        let task: Task<[Farm], Swift.Error>
        var readers = 1

        init(task: Task<[Farm], Swift.Error>) { self.task = task }
    }

    private let catalogLock = NSLock()
    private var farms: [Farm] = []
    private var loading: CatalogRequest?
    
    init(operationFactory: DemeterFarmingOperationFactory,
         fiatService: FiatServiceProtocol,
         assetManager: AssetManagerProtocol,
         runtimeOperation: @escaping () -> BaseOperation<RuntimeCoderFactoryProtocol>? = {
             ChainRegistryFacade.sharedRegistry.getRuntimeProvider(for: Chain.sora.genesisHash())?.fetchCoderFactoryOperation()
         }) {
        self.runtimeOperation = runtimeOperation
        self.operationFactory = operationFactory
        self.fiatService = fiatService
        self.assetManager = assetManager
    }
}

extension DemeterFarmingService: DemeterFarmingServiceProtocol {
    
    func getAllFarms() async throws -> [Farm] {
        try Task.checkCancellation()
        let request: CatalogRequest? = catalogLock.withLock {
            guard farms.isEmpty else { return nil }
            if let loading {
                loading.readers += 1
                return loading
            }
            let request = CatalogRequest(task: Task { try await self.loadCatalog() })
            loading = request
            return request
        }
        guard let request else { return catalogLock.withLock { farms } }

        return try await withTaskCancellationHandler {
            let result = await request.task.result
            try Task.checkCancellation()
            catalogLock.withLock {
                guard loading === request else { return }
                loading = nil
                if case let .success(rows) = result { farms = rows }
            }
            return try result.get()
        } onCancel: {
            // An abandoned screen must not cancel another screen's read.
            let cancel = self.catalogLock.withLock {
                guard self.loading === request else { return false }
                request.readers -= 1
                guard request.readers == 0 else { return false }
                self.loading = nil
                return true
            }
            if cancel { request.task.cancel() }
        }
    }

    private func loadCatalog() async throws -> [Farm] {
        let keys = try await getPoolKeys()
        let pairs = try Self.poolPairs(from: keys)
        guard !pairs.isEmpty else { return [] }
        let pools = try await readPools(pairs)
        guard !pools.isEmpty else { return [] }

        // The pool rows already identify every reward we need, including
        // those outside the first page of the token storage map.
        var seen = Set<String>()
        let ids = pools.compactMap { seen.insert($0.rewardAssetId).inserted ? $0.rewardAssetId : nil }
        async let rewards = readRewards(ids)
        async let prices = fiatService.getFiat()
        return try await makeFarms(pools, rewards: rewards, prices: prices)
    }

    private typealias PoolKey = DemeterFarmingOperationFactory.PoolKey

    private static func poolPairs(from keys: [String]) throws -> [PoolKey] {
        guard keys.count <= DemeterFarmingOperationFactory.pageSize else {
            throw DemeterFarmingServiceError.unavailable
        }
        let prefix = try StorageKeyFactory().demeterFarmingPoolsKeysPaged().toHex(includePrefix: true)
        var seen = Set<PoolKey>()
        var pairs: [PoolKey] = []
        // The SORA Pools storage key has two 32-byte asset IDs after its prefix.
        for raw in keys {
            guard raw.utf8.count == prefix.utf8.count + 128 else { throw DemeterFarmingServiceError.unavailable }
            let key = raw.lowercased()
            let ids = key.dropFirst(prefix.count)
            guard key.hasPrefix(prefix), ids.count == 128, ids.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                throw DemeterFarmingServiceError.unavailable
            }
            let pair = PoolKey(poolAssetId: "0x" + ids.prefix(64), rewardAssetId: "0x" + ids.suffix(64))
            if seen.insert(pair).inserted { pairs.append(pair) }
        }
        return pairs
    }

    func getFarm(with id: String) -> Farm? {
        catalogLock.withLock { farms.first { $0.id == id } }
    }

    func getFarmDetails(baseAssetId: String, poolAssetId: String, rewardAssetId: String) async throws -> [Farm] {
        try Task.checkCancellation()
        async let pools = getPools(poolAssetId: poolAssetId, rewardAssetId: rewardAssetId)
        async let rewards = readRewards([rewardAssetId])
        async let prices = fiatService.getFiat()
        return try await makeFarms(
            pools.filter { $0.baseAssetId == baseAssetId },
            rewards: rewards,
            prices: prices
        )
    }

    private struct LiquidityPair: Hashable {
        let base: String
        let target: String

        init(_ pool: FarmedPool) {
            base = pool.baseAssetId
            target = pool.poolAssetId
        }
    }

    private func poolStates(for pools: [FarmedPool]) async throws -> [LiquidityPair: PoolInfo] {
        guard let service = poolsService else { return [:] }
        let pairs = Set(pools.map(LiquidityPair.init))
        // Several rewards can share reserves. Bound the number of simultaneous
        // pool-detail requests when none of them are available locally.
        return try await withThrowingTaskGroup(of: (LiquidityPair, PoolInfo?).self) { group in
            var states: [LiquidityPair: PoolInfo] = [:]
            let limit = 8
            for (index, pair) in pairs.enumerated() {
                if index >= limit, let (key, info) = try await group.next() { states[key] = info }
                try Task.checkCancellation()
                group.addTask {
                    try Task.checkCancellation()
                    let info = await service.getPool(by: pair.base, targetAssetId: pair.target)
                    guard info?.baseAssetId == pair.base, info?.targetAssetId == pair.target else {
                        return (pair, nil)
                    }
                    return (pair, info)
                }
            }
            for try await (key, info) in group { states[key] = info }
            return states
        }
    }

    private func makeFarms(
        _ pools: [FarmedPool],
        rewards: [String: FarmedRewardTokenInfo],
        prices: [PIExactFiatData]
    ) async throws -> [Farm] {
        try Task.checkCancellation()
        guard !pools.isEmpty else { return [] }
        let states = try await poolStates(for: pools)
        try Task.checkCancellation()
        // PI quantities parse their decimal value on access. Convert each
        // required price only once, keeping the first quote for each asset.
        var needed = Set(pools.map(\.poolAssetId))
        needed.formUnion(pools.lazy.map(\.rewardAssetId))
        var quotes: [String: Decimal] = [:]
        for row in prices where needed.remove(row.id) != nil {
            if let price = row.priceUsd?.decimalValue, !price.isNaN, price > 0 { quotes[row.id] = price }
            if needed.isEmpty { break }
        }

        return try pools.map { pool in
            try Task.checkCancellation()
            let baseAsset = assetManager.assetInfo(for: pool.baseAssetId)
            let poolAsset = assetManager.assetInfo(for: pool.poolAssetId)
            let rewardAsset = assetManager.assetInfo(for: pool.rewardAssetId)
            let reward = rewards[pool.rewardAssetId]
            let price = quotes[pool.poolAssetId]
            let rewardPrice = quotes[pool.rewardAssetId]
            let info = states[LiquidityPair(pool)]
            let value = calculateTVL(farmedPool: pool, poolInfo: info, price: price)
            let emission = calculateEmission(farmedPool: pool, rewardTokenInfo: reward)
            let tvl = value ?? 0
            let apr = tvl.isZero ? 0 : emission * Decimal(5_256_000) * (rewardPrice ?? 0) / tvl
            return Farm(
                id: "\(pool.baseAssetId)-\(pool.poolAssetId)-\(pool.rewardAssetId)",
                name: "\(baseAsset?.symbol ?? "")-\(poolAsset?.symbol ?? "")",
                baseAsset: baseAsset,
                poolAsset: poolAsset,
                rewardAsset: rewardAsset,
                tvl: tvl,
                apr: apr.isNaN ? 0 : apr,
                depositFee: pool.depositFee * 100,
                tvlIsKnown: value != nil,
                aprIsKnown: value != nil && rewardPrice != nil && reward != nil && !apr.isNaN,
                isRemoved: pool.isRemoved
            )
        }
    }

    func getPoolKeys() async throws -> [String] {
        let keys = try operationFactory.poolsKeysPagedOperation()
        return try await run(CompoundOperationWrapper(targetOperation: keys))
    }

    func getPools(poolAssetId: String, rewardAssetId: String) async throws -> [FarmedPool] {
        try await readPools([PoolKey(poolAssetId: poolAssetId, rewardAssetId: rewardAssetId)])
    }

    private func readPools(_ pairs: [PoolKey]) async throws -> [FarmedPool] {
        try Task.checkCancellation()
        guard let runtime = runtimeOperation() else { throw DemeterFarmingServiceError.unavailable }
        let rows = try await run(operationFactory.poolsOperation(pairs: pairs, runtimeOperation: runtime))
        guard rows.count == pairs.count else { throw DemeterFarmingServiceError.unavailable }
        var result: [FarmedPool] = []
        for (pair, values) in zip(pairs, rows) {
            // A farm can reopen next to its ended row. Only an open farm
            // for this same base, pool and reward supersedes an ended one.
            let farms = (values ?? []).filter(\.isFarm)
            let openBases = Set(farms.lazy.filter { !$0.isRemoved }.map { $0.baseAsset.value })
            for farm in farms where !farm.isRemoved || !openBases.contains(farm.baseAsset.value) {
                guard let multiplier = Decimal(string: farm.multiplier),
                      let fee = Decimal.fromSubstrateAmount(farm.depositFee, precision: 18),
                      let tokens = Decimal.fromSubstrateAmount(farm.totalTokensInPool, precision: 18),
                      let rewards = Decimal.fromSubstrateAmount(farm.rewards, precision: 18),
                      let remaining = Decimal.fromSubstrateAmount(farm.rewardsToBeDistributed, precision: 18)
                else { throw DemeterFarmingServiceError.unavailable }
                result.append(FarmedPool(
                    baseAssetId: farm.baseAsset.value,
                    poolAssetId: pair.poolAssetId,
                    rewardAssetId: pair.rewardAssetId,
                    multiplier: multiplier,
                    depositFee: fee,
                    isCore: farm.isCore,
                    isFarm: farm.isFarm,
                    totalTokensInPool: tokens,
                    rewards: rewards,
                    rewardsToBeDistributed: remaining,
                    isRemoved: farm.isRemoved
                ))
            }
        }
        return result
    }

    func getTokenInfosKeys() async throws -> [String] {
        let keys = try operationFactory.tokenInfosKeysPagedOperation()
        return try await run(CompoundOperationWrapper(targetOperation: keys))
    }

    func getRewardTokenInfos(with assetId: String) async throws -> FarmedRewardTokenInfo? {
        try await readRewards([assetId])[assetId]
    }

    private func readRewards(_ ids: [String]) async throws -> [String: FarmedRewardTokenInfo] {
        try Task.checkCancellation()
        guard let runtime = runtimeOperation() else { throw DemeterFarmingServiceError.unavailable }
        let rows = try await run(operationFactory.tokenInfos(assetIds: ids, runtimeOperation: runtime))
        guard rows.count == ids.count else { throw DemeterFarmingServiceError.unavailable }
        var result: [String: FarmedRewardTokenInfo] = [:]
        for (id, row) in zip(ids, rows) {
            guard let row else { continue }
            guard let farms = Decimal(string: row.farmsTotalMultiplier),
                  let staking = Decimal(string: row.stakingTotalMultiplier),
                  let perBlock = Decimal.fromSubstrateAmount(row.tokenPerBlock, precision: 18),
                  let farmsAllocation = Decimal.fromSubstrateAmount(row.farmsAllocation, precision: 18),
                  let stakingAllocation = Decimal.fromSubstrateAmount(row.stakingAllocation, precision: 18)
            else { throw DemeterFarmingServiceError.unavailable }
            result[id] = FarmedRewardTokenInfo(
                assetId: id, farmsTotalMultiplier: farms, stakingTotalMultiplier: staking,
                tokenPerBlock: perBlock, farmsAllocation: farmsAllocation, stakingAllocation: stakingAllocation
            )
        }
        return result
    }

    private func run<Value>(_ wrapper: CompoundOperationWrapper<Value>) async throws -> Value {
        try Task.checkCancellation()
        let operation = wrapper.targetOperation
        let result: Value = try await withCheckedThrowingContinuation { continuation in
            operation.completionBlock = { [weak operation] in
                do {
                    guard let operation else { throw DemeterFarmingServiceError.unavailable }
                    continuation.resume(returning: try operation.extractResultData(throwing: DemeterFarmingServiceError.unavailable))
                } catch { continuation.resume(throwing: error) }
            }
            operationManager.enqueue(operations: wrapper.allOperations, in: .transient)
        }
        try Task.checkCancellation()
        return result
    }

    func getUserFarmInfos(baseAssetId: String?, targetAssetId: String?) async -> [UserFarm] {
        guard let account = SelectedWalletSettings.shared.currentAccount,
              let accountId = try? SS58AddressFactory().accountId(
                fromAddress: account.address,
                type: account.networkType
              ) else {
            return []
        }
        return (try? await loadUserFarmInfos(
            baseAssetId: baseAssetId,
            targetAssetId: targetAssetId,
            accountId: accountId
        )) ?? []
    }

    func loadUserFarmInfos(
        baseAssetId: String?,
        targetAssetId: String?,
        accountId: Data
    ) async throws -> [UserFarm] {
        try Task.checkCancellation()
        guard let baseAssetId, let targetAssetId,
              !accountId.isEmpty,
              let runtimeOperation = runtimeOperation(),
              let farmedPoolsOperation = try? operationFactory.userInfo(
                accountId: accountId,
                runtimeOperation: runtimeOperation
              ) else {
            throw DemeterFarmingServiceError.unavailable
        }
        let rows = try await run(farmedPoolsOperation)
        return try rows.compactMap { row in
            guard row.isFarm, row.baseAsset.value == baseAssetId, row.poolAsset.value == targetAssetId else {
                return nil
            }
            guard let pooledTokens = Decimal.fromSubstrateAmount(row.pooledTokens, precision: 18),
                  let rewards = Decimal.fromSubstrateAmount(row.rewards, precision: 18) else {
                throw DemeterFarmingServiceError.unavailable
            }
            return UserFarm(
                id: "\(baseAssetId)-\(targetAssetId)-\(row.rewardAsset.value)",
                baseAssetId: baseAssetId,
                poolAssetId: targetAssetId,
                rewardAssetId: row.rewardAsset.value,
                isFarm: row.isFarm,
                pooledTokens: pooledTokens,
                rewards: rewards
            )
        }
    }

    func getSingleSidedXorFarmedPools(completion: @escaping ([UserFarmInfo]) -> Void) {
        guard let account = SelectedWalletSettings.shared.currentAccount,
              let accountId = try? SS58AddressFactory().accountId(fromAddress: account.address, type: account.networkType),
              let runtimeOperation = runtimeOperation(),
              let farmedPoolsOperation = try? operationFactory.userInfo(
                accountId: accountId,
                runtimeOperation: runtimeOperation
              )
        else {
            completion([])
            return
        }

        let operation = farmedPoolsOperation.targetOperation
        operation.completionBlock = { [weak operation] in
            guard let pools = try? operation?.extractResultData() else {
                completion([])
                return
            }
            let xorId = WalletAssetId.xor.rawValue
            let filteredPools = pools.filter { $0.poolAsset.value == xorId && !($0.isFarm) }
            completion(filteredPools)
        }

        operationManager.enqueue(operations: farmedPoolsOperation.allOperations, in: .transient)
    }
    
    private func calculateEmission(farmedPool: FarmedPool, rewardTokenInfo: FarmedRewardTokenInfo?) -> Decimal {
        // An ended farm distributes nothing.
        guard let rewardTokenInfo, !farmedPool.isRemoved else { return .zero }
        
        let tokenMultiplier = farmedPool.isFarm ? rewardTokenInfo.farmsTotalMultiplier : rewardTokenInfo.stakingTotalMultiplier

        if tokenMultiplier.isZero {
            return .zero
        }
        
        let multiplier = farmedPool.multiplier / tokenMultiplier
        
        let allocation = farmedPool.isFarm ? rewardTokenInfo.farmsAllocation : rewardTokenInfo.stakingAllocation
        
        return allocation * rewardTokenInfo.tokenPerBlock * multiplier
    }
    
    private func calculateTVL(farmedPool: FarmedPool, poolInfo: PoolInfo?, price: Decimal?) -> Decimal? {
        guard let price, let poolInfo,
              let reserves = poolInfo.targetAssetReserves, !reserves.isNaN, reserves >= 0,
              let issuance = poolInfo.totalIssuances, !issuance.isNaN, issuance > 0 else { return nil }
        let value = reserves / issuance * farmedPool.totalTokensInPool * 2 * price
        return value.isNaN ? nil : value
    }
}
