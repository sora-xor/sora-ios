import Foundation
import RobinHood

public typealias AsyncSingleValueRepository = AsyncCoreDataRepositoryDefault<
    SingleValueProviderObject,
    CDSingleValue
>
public typealias SingleValueRepository = CoreDataRepository<
    SingleValueProviderObject,
    CDSingleValue
>

public protocol SingleValueCacheRepositoryAssembly {
    func createSingleValueCacheRepository() -> SingleValueRepository
    func createAsyncSingleValueCacheRepository() -> AsyncSingleValueRepository
}

public final class SingleValueCacheRepositoryFactoryDefault: SingleValueCacheRepositoryAssembly {
    // All factories use the same SQLite file. Share its setup lock and
    // context, but keep repository instances and their keys independent.
    private static let storage = CacheStorageFacade()

    public init() {}

    public func createAsyncSingleValueCacheRepository() -> AsyncSingleValueRepository {
        let mapper = AnyCoreDataMapper(CodableCoreDataMapper<
            SingleValueProviderObject,
            CDSingleValue
        >())
        return Self.storage.createAsyncRepository(
            filter: nil,
            sortDescriptors: [],
            mapper: mapper
        )
    }

    public func createSingleValueCacheRepository() -> SingleValueRepository {
        let mapper = AnyCoreDataMapper(CodableCoreDataMapper<
            SingleValueProviderObject,
            CDSingleValue
        >())
        return Self.storage.createRepository(
            filter: nil,
            sortDescriptors: [],
            mapper: mapper
        )
    }
}
