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
import Combine
import BigInt
import SoraUIKit

final class ExploreAssetViewModelService {
    let marketCapService: MarketCapServiceProtocol
    var fiatService: FiatServiceProtocol?
    let itemFactory: ExploreItemFactory
    private let assetInfos: [AssetInfo]
    private let priceInfoService: PriceInfoServiceProtocol
    
    @Published var viewModels: [ExploreAssetViewModel] = {
        let serialNumbers = Array(1...20)
        let shimmersAssetItems = serialNumbers.map {
            ExploreAssetViewModel(
                assetId: nil,
                symbol: nil,
                title: nil,
                price: nil,
                serialNumber: String($0),
                marketCap: .loading,
                icon: nil,
                deltaPrice: .loading
            )
        }
        return shimmersAssetItems
    }()
    
    init(
        marketCapService: MarketCapServiceProtocol,
        fiatService: FiatServiceProtocol?,
        itemFactory: ExploreItemFactory,
        assetInfos: [AssetInfo],
        priceInfoService: PriceInfoServiceProtocol = PriceInfoService.shared
    ) {
        self.marketCapService = marketCapService
        self.fiatService = fiatService
        self.itemFactory = itemFactory
        self.assetInfos = assetInfos
        self.priceInfoService = priceInfoService
    }
    
    func setup() async -> [ExploreAssetViewModel] {
        
        let assetIds = assetInfos.map { $0.assetId }
        let read = await priceInfoService.getPriceInfo(for: assetIds)
        guard !Task.isCancelled else { return viewModels }
        // Prices saved on an earlier day would pass for today's here, where nothing says how old they are.
        let result = read.pricesAsOf == nil ? read : PriceInfo(fiatData: [], marketCapInfo: [])

        // Fiat covers the entire catalog. Parse prices just once, and only
        // for tokens offered here, including those without market data.
        var remaining = Set(assetIds)
        var prices: [String: Decimal] = [:]
        for item in result.fiatData where remaining.contains(item.id) {
            if let price = item.priceUsd?.decimalValue, !price.isNaN {
                prices[item.id] = price
            }
        }

        let assetMarketCap = result.marketCapInfo.compactMap { asset -> ExploreAssetLiquidity? in
            let value = asset.liquidity * (prices[asset.assetId] ?? 0)
            // Overflow leaves the token in the fallback list with its price.
            guard !value.isNaN, remaining.remove(asset.assetId) != nil else { return nil }
            return ExploreAssetLiquidity(tokenId: asset.assetId, marketCap: value, oldPrice: asset.hourDelta)
        }.sorted { $0.marketCap > $1.marketCap }
        
        var fullListAssets = assetMarketCap.compactMap { marketCap in
            let price = prices[marketCap.tokenId]
            
            let marketCapText: LoadingState<String> = price == nil
                ? .error
                : .loaded("$" + marketCap.marketCap.formatNumber())
            
            let deltaArributedText: LoadingState<SoramitsuAttributedText?> = price == nil
                ? .error
                : .loaded(marketCap.oldPrice.priceDeltaAttributedText())
            
            return self.itemFactory.createExploreAssetViewModel(
                with: marketCap.tokenId,
                price: price,
                deltaPrice: deltaArributedText,
                marketCap: marketCapText,
                liquidityUSD: price == nil ? nil : marketCap.marketCap
            )
        }
        
        if !remaining.isEmpty {
            let missing = assetInfos.compactMap { asset -> (name: String, id: String)? in
                guard remaining.remove(asset.assetId) != nil else { return nil }
                return (asset.name.lowercased(), asset.assetId)
            }.sorted { $0.name < $1.name }
            for asset in missing {
                if let row = itemFactory.createExploreAssetViewModel(
                    with: asset.id,
                    price: prices[asset.id],
                    deltaPrice: .error,
                    marketCap: .error
                ) {
                    fullListAssets.append(row)
                }
            }
        }
        for index in fullListAssets.indices {
            fullListAssets[index].serialNumber = String(index + 1)
        }
        // A newer read has taken over: this older one must not replace what it lists.
        guard !Task.isCancelled else { return viewModels }
        viewModels = fullListAssets
        return fullListAssets
    }
}
