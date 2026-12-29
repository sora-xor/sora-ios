import Foundation
import RobinHood

// The closure is immutable. The base class owns its single task and serializes
// completion with cancellation. Callers remain responsible for closure captures.
public final class AwaitOperation<ResultType>: RobinHoodAsyncOperation<ResultType>, @unchecked Sendable {
    public let closure: () async throws -> ResultType

    public init(closure: @escaping () async throws -> ResultType) {
        self.closure = closure
        super.init(start: { complete in
            do {
                complete(.success(try await closure()))
            } catch {
                complete(.failure(error))
            }
        })
    }
}
