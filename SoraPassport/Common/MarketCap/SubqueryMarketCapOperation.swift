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

import sorawallet
import Foundation

enum PIMarketCapLiquidityValidator {
    static func validatedWireValue(_ quantity: PIQuantity?) throws -> String {
        // PIQuantity already enforces canonical decimal syntax. Only
        // unsigned, whole atomic units are valid here.
        guard
            let rawValue = quantity?.rawValue,
            rawValue.utf8.allSatisfy({ (48 ... 57).contains($0) })
        else {
            throw PIIndexerError.invalidQuantity
        }
        return rawValue
    }
}

enum PIMarketCapCatalogValidator {
    /// As many assets as the catalog walk can return
    /// (`PIIndexerClient.maximumCatalogPages` pages of 100).
    static let maximumRequestedAssetCount = 10_000
    static let maximumAssetIDBytes = 256

    static func validatedRequestedAssetIDs(
        _ requestedAssetIDs: [String]
    ) throws -> Set<String> {
        guard (1 ... maximumRequestedAssetCount).contains(requestedAssetIDs.count) else {
            throw PIIndexerError.invalidResponse
        }
        var requested = Set<String>(minimumCapacity: requestedAssetIDs.count)
        for id in requestedAssetIDs {
            guard !id.isEmpty, id.utf8.count <= maximumAssetIDBytes else {
                throw PIIndexerError.invalidResponse
            }
            // Ordinary IDs contain only printable, non-space ASCII.
            if !id.utf8.allSatisfy({ (0x21 ... 0x7E).contains($0) }) {
                guard id == id.trimmingCharacters(in: .whitespacesAndNewlines),
                      id.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
                else {
                    throw PIIndexerError.invalidResponse
                }
            }
            guard requested.insert(id).inserted else {
                throw PIIndexerError.invalidResponse
            }
        }
        return requested
    }

    static func requireExactRequestedCoverage(
        requestedAssetIDs: [String],
        returnedAssetIDs: [String]
    ) throws {
        let requested = try validatedRequestedAssetIDs(requestedAssetIDs)
        let returned = Set(returnedAssetIDs)
        guard
            returned.count == returnedAssetIDs.count,
            returned == requested
        else {
            throw PIIndexerError.invalidResponse
        }
    }
}

/// Both the native services and the compatibility operation admit the
/// same requests and return the same subset in catalog order.
struct PIMarketCapRequest {
    private let requested: Set<String>

    init(assetIDs: [String], baseURL: URL = ConfigService.shared.config.subqueryURL) throws {
        requested = try PIMarketCapCatalogValidator.validatedRequestedAssetIDs(assetIDs)
        try PIIndexerClient.validateProductionEndpoint(baseURL)
    }

    func forEachMatch(
        in assets: [PIAsset],
        _ visit: (PIAsset, String) throws -> Void
    ) throws {
        var seen = Set<String>(minimumCapacity: min(requested.count, assets.count))
        for asset in assets where requested.contains(asset.id) {
            try Task.checkCancellation()
            guard seen.insert(asset.id).inserted else { throw PIIndexerError.invalidResponse }
            guard asset.priceChangeDay?.isFinite != false else { throw PIIndexerError.invalidQuantity }
            let raw = try PIMarketCapLiquidityValidator.validatedWireValue(asset.liquidity)
            try visit(asset, raw)
        }
        try Task.checkCancellation()
        // PI can omit unpriced assets. Keep the matches that do exist.
        guard !seen.isEmpty else { throw PIIndexerError.missingData }
    }
}

public final class SubqueryMarketCapInfoOperation<ResultType>: PIAsyncOperation<ResultType> {
    private let assetIds: [String]
    private let baseUrl: URL
    private let catalog: () async throws -> [PIAsset]

    public convenience init(baseUrl: URL, assetIds: [String]) {
        // The same catalog read that serves fiat prices: opening the wallet
        // walks PI once, not once per service.
        self.init(baseUrl: baseUrl, assetIds: assetIds) {
            try await PICatalogs.assets.values()
        }
    }

    init(
        baseUrl: URL,
        assetIds: [String],
        catalog: @escaping () async throws -> [PIAsset]
    ) {
        self.assetIds = assetIds
        self.baseUrl = baseUrl
        self.catalog = catalog
        super.init()
    }

    override public func execute() async throws -> ResultType {
        let request = try PIMarketCapRequest(assetIDs: assetIds, baseURL: baseUrl)
        let assets = try await catalog()
        try Task.checkCancellation()
        var values: [AssetsInfo] = []
        try request.forEachMatch(in: assets) { asset, raw in
            values.append(AssetsInfo(
                tokenId: asset.id,
                liquidity: raw,
                hourDelta: asset.priceChangeDay.map { NSNumber(value: $0) }
            ))
        }
        guard let result = values as? ResultType else {
            throw PIIndexerError.invalidResponse
        }
        return result
    }
}
