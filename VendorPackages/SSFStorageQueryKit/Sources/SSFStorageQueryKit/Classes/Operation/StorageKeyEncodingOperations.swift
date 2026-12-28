import Foundation
import RobinHood
import SSFModels
import SSFRuntimeCodingService
import SSFUtils

public protocol NMapKeyParamProtocol {
    associatedtype Value: Encodable
    var value: Value { get }
    func encode(encoder: DynamicScaleEncoding, type: String) throws -> Data
}

public struct NMapKeyParam<T: Encodable>: NMapKeyParamProtocol {
    public var value: T

    public init(value: T) {
        self.value = value
    }

    public func encode(encoder: DynamicScaleEncoding, type: String) throws -> Data {
        try encoder.append(value, ofType: type)
        return try encoder.encode()
    }
}

enum StorageKeyEncodingOperationError: Error {
    case missingRequiredParams
    case incompatibleStorageType
    case invalidStoragePath
}

// OperationQueue runs each encoder once. OperationSlot protects mutable
// inputs handed off by the configuration callbacks before encoding.
final class UnkeyedEncodingOperation: BaseOperation<Data>, @unchecked Sendable {
    @OperationSlot var codingFactory: RuntimeCoderFactoryProtocol?

    let path: any StorageCodingPathProtocol
    let storageKeyFactory: StorageKeyFactoryProtocol

    init(path: any StorageCodingPathProtocol, storageKeyFactory: StorageKeyFactoryProtocol) {
        self.path = path
        self.storageKeyFactory = storageKeyFactory

        super.init()
    }

    private func performEncoding() {
        do {
            guard let factory = codingFactory else {
                throw StorageKeyEncodingOperationError.missingRequiredParams
            }

            guard factory.metadata.getStorageMetadata(
                in: path.moduleName,
                storageName: path.itemName
            ) != nil else {
                throw StorageKeyEncodingOperationError.invalidStoragePath
            }

            let keyData: Data = try storageKeyFactory.createStorageKey(
                moduleName: path.moduleName,
                storageName: path.itemName
            )

            result = .success(keyData)
        } catch {
            result = .failure(error)
        }
    }

    override func main() {
        super.main()

        if isCancelled {
            return
        }

        if result != nil {
            return
        }

        performEncoding()
    }
}

final class MapKeyEncodingOperation<T: Encodable>: BaseOperation<[Data]>, @unchecked Sendable {
    @OperationSlot var keyParams: [T]?
    @OperationSlot var codingFactory: RuntimeCoderFactoryProtocol?

    let path: any StorageCodingPathProtocol
    let storageKeyFactory: StorageKeyFactoryProtocol

    init(
        path: any StorageCodingPathProtocol,
        storageKeyFactory: StorageKeyFactoryProtocol,
        keyParams: [T]? = nil
    ) {
        self.path = path
        self.keyParams = keyParams
        self.storageKeyFactory = storageKeyFactory

        super.init()
    }

    private func performEncoding() {
        do {
            guard let factory = codingFactory, let keyParams = keyParams else {
                throw StorageKeyEncodingOperationError.missingRequiredParams
            }

            guard let entry = factory.metadata.getStorageMetadata(
                in: path.moduleName,
                storageName: path.itemName
            ) else {
                throw StorageKeyEncodingOperationError.invalidStoragePath
            }

            let keyType: String
            let hasher: StorageHasher

            switch entry.type {
            case let .map(mapEntry):
                keyType = mapEntry.key
                hasher = mapEntry.hasher
            case let .doubleMap(doubleMapEntry):
                keyType = doubleMapEntry.key1
                hasher = doubleMapEntry.hasher
            case let .nMap(nMapEntry):
                guard let firstKey = try nMapEntry.keys(using: factory.metadata.schemaResolver)
                    .first,
                    let firstHasher = nMapEntry.hashers.first else
                {
                    throw StorageKeyEncodingOperationError.missingRequiredParams
                }

                keyType = firstKey
                hasher = firstHasher
            case .plain:
                throw StorageKeyEncodingOperationError.incompatibleStorageType
            }

            let keys: [Data] = try keyParams.map { keyParam in
                let encoder = factory.createEncoder()
                try encoder.append(keyParam, ofType: keyType)

                let encodedParam = try encoder.encode()

                return try storageKeyFactory.createStorageKey(
                    moduleName: path.moduleName,
                    storageName: path.itemName,
                    key: encodedParam,
                    hasher: hasher
                )
            }

            result = .success(keys)
        } catch {
            result = .failure(error)
        }
    }

    override func main() {
        super.main()

        if isCancelled {
            return
        }

        if result != nil {
            return
        }

        performEncoding()
    }
}

final class DoubleMapKeyEncodingOperation<T1: Encodable, T2: Encodable>: BaseOperation<[Data]>, @unchecked Sendable {
    @OperationSlot var keyParams1: [T1]?
    @OperationSlot var keyParams2: [T2]?
    @OperationSlot var codingFactory: RuntimeCoderFactoryProtocol?

