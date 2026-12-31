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
import IrohaCrypto
import RobinHood
import sorawallet

struct APYPoolPair: Hashable {
    let baseAssetId: String
    let targetAssetId: String

    var isValid: Bool { !baseAssetId.isEmpty && !targetAssetId.isEmpty }
    var identifier: String { "\(baseAssetId)-\(targetAssetId)" }
}

protocol APYServiceProtocol: Actor {
    func getApy(for baseAssetId: String, targetAssetId: String) async -> Decimal?
    func rates(for pairs: [APYPoolPair]) async -> [APYPoolPair: Decimal]
    func setup(factory: PolkaswapNetworkOperationFactoryProtocol)
}

extension APYServiceProtocol {
    /// Providers that only offer individual rates can still serve a list.
    func rates(for pairs: [APYPoolPair]) async -> [APYPoolPair: Decimal] {
        var rates = [APYPoolPair: Decimal]()
        for pair in Set(pairs) where pair.isValid {
            guard !Task.isCancelled else { return [:] }
            rates[pair] = await getApy(for: pair.baseAssetId, targetAssetId: pair.targetAssetId)
        }
        return rates
    }
}

/// Index one catalog snapshot for one list refresh. The first matching
/// row wins, whether it matched by fields or by ID, even if its rate is nil.
struct APYCatalogIndex {
    private let rows: [PIPoolXYK]
    private var byPair: [APYPoolPair: Int] = [:]
    private var byID: [String: Int] = [:]
    private(set) var usesPairIDs = false

    init(_ rows: [PIPoolXYK], requestedCount: Int) {
        self.rows = rows
        // For short lists a scan costs less than building two tables.
        guard min(requestedCount, rows.count) > 128 else {
            usesPairIDs = rows.contains { $0.id.contains("-") }
            return
        }
        byID.reserveCapacity(rows.count)
        for index in rows.indices.reversed() {
            let row = rows[index]
            if !usesPairIDs && row.id.contains("-") { usesPairIDs = true }
            byID[row.id] = index
            if let base = row.baseAssetId, let target = row.targetAssetId {
                let pair = APYPoolPair(baseAssetId: base, targetAssetId: target)
                // Usually the ID already covers the pair. Only index the
                // fields separately when they could find a different row.
                if row.id != pair.identifier { byPair[pair] = index }
            }
        }
    }

    func pool(for pair: APYPoolPair) -> PIPoolXYK? {
        if byID.isEmpty {
            return APYService.pool(in: rows, baseAssetId: pair.baseAssetId, targetAssetId: pair.targetAssetId)
        }
        let first = min(byPair[pair] ?? rows.count, byID[pair.identifier] ?? rows.count)
        return first < rows.count ? rows[first] : nil
    }

    func pool(id: String) -> PIPoolXYK? {
        if byID.isEmpty { return rows.first { $0.id == id } }
        return byID[id].map { rows[$0] }
    }
}

actor APYService {
    /// Only the reserves account is shared across catalog snapshots. Each
    /// caller resolves that account's rate against the snapshot it read.
    private struct ReserveRead {
        let id: UUID
        let operation: Operation
        var waiters: [UUID: CheckedContinuation<String?, Never>]
    }

    private struct RequestKey: Hashable {
        let pair: APYPoolPair
        let accountAddress: String
        let networkType: SNAddressType
        let factoryIdentifier: ObjectIdentifier
    }

    private struct RequestFlight {
        let id: UUID
        let task: Task<Decimal?, Never>
    }

    static let shared = APYService()

    private var polkaswapNetworkOperationFactory: PolkaswapNetworkOperationFactoryProtocol?
    private let pools: () async throws -> [PIPoolXYK]
    private let operationManager: OperationManager = OperationManager()
    private var requestFlights: [RequestKey: RequestFlight] = [:]
    private var legacyReads: [RequestKey: ReserveRead] = [:]

    /// The pool catalog is shared: it is read once for the pools on screen,
    /// reused for a minute, and after a failed read it is not requested
    /// again until its backoff has passed.
    init(
        pools: @escaping () async throws -> [PIPoolXYK] = {
            try await PICatalogs.pools.values()
        }
    ) {
        self.pools = pools
    }
}

