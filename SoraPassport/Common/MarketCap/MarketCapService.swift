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

struct MarketCapInfo: Hashable {
    let assetId: String
    let hourDelta: Decimal
    let liquidity: Decimal
    
    init(assetId: String,
         hourDelta: Decimal = 0,
         liquidity: Decimal = 0) {
        self.assetId = assetId
        self.hourDelta = hourDelta
        self.liquidity = liquidity
    }
    
    static func == (lhs: MarketCapInfo, rhs: MarketCapInfo) -> Bool {
        lhs.assetId == rhs.assetId
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(assetId)
    }
}

protocol MarketCapServiceProtocol: AnyObject {
    func getMarketCap(for assetIds: [String]) async -> Set<MarketCapInfo>
}

extension PIMarketCapRequest {
    /// Convert the catalog directly for Swift callers. If a requested row
    /// cannot be represented, discard the entire market result.
    func marketCap(in assets: [PIAsset]) throws -> Set<MarketCapInfo> {
        var result = Set<MarketCapInfo>()
        try forEachMatch(in: assets) { asset, raw in
            let delta = Decimal(asset.priceChangeDay ?? 0)
            guard !delta.isNaN else { throw PIIndexerError.invalidQuantity }
            result.insert(MarketCapInfo(
                assetId: asset.id,
                hourDelta: delta,
                liquidity: try Self.liquidity(from: raw)
            ))
        }
        return result
    }

    private static func liquidity(from raw: String) throws -> Decimal {
        // Decimal(string:) can silently drop significant digits beyond 38.
        // Larger integers with enough trailing zeroes can still be exact.
        guard var units = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")),
              raw.utf8.count <= 38 || units.description == raw else {
            throw PIIndexerError.invalidQuantity
        }
        var amount = Decimal()
        guard NSDecimalMultiplyByPowerOf10(&amount, &units, -18, .plain) == .noError else {
            throw PIIndexerError.invalidQuantity
        }
        return amount
    }
}

/// The shared catalog owns freshness, caching and retry backoff.
actor MarketCapService {
    static let shared = MarketCapService()
    private let catalog: () async throws -> [PIAsset]

    init(
        catalog: @escaping () async throws -> [PIAsset] = {
            try await PICatalogs.assets.values()
        }
    ) {
        self.catalog = catalog
    }
}

extension MarketCapService: MarketCapServiceProtocol {

    /// Market data for exactly the requested assets, from the catalog as it
    /// is now. An asset without a price is left out; empty when the catalog
    /// cannot be read.
    func getMarketCap(for assetIds: [String]) async -> Set<MarketCapInfo> {
        do {
            try Task.checkCancellation()
            let request = try PIMarketCapRequest(assetIDs: assetIds)
            let assets = try await catalog()
            try Task.checkCancellation()
            return try request.marketCap(in: assets)
        } catch {
            return []
        }
    }
}
