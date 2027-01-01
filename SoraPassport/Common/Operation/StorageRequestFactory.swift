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
import SSFUtils
import SSFStorageQueryKitFixed

struct StorageResponse<T: Decodable> {
    let key: Data
    let data: Data?
    let value: T?
}

protocol StorageRequestFactoryProtocol {
    func queryItems<K, T>(
        engine: JSONRPCEngine,
        keyParams: @escaping () throws -> [K],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath,
        at blockHash: Data?
    )
        -> CompoundOperationWrapper<[StorageResponse<T>]> where K: Encodable, T: Decodable

    func queryItems<K1, K2, T>(
        engine: JSONRPCEngine,
        keyParams1: @escaping () throws -> [K1],
        keyParams2: @escaping () throws -> [K2],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath,
        at blockHash: Data?
    )
        -> CompoundOperationWrapper<[StorageResponse<T>]> where K1: Encodable, K2: Encodable, T: Decodable

    func queryItems<T>(
        engine: JSONRPCEngine,
        keys: @escaping () throws -> [Data],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath,
        at blockHash: Data?
    )
        -> CompoundOperationWrapper<[StorageResponse<T>]> where T: Decodable
}

/// A single snapshot of the caller's keys. Read and decode each unique key
/// once, then project the result back to every requested position.
private struct StorageReadPlan {
    static let pageSize = 1_000
    let keys: [Data]
    private let positions: [Data: Int]
    private let requested: [Int]
    private let longestKey: Int

    init(_ input: [Data]) {
        var keys = [Data]()
        keys.reserveCapacity(input.count)
        var positions = [Data: Int](minimumCapacity: input.count)
        var requested = [Int]()
        requested.reserveCapacity(input.count)
        var longestKey = 0
        for key in input {
            if let index = positions[key] {
                requested.append(index)
            } else {
                positions[key] = keys.count
                requested.append(keys.count)
                keys.append(key)
                longestKey = max(longestKey, key.count)
            }
        }
        self.keys = keys
        self.positions = positions
        self.requested = requested
        self.longestKey = longestKey
    }

    /// Only an explicit null can select the runtime default. An omitted,
    /// malformed or repeated change invalidates the whole read.
    func values(from pages: [[StorageUpdate]], at blockHash: Data?) throws -> [Data?] {
        var values = [Data?](repeating: nil, count: keys.count)
        var seen = [Bool](repeating: false, count: keys.count)
        var start = 0
        for page in pages {
            let end = min(start + Self.pageSize, keys.count)
            guard start < end, page.count == 1, let update = page.first,
                  let block = update.blockHash, let hash = Data(storageHex: block, count: 32),
                  blockHash == nil || hash == blockHash,
                  let changes = update.changes, changes.count == end - start else {
                throw StorageReadError.invalidResponse
            }
            // The exact count and one use per position guarantee coverage, even for nulls.
            for change in changes {
                guard change.count == 2, let text = change[0], text.utf8.count <= longestKey * 2 + 2,
                      let key = Data(storageHex: text), let index = positions[key],
                      (start..<end).contains(index), !seen[index] else {
                    throw StorageReadError.invalidResponse
                }
                seen[index] = true
                if let encoded = change[1] {
                    guard let data = Data(storageHex: encoded) else { throw StorageReadError.invalidResponse }
                    values[index] = data
                }
            }
            start = end
        }
        guard start == keys.count else { throw StorageReadError.invalidResponse }
        return values
    }

    func responses<T>(data: [Data?], items: [T?]) throws -> [StorageResponse<T>] {
        guard data.count == keys.count, items.count == keys.count else { throw StorageReadError.invalidResponse }
        return requested.map { StorageResponse(key: keys[$0], data: data[$0], value: items[$0]) }
    }
}

enum StorageReadError: Error {
    case invalidResponse
}

final class StorageRequestFactory: StorageRequestFactoryProtocol {
    let remoteFactory: StorageKeyFactoryProtocol
    let operationManager: OperationManagerProtocol

    init(remoteFactory: StorageKeyFactoryProtocol, operationManager: OperationManagerProtocol) {
        self.remoteFactory = remoteFactory
        self.operationManager = operationManager
    }

    private func createQueryOperation(
        for plan: BaseOperation<StorageReadPlan>,
        at blockHash: Data?,
        engine: JSONRPCEngine
    ) -> BaseOperation<[[StorageUpdate]]> {
        OperationCombiningService<[StorageUpdate]>(
            operationManager: operationManager) {
            let keys = try plan.extractNoCancellableResultData().keys
            let size = StorageReadPlan.pageSize
            let starts = stride(from: 0, to: keys.count, by: size)
            let wrappers: [CompoundOperationWrapper<[StorageUpdate]>] = starts.map { start in
                let subkeys = Array(keys[start...].prefix(size))
                let params = StorageQuery(keys: subkeys, blockHash: blockHash)
                let queryOperation = JSONRPCQueryOperation(
                    engine: engine,
                    method: RPCMethod.queryStorageAt,
                    parameters: params
                )

                return CompoundOperationWrapper(targetOperation: queryOperation)
            }

            if !wrappers.isEmpty {
                for index in 1 ..< wrappers.count {
                    wrappers[index].allOperations
                        .forEach { $0.addDependency(wrappers[0].targetOperation) }
                }
            }

            return wrappers
        }.longrunOperation()
    }