extension APYService: APYServiceProtocol {
    
    func setup(factory: PolkaswapNetworkOperationFactoryProtocol) {
        if let currentFactory = polkaswapNetworkOperationFactory,
           ObjectIdentifier(currentFactory) != ObjectIdentifier(factory) {
            requestFlights.values.forEach { $0.task.cancel() }
            requestFlights.removeAll()
            let oldReads = legacyReads.values
            legacyReads.removeAll()
            for read in oldReads {
                read.operation.cancel()
                read.waiters.values.forEach { $0.resume(returning: nil) }
            }
        }
        polkaswapNetworkOperationFactory = factory
    }

    private func isCurrent(_ factory: PolkaswapNetworkOperationFactoryProtocol, _ account: AccountItem) -> Bool {
        guard !Task.isCancelled, polkaswapNetworkOperationFactory === factory,
              let selected = SelectedWalletSettings.shared.currentAccount else { return false }
        return selected.address == account.address && selected.networkType == account.networkType
    }

    /// Explore reads and indexes the catalog once, without starting a task
    /// or reading wallet settings for every pool.
    func rates(for pairs: [APYPoolPair]) async -> [APYPoolPair: Decimal] {
        guard !Task.isCancelled, pairs.contains(where: \.isValid),
              let factory = polkaswapNetworkOperationFactory,
              let account = SelectedWalletSettings.shared.currentAccount,
              let rows = await loadCatalog(), !rows.isEmpty,
              isCurrent(factory, account) else { return [:] }

        let index = APYCatalogIndex(rows, requestedCount: pairs.count)
        var rates = [APYPoolPair: Decimal]()
        var legacy = Set<APYPoolPair>()
        for pair in pairs where pair.isValid {
            guard !Task.isCancelled else { return [:] }
            if let row = index.pool(for: pair) {
                rates[pair] = Self.presentableApy(row.strategicBonusApy)
            } else if !index.usesPairIDs {
                legacy.insert(pair)
            }
        }

        // Older catalogs need a node lookup for each missing pair. Limit
        // concurrent reads, and resolve their IDs against this same snapshot.
        if !legacy.isEmpty {
            await withTaskGroup(of: (APYPoolPair, String?).self) { group in
                let limit = 6
                for (offset, pair) in legacy.enumerated() {
                    if offset >= limit, let (finished, id) = await group.next(), let id {
                        rates[finished] = Self.presentableApy(index.pool(id: id)?.strategicBonusApy)
                    }
                    guard isCurrent(factory, account) else {
                        group.cancelAll()
                        return
                    }
                    group.addTask {
                        (pair, await self.reservesAccount(for: pair, factory: factory, account: account))
                    }
                }
                for await (pair, id) in group {
                    if let id {
                        rates[pair] = Self.presentableApy(index.pool(id: id)?.strategicBonusApy)
                    }
                }
            }
        }
        return isCurrent(factory, account) ? rates : [:]
    }

    func getApy(for baseAssetId: String, targetAssetId: String) async -> Decimal? {
        let pair = APYPoolPair(baseAssetId: baseAssetId, targetAssetId: targetAssetId)
        guard pair.isValid, let factory = polkaswapNetworkOperationFactory,
              let account = SelectedWalletSettings.shared.currentAccount else { return nil }
        guard !Task.isCancelled else { return nil }
        let key = RequestKey(
            pair: pair, accountAddress: account.address, networkType: account.networkType,
            factoryIdentifier: ObjectIdentifier(factory)
        )
        if let flight = requestFlights[key] {
            let result = await flight.task.value
            return isCurrent(factory, account) ? result : nil
        }

        let flight = RequestFlight(
            id: UUID(),
            task: Task { [weak self] in
                guard let self else { return nil }
                return await self.loadApy(for: pair, factory: factory, account: account)
            }
        )
        requestFlights[key] = flight
        let result = await flight.task.value
        if requestFlights[key]?.id == flight.id {
            requestFlights.removeValue(forKey: key)
        }
        return isCurrent(factory, account) ? result : nil
    }

