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

protocol LocalTransactionStorageProtocol {
    var transactions: [String: [Transaction]] { get set }
}

/// The transactions sent in this run of the app, by account, until the
/// indexer lists them. Events arrive on the event center's queue and the
/// history is read on others, so every access goes through one lock.
final class LocalTransactionStorage: LocalTransactionStorageProtocol {
    
    static let shared = LocalTransactionStorage()
    private let lock = NSLock()
    private var stored: [String: [Transaction]] = [:]
    // Each wallet's list is append-only until the entire store is replaced.
    // A confirmation can concern more than one wallet, even after a switch.
    private struct Location {
        let address: String
        let index: Int
    }
    private var locations: [String: [Location]] = [:]
    // Block delivery can win the race with the send completion. Keep a
    // bounded set of unmatched outcomes, without creating any wallet rows.
    private var earlyConfirmations: [(key: String, status: TransactionBase.Status)] = []
    private static let confirmationLimit = 128
    var transactions: [String: [Transaction]] {
        get { lock.withLock { stored } }
        set {
            var rebuilt: [String: [Location]] = [:]
            for (address, rows) in newValue {
                for (index, row) in rows.enumerated() {
                    let key = row.base.hashKey
                    if !key.isEmpty {
                        rebuilt[key, default: []].append(Location(address: address, index: index))
                    }
                }
            }
            lock.withLock {
                stored = newValue
                locations = rebuilt
                earlyConfirmations.removeAll()
            }
        }
    }
    init(eventCenter: EventCenterProtocol = EventCenter.shared) {
        eventCenter.add(observer: self)
    }

    func status(forKey key: String, address: String) -> TransactionBase.Status? {
        lock.withLock {
            guard let row = locations[key]?.first(where: { $0.address == address }) else { return nil }
            return stored[address]?[row.index].base.status
        }
    }
}

extension LocalTransactionStorage: EventVisitorProtocol {
    func processNewTransactionCreated(event: NewTransactionCreatedEvent) {
        guard let address = event.accountAddress, !address.isEmpty else { return }
        let key = event.item.base.hashKey
        lock.withLock {
            if let existing = locations[key]?.first(where: { $0.address == address }) {
                if stored[address]?[existing.index].base.status == .pending && event.item.base.status != .pending {
                    stored[address]?[existing.index] = event.item
                }
                return
            }
            var item = event.item
            if let index = earlyConfirmations.lastIndex(where: { $0.key == key }) {
                let confirmation = earlyConfirmations.remove(at: index)
                if item.base.status == .pending { item.base.status = confirmation.status }
            }
            if !key.isEmpty {
                let location = Location(address: address, index: stored[address]?.count ?? 0)
                locations[key, default: []].append(location)
            }
            stored[address, default: []].append(item)
        }
    }
    
    func processNewTransaction(event: WalletNewTransactionInserted) {
        guard !event.items.isEmpty else { return }
        var statuses: [String: TransactionBase.Status] = [:]
        var conflicts = Set<String>()
        var recentKeys: [String] = []
        for (index, transaction) in event.items.enumerated() {
            let spelling = transaction.extrinsicHash.toHex(includePrefix: true)
            let normalized = Sora2PendingSubmissionStore.normalizedHash(spelling)
            let key = normalized ?? spelling
            let status: TransactionBase.Status = transaction.processingResult.isSuccess ? .success : .failed
            if let previous = statuses.updateValue(status, forKey: key), previous != status {
                // A contradictory batch cannot establish an outcome by delivery order.
                conflicts.insert(key)
            }
            if index >= event.items.count - Self.confirmationLimit, let normalized {
                recentKeys.append(normalized)
            }
        }
        // Confirmation may arrive after the user switched wallets. The signed
        // transaction hash identifies the stored row independently of selection.
        lock.lock()
        defer { lock.unlock() }
        earlyConfirmations.removeAll { statuses[$0.key] != nil }
        for key in conflicts { statuses[key] = nil }
        for (key, status) in statuses {
            guard let rows = locations[key] else { continue }
            for row in rows {
                stored[row.address]?[row.index].base.status = status
            }
        }
        for key in recentKeys {
            guard locations[key] == nil, let status = statuses.removeValue(forKey: key) else { continue }
            earlyConfirmations.append((key, status))
        }
        if earlyConfirmations.count > Self.confirmationLimit {
            earlyConfirmations.removeFirst(earlyConfirmations.count - Self.confirmationLimit)
        }
    }
}