    let path: any StorageCodingPathProtocol
    let storageKeyFactory: StorageKeyFactoryProtocol

    init(
        path: any StorageCodingPathProtocol,
        storageKeyFactory: StorageKeyFactoryProtocol,
        keyParams1: [T1]? = nil,
        keyParams2: [T2]? = nil
    ) {
        self.path = path
        self.keyParams1 = keyParams1
        self.keyParams2 = keyParams2
        self.storageKeyFactory = storageKeyFactory

        super.init()
    }

    override func main() {
        super.main()

        if isCancelled {
            return
        }

        if result != nil {
            return
        }

        do {
            guard let factory = codingFactory,
                  let keyParams1 = keyParams1,
                  let keyParams2 = keyParams2,
                  keyParams1.count == keyParams2.count else
            {
                throw StorageKeyEncodingOperationError.missingRequiredParams
            }

            guard let entry = factory.metadata.getStorageMetadata(
                in: path.moduleName,
                storageName: path.itemName
            ) else {
                throw StorageKeyEncodingOperationError.invalidStoragePath
            }

            guard case let .doubleMap(doubleMapEntry) = entry.type else {
                throw StorageKeyEncodingOperationError.incompatibleStorageType
            }

            let keys: [Data] = try zip(keyParams1, keyParams2).map { param in
                let encodedParam1 = try encodeParam(
                    param.0,
                    factory: factory,
                    type: doubleMapEntry.key1
                )

                let encodedParam2 = try encodeParam(
                    param.1,
                    factory: factory,
                    type: doubleMapEntry.key2
                )

                return try storageKeyFactory.createStorageKey(
                    moduleName: path.moduleName,
                    storageName: path.itemName,
                    key1: encodedParam1,
                    hasher1: doubleMapEntry.hasher,
                    key2: encodedParam2,
                    hasher2: doubleMapEntry.key2Hasher
                )
            }

            result = .success(keys)
        } catch {
            result = .failure(error)
        }
    }

    private func encodeParam<T: Encodable>(
        _ param: T,
        factory: RuntimeCoderFactoryProtocol,
        type: String
    ) throws -> Data {
        let encoder = factory.createEncoder()
        try encoder.append(param, ofType: type)
        return try encoder.encode()
    }
}

final class NMapKeyEncodingOperation: BaseOperation<[Data]>, @unchecked Sendable {
    @OperationSlot var keyParams: [[any NMapKeyParamProtocol]]?
    @OperationSlot var codingFactory: RuntimeCoderFactoryProtocol?

    let path: any StorageCodingPathProtocol
    let storageKeyFactory: StorageKeyFactoryProtocol

    init(
        path: any StorageCodingPathProtocol,
        storageKeyFactory: StorageKeyFactoryProtocol,
        keyParams: [[any NMapKeyParamProtocol]]? = nil
    ) {
        self.path = path
        self.keyParams = keyParams
        self.storageKeyFactory = storageKeyFactory

        super.init()
    }

    override func main() {
        super.main()

        if isCancelled {
            return
        }

        if result != nil {
            return
        }

        do {
            guard let factory = codingFactory,
                  let keyParams = keyParams else
            {
                throw StorageKeyEncodingOperationError.missingRequiredParams
            }

            guard let entry = factory.metadata.getStorageMetadata(
                in: path.moduleName,
                storageName: path.itemName
            ) else {
                throw StorageKeyEncodingOperationError.invalidStoragePath
            }

            guard case let .nMap(nMapEntry) = entry.type else {
                throw StorageKeyEncodingOperationError.incompatibleStorageType
            }

            let keyEntries = try nMapEntry.keys(using: factory.metadata.schemaResolver)
            guard keyEntries.count == keyParams.count else {
                throw StorageKeyEncodingOperationError.incompatibleStorageType
            }

            var params: [[any NMapKeyParamProtocol]] = []
            for index in 0 ..< keyParams[0].count {
                var array: [any NMapKeyParamProtocol] = []
                for param in keyParams {
                    array.append(param[index])
                }
                params.append(array)
            }

            let keys: [Data] = try params.map { params in
                let encodedParams: [Data] = try params.enumerated().map { index, param in
                    try param.encode(encoder: factory.createEncoder(), type: keyEntries[index])
                }

                return try storageKeyFactory.createStorageKey(
                    moduleName: path.moduleName,
                    storageName: path.itemName,
                    keys: encodedParams,
                    hashers: nMapEntry.hashers
                )
            }

            result = .success(keys)
        } catch {
            result = .failure(error)
        }
    }

    private func encodeParam(
        _ param: any NMapKeyParamProtocol,
        factory: RuntimeCoderFactoryProtocol,
        type: String
    ) throws -> Data {
        try param.encode(encoder: factory.createEncoder(), type: type)
    }
}
