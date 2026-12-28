import Foundation
import RobinHood

// The base class accepts the first completion only and invokes cancel once.
// The wrapped service synchronizes its batch with cancellation.
final class LongrunOperation<T>: RobinHoodAsyncOperation<T>, @unchecked Sendable {
    init(longrun: AnyLongrun<T>) {
        super.init(start: { complete in
            longrun.start(with: complete)
        }, cancel: longrun.cancel)
    }
}
