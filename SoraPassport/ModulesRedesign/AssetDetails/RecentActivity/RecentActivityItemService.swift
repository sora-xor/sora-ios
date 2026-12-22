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


final class RecentActivityItemService {
    @Published var historyViewModels: [ActivityContentViewModel] = [ ActivityContentViewModel(),
                                                                     ActivityContentViewModel(),
                                                                     ActivityContentViewModel() ]
    
    /// Set when the last read could not tell what the recent activity is.
    private(set) var gap: RecentActivityGap?

    var updateHandler: (() -> Void)?
    private var loadTask: Task<Void, Never>?
    private let assetId: String
    private let historyService: HistoryServiceProtocol
    private let viewModelFactory: ActivityViewModelFactoryProtocol
    private let eventCenter: EventCenterProtocol
    private var assetsProvider: AssetProviderProtocol

    
    init(assetId: String, 
         viewModelFactory: ActivityViewModelFactoryProtocol,
         historyService: HistoryServiceProtocol,
         eventCenter: EventCenterProtocol,
         assetsProvider: AssetProviderProtocol) {
        self.assetId = assetId
        self.historyService = historyService
        self.viewModelFactory = viewModelFactory
        self.eventCenter = eventCenter
        self.assetsProvider = assetsProvider
        self.eventCenter.add(observer: self)
        self.assetsProvider.add(observer: self)
    }
    
    deinit {
        loadTask?.cancel()
        eventCenter.remove(observer: self)
        assetsProvider.remove(observer: self)
    }

    func setup() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.setup() }
            return
        }
        loadTask?.cancel()
        let historyService = self.historyService
        let assetId = self.assetId
        loadTask = Task { @MainActor [weak self] in
            let read: Result<[Transaction], RecentActivityGap>
            do {
                read = .success(try await historyService.getHistory(count: 100, assetId: assetId))
            } catch {
                read = .failure(error as? RecentActivityGap ?? .unavailable)
            }
            guard !Task.isCancelled, let self else { return }
            switch read {
            case let .success(transactions):
                gap = nil
                historyViewModels = recentRows(from: transactions)
            case let .failure(reason):
                // The rows of an earlier read stay; the loading rows go.
                gap = reason
                historyViewModels = historyViewModels.filter { !$0.txHash.isEmpty }
            }
            updateHandler?()
        }
    }

    /// Count only visible, distinct rows. A final receipt later in this
    /// page may still replace one of the first three pending transfers.
    private func recentRows(from transactions: [Transaction]) -> [ActivityContentViewModel] {
        var rows: [ActivityContentViewModel] = []
        var positions: [String: Int] = [:]
        for transaction in transactions {
            let key = transaction.base.hashKey
            if let index = positions[key] {
                guard rows[index].status == .pending, transaction.base.status != .pending,
                      let row = viewModelFactory.createActivityViewModel(with: transaction) else { continue }
                rows[index] = row
            } else {
                guard rows.count < 3,
                      let row = viewModelFactory.createActivityViewModel(with: transaction) else { continue }
                if !key.isEmpty { positions[key] = rows.count }
                rows.append(row)
            }
            if rows.count == 3, !rows.contains(where: { $0.status == .pending }) { break }
        }
        return rows
    }
}

extension RecentActivityItemService: EventVisitorProtocol {
    func processNewTransactionCreated(event: NewTransactionCreatedEvent) {
        guard HistoryService.containsAsset(assetId, in: event.item) else { return }
        setup()
    }

    func processNewTransaction(event: WalletNewTransactionInserted) {
        setup()
    }

    /// A sent transaction received its final status: show it.
    func processPendingSubmissionsResolved(event _: Sora2PendingSubmissionsResolved) {
        setup()
    }
}

extension RecentActivityItemService: AssetProviderObserverProtocol {
    func processBalance(data: [BalanceData]) {
        setup()
    }
}
