// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import UIKit

enum HashiBridgeFactory {
    /// Debug builds started with `-HashiBridgeFixture 1` run the bridge against a
    /// chain kept in a file (`HashiBridgeFixtureChain`): no node, no Ethereum,
    /// no wallet key. Always false in a release build.
    static var isFixture: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-HashiBridgeFixture")
        #else
        return false
        #endif
    }

    /// Seconds between two looks at a transfer, as nanoseconds. The fixture chain moves when it is
    /// looked at, so its screens look every 2 seconds.
    static func pollNanoseconds(_ seconds: UInt64) -> UInt64 { (isFixture ? 2 : seconds) * 1_000_000_000 }

    /// The live bridge for the selected SORA account, on the app's SORA node.
    static func makeService(assetManager: AssetManagerProtocol? = nil) -> HashiBridgeServicing? {
        guard let account = SelectedWalletSettings.shared.currentAccount else { return nil }
        #if DEBUG
        if isFixture { return HashiBridgeFixtureChain.makeService(account: account) }
        #endif
        let registry = ChainRegistryFacade.sharedRegistry
        guard let engine = registry.getConnection(for: Chain.sora.genesisHash()),
              let runtime = registry.getRuntimeProvider(for: Chain.sora.genesisHash()),
              let store = try? HashiBridgeStore() else {
            return nil
        }
        let assets = assetManager
        return HashiBridgeService(
            account: account, sora: HashiBridgeSoraRPC(engine: engine, runtime: runtime),
            submitter: HashiBridgeExtrinsicSubmitter(account: account, engine: engine, runtime: runtime),
            store: store,
            assetInfo: { assetId in
                let info = assets?.assetInfo(for: assetId)
                    ?? AssetManager.networkAssets.first { $0.assetId.lowercased() == assetId.lowercased() }
                return info.map { (symbol: $0.symbol, name: $0.name, icon: $0.icon) }
            }
        )
    }

    @MainActor static func makeViewController(initialAssetId: String? = nil, opensWithPicker: Bool = false,
                                              assetManager: AssetManagerProtocol? = nil) -> UIViewController? {
        guard let service = makeService(assetManager: assetManager) else { return nil }
        return HashiBridgeViewController(service: service, initialAssetId: initialAssetId, opensWithPicker: opensWithPicker)
    }

    /// The asset's HASHI registration, read once per session.
    static func isRegistered(assetId: String) async -> Bool {
        #if DEBUG
        if isFixture { return HashiBridgeFixtureChain.assets.contains { $0.assetId == assetId.lowercased() } }
        #endif
        return await HashiBridgeRegistryCache.shared.isRegistered(assetId: assetId)
    }

    /// What the More row says about the bridge without opening it: the
    /// status of the newest unfinished transfer this iPhone remembers (no
    /// network), so an interrupted transfer is in sight right after a restart.
    static func pendingSummary() -> String? {
        guard let account = SelectedWalletSettings.shared.currentAccount else { return nil }
        let transfers: [HashiBridgeTransfer]
        #if DEBUG
        if isFixture {
            transfers = HashiBridgeFixtureChain.transfers(account: account.address)
        } else {
            transfers = (try? HashiBridgeStore().transfers(account: account.address)) ?? []
        }
        #else
        transfers = (try? HashiBridgeStore().transfers(account: account.address)) ?? []
        #endif
        guard let newest = transfers.first(where: { !$0.state.isTerminal }) else { return nil }
        return HashiBridgeL10n.status(HashiBridgeStatusKind.kind(for: newest))
    }
}

actor HashiBridgeRegistryCache {
    static let shared = HashiBridgeRegistryCache()
    private var assetIds: Set<String>?

    func isRegistered(assetId: String) async -> Bool {
        if let assetIds { return assetIds.contains(assetId.lowercased()) }
        guard let engine = ChainRegistryFacade.sharedRegistry.getConnection(for: Chain.sora.genesisHash()),
              let assets = try? await HashiBridgeSoraRPC(engine: engine, runtime: nil).registeredAssets() else {
            return false
        }
        let ids = Set(assets.map { $0.assetId.lowercased() })
        if !ids.isEmpty { assetIds = ids }
        return ids.contains(assetId.lowercased())
    }
}
