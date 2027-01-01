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

final class AssetViewModelFactory {
    private let walletAssets: [String: AssetInfo]
    let assetManager: AssetManagerProtocol
    weak var fiatService: FiatServiceProtocol?
    let selectedAssetId: String?

    init(walletAssets: [AssetInfo], assetManager: AssetManagerProtocol, fiatService: FiatServiceProtocol?,
         selectedAssetId: String? = nil) {
        self.walletAssets = Dictionary(walletAssets.lazy.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        self.assetManager = assetManager
        self.fiatService = fiatService
        self.selectedAssetId = selectedAssetId
    }
}

extension AssetViewModelFactory {
    func createAssetViewModel(with balanceData: BalanceData, fiatData: [PIExactFiatData], mode: WalletViewMode, priceDelta: Decimal? = nil) -> AssetViewModel? {
        guard let asset = walletAssets[balanceData.identifier],
              let assetInfo = assetManager.assetInfo(for: asset.identifier) else {
            return nil
        }
        
        let isRTL = LocalizationManager.shared.isRightToLeft
        let number = NumberFormatter.holdingAmounts.holdingAmountString(balanceData.balance.decimalValue)
        let balance = number + " " + asset.symbol
        let balanceReversed = asset.symbol + " " + number
        var fiatText = ""
        if let priceUsd = fiatData.first(where: { $0.id == asset.assetId })?.priceUsd?.decimalValue {
            let fiatDecimal = balanceData.balance.decimalValue * priceUsd
            // A positive value below one cent reads "<$0.01", never a "$0" under an amount that is held.
            fiatText = fiatDecimal.priceText()
        }
        
        let deltaArributedText = priceDelta?.priceDeltaAttributedText()
        
        return AssetViewModel(identifier: asset.identifier,
                              title: asset.name,
                              subtitle: asset.symbol,
                              amountText: isRTL ? balanceReversed : balance,
                              fiatText: fiatText,
                              icon: RemoteSerializer.shared.image(with: assetInfo.icon ?? ""),
                              mode: mode,
                              isFavorite: assetInfo.visible,
                              deltaPriceText: deltaArributedText)
    }
    
    /// The row of an asset whose balance could not be read. It keeps its
    /// place in the list and says so; it shows no amount and no value.
    private func createBalanceUnavailableViewModel(asset: AssetInfo, mode: WalletViewMode) -> AssetViewModel {
        var viewModel = AssetViewModel(identifier: asset.identifier,
                                       title: asset.name,
                                       subtitle: WalletUX.balanceUnavailableText,
                                       fiatText: "",
                                       mode: mode,
                                       isFavorite: asset.visible,
                                       deltaPriceText: nil)
        // Nothing more will arrive for this row: no loading placeholder.
        viewModel.priceLoadFinished = true
        return viewModel
    }

    /// The row of an asset whose balance is still being read: the token's
    /// name, icon and symbol, which are known before any read, and no
    /// amount or value yet.
    func createBalanceLoadingViewModel(assetId: String, mode: WalletViewMode) -> AssetViewModel? {
        guard let asset = walletAssets[assetId],
              let assetInfo = assetManager.assetInfo(for: asset.identifier) else {
            return nil
        }
        var viewModel = AssetViewModel(identifier: asset.identifier,
                                       title: asset.name,
                                       subtitle: asset.symbol,
                                       fiatText: "",
                                       icon: RemoteSerializer.shared.image(with: assetInfo.icon ?? ""),
                                       mode: mode,
                                       isFavorite: assetInfo.visible,
                                       deltaPriceText: nil)
        viewModel.balanceIsLoading = true
        return viewModel
    }