    func queryItems<T>(
        engine: JSONRPCEngine,
        keys: @escaping () throws -> [Data],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath,
        at blockHash: Data?
    ) -> CompoundOperationWrapper<[StorageResponse<T>]> where T: Decodable {
        let plan = ClosureOperation { try StorageReadPlan(keys()) }
        let queryOperation = createQueryOperation(for: plan, at: blockHash, engine: engine)
        queryOperation.addDependency(plan)

        let decodingOperation = StorageFallbackDecodingListOperation<T>(path: storagePath)
        decodingOperation.configurationBlock = { [weak decodingOperation] in
            guard let decodingOperation else { return }
            do {
                let pages = try queryOperation.extractNoCancellableResultData()
                let request = try plan.extractNoCancellableResultData()
                decodingOperation.dataList = try request.values(from: pages, at: blockHash)
                decodingOperation.codingFactory = try factory()
            } catch {
                decodingOperation.result = .failure(error)
            }
        }
        decodingOperation.addDependency(queryOperation)

        let mergeOperation = ClosureOperation<[StorageResponse<T>]> {
            let items = try decodingOperation.extractNoCancellableResultData()
            guard let data = decodingOperation.dataList else { throw StorageReadError.invalidResponse }
            return try plan.extractNoCancellableResultData().responses(data: data, items: items)
        }
        mergeOperation.addDependency(decodingOperation)

        return CompoundOperationWrapper(
            targetOperation: mergeOperation,
            dependencies: [plan, queryOperation, decodingOperation]
        )
    }

    func queryItems<K, T>(
        engine: JSONRPCEngine,
        keyParams: @escaping () throws -> [K],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath,
        at blockHash: Data?
    ) -> CompoundOperationWrapper<[StorageResponse<T>]> where K: Encodable, T: Decodable {
        let keysOperation = MapKeyEncodingOperation<K>(
            path: storagePath,
            storageKeyFactory: remoteFactory
        )

        keysOperation.configurationBlock = {
            do {
                keysOperation.keyParams = try keyParams()
                keysOperation.codingFactory = try factory()
            } catch {
                keysOperation.result = .failure(error)
            }
        }

        let keys: () throws -> [Data] = {
            try keysOperation.extractNoCancellableResultData()
        }

        let queryWrapper: CompoundOperationWrapper<[StorageResponse<T>]> =
            queryItems(engine: engine, keys: keys, factory: factory, storagePath: storagePath, at: blockHash)

        queryWrapper.allOperations.forEach { $0.addDependency(keysOperation) }

        let dependencies = [keysOperation] + queryWrapper.dependencies

        return CompoundOperationWrapper(
            targetOperation: queryWrapper.targetOperation,
            dependencies: dependencies
        )
    }

    func queryItems<K1, K2, T>(
        engine: JSONRPCEngine,
        keyParams1: @escaping () throws -> [K1],
        keyParams2: @escaping () throws -> [K2],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath,
        at blockHash: Data?
    ) -> CompoundOperationWrapper<[StorageResponse<T>]> where K1: Encodable, K2: Encodable, T: Decodable {
        let keysOperation = DoubleMapKeyEncodingOperation<K1, K2>(path: storagePath,
                                                                  storageKeyFactory: remoteFactory)

        keysOperation.configurationBlock = {
            do {
                keysOperation.keyParams1 = try keyParams1()
                keysOperation.keyParams2 = try keyParams2()
                keysOperation.codingFactory = try factory()
            } catch {
                keysOperation.result = .failure(error)
            }
        }

        let keys: () throws -> [Data] = {
            try keysOperation.extractNoCancellableResultData()
        }

        let queryWrapper: CompoundOperationWrapper<[StorageResponse<T>]> =
            queryItems(engine: engine, keys: keys, factory: factory, storagePath: storagePath, at: blockHash)

        queryWrapper.allOperations.forEach { $0.addDependency(keysOperation) }

        let dependencies = [keysOperation] + queryWrapper.dependencies

        return CompoundOperationWrapper(
            targetOperation: queryWrapper.targetOperation,
            dependencies: dependencies
        )
    }
}

extension StorageRequestFactoryProtocol {
    func queryItems<K, T>(
        engine: JSONRPCEngine,
        keyParams: @escaping () throws -> [K],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath
    ) -> CompoundOperationWrapper<[StorageResponse<T>]> where K: Encodable, T: Decodable {
        queryItems(
            engine: engine,
            keyParams: keyParams,
            factory: factory,
            storagePath: storagePath,
            at: nil
        )
    }

    func queryItems<K1, K2, T>(
        engine: JSONRPCEngine,
        keyParams1: @escaping () throws -> [K1],
        keyParams2: @escaping () throws -> [K2],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath
    ) -> CompoundOperationWrapper<[StorageResponse<T>]> where K1: Encodable, K2: Encodable, T: Decodable {
        queryItems(
            engine: engine,
            keyParams1: keyParams1,
            keyParams2: keyParams2,
            factory: factory,
            storagePath: storagePath,
            at: nil
        )
    }

    func queryItems<T>(
        engine: JSONRPCEngine,
        keys: @escaping () throws -> [Data],
        factory: @escaping () throws -> RuntimeCoderFactoryProtocol,
        storagePath: StorageCodingPath
    ) -> CompoundOperationWrapper<[StorageResponse<T>]> where T: Decodable {
        queryItems(
            engine: engine,
            keys: keys,
            factory: factory,
            storagePath: storagePath,
            at: nil
        )
    }
}
