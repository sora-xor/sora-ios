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
import IrohaCrypto

protocol ExplorePoolsServiceInputProtocol: AnyObject {
    func getPools(with fiatData: [PIExactFiatData]) async throws -> [ExplorePool]
}

struct ExplorePool {
    let id: String
    let baseAssetId: String
    let targetAssetId: String
    var tvl: Decimal
    var apy: Decimal?
    /// False when the base asset had no price: `tvl` is then 0 only because
    /// it could not be computed, and must not be shown as "$0".
    var tvlIsKnown = true
    /// The reserves on the chain, known with or without a price.
    var baseReserves: Decimal = 0
    var targetReserves: Decimal = 0
}

final class ExplorePoolsService {

    /// One pool's reserves as read from the chain. Prices are not part of
    /// it: the value is worked out from these and the prices of the moment.
    struct ScannedPool {
        let id: String
        let baseAssetId: String
        let targetAssetId: String
        let reserves: Decimal
        var targetReserves: Decimal = 0
        /// Position in the scan (base asset, then the wallet's asset
        /// order). It orders pools of equal value.
        var order = 0
    }

    /// The reserves of every pool, read from the node once and kept for the
    /// session. Callers that arrive while the scan runs join it, and a
    /// missing or changed price never starts another one.
    private actor ReserveScan {
        private var kept: [ScannedPool] = []
        private var running: Task<[ScannedPool], Never>?

        func pools(
            scan: @escaping () async -> [ScannedPool]
        ) async -> [ScannedPool] {
            if !kept.isEmpty {
                return kept
            }
            if let running {
                return await running.value
            }
            // Unstructured on purpose: a caller that goes away does not
            // stop the scan the other callers are waiting for.
            let task = Task { await scan() }
            running = task
            let scanned = await task.value
            running = nil
            // A scan that found nothing (the node was not ready) is not
            // kept; the next call scans again.
            if !scanned.isEmpty {
                kept = scanned
            }
            return scanned
        }
    }

    private let reserves: PoolReservesReading
    private var networkFacade: WalletNetworkOperationFactoryProtocol?
    private let assetInfos: [AssetInfo]
    private let reserveScan = ReserveScan()

    init(
        assetInfos: [AssetInfo],
        reserves: PoolReservesReading,
        networkFacade: WalletNetworkOperationFactoryProtocol?
    ) {
        self.assetInfos = assetInfos
        self.reserves = reserves
        self.networkFacade = networkFacade
    }
}

extension ExplorePoolsService: ExplorePoolsServiceInputProtocol {

    /// The pools, valued with `fiatData`. The reserves come from the scan
    /// kept for the session; only the valuation is done again on each call.
    func getPools(with fiatData: [PIExactFiatData]) async throws -> [ExplorePool] {
        try Task.checkCancellation()
        let scanned = await reserveScan.pools { [weak self] in
            await self?.scanReserves() ?? []
        }
        try Task.checkCancellation()
        return Self.value(scanned, with: fiatData)
    }

    /// Values scanned pools at the given prices, highest value first. A pool
    /// whose base asset has no price keeps `tvlIsKnown == false`. Pools of
    /// equal value (all of them while no price is known) stay in the order
    /// of the scan, so the list does not reshuffle each time it is valued.
    static func value(_ scanned: [ScannedPool], with fiatData: [PIExactFiatData]) -> [ExplorePool] {
        guard !scanned.isEmpty else { return [] }
        // Only base-token prices enter TVL. Stop as soon as all of them
        // have a usable price, keeping the first price for each token.
        var needed = Set(scanned.lazy.map(\.baseAssetId))
        var prices: [String: Decimal] = [:]
        for item in fiatData where needed.contains(item.id) {
            if let price = item.priceUsd?.decimalValue, !price.isNaN {
                prices[item.id] = price
                needed.remove(item.id)
                if needed.isEmpty { break }
            }
        }
        return scanned
            .map { pool -> (pool: ExplorePool, order: Int) in
                let knownPriceUsd = prices[pool.baseAssetId]
                let tvl = (knownPriceUsd ?? .zero) * pool.reserves * 2
                let valued = ExplorePool(id: pool.id,
                                         baseAssetId: pool.baseAssetId,
                                         targetAssetId: pool.targetAssetId,
                                         tvl: tvl.isNaN ? .zero : tvl,
                                         tvlIsKnown: knownPriceUsd != nil && !tvl.isNaN,
                                         baseReserves: pool.reserves,
                                         targetReserves: pool.targetReserves)
                return (valued, pool.order)
            }
            .sorted { first, second in
                if first.pool.tvl != second.pool.tvl {
                    return first.pool.tvl > second.pool.tvl
                }
                return first.order < second.order
            }
            .map(\.pool)
    }

    private func scanReserves() async -> [ScannedPool] {
        var known: [String: (asset: AssetInfo, order: Int)] = [:]
        for (order, asset) in assetInfos.enumerated() where known[asset.assetId] == nil {
            known[asset.assetId] = (asset, order)
        }
        let accountId = (networkFacade as? WalletNetworkFacade)?.accountSettings.accountId ?? ""
        // A read that failed is no list at all: what is returned here is kept for the session.
        guard let entries = try? await reserves.allReserves() else { return [] }
        let found = entries.compactMap { entry -> (pool: ScannedPool, base: Int, target: Int)? in
            // A pool of a token this wallet does not know could not be named or opened.
            guard let base = known[entry.baseAssetId], let target = known[entry.targetAssetId] else { return nil }
            let pool = ScannedPool(
                id: Self.poolId(baseAssetId: entry.baseAssetId, targetAssetId: entry.targetAssetId, accountId: accountId),
                baseAssetId: entry.baseAssetId,
                targetAssetId: entry.targetAssetId,
                reserves: Decimal.fromSubstrateAmount(entry.base, precision: Int16(base.asset.precision)) ?? .zero,
                targetReserves: Decimal.fromSubstrateAmount(entry.target,
                                                            precision: Int16(target.asset.precision)) ?? .zero
            )
            return (pool, base.order, target.order)
        }
        return found.sorted { ($0.base, $0.target) < ($1.base, $1.target) }.enumerated().map { order, item in
            var pool = item.pool
            pool.order = order
            return pool
        }
    }

    /// Tells the pools of one scan apart. The account's own pools carry other ids: they are matched by their tokens.
    private static func poolId(baseAssetId: String, targetAssetId: String, accountId: String) -> String {
        let idData = NSMutableData()
        idData.append(Data(baseAssetId.utf8))
        idData.append(Data(targetAssetId.utf8))
        idData.append(Data(accountId.utf8))
        return String(idData.hashValue)
    }
}
