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
import RobinHood

protocol AssetProviderObserverProtocol: AnyObject {
    func processBalance(data: [BalanceData])
}


protocol AssetProviderProtocol: AnyObject {
    /// Balances that were read. An asset whose balance could not be read
    /// has no entry here (it is never reported as zero); see
    /// `unavailableBalanceAssetIds(among:)`.
    func getBalances(with assetIds: [String]) -> [BalanceData]
    /// The assets among `assetIds` whose balance the last read could not
    /// give. They are shown as "Balance unavailable".
    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String>
    func availableBalance(for assetId: String, missingAsZero: Bool) -> BalanceData?
    /// No read from the node has ended yet. Until one has, an asset with
    /// no balance here is still loading rather than missing.
    var isAwaitingFirstRead: Bool { get }
    func add(observer: AssetProviderObserverProtocol)
    func remove(observer: AssetProviderObserverProtocol)
}

extension AssetProviderProtocol {
    func unavailableBalanceAssetIds(among _: [String]) -> Set<String> { [] }
    var isAwaitingFirstRead: Bool { false }

    func availableBalance(for assetId: String) -> BalanceData? {
        availableBalance(for: assetId, missingAsZero: false)
    }

    /// A cached row can outlive a failed read. Both the provider and the row
    /// must agree that there is one usable balance for this asset.
    func availableBalance(for assetId: String, missingAsZero: Bool) -> BalanceData? {
        guard !assetId.isEmpty, !unavailableBalanceAssetIds(among: [assetId]).contains(assetId) else { return nil }
        let matches = getBalances(with: [assetId]).filter { $0.identifier == assetId }
        // Swap can receive a token the wallet has never held. Only a completed read
        // with no matching entry may stand for zero, never a failed or unread row.
        if missingAsZero, matches.isEmpty, !isAwaitingFirstRead {
            return BalanceData(identifier: assetId, balance: AmountDecimal(value: 0))
        }
        guard matches.count == 1, let balance = matches.first, !balance.isUnavailable,
              !balance.balance.decimalValue.isNaN, balance.balance.decimalValue >= 0 else { return nil }
        return balance
    }
}

struct AssetProviderObserver {
    weak var observer: AssetProviderObserverProtocol?
}

final class AssetProvider {
    /// How long after a read that left a balance out the next read is
    /// asked for, and how many times. Then the next balance event, start
    /// or screen asks again.
    static let retryDelays: [TimeInterval] = [5, 15, 45, 120, 300]

    // Only the main queue writes. Build the next snapshot outside the lock,
    // then publish the balances and first-read state together for all readers.
    private enum FirstRead { case inactive, waiting, failed, received }
    private var firstRead: FirstRead
    private var snapshot = Snapshot(balances: [], byId: [:], unavailable: [], incomplete: false)
    private let stateLock = NSLock()
    private let balanceProvider: SingleValueProvider<[BalanceData]>?
    private var observers: [AssetProviderObserver] = []
    private let syncQueue = DispatchQueue(label: "co.jp.soramitsu.sora.balance.provider")
    private let refresh: () -> Void
    private let retryDelays: [TimeInterval]
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    /// The last read left a balance out, or failed as a whole.
    private var readIsIncomplete = false
    private var retryStep = 0
    /// Each chain of retries has a number; a timer of an earlier chain
    /// does nothing.
    private var retryChain = 0
    private var retryScheduled = false

    convenience init(assetInfos: [AssetInfo], providerFactory: BalanceProviderFactory) {
        self.init(assetInfos: assetInfos) { assets in
            try? providerFactory.createBalanceDataProvider(for: assets, onlyVisible: false)
        }
    }

    /// - Parameter makeBalanceProvider: creates the provider that loads and
    ///   caches the balances of `assetInfos`. It is not called for an empty
    ///   list.
    ///
    /// Startup does not wait for the on-chain asset list, so a wallet can be
    /// built before any list exists. Such a wallet has no balance to load. It
    /// used to load "no balances" all the same and save that over the
    /// account's cached balances: every provider of an account shares one
    /// cache entry. The tabs that were built again when the list arrived then
    /// read that empty answer, and the wallet showed no asset until the next
    /// launch. Without a list nothing is loaded and nothing is saved; the
    /// asset rows keep their loading state.
    init(assetInfos: [AssetInfo], makeBalanceProvider: ([AssetInfo]) -> SingleValueProvider<[BalanceData]>?) {
        balanceProvider = assetInfos.isEmpty ? nil : makeBalanceProvider(assetInfos)
        firstRead = balanceProvider == nil ? .inactive : .waiting
        let provider = balanceProvider
        refresh = { provider?.refresh() }
        retryDelays = Self.retryDelays
        schedule = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
        setupBalanceDataProvider()
        loadSavedBalances()
        EventCenter.shared.add(observer: self)
    }

