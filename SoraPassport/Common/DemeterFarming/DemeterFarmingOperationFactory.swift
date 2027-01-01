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
import BigInt
import RobinHood

final class DemeterFarmingOperationFactory {
    struct PoolKey: Hashable {
        let poolAssetId: String
        let rewardAssetId: String
    }

    static let pageSize: UInt32 = 100
    let engine: JSONRPCEngine
    
    init(engine: JSONRPCEngine) {
        self.engine = engine
    }
    
    func userInfo(accountId: Data,
                  runtimeOperation: BaseOperation<RuntimeCoderFactoryProtocol>) throws -> CompoundOperationWrapper<[UserFarmInfo]> {
        let storageRequestFactory = StorageRequestFactory(
            remoteFactory: StorageKeyFactory(),
            operationManager: OperationManagerFacade.sharedManager
        )
        
        let eventsWrapper: CompoundOperationWrapper<[StorageResponse<[UserFarmInfo]>]> =
        storageRequestFactory.queryItems(
            engine: engine,
            keyParams: { [accountId] },
            factory: { return try runtimeOperation.extractNoCancellableResultData() },
            storagePath: .demeterFarmingUserInfo
        )
        
        eventsWrapper.allOperations.forEach { $0.addDependency(runtimeOperation) }
        
        let mapOperation = ClosureOperation<[UserFarmInfo]> {
            try eventsWrapper.targetOperation.extractNoCancellableResultData().first?.value ?? []
        }

        mapOperation.addDependency(eventsWrapper.targetOperation)

        return CompoundOperationWrapper(targetOperation: mapOperation, dependencies: [runtimeOperation] + eventsWrapper.allOperations)
    }
    
    func poolsKeysPagedOperation() throws -> JSONRPCOperation<[JSONAny], [String]> {
        let poolsKey = try StorageKeyFactory().demeterFarmingPoolsKeysPaged().toHex(includePrefix: true)
        
        let paramsArray: [JSONAny] = [ JSONAny(poolsKey), JSONAny(Self.pageSize) ]
        
        return JSONRPCOperation<[JSONAny], [String]>(
            engine: engine,
            method: RPCMethod.getStorageKeysPaged,
            parameters: paramsArray)
    }
    
    func poolsOperation(
        pairs: [PoolKey],
        runtimeOperation: BaseOperation<RuntimeCoderFactoryProtocol>
    ) -> CompoundOperationWrapper<[[FarmedPoolInfo]?]> {
        let keys = NMapKeyEncodingOperation(
            path: .demeterFarmingPools,
            storageKeyFactory: StorageKeyFactory(),
            keyParams: [
                pairs.map { NMapKeyParam(value: AssetId(wrappedValue: $0.poolAssetId)) },
                pairs.map { NMapKeyParam(value: AssetId(wrappedValue: $0.rewardAssetId)) }
            ]
        )
        keys.configurationBlock = { [weak keys] in
            do {
                keys?.codingFactory = try runtimeOperation.extractNoCancellableResultData()
            } catch {
                keys?.result = .failure(error)
            }
        }
        return readValues(keys: keys, runtime: runtimeOperation, path: .demeterFarmingPools)
    }

    func tokenInfosKeysPagedOperation() throws -> JSONRPCOperation<[JSONAny], [String]> {
        let tokenInfosKey = try StorageKeyFactory().demeterFarmingTokenInfosKeysPaged().toHex(includePrefix: true)
        
        let paramsArray: [JSONAny] = [ JSONAny(tokenInfosKey), JSONAny(Self.pageSize) ]
        
        return JSONRPCOperation<[JSONAny], [String]>(
            engine: engine,
            method: RPCMethod.getStorageKeysPaged,
            parameters: paramsArray)
    }
    
    func tokenInfos(
        assetIds: [String],
        runtimeOperation: BaseOperation<RuntimeCoderFactoryProtocol>
    ) -> CompoundOperationWrapper<[FarmedTokenInfo?]> {
        let keys = MapKeyEncodingOperation(
            path: .demeterFarmingTokenInfo,
            storageKeyFactory: StorageKeyFactory(),
            keyParams: assetIds.map { AssetId(wrappedValue: $0) }
        )
        keys.configurationBlock = { [weak keys] in
            do {
                keys?.codingFactory = try runtimeOperation.extractNoCancellableResultData()
            } catch {
                keys?.result = .failure(error)
            }
        }
        return readValues(keys: keys, runtime: runtimeOperation, path: .demeterFarmingTokenInfo)
    }

    /// StorageRequestFactory restores request order. Require one response for
    /// each encoded key before pairing values with asset IDs. An explicit null
    /// (no on-chain value) is different from an omitted response.
    private func readValues<Value: Decodable>(
        keys: BaseOperation<[Data]>,
        runtime: BaseOperation<RuntimeCoderFactoryProtocol>,
        path: StorageCodingPath
    ) -> CompoundOperationWrapper<[Value?]> {
        keys.addDependency(runtime)
        let factory = StorageRequestFactory(
            remoteFactory: StorageKeyFactory(),
            operationManager: OperationManagerFacade.sharedManager
        )
        let query: CompoundOperationWrapper<[StorageResponse<Value>]> = factory.queryItems(
            engine: engine,
            keys: { try keys.extractNoCancellableResultData() },
            factory: { try runtime.extractNoCancellableResultData() },
            storagePath: path
        )
        query.allOperations.forEach { $0.addDependency(keys) }

        let values = ClosureOperation<[Value?]> {
            let expected = try keys.extractNoCancellableResultData()
            let responses = try query.targetOperation.extractNoCancellableResultData()
            guard responses.lazy.map(\.key).elementsEqual(expected) else {
                throw DemeterFarmingServiceError.unavailable
            }
            return responses.map(\.value)
        }
        values.addDependency(query.targetOperation)
        return CompoundOperationWrapper(targetOperation: values, dependencies: [runtime, keys] + query.allOperations)
    }
}
