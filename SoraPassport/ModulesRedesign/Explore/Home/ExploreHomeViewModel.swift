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
import Combine
import Foundation

/// What a card on Explore's page holds.
enum ExploreHomeRows<Row: Equatable>: Equatable {
    case loading
    /// Empty when there is nothing to show, or it could not be read.
    case loaded([Row])
}

struct ExploreHomeContent: Equatable {
    var tokens: ExploreHomeRows<ExploreAssetViewModel> = .loading
    var pools: ExploreHomeRows<ExplorePoolViewModel> = .loading
    /// Loading has finished and there are no current prices: the page says so, and its rows carry no value
    /// and no rank.
    var pricesAreMissing = false
}

protocol ExploreHomeViewModelProtocol: AnyObject {
    var contentPublisher: AnyPublisher<ExploreHomeContent, Never> { get }
    func setup()
    func select(token: ExploreAssetViewModel)
    func select(pool: ExplorePoolViewModel)
}

/// Explore's page: the tokens and pools with real money in them. Everything else SORA lists is in search, which
/// reads the same services, so the page loads them for both.
final class ExploreHomeViewModel {
    @Published private(set) var content = ExploreHomeContent()
    weak var view: ControllerBackedProtocol?

    private let wireframe: ExploreWireframeProtocol
    private let assetsService: ExploreAssetViewModelService
    private let poolsService: ExplorePoolsViewModelService
    private let farmsService: ExploreFarmsViewModelService
    private weak var accountPoolsService: PoolsServiceInputProtocol?
    private let patience: TimeInterval

    private var cancellables: Set<AnyCancellable> = []
    private var loading: Task<Void, Never>?
    private var gaveUpWaiting = false

    deinit {
        loading?.cancel()
    }

    /// - Parameter patience: How long a card may keep loading before it says that there is nothing to show. What
    ///   arrives later still replaces that.
    init(wireframe: ExploreWireframeProtocol,
         assetsService: ExploreAssetViewModelService,
         poolsService: ExplorePoolsViewModelService,
         farmsService: ExploreFarmsViewModelService,
         accountPoolsService: PoolsServiceInputProtocol?,
         patience: TimeInterval = 12) {
        self.wireframe = wireframe
        self.assetsService = assetsService
        self.poolsService = poolsService
        self.farmsService = farmsService
        self.accountPoolsService = accountPoolsService
        self.patience = patience
    }

    static func content(assets: [ExploreAssetViewModel],
                        pools: [ExplorePoolViewModel],
                        gaveUpWaiting: Bool,
                        symbol: (String) -> String?) -> ExploreHomeContent {
        let awaitsPrices = assets.contains { $0.assetId == nil } && !gaveUpWaiting
        // An empty list is a read that failed: the service is asking again.
        let poolsAreRead = !pools.isEmpty && pools.allSatisfy { $0.poolId != nil }
        let awaitsPools = !poolsAreRead && !gaveUpWaiting
        guard !awaitsPrices else { return ExploreHomeContent() }

        if assets.arePriced {
            let tokens = ExploreHighlights.largest(assets.map(\.liquidityUSD), limit: ExploreHighlights.tokenLimit)
                .enumerated().map { place, index in assets[index].ranked(place + 1) }
            let largest = ExploreHighlights.largest(poolsAreRead ? pools.map(\.tvlUSD) : [],
                                                    limit: ExploreHighlights.poolLimit)
                .enumerated().map { place, index in pools[index].ranked(place + 1) }
            return ExploreHomeContent(tokens: .loaded(tokens), pools: awaitsPools ? .loading : .loaded(largest))
        }

        // Without prices the chain itself still says where the money is.
        guard !awaitsPools else { return ExploreHomeContent() }
        let reserves = poolsAreRead ? pools.map(\.reserves) : []
        let listed = Dictionary(assets.compactMap { asset in asset.assetId.map { ($0, asset) } },
                                uniquingKeysWith: { first, _ in first })
        let tokens = ExploreHighlights.deepestTokens(reserves, xor: WalletAssetId.xor.rawValue)
            .compactMap { listed[$0]?.unpriced }
            .prefix(ExploreHighlights.tokenLimit)
        let deepest = ExploreHighlights.deepest(reserves, xor: WalletAssetId.xor.rawValue)
            .map { pools[$0].unpriced(baseSymbol: symbol(pools[$0].baseAssetId ?? "")) }
        return ExploreHomeContent(tokens: .loaded(Array(tokens)), pools: .loaded(deepest), pricesAreMissing: true)
    }

    private func loadAssets() {
        loading?.cancel()
        loading = Task { [weak self] in
            _ = await self?.assetsService.setup()
        }
    }

    private func update(assets: [ExploreAssetViewModel], pools: [ExplorePoolViewModel]) {
        let assetManager = poolsService.itemFactory.assetManager
        let content = Self.content(assets: assets, pools: pools, gaveUpWaiting: gaveUpWaiting) {
            assetManager.assetInfo(for: $0)?.symbol
        }
        if content != self.content {
            self.content = content
        }
    }
}

extension ExploreHomeViewModel: ExploreHomeViewModelProtocol {
    var contentPublisher: AnyPublisher<ExploreHomeContent, Never> {
        $content.eraseToAnyPublisher()
    }

    func setup() {
        cancellables.removeAll()
        // Each list goes to the main queue before they are combined: the services finish on threads of their own,
        // and an older pair could otherwise be delivered after the newest one and stay.
        Publishers.CombineLatest(assetsService.$viewModels.receive(on: DispatchQueue.main),
                                 poolsService.$viewModels.receive(on: DispatchQueue.main))
            .sink { [weak self] assets, pools in self?.update(assets: assets, pools: pools) }
            .store(in: &cancellables)
        // Prices arrived or were refreshed, or there is a new token blacklist: list the tokens again, here and
        // in search. The pools service watches both by itself.
        for name in [PICatalogs.pricesDidChange, AssetBlacklistStore.didChange] {
            NotificationCenter.default.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.loadAssets() }
                .store(in: &cancellables)
        }
        Just(()).delay(for: .seconds(patience), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                self.gaveUpWaiting = true
                self.update(assets: self.assetsService.viewModels, pools: self.poolsService.viewModels)
            }
            .store(in: &cancellables)
        loadAssets()
        poolsService.setup()
        farmsService.setup()
    }

    func select(token: ExploreAssetViewModel) {
        guard let id = token.assetId else { return }
        wireframe.showAssetDetails(on: view?.controller, assetId: id)
    }

    func select(pool: ExplorePoolViewModel) {
        guard pool.poolId != nil else { return }
        wireframe.showPool(pool, accountPools: accountPoolsService, on: view?.controller)
    }
}