    /// For tests: what the balance provider delivers is passed to
    /// `receive(_:)` and `receiveReadFailure()` directly. `readsBalances`
    /// stands for a balance provider whose first read has not ended.
    init(
        refresh: @escaping () -> Void,
        retryDelays: [TimeInterval] = AssetProvider.retryDelays,
        schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void,
        readsBalances: Bool = false
    ) {
        balanceProvider = nil
        self.refresh = refresh
        self.retryDelays = retryDelays
        self.schedule = schedule
        firstRead = readsBalances ? .waiting : .inactive
    }
    
    func setupBalanceDataProvider() {
        let changesBlock = { [weak self] (changes: [DataProviderChange<[BalanceData]>]) -> Void in
            guard let change = changes.first else {
                // The observer's first answer comes after the provider's
                // first read. Nothing at all means that read failed and no
                // earlier read was saved: ask again instead of waiting for
                // the next balance event.
                self?.receiveEmptyFirstAnswer()
                return
            }
            switch change {
            case .insert(let items), .update(let items):
                self?.receive(items)
            default:
                break
            }
        }

        let options = DataProviderObserverOptions()
        balanceProvider?.addObserver(self,
                                    deliverOn: .main,
                                    executing: changesBlock,
                                    failing: { [weak self] (_: Error) in
                                        self?.receiveReadFailure()
                                    },
                                    options: options)
    }

    /// One read of the balances arrived (main queue).
    func receive(_ items: [BalanceData]) {
        let previous = stateLock.withLock { snapshot.byId }
        let merged = Self.merge(previous: previous, items: items)
        stateLock.withLock {
            snapshot = merged
            firstRead = .received
        }
        notify()
        readEnded(incomplete: merged.incomplete)
    }

    /// A read failed as a whole (main queue). The balances shown stay.
    func receiveReadFailure() {
        let changed = stateLock.withLock {
            guard firstRead == .waiting else { return false }
            firstRead = .failed
            return true
        }
        if changed {
            notify()
        }
        readEnded(incomplete: true)
    }

    /// The balances the last read of an earlier run saved (main queue).
    /// They are shown at once, while the first read of this run waits for
    /// the node; that read replaces them. They never replace a read of
    /// this run, and they ask for no further read.
    func receiveSaved(_ items: [BalanceData]) {
        let canUseSaved = stateLock.withLock {
            (firstRead == .waiting || firstRead == .failed) && snapshot.byId.isEmpty && snapshot.unavailable.isEmpty
        }
        guard canUseSaved else { return }
        let merged = Self.merge(previous: [:], items: items)
        stateLock.withLock { snapshot = merged }
        notify()
    }

    /// The first read failed and nothing was saved before (main queue).
    func receiveEmptyFirstAnswer() {
        let isFirst = stateLock.withLock { firstRead == .waiting || firstRead == .failed }
        guard isFirst else { return }
        receiveReadFailure()
    }

    /// Reads what the provider saved for this account without waiting for
    /// its first read, which needs the node. The provider's own observer
    /// waits for that read before it answers.
    private func loadSavedBalances() {
        guard let provider = balanceProvider else { return }
        let operation = provider.repository.fetchOperation(by: provider.targetIdentifier,
                                                           options: RepositoryFetchOptions())
        operation.completionBlock = { [weak self] in
            guard
                let saved = try? operation.extractNoCancellableResultData(),
                let items = try? JSONDecoder().decode([BalanceData].self, from: saved.payload),
                !items.isEmpty
            else {
                return
            }
            DispatchQueue.main.async {
                self?.receiveSaved(items)
            }
        }
        provider.executionQueue.addOperation(operation)
    }
}

extension AssetProvider {
    struct Snapshot {
        let balances: [BalanceData]
        let byId: [String: BalanceData]
        let unavailable: Set<String>
        let incomplete: Bool
    }

    /// Separates the balances that were read from the assets whose balance
    /// could not be read, so no consumer can take the latter for a number.
    static func split(_ items: [BalanceData]) -> (balances: [BalanceData], unavailable: Set<String>) {
        let merged = merge(previous: [:], items: items)
        return (merged.balances, merged.unavailable)
    }

