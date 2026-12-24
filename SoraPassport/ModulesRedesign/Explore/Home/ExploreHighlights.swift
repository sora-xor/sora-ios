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

/// Picks what Explore's page shows out of everything SORA lists: the tokens and the pools with real money in
/// them. SORA has hundreds of pools and all but a dozen are close to empty; the rest are found by searching.
enum ExploreHighlights {
    /// A token or a pool with less than this in it stays off the page.
    static let minimumUSD: Decimal = 1000
    static let tokenLimit = 8
    static let poolLimit = 12

    /// A pool's two reserves as the chain has them.
    struct Pool: Equatable {
        let baseAssetId: String
        let targetAssetId: String
        let baseReserves: Decimal
        let targetReserves: Decimal
    }

    /// Where the rows worth showing are in `values`, the most valuable first. A row without a value is left out.
    static func largest(_ values: [Decimal?], limit: Int) -> [Int] {
        let known = values.enumerated().compactMap { index, value in value.map { (index: index, value: $0) } }
        return known
            .filter { $0.value >= minimumUSD }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.index < $1.index }
            .prefix(limit)
            .map(\.index)
    }

    /// What each pool holds, in XOR, worked out from the reserves alone. It ranks the pools while no price is
    /// known; it is never shown as a value. `nil` for an empty pool, and for one whose base token has no way
    /// to XOR.
    static func depths(of pools: [Pool], xor: String) -> [Decimal?] {
        let rates = xorRates(pools, xor: xor)
        return pools.map { pool in
            guard pool.isFilled, let rate = rates[pool.baseAssetId] else { return nil }
            return 2 * pool.baseReserves * rate
        }
    }

    /// The deepest pools' places in `pools`, the deepest first.
    static func deepest(_ pools: [Pool], xor: String, limit: Int = poolLimit) -> [Int] {
        let depths = depths(of: pools, xor: xor)
        return pools.indices
            .compactMap { index in depths[index].map { (index: index, depth: $0) } }
            .sorted { first, second in
                if first.depth != second.depth { return first.depth > second.depth }
                return pools[first.index].pair < pools[second.index].pair
            }
            .prefix(limit)
            .map(\.index)
    }

    /// All the places in `pools`, the deepest first. The ones whose depth is not known stay behind them in the
    /// order they came in.
    static func byDepth(_ pools: [Pool], xor: String) -> [Int] {
        let ranked = deepest(pools, xor: xor, limit: pools.count)
        let known = Set(ranked)
        return ranked + pools.indices.filter { !known.contains($0) }
    }

    /// The tokens with the most behind them across all their pools: half of each pool's depth is the token's.
    static func deepestTokens(_ pools: [Pool], xor: String) -> [String] {
        var totals: [String: Decimal] = [:]
        for (pool, depth) in zip(pools, depths(of: pools, xor: xor)) {
            guard let depth else { continue }
            totals[pool.baseAssetId, default: 0] += depth / 2
            totals[pool.targetAssetId, default: 0] += depth / 2
        }
        return totals
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map(\.key)
    }

    /// How much XOR one unit of each base token is worth in the pools: straight from its pool with XOR when
    /// there is one, otherwise through the token both are paired with, taking the pair that holds the most XOR.
    private static func xorRates(_ pools: [Pool], xor: String) -> [String: Decimal] {
        let filled = pools.filter(\.isFilled)
        var withXor: [String: Pool] = [:]
        for pool in filled where pool.baseAssetId == xor {
            withXor[pool.targetAssetId] = pool
        }
        var rates = [xor: Decimal(1)]
        for base in Set(filled.map(\.baseAssetId)) where base != xor {
            if let direct = withXor[base] {
                rates[base] = direct.baseReserves / direct.targetReserves
                continue
            }
            let through = filled
                .filter { $0.baseAssetId == base }
                .compactMap { pool in withXor[pool.targetAssetId].map { (pool: pool, xor: $0) } }
                .max { first, second in
                    if first.xor.baseReserves != second.xor.baseReserves {
                        return first.xor.baseReserves < second.xor.baseReserves
                    }
                    return first.pool.pair > second.pool.pair
                }
            if let through {
                rates[base] = through.xor.baseReserves / through.xor.targetReserves
                    * (through.pool.targetReserves / through.pool.baseReserves)
            }
        }
        return rates
    }
}

private extension ExploreHighlights.Pool {
    var isFilled: Bool { baseReserves > 0 && targetReserves > 0 }
    var pair: String { baseAssetId + targetAssetId }
}
