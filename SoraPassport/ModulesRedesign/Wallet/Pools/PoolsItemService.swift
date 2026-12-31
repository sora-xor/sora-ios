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

final class PoolsItemService {
    let marketCapService: MarketCapServiceProtocol
    var fiatService: FiatServiceProtocol?
    let poolViewModelsFactory: PoolViewModelFactory
    var fiatData: [PIExactFiatData] = []
    var updateHandler: (() -> Void)?
    
    /// Empty until the account's pools are known: the card stays closed
    /// rather than showing placeholder rows, and opens with the real ones.
    @Published var poolViewModels: [PoolViewModel] = []

    /// Empty while loading, the total once prices are known, or the "price
    /// unavailable" notice. Never "$0" for want of prices.
    @Published var moneyText: String = ""
    /// Set before `moneyText`, so the cell can style the notice.
    private(set) var priceIsUnavailable = false

    private var priceRead: Task<Void, Never>?
    private var priceRetry: Task<Void, Never>?
    private var priceFailures = 0
    private var lastPools: [PoolInfo]?
    private var valuationID = UUID()
    private var pricesObserver: NSObjectProtocol?

    deinit {
        priceRead?.cancel()
        priceRetry?.cancel()
        if let pricesObserver {
            NotificationCenter.default.removeObserver(pricesObserver)
        }
    }

    init(
        marketCapService: MarketCapServiceProtocol,
        fiatService: FiatServiceProtocol?,
        poolViewModelsFactory: PoolViewModelFactory
    ) {
        self.marketCapService = marketCapService
        self.fiatService = fiatService
        self.poolViewModelsFactory = poolViewModelsFactory
    }
    
    func setup(with pools: [PoolInfo]) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.setup(with: pools) }
            return
        }
        let id = UUID()
        valuationID = id
        priceRead?.cancel()
        priceRetry?.cancel()
        priceRetry = nil
        let favorites = pools.filter { $0.isFavorite }
        lastPools = favorites
        if pricesObserver == nil {
            // Prices were refreshed in the background, or the app came back
            // to the foreground: value the pools again.
            pricesObserver = NotificationCenter.default.addObserver(
                forName: PICatalogs.pricesDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self, let pools = self.lastPools else { return }
                self.setup(with: pools)
            }
        }
        publish(favorites, prices: fiatData, finished: !fiatData.isEmpty)
        guard valuationID == id else { return }
        priceRead = Task { @MainActor [weak self, fiatService] in
            guard !Task.isCancelled else { return }
            let prices = await fiatService?.getFiat() ?? []
            guard !Task.isCancelled, let self, self.valuationID == id else { return }
            self.fiatData = prices
            self.publish(favorites, prices: prices, finished: true)
            guard self.valuationID == id else { return }
            self.schedulePriceRetry(needed: prices.isEmpty && !favorites.isEmpty, pools: favorites, id: id)
        }
    }

    private func publish(_ favorites: [PoolInfo], prices: [PIExactFiatData], finished: Bool) {
        let valuation = PoolValuation(pools: favorites, fiatData: prices)
        if finished {
            let total = valuation.total
            priceIsUnavailable = total == nil
            moneyText = total?.priceText() ?? WalletUX.priceUnavailableText
        }
        poolViewModels = valuation.positions.compactMap {
            var model = poolViewModelsFactory.createPoolViewModel(for: $0, mode: .view)
            model?.priceLoadFinished = finished
            return model
        }
        updateHandler?()
    }
}

extension PoolsItemService {
    /// Whether a total can be given for these pool positions: the prices
    /// were read, and at least one position has a price for both of its
    /// assets (or there is no position at all).
    static func pricesKnown(for pools: [PoolInfo], fiatData: [PIExactFiatData]) -> Bool {
        PoolValuation(pools: pools, fiatData: fiatData).total != nil
    }
}

private extension PoolsItemService {
    /// While prices are unavailable, asks again by itself so the notice is
    /// replaced as soon as PI answers; nothing is asked of the user.
    @MainActor func schedulePriceRetry(needed: Bool, pools: [PoolInfo], id: UUID) {
        // A newer pool list replaces a retry planned for an older one.
        priceRetry?.cancel()
        priceRetry = nil
        guard needed else {
            priceFailures = 0
            return
        }
        let delay = WalletUX.priceRetryDelay(afterFailures: priceFailures)
        priceFailures += 1
        priceRetry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.valuationID == id else { return }
            self.setup(with: pools)
        }
    }
}

extension PoolsItemService: PoolsServiceOutput {
    func loaded(pools: [PoolInfo]) {
        setup(with: pools)
    }
}
