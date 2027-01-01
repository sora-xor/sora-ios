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
    var canCompare = false
    var network: ExploreNetwork = .hidden
    /// The last 30 days of the tokens listed, for the small lines in their rows.
    var histories: [String: [Double]] = [:]
}

protocol ExploreHomeViewModelProtocol: AnyObject {
    var contentPublisher: AnyPublisher<ExploreHomeContent, Never> { get }
    var comparisonSource: ExploreComparisonSource? { get }
    func setup()
    func select(token: ExploreAssetViewModel)
    func select(pool: ExplorePoolViewModel)
}

extension ExploreHomeViewModelProtocol {
    var comparisonSource: ExploreComparisonSource? { nil }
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
    private let stats: StatsStore?

    private var cancellables: Set<AnyCancellable> = []
    private var loading: Task<Void, Never>?
    private var gaveUpWaiting = false
    private var network = ExploreNetwork.hidden
    private var histories: [String: [Double]] = [:]
    private var historyIds: [String] = []
    private var networkTask: Task<Void, Never>?
    private var historyTask: Task<Void, Never>?

    deinit {
        loading?.cancel()
        networkTask?.cancel()
        historyTask?.cancel()
    }

    /// - Parameter patience: How long a card may keep loading before it says that there is nothing to show. What
    ///   arrives later still replaces that.
    /// - Parameter stats: Where the network's figures and the price histories are read. Without it the page has neither.
    init(wireframe: ExploreWireframeProtocol,
         assetsService: ExploreAssetViewModelService,
         poolsService: ExplorePoolsViewModelService,
         farmsService: ExploreFarmsViewModelService,
         accountPoolsService: PoolsServiceInputProtocol?,
         patience: TimeInterval = 12,
         stats: StatsStore? = nil) {
        self.wireframe = wireframe
        self.assetsService = assetsService
        self.poolsService = poolsService
        self.farmsService = farmsService
        self.accountPoolsService = accountPoolsService
        self.patience = patience
        self.stats = stats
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
        let leaders = ExploreHighlights.leaders(reserves, xor: WalletAssetId.xor.rawValue)
        let tokens = leaders.tokens.lazy
            .compactMap { listed[$0]?.unpriced }
            .prefix(ExploreHighlights.tokenLimit)
        let deepest = leaders.pools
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
        var content = Self.content(assets: assets, pools: pools, gaveUpWaiting: gaveUpWaiting) {
            assetManager.assetInfo(for: $0)?.symbol
        }
        content.canCompare = ExploreComparison(assets: assets, pools: []).pair(keeping: []).count == 2
        content.network = network
        content.histories = content.pricesAreMissing ? [:] : histories
        // Without a price of today there is nothing for a line to lead up to.
        if case let .loaded(tokens) = content.tokens, !content.pricesAreMissing { loadHistories(tokens.compactMap(\.assetId)) }
        if content != self.content {
            self.content = content
        }
    }

    // MARK: Figures

    /// Asked again whenever prices are: the store answers from what it holds until that is old.
    private func loadNetwork() {
        guard let stats else { return }
        // Retry even if all the same assets remain in the top eight.
        historyIds = []
        networkTask?.cancel()
        networkTask = Task { @MainActor [weak self] in
            let saved = await stats.savedNetwork()
            guard !Task.isCancelled else { return }
            if self?.network == ExploreNetwork.hidden { self?.show(saved.map { .loaded($0) } ?? .loading) }
            let read = await stats.networkStatistics()
            guard !Task.isCancelled else { return }
            self?.show(read.map { .loaded($0) } ?? .hidden)
        }
    }

    @MainActor
    private func show(_ network: ExploreNetwork) {
        self.network = network
        content.network = network
    }

    private func loadHistories(_ ids: [String]) {
        guard let stats, !ids.isEmpty, ids != historyIds else { return }
        historyIds = ids
        historyTask?.cancel()
        historyTask = Task { @MainActor [weak self] in
            let read = await stats.history(of: ids, range: .month)
            guard !Task.isCancelled, let self else { return }
            let now = Date()
            self.histories = read.compactMapValues { history in
                let series = ValueSeries.price(history.points, range: .month, current: nil, now: now)
                return series.isDrawable ? series.points.map(\.value) : nil
            }
            if !self.content.pricesAreMissing { self.content.histories = self.histories }
        }
    }
}

extension ExploreHomeViewModel: ExploreHomeViewModelProtocol {
    var comparisonSource: ExploreComparisonSource? {
        guard let stats else { return nil }
        let updates = Publishers.CombineLatest(assetsService.$viewModels, poolsService.$viewModels)
            .receive(on: DispatchQueue.main)
            .map { ExploreComparison(assets: $0.0, pools: $0.1) }
            .removeDuplicates()
            .eraseToAnyPublisher()
        return ExploreComparisonSource(stats: stats, updates: updates)
    }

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
                .sink { [weak self] _ in
                    self?.loadAssets()
                    self?.loadNetwork()
                }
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
        loadNetwork()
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
