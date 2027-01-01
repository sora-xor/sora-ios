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
import BigInt
import Foundation
import RobinHood
import SSFStorageQueryKitFixed
import SSFUtils

/// One pool's reserves in the smallest units of each token.
struct PoolReservesEntry: Equatable {
    let baseAssetId: String
    let targetAssetId: String
    let base: BigUInt
    let target: BigUInt
}

protocol PoolReservesReading: AnyObject {
    /// Every pool on the chain, whichever its base token.
    func allReserves() async throws -> [PoolReservesEntry]
}

/// Reads all the pools at once: the list of them, then their reserves in one answer. Asking for each possible
/// pair took about 1,900 reads and three times as long, and only found the pools of the base tokens asked about:
/// on 2026-12-24 the two largest pools of the main network were KUSD's.
final class PoolReservesReader: PoolReservesReading {
    static let pageSize = 1000

    private let engine: JSONRPCEngine
    private let operationQueue: OperationQueue

    init(engine: JSONRPCEngine, operationQueue: OperationQueue = OperationQueue()) {
        self.engine = engine
        self.operationQueue = operationQueue
    }

    func allReserves() async throws -> [PoolReservesEntry] {
        let prefix = try StorageKeyFactory().poolReservesPrefix()
        var entries: [PoolReservesEntry] = []
        var last: String?
        repeat {
            let start = prefix.toHex(includePrefix: true)
            let keys = try await run(JSONRPCOperation<[JSONAny], [String]>(
                engine: engine,
                method: RPCMethod.getStorageKeysPaged,
                parameters: [JSONAny(start), JSONAny(UInt32(Self.pageSize)), JSONAny(last ?? start)]
            ))
            guard !keys.isEmpty else { break }
            let updates = try await run(JSONRPCOperation<[[String]], [StorageUpdate]>(
                engine: engine,
                method: RPCMethod.queryStorageAt,
                parameters: [keys]
            ))
            let changes = updates.flatMap { StorageUpdateData(update: $0).changes }
            entries += Self.decode(changes.map { (key: $0.key, value: $0.value) }, prefix: prefix)
            // A full page may have more behind it. The same last key again would be the same page for ever.
            last = keys.count == Self.pageSize && keys.last != last ? keys.last : nil
        } while last != nil
        return entries
    }

    /// `Reserves: double_map blake2_128_concat(base), blake2_128_concat(target) => (Balance, Balance)`: after
    /// each 16-byte hash the key has the token's own 32 bytes, the value is the base's reserve and then the
    /// target's. Entries of any other shape are skipped.
    static func decode(_ entries: [(key: Data, value: Data?)], prefix: Data) -> [PoolReservesEntry] {
        entries.compactMap { entry in
            guard entry.key.count == prefix.count + 2 * (16 + 32), entry.key.prefix(prefix.count) == prefix,
                  let value = entry.value, value.count == 32 else { return nil }
            let tokens = entry.key.suffix(32 + 16 + 32)
            return PoolReservesEntry(baseAssetId: Data(tokens.prefix(32)).toHex(includePrefix: true),
                                     targetAssetId: Data(tokens.suffix(32)).toHex(includePrefix: true),
                                     base: BigUInt(Data(value.prefix(16).reversed())),
                                     target: BigUInt(Data(value.suffix(16).reversed())))
        }
    }

    private func run<Value>(_ operation: BaseOperation<Value>) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            operation.completionBlock = {
                continuation.resume(with: Result { try operation.extractNoCancellableResultData() })
            }
            operationQueue.addOperation(operation)
        }
    }
}
