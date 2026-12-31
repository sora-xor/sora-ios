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

struct PriceInfo {
    let fiatData: [PIExactFiatData]
    let marketCapInfo: Set<MarketCapInfo>
    /// `nil` when the prices are current. Otherwise the time they date
    /// from, which the wallet shows next to its total.
    var pricesAsOf: Date? = nil
}

protocol PriceInfoServiceProtocol: AnyObject {
    func getPriceInfo(for assetIds: [String]) async -> PriceInfo
}

actor PriceInfoService {
    static let shared = PriceInfoService()
    private let catalog: () async throws -> PICatalogSnapshot<PIAsset>

    init(catalog: @escaping () async throws -> PICatalogSnapshot<PIAsset> = {
        try await PICatalogs.assets.snapshot()
    }) {
        self.catalog = catalog
    }
}

extension PriceInfoService: PriceInfoServiceProtocol {
    func getPriceInfo(for assetIds: [String]) async -> PriceInfo {
        let empty = PriceInfo(fiatData: [], marketCapInfo: [])
        guard !Task.isCancelled else { return empty }
        let request = try? PIMarketCapRequest(assetIDs: assetIds)

        // A saved catalog can be replaced between reads. Use one snapshot
        // for the fiat prices, their age and the requested daily changes.
        guard let snapshot = try? await catalog(), !Task.isCancelled else { return empty }
        // Callers also need fiat prices for related tokens outside the
        // request. A bad market row must not hide those prices.
        let fiat = snapshot.values.map(\.fiatData)
        let market = try? request?.marketCap(in: snapshot.values)
        guard !Task.isCancelled else { return empty }
        return PriceInfo(
            fiatData: fiat,
            marketCapInfo: market ?? [],
            pricesAsOf: snapshot.asOf
        )
    }
}