    /// The rows of an asset list, in the order of `assetIds`: one for each
    /// balance that was read, and one saying "Balance unavailable" for each
    /// asset whose balance could not be read. Such an asset is neither left
    /// out of the list nor shown as zero.
    func assetListItems(
        assetIds: [String],
        balances: [BalanceData],
        unavailable: Set<String>,
        mode: WalletViewMode,
        build: (BalanceData, AssetInfo) -> AssetViewModel?
    ) -> [AssetListItem] {
        // An ambiguous or failed read must never become a spendable amount, even
        // when the provider's separate failure snapshot has not caught up yet.
        var unavailable = unavailable
        var seen = Set<String>(minimumCapacity: balances.count)
        for balance in balances {
            let id = balance.identifier
            let amount = balance.balance.decimalValue
            if balance.isUnavailable || amount.isNaN || amount < 0 || !seen.insert(id).inserted {
                unavailable.insert(id)
            }
        }
        guard !unavailable.isEmpty else {
            return balances.compactMap { item(for: $0, build: build) }
        }
        let byId = Dictionary(balances.lazy.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        var listed = Set<String>()
        func row(for assetId: String) -> AssetListItem? {
            guard listed.insert(assetId).inserted else { return nil }
            // A newer failure may already have invalidated the delivered amount.
            if !unavailable.contains(assetId) {
                return byId[assetId].flatMap { item(for: $0, build: build) }
            }
            // The manager can know about tokens added since this factory was created.
            guard let assetInfo = assetManager.assetInfo(for: assetId), assetInfo.identifier == assetId else { return nil }
            let viewModel = createBalanceUnavailableViewModel(asset: assetInfo, mode: mode)
            let item = AssetListItem(assetInfo: assetInfo, assetViewModel: viewModel, balance: 0)
            item.balanceUnavailable = true
            return item
        }
        var items = assetIds.compactMap(row(for:))
        // A balance for an asset the caller did not name keeps its row.
        for balance in balances where !listed.contains(balance.identifier) {
            if let item = row(for: balance.identifier) { items.append(item) }
        }
        return items
    }

    private func item(for balance: BalanceData, build: (BalanceData, AssetInfo) -> AssetViewModel?) -> AssetListItem? {
        guard let assetInfo = assetManager.assetInfo(for: balance.identifier),
              assetInfo.identifier == balance.identifier,
              let viewModel = build(balance, assetInfo) else {
            return nil
        }
        return AssetListItem(assetInfo: assetInfo, assetViewModel: viewModel,
                             balance: balance.balance.decimalValue, owned: balance.owned)
    }

    func createAssetViewModel(with balanceData: BalanceData, assetInfo: AssetInfo, fiatData: [PIExactFiatData], mode: WalletViewMode, priceDelta: Decimal? = nil) -> AssetViewModel? {
        
        let isRTL = LocalizationManager.shared.isRightToLeft
        let number = NumberFormatter.holdingAmounts.holdingAmountString(balanceData.balance.decimalValue)
        let balance = number + " " + assetInfo.symbol
        let balanceReversed = assetInfo.symbol + " " + number
        
        var fiatText = ""
        if let priceUsd = fiatData.first(where: { $0.id == assetInfo.assetId })?.priceUsd?.decimalValue {
            let fiatDecimal = balanceData.balance.decimalValue * priceUsd
            // A positive value below one cent reads "<$0.01", never a "$0" under an amount that is held.
            fiatText = fiatDecimal.priceText()
        }
        
        let deltaArributedText = priceDelta?.priceDeltaAttributedText()
        
        return AssetViewModel(identifier: assetInfo.identifier,
                              title: assetInfo.name,
                              subtitle: assetInfo.symbol,
                              amountText: isRTL ? balanceReversed : balance,
                              fiatText: fiatText,
                              mode: mode,
                              isFavorite: assetInfo.visible,
                              deltaPriceText: deltaArributedText)
    }
    
    func createAssetViewModel(with asset: AssetInfo, fiatData: [PIExactFiatData], mode: WalletViewMode, priceDelta: Decimal? = nil) -> AssetViewModel? {
        var fiatText = ""
        if let usdPrice = fiatData.first(where: { $0.id == asset.assetId })?.priceUsd?.decimalValue {
            let formatter = usdPrice > 0.01 ? NumberFormatter.fiat : NumberFormatter.cryptoAssets
            fiatText = "$" + (formatter.stringFromDecimal(usdPrice) ?? "")
        }

        let deltaArributedText = priceDelta?.priceDeltaAttributedText()

        return AssetViewModel(identifier: asset.assetId,
                              title: asset.name,
                              subtitle: asset.symbol,
                              fiatText: fiatText,
                              icon: RemoteSerializer.shared.image(with: asset.icon ?? ""),
                              mode: mode,
                              isFavorite: asset.visible,
                              deltaPriceText: deltaArributedText)
    }
}