    /// What the provider holds after one read.
    ///
    /// - An asset that was read has its balance.
    /// - An asset whose request got no answer this time (a timeout, a
    ///   dropped connection) keeps the balance of the read before, if there
    ///   was one: a missing answer says nothing new about it. Without an
    ///   earlier value it is unavailable.
    /// - An asset whose answer arrived and was not understood is
    ///   unavailable: the value held before is no longer known to be
    ///   right.
    ///
    /// `incomplete` is true when either happened, so the read is asked for
    /// again.
    static func merge(
        previous: [String: BalanceData],
        items: [BalanceData]
    ) -> Snapshot {
        var byId = Dictionary<String, BalanceData>(minimumCapacity: items.count)
        var unavailable = Set<String>()
        var incomplete = false
        for item in items {
            let id = item.identifier
            // A repeated id invalidates every row for it, including a cached
            // fallback. Never choose an amount by response order.
            if unavailable.contains(id) || byId[id] != nil {
                byId[id] = nil
                unavailable.insert(id)
                incomplete = true
            } else if item.balanceWasNotRead, let kept = previous[id] {
                byId[id] = kept
                incomplete = true
            } else if id.isEmpty || item.isUnavailable || item.balance.decimalValue.isNaN || item.balance.decimalValue < 0 {
                unavailable.insert(id)
                incomplete = true
            } else {
                byId[id] = item
            }
        }
        // Share the input array for complete reads. Observers expect the original order.
        let balances = incomplete ? items.compactMap { byId[$0.identifier] } : items
        return Snapshot(balances: balances, byId: byId, unavailable: unavailable, incomplete: incomplete)
    }

    /// Follows a read that left something out with further reads, a
    /// bounded number of times, so a row does not stay at "Balance
    /// unavailable" (or at an earlier value) until the account's XOR next
    /// changes. A complete read ends the asking.
    private func readEnded(incomplete: Bool) {
        readIsIncomplete = incomplete
        guard incomplete else {
            retryChain += 1
            retryStep = 0
            retryScheduled = false
            return
        }
        scheduleRetryIfNeeded()
    }

    private func scheduleRetryIfNeeded() {
        guard readIsIncomplete, !retryScheduled, retryDelays.indices.contains(retryStep) else {
            return
        }
        let delay = retryDelays[retryStep]
        retryStep += 1
        retryScheduled = true
        let chain = retryChain
        schedule(delay) { [weak self] in
            guard let self, self.retryChain == chain else { return }
            self.retryScheduled = false
            guard self.readIsIncomplete else { return }
            self.refresh()
            // A read that brings the same values again is not delivered,
            // so the next try does not wait for an answer to this one.
            self.scheduleRetryIfNeeded()
        }
    }
}

extension AssetProvider: AssetProviderProtocol {
    /// Without a balance provider (no asset list yet) nothing is read, and
    /// nothing is awaited.
    var isAwaitingFirstRead: Bool {
        stateLock.withLock { firstRead == .waiting }
    }

    func availableBalance(for assetId: String, missingAsZero: Bool) -> BalanceData? {
        guard !assetId.isEmpty else { return nil }
        return stateLock.withLock {
            if let balance = snapshot.byId[assetId] { return balance }
            guard missingAsZero, firstRead == .received, !snapshot.unavailable.contains(assetId) else { return nil }
            return BalanceData(identifier: assetId, balance: AmountDecimal(value: 0))
        }
    }

    func unavailableBalanceAssetIds(among assetIds: [String]) -> Set<String> {
        let (current, failed) = stateLock.withLock { (snapshot, firstRead == .failed) }
        if failed {
            // The account request failed before giving any balances. A
            // cached amount remains useful; every other requested asset is
            // unavailable, rather than loading forever or appearing as zero.
            return Set(assetIds.lazy.filter { current.byId[$0] == nil })
        }
        return current.unavailable.intersection(assetIds)
    }

    func getBalances(with assetIds: [String]) -> [BalanceData] {
        let byId = stateLock.withLock { snapshot.byId }
        return assetIds.compactMap { byId[$0] }
    }
    
    func add(observer: AssetProviderObserverProtocol) {
        syncQueue.async {
            self.observers = self.observers.filter { $0.observer != nil }

            if !self.observers.contains(where: { $0.observer === observer }) {
                self.observers.append(AssetProviderObserver(observer: observer))
            }
        }
    }

    func remove(observer: AssetProviderObserverProtocol) {
        let identity = ObjectIdentifier(observer)
        syncQueue.async {
            self.observers.removeAll {
                guard let current = $0.observer else { return true }
                return ObjectIdentifier(current) == identity
            }
        }
    }
    
    func notify() {
        syncQueue.async {
            self.observers = self.observers.filter { $0.observer != nil }

            let balanceData = self.stateLock.withLock { self.snapshot.balances }
            for wrapper in self.observers {
                guard let observer = wrapper.observer else {
                    continue
                }

                observer.processBalance(data: balanceData)
            }
        }
    }
}

extension AssetProvider: EventVisitorProtocol {
    func processBalanceChanged(event: WalletBalanceChanged) {
        refresh()
        // If the read before left a balance out, this event starts the
        // asking again from its first delay.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.readIsIncomplete else { return }
            self.retryChain += 1
            self.retryStep = 0
            self.retryScheduled = false
            self.scheduleRetryIfNeeded()
        }
    }
}
