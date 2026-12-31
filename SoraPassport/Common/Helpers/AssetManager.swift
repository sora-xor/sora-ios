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
import SoraKeystore

import RobinHood
import sorawallet

protocol AssetManagerProtocol: AnyObject {
    func assetInfo(for identifier: String) -> AssetInfo?
    func getAssetList() -> [AssetInfo]?
    func assetsById() -> [String: AssetInfo]
    func updateAssetList(_ list: [AssetInfo])
    func saveAssetList(_ list: [AssetInfo])
    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool) -> [WalletAsset]
    func visibleCount() -> UInt
    static var networkAssets: [AssetInfo] { get set }
    func setup(for accountSettings: SelectedWalletSettings)
}

extension AssetManagerProtocol {
    /// A consistent view for callers resolving several assets in one update.
    func assetsById() -> [String: AssetInfo] {
        Dictionary((getAssetList() ?? []).lazy.map { ($0.assetId, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

final class AssetManager: AssetManagerProtocol {
    /// The on-chain asset list of this session, read by the chain sync. It is
    /// empty until the list has been loaded; the chain sync then keeps the
    /// assets saved in the chain store. The list is loaded in the background
    /// and read on the chain sync's queue, so access is locked.
    static var networkAssets: [AssetInfo] {
        get {
            networkAssetsLock.lock()
            defer { networkAssetsLock.unlock() }
            return storedNetworkAssets
        }
        set {
            networkAssetsLock.lock()
            storedNetworkAssets = newValue
            networkAssetsLock.unlock()
        }
    }
    private static let networkAssetsLock = NSLock()
    private static var storedNetworkAssets: [AssetInfo] = []

    private let storage: AnyDataProviderRepository<AssetInfo>
    private let operationManager: OperationManagerProtocol
    private let chainProvider: StreamableProvider<ChainModel>
    private let chainId: ChainModel.Id
    private let eventCenter: EventCenterProtocol
    private var chain: ChainModel?
    private var settings: AccountSettings?
    private var accountSettings: SelectedWalletSettings? {
        didSet {
            settings = accountSettings?.value?.settings ?? AccountSettings()
        }
    }

    // Off-main balance reads need the same metadata, order and visibility throughout a sort.
    private struct Catalog {
        let assets: [AssetInfo]
        let byId: [String: AssetInfo]
        let order: [String: Int]
        let visibleCount: UInt

        init(assets: [AssetInfo], selection: (ordered: [String], visible: [String])) {
            self.assets = assets
            byId = Dictionary(assets.lazy.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
            order = Dictionary(selection.ordered.enumerated().lazy.map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
            visibleCount = UInt(max(1, selection.visible.count))
        }
    }

    private let assetsLock = NSLock()
    private var storedCatalog: Catalog?
    private var catalog: Catalog? { assetsLock.withLock { storedCatalog } }

    init(storage: AnyDataProviderRepository<AssetInfo>,
         chainProvider: StreamableProvider<ChainModel>,
         chainId: ChainModel.Id,
         operationManager: OperationManagerProtocol,
         eventCenter: EventCenterProtocol = EventCenter.shared) {
        self.storage = storage
        self.operationManager = operationManager
        self.chainProvider = chainProvider
        self.chainId = chainId
        self.eventCenter = eventCenter

        let updateClosure: ([DataProviderChange<ChainModel>]) -> Void = { [weak self] changes in
            self?.handle(changes: changes)
        }

        let failureClosure: (Swift.Error) -> Void = { _ in
            Logger.shared.error("Asset chain listener setup failed")
        }

        let options = StreamableProviderObserverOptions(
            alwaysNotifyOnRefresh: false,
            waitsInProgressSyncOnAdd: false,
            refreshWhenEmpty: false
        )


        chainProvider.addObserver(
            self,
            deliverOn: DispatchQueue.global(qos: .userInitiated),
            executing: updateClosure,
            failing: failureClosure,
            options: options
        )
    }

    private func handle(changes: [DataProviderChange<ChainModel>]) {
        changes.forEach { change in
            switch change {
            case let .insert(chain):
                guard chain.chainId == self.chainId else {
                    return
                }
                self.updateChain(chain)
            case let .update(chain):
                guard chain.chainId == self.chainId else {
                    return
                }
                self.updateChain(chain)
            case .delete:
                break
            }
        }
    }

    /// The first chain sync after an update can use an older asset whitelist than the
    /// live one; the live list arrives a moment later as a chain update. When the set of
    /// listed assets changes after `setup`, the asset list is rebuilt, so a token that was
    /// missing for a moment is listed again with the user's order and visibility.
    private func updateChain(_ chain: ChainModel) {
        let previousIds = Set(self.chain?.chainAssets.map(\.asset.assetId) ?? [])
        self.chain = chain
        let currentIds = Set(chain.chainAssets.map(\.asset.assetId))
        guard previousIds != currentIds else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.accountSettings != nil else {
                return
            }
            let shownAssets = self.catalog?.assets
            let chainAssets = self.chain?.chainAssets.map { $0.asset } ?? []
            self.updateWhitelisted(chainAssets)
            if Self.needsWalletRebuild(shown: shownAssets, arrived: chainAssets) {
                self.eventCenter.notify(with: WalletAssetListArrived())
            }
        }
    }

    /// The wallet's screens take the asset list when they are built. Startup does not
    /// wait for the on-chain list, so on a launch without a saved list (a first launch on
    /// which no node has answered yet) the wallet can be open with no asset at all. When
    /// the list arrives the screens must be built again; otherwise the wallet looks empty
    /// until the next launch. A list that only gains or loses some assets is left to the
    /// next ordinary reload, as before, so that a screen in use is not replaced.
    static func needsWalletRebuild(shown: [AssetInfo]?, arrived: [AssetInfo]) -> Bool {
        shown?.isEmpty == true && !arrived.isEmpty
    }

    func setup(for accountSettings: SelectedWalletSettings) {
        self.accountSettings = accountSettings
        let chainAssets = chain?.chainAssets.map { $0.asset } ?? []
        self.updateWhitelisted(chainAssets)
    }

    func sortedAssets(_ list: [WalletAsset], onlyVisible: Bool = false) -> [WalletAsset] {
        let snapshot = catalog
        // Keep the saved order ahead of new symbols. Mixing symbol and position
        // comparisons for a partially ordered list can make the sort non-transitive.
        let sorted = list.sorted { lhs, rhs in
            let left = snapshot?.order[lhs.identifier] ?? Int.max
            let right = snapshot?.order[rhs.identifier] ?? Int.max
            return left == right ? lhs.symbol < rhs.symbol : left < right
        }
        guard onlyVisible else { return sorted }
        var visible = sorted.filter { $0.isFeeAsset || snapshot?.byId[$0.identifier]?.visible != false }
        if let fee = visible.first(where: { $0.isFeeAsset }), snapshot?.byId[fee.identifier]?.visible == true {
            // Capital uses this marker to reload when the fee balance is shown.
            visible.append(WalletAsset.dummyAsset)
        }
        return visible
    }

    func assetInfo(for identifier: String) -> AssetInfo? {
        catalog?.byId[identifier]
    }

    func assetsById() -> [String: AssetInfo] {
        catalog?.byId ?? [:]
    }

    func visibleCount() -> UInt {
        catalog?.visibleCount ?? 1
    }

    private static func defaultSort(_ a0: AssetInfo, _ a1: AssetInfo) -> Bool {
        let defAssetA = WalletAssetId(rawValue: a0.assetId)
        let defAssetB = WalletAssetId(rawValue: a1.assetId)
        if let assetA = defAssetA?.defaultSort,
           let assetB = defAssetB?.defaultSort {
            return assetA < assetB
        } else if defAssetA != nil {
            return true
        } else if defAssetB != nil {
            return false
        } else {
            return a0.symbol < a1.symbol
        }
    }

    private func updateWhitelisted(_ list: [AssetInfo]) {
        saveAssetList(Self.arrangedAssets(list, settings: settings))
    }

    /// The asset list in the user's order and with their visibility. Assets the user has
    /// not ordered yet follow; without any saved order, the default sort is used and only
    /// the wallet's own assets are visible.
    static func arrangedAssets(_ list: [AssetInfo], settings: AccountSettings?) -> [AssetInfo] {
        guard let order = settings?.orderedAssetIds, !order.isEmpty else {
            return list.sorted(by: defaultSort).map { asset in
                var item = asset
                item.visible = WalletAssetId(rawValue: item.assetId) != nil
                return item
            }
        }
        var remaining = Dictionary(list.lazy.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        let visible = settings?.visibleAssetIds.map { Set($0) }
        var ordered: [AssetInfo] = []
        ordered.reserveCapacity(remaining.count)
        for id in order {
            guard var asset = remaining.removeValue(forKey: id) else { continue }
            if let visible {
                asset.visible = visible.contains(id)
            }
            ordered.append(asset)
        }
        for asset in list where remaining.removeValue(forKey: asset.identifier) != nil {
            ordered.append(asset)
        }
        return ordered
    }

    /// The order and visibility to save for `assets`. Ids the user had saved that are not
    /// in `assets` are kept, each after the id it followed: an asset can be missing for a
    /// while (an older whitelist on the first launch after an update, a whitelist outage,
    /// a chain that is not loaded yet), and the user's choice must outlive that.
    static func savedSelection(
        for assets: [AssetInfo],
        keeping previous: AccountSettings?
    ) -> (ordered: [String], visible: [String]) {
        var placed = Set<String>()
        let current = assets.map(\.identifier).filter { placed.insert($0).inserted }
        let listed = placed

        // Group missing runs by their last listed predecessor, then emit each run
        // once. Repeated middle insertions were costly during a whitelist outage.
        var missingAfter: [String?: [String]] = [:]
        var predecessor: String?
        for identifier in previous?.orderedAssetIds ?? [] {
            if listed.contains(identifier) {
                predecessor = identifier
            } else if placed.insert(identifier).inserted {
                missingAfter[predecessor, default: []].append(identifier)
            }
        }
        var ordered = missingAfter[nil] ?? []
        ordered.reserveCapacity(placed.count)
        for id in current {
            ordered.append(id)
            if let missing = missingAfter[id] { ordered.append(contentsOf: missing) }
        }

        var visible = assets.filter(\.visible).map(\.identifier)
        var shown = Set(visible)
        for identifier in previous?.visibleAssetIds ?? []
        where !listed.contains(identifier) && shown.insert(identifier).inserted {
            visible.append(identifier)
        }
        return (ordered, visible)
    }

    func updateAssetList(_ list: [AssetInfo]) {
        saveAssetList(catalog?.assets ?? [])
    }

    func saveAssetList(_ list: [AssetInfo]) {
        let selection = Self.savedSelection(for: list, keeping: settings)
        let updated = Catalog(assets: list, selection: selection)
        assetsLock.withLock { storedCatalog = updated }
        settings?.orderedAssetIds = selection.ordered
        settings?.visibleAssetIds = selection.visible
        self.persistAssets()
    }

    private func persistAssets() {
        guard let account = accountSettings?.value,
              let updatedSettings = settings
        else {
            return
        }

        accountSettings?.performUpdateAssetSettings(
            account: account,
            settings: updatedSettings
        ) { result in
            if case .failure = result {
                Logger.shared.error("Unable to persist account asset settings")
            }
        }
    }

    func getAssetList() -> [AssetInfo]? {
        catalog?.assets
    }
}
