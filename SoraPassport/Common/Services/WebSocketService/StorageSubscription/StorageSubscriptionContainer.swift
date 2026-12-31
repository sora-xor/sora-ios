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
import SSFUtils
import SSFStorageQueryKitFixed

final class StorageSubscriptionContainer: WebSocketSubscribing {
    let children: [StorageChildSubscribing]
    let engine: JSONRPCEngine
    let logger: LoggerProtocol

    private let childrenByKey: [Data: [StorageChildSubscribing]]
    private let longestKey: Int
    private var subscriptionId: UInt16?

    init(
        engine: JSONRPCEngine,
        children: [StorageChildSubscribing],
        logger: LoggerProtocol
    ) {
        self.children = children
        self.engine = engine
        self.logger = logger

        var groups: [Data: [StorageChildSubscribing]] = [:]
        var keys: [Data] = []
        for child in children {
            let key = child.remoteStorageKey
            guard !key.isEmpty else { continue }
            if groups[key] == nil { keys.append(key) }
            groups[key, default: []].append(child)
        }
        childrenByKey = groups
        longestKey = keys.lazy.map(\.count).max() ?? 0
        if !keys.isEmpty { subscribe(to: keys) }
    }

    deinit {
        unsubscribe()
    }

    private func subscribe(to keys: [Data]) {
        do {
            let storageKeys = keys.map { $0.toHex(includePrefix: true) }

            let updateClosure: (StorageSubscriptionUpdate) -> Void = { [weak self] update in
                self?.handleUpdate(update.params.result)
            }

            let failureClosure: (Error, Bool) -> Void = { [weak self] _, _ in
                self?.logger.error("Storage subscription failed")
            }

            subscriptionId = try engine.subscribe(
                RPCMethod.storageSubscribe,
                params: [storageKeys],
                updateClosure: updateClosure,
                failureClosure: failureClosure
            )
        } catch {
            logger.error("Storage subscription setup failed")
        }
    }

    private func unsubscribe() {
        if let identifier = subscriptionId {
            engine.cancelForIdentifier(identifier)
        }
    }

    private func handleUpdate(_ update: StorageUpdate) {
        guard let notification = StorageNotification(update, longestKey: longestKey, includes: {
            childrenByKey[$0] != nil
        }) else { return }

        for change in notification.changes {
            for child in childrenByKey[change.key] ?? [] {
                child.processUpdate(change.value, blockHash: notification.blockHash)
            }
        }
    }
}

/// Decode only subscribed rows. A missing row means no update, while a
/// matching row with an explicit null means the stored value was removed.
struct StorageNotification {
    struct Change {
        let key: Data
        let value: Data?
    }

    let blockHash: Data?
    let changes: [Change]

    init?(_ update: StorageUpdate, longestKey: Int, includes: (Data) -> Bool) {
        if let block = update.blockHash {
            guard let hash = Data(storageHex: block, count: 32) else { return nil }
            blockHash = hash
        } else {
            blockHash = nil
        }

        var seen = Set<Data>()
        var repeated = Set<Data>()
        var decoded: [Change] = []
        for row in update.changes ?? [] {
            guard !row.isEmpty, let text = row[0], text.utf8.count <= longestKey * 2 + 2,
                  let key = Data(storageHex: text), includes(key) else { continue }
            // One snapshot cannot supply two authoritative values for a key.
            guard seen.insert(key).inserted else {
                repeated.insert(key)
                continue
            }
            guard row.count == 2 else { continue }
            if let encoded = row[1] {
                guard let value = encoded == "0x" ? Data() : Data(storageHex: encoded) else { continue }
                decoded.append(Change(key: key, value: value))
            } else {
                decoded.append(Change(key: key, value: nil))
            }
        }
        if !repeated.isEmpty { decoded.removeAll { repeated.contains($0.key) } }
        changes = decoded
    }
}
