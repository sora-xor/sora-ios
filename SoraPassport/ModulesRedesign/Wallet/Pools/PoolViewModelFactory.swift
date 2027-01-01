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

import SoraUIKit
import sorawallet
import SoraFoundation

/// Values for one pool list and one price snapshot. Keep the pool next to
/// its value so a missing quote never shifts a price onto the next row.
struct PoolValuation {
    struct Position {
        let pool: PoolInfo
        let value: Decimal?
    }

    let positions: [Position]
    private let hasCatalog: Bool

    init(pools: [PoolInfo], fiatData: [PIExactFiatData]) {
        hasCatalog = !fiatData.isEmpty
        var prices = [String: Decimal]()
        if !pools.isEmpty && !fiatData.isEmpty {
            var needed = Set<String>()
            for pool in pools {
                needed.insert(pool.baseAssetId)
                needed.insert(pool.targetAssetId)
            }
            // Match the first quote for each ID, even if it was unavailable.
            for item in fiatData where needed.remove(item.id) != nil {
                if let price = item.priceUsd?.decimalValue, !price.isNaN, price > 0 {
                    prices[item.id] = price
                }
                if needed.isEmpty { break }
            }
        }
        positions = pools.map { pool in
            Position(pool: pool, value: Self.value(pool, prices: prices))
        }
    }

    private static func value(_ pool: PoolInfo, prices: [String: Decimal]) -> Decimal? {
        guard let base = pool.baseAssetPooledByAccount, !base.isNaN, base >= 0,
              let target = pool.targetAssetPooledByAccount, !target.isNaN, target >= 0,
              let basePrice = prices[pool.baseAssetId], let targetPrice = prices[pool.targetAssetId]
        else { return nil }
        let value = base * basePrice + target * targetPrice
        return value.isNaN ? nil : value
    }

    /// Include positions with both amounts and prices. An empty holding
    /// can be valued at zero, but it cannot price another holding.
    var total: Decimal? {
        guard hasCatalog else { return nil }
        var sum: Decimal = 0
        var held = false
        var priced = false
        for position in positions {
            if position.pool.baseAssetPooledByAccount == 0 && position.pool.targetAssetPooledByAccount == 0 {
                continue
            }
            held = true
            guard let value = position.value else { continue }
            sum += value
            guard !sum.isNaN else { return nil }
            priced = true
        }
        return !held || priced ? sum : nil
    }
}

final class PoolViewModelFactory {
    private let symbols: [String: String]
    let assetManager: AssetManagerProtocol
    weak var fiatService: FiatServiceProtocol?
    
    init(walletAssets: [AssetInfo], assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol?) {
        symbols = Dictionary(walletAssets.lazy.map { ($0.identifier, $0.symbol) },
                             uniquingKeysWith: { first, _ in first })
        self.assetManager = assetManager
        self.fiatService = fiatService
    }
}

extension PoolViewModelFactory {
    
    func createPoolViewModel(with pool: PoolInfo, fiatData: [PIExactFiatData], mode: WalletViewMode, priceTrend: Decimal? = nil) -> PoolViewModel? {
        guard let position = PoolValuation(pools: [pool], fiatData: fiatData).positions.first else { return nil }
        return createPoolViewModel(for: position, mode: mode, priceTrend: priceTrend)
    }

    func createPoolViewModel(for position: PoolValuation.Position, mode: WalletViewMode, priceTrend: Decimal? = nil) -> PoolViewModel? {
        let pool = position.pool
        guard let baseSymbol = symbols[pool.baseAssetId], let targetSymbol = symbols[pool.targetAssetId],
              let baseAssetInfo = assetManager.assetInfo(for: pool.baseAssetId),
              let targetAssetInfo = assetManager.assetInfo(for: pool.targetAssetId) else { return nil }

        guard let rewardAssetInfo = assetManager.assetInfo(for: WalletAssetId.pswap.rawValue) else { return nil }
        
        let isRTL = LocalizationManager.shared.isRightToLeft
        func amount(_ value: Decimal?) -> String {
            guard let value, !value.isNaN, value >= 0 else { return "—" }
            return NumberFormatter.holdingAmounts.holdingAmountString(value)
        }
        let baseBalance = amount(pool.baseAssetPooledByAccount)
        let targetBalance = amount(pool.targetAssetPooledByAccount)
        
        let fiatText = position.value.priceText()

        let title = isRTL ? "\(targetSymbol)-\(baseSymbol)" : "\(baseSymbol)-\(targetSymbol)"
        let subtitle = isRTL ? "\(targetSymbol) \(targetBalance) - \(baseSymbol) \(baseBalance)" : "\(baseBalance) \(baseSymbol) - \(targetBalance) \(targetSymbol)"

        var deltaArributedText: SoramitsuTextItem?
        if let priceTrend {
            let deltaText = "\(NumberFormatter.percent.stringFromDecimal(priceTrend) ?? "")%"
            let deltaColor: SoramitsuColor = priceTrend > 0 ? .statusSuccess : .statusError
            deltaArributedText = SoramitsuTextItem(text: deltaText,
                                                   attributes: SoramitsuTextAttributes(fontData: FontType.textBoldXS,
                                                                                       textColor: deltaColor,
                                                                                       alignment: .right))
        }
        
        let farmedRewardAssetsImages = pool.farms.compactMap { farm in
            RemoteSerializer.shared.image(with: assetManager.assetInfo(for: farm.rewardAssetId)?.icon ?? "")
        }
        
        return PoolViewModel(identifier: pool.poolId,
                             title: title,
                             subtitle: subtitle,
                             fiatText: fiatText,
                             baseAssetImage: RemoteSerializer.shared.image(with: baseAssetInfo.icon ?? ""),
                             targetAssetImage: RemoteSerializer.shared.image(with: targetAssetInfo.icon ?? ""),
                             rewardAssetImage: RemoteSerializer.shared.image(with: rewardAssetInfo.icon ?? ""),
                             mode: mode,
                             isFavorite: pool.isFavorite,
                             deltaArributedText: deltaArributedText,
                             farmedRewardAssetsImages: farmedRewardAssetsImages)
    }
}
