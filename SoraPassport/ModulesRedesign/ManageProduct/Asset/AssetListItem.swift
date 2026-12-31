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

final class AssetListItem: NSObject {

    var assetInfo: AssetInfo
    var assetViewModel: AssetViewModel
    var assetHandler: ((String) -> Void)?
    var favoriteHandle: ((AssetListItem) -> Void)?
    /// What can be spent: the balance Send uses.
    var balance: Decimal
    /// What the wallet owns: free plus reserved. It can be above zero while `balance` is zero.
    var owned: Decimal
    /// The balance could not be read: the row says "Balance unavailable",
    /// `balance` is a placeholder and no value is worked out from it.
    var balanceUnavailable = false
    var isCurrentToken = false
    /// Show a distinguishing ID for shared symbols, or the full ID during an ID lookup.
    var pickerIdentifier: String?
    var matchingAssetId = false
    /// The asset is on the Polkaswap token blacklist and the wallet holds some: the row is
    /// listed only so the funds stay in view. It says so and cannot be starred back onto the
    /// home screen.
    private(set) var isHiddenByBlacklist = false
    
    var canFavorite: Bool {
        assetInfo.symbol != .xor && !isHiddenByBlacklist
    }

    /// The star as the row shows it. A blacklisted asset is not on the home screen, whatever
    /// its saved visibility (which is left as it is).
    var showsAsFavorite: Bool {
        assetInfo.visible && !isHiddenByBlacklist
    }

    /// Marks the row of a blacklisted asset the wallet holds: the amount stays, and the note that
    /// the blacklist hides the token follows the symbol under the name.
    func markHiddenByBlacklist() {
        guard !isHiddenByBlacklist else { return }
        isHiddenByBlacklist = true
        let old = assetViewModel
        var marked = AssetViewModel(identifier: old.identifier,
                                    title: old.title,
                                    subtitle: [old.subtitle, AssetBlacklist.hiddenNote]
                                        .filter { !$0.isEmpty }
                                        .joined(separator: " · "),
                                    amountText: old.amountText,
                                    fiatText: old.fiatText,
                                    icon: old.icon,
                                    mode: old.mode,
                                    isFavorite: false,
                                    deltaPriceText: old.deltaPriceText)
        marked.priceLoadFinished = old.priceLoadFinished
        marked.balanceIsLoading = old.balanceIsLoading
        assetViewModel = marked
    }

    init(assetInfo: AssetInfo, assetViewModel: AssetViewModel, balance: Decimal, owned: Decimal? = nil) {
        self.assetInfo = assetInfo
        self.assetViewModel = assetViewModel
        self.balance = balance
        self.owned = owned ?? balance
    }
}

extension AssetListItem: SoramitsuTableViewItemProtocol {
    var cellType: AnyClass { assetViewModel.mode == .selection ? TokenPickerCell.self : AssetListCell.self }

    var backgroundColor: SoramitsuColor { .custom(uiColor: .clear) }

    var clipsToBounds: Bool { false }

    var canMove: Bool {
        assetViewModel.mode != .selection && assetInfo.symbol != .xor
    }
    
    func itemActionTap(with context: SoramitsuTableViewContext?) {
        assetHandler?(assetInfo.identifier)
    }
}

/// A search belongs to one catalog snapshot. Normalize only when search starts,
/// and keep matches in catalog order even when exact hits are displayed first.
struct AssetListSearch {
    private struct Fields {
        let id: String
        let symbol: String
        let name: String

        init(_ row: AssetListItem) {
            id = row.assetInfo.assetId.lowercased()
            symbol = row.assetInfo.symbol.lowercased()
            name = row.assetViewModel.title.lowercased()
        }
    }

    private let rows: [AssetListItem]
    private lazy var fields = rows.map(Fields.init)
    private var previous = ""
    private var matches: [Int] = []

    init(_ rows: [AssetListItem] = []) {
        self.rows = rows
    }

    mutating func results(for query: String, picker: Bool) -> [AssetListItem] {
        if query.isEmpty {
            if picker {
                for index in matches { rows[index].matchingAssetId = false }
            }
            previous = ""
            matches.removeAll(keepingCapacity: true)
            return rows
        }

        let narrowing = !previous.isEmpty && query.hasPrefix(previous)
        let isID = picker && query.hasPrefix("0x")
        var exact: [AssetListItem] = []
        var partial: [AssetListItem] = []
        var next: [Int] = []
        let catalog = fields
        for offset in 0..<(narrowing ? matches.count : rows.count) {
            let index = narrowing ? matches[offset] : offset
            let key = catalog[index]
            let row = rows[index]
            let exactID = key.id == query
            let matchesID = exactID || key.id.contains(query)
            if picker { row.matchingAssetId = exactID || (isID && matchesID) }
            if picker && (exactID || key.symbol == query) {
                exact.append(row)
            } else if matchesID || key.symbol.contains(query) || key.name.contains(query) {
                partial.append(row)
            } else {
                continue
            }
            next.append(index)
        }
        previous = query
        matches = next
        if exact.isEmpty { return partial }
        exact.append(contentsOf: partial)
        return exact
    }
}