    private func loadApy(
        for pair: APYPoolPair,
        factory: PolkaswapNetworkOperationFactoryProtocol,
        account: AccountItem
    ) async -> Decimal? {
        guard let catalog = await loadCatalog(), !catalog.isEmpty, isCurrent(factory, account) else {
            return nil
        }
        if let pool = Self.pool(in: catalog, baseAssetId: pair.baseAssetId, targetAssetId: pair.targetAssetId) {
            return Self.presentableApy(pool.strategicBonusApy)
        }
        guard !catalog.contains(where: { $0.id.contains("-") }),
              let id = await reservesAccount(for: pair, factory: factory, account: account)
        else { return nil }
        return Self.presentableApy(catalog.first { $0.id == id }?.strategicBonusApy)
    }

    private func reservesAccount(
        for pair: APYPoolPair,
        factory: PolkaswapNetworkOperationFactoryProtocol,
        account: AccountItem
    ) async -> String? {
        let key = RequestKey(
            pair: pair, accountAddress: account.address, networkType: account.networkType,
            factoryIdentifier: ObjectIdentifier(factory)
        )
        let waiter = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard isCurrent(factory, account) else {
                    continuation.resume(returning: nil)
                    return
                }
                if legacyReads[key] != nil {
                    legacyReads[key]?.waiters[waiter] = continuation
                    return
                }
                guard let operation = try? factory.poolProperties(
                    baseAsset: pair.baseAssetId, targetAsset: pair.targetAssetId
                ) else {
                    continuation.resume(returning: nil)
                    return
                }
                legacyReads[key] = ReserveRead(id: waiter, operation: operation, waiters: [waiter: continuation])
                operation.completionBlock = { [weak self, weak operation] in
                    guard let self, let operation else { return }
                    let address: String?
                    if let data = try? operation.extractResultData()?.underlyingValue?.reservesAccountId {
                        address = try? SS58AddressFactory().addressFromAccountId(
                            data: data.value, type: key.networkType
                        )
                    } else {
                        address = nil
                    }
                    Task { await self.finishRead(key, id: waiter, address: address) }
                }
                operationManager.enqueue(operations: [operation], in: .transient)
            }
        } onCancel: {
            Task { await self.cancelWaiter(waiter, for: key) }
        }
    }

    // Completion, connection changes and cancellation all remove waiters
    // on this actor. A late callback cannot finish a newer read of the pair.
    private func finishRead(_ key: RequestKey, id: UUID, address: String?) {
        guard legacyReads[key]?.id == id, let read = legacyReads.removeValue(forKey: key) else { return }
        read.waiters.values.forEach { $0.resume(returning: address) }
    }

    private func cancelWaiter(_ waiter: UUID, for key: RequestKey) {
        guard let continuation = legacyReads[key]?.waiters.removeValue(forKey: waiter) else { return }
        if legacyReads[key]?.waiters.isEmpty == true {
            legacyReads.removeValue(forKey: key)?.operation.cancel()
        }
        continuation.resume(returning: nil)
    }

    /// The pool catalog, or `nil` when PI could not be read and there is no
    /// last good catalog. A validated empty catalog is a value, not `nil`.
    private func loadCatalog() async -> [PIPoolXYK]? {
        try? await pools()
    }

    /// The catalog row for an asset pair: by its pair fields, or by the
    /// `<base>-<target>` identifier PI builds from them.
    static func pool(
        in catalog: [PIPoolXYK],
        baseAssetId: String,
        targetAssetId: String
    ) -> PIPoolXYK? {
        let pairIdentifier = APYPoolPair(baseAssetId: baseAssetId, targetAssetId: targetAssetId).identifier
        return catalog.first {
            ($0.baseAssetId == baseAssetId &&
                $0.targetAssetId == targetAssetId) ||
                $0.id == pairIdentifier
        }
    }

    /// The APY to show, or `nil` for "nothing to show". PI currently
    /// publishes `strategicBonusApy` as 0 for every pool; a rate of zero is
    /// not shown as "0% APY", because the wallet cannot tell a pool without
    /// a bonus from a rate PI did not compute.
    static func presentableApy(_ quantity: PIQuantity?) -> Decimal? {
        guard let value = quantity?.decimalValue, value > 0 else {
            return nil
        }
        return value
    }
}
