// SPDX-License-Identifier: Apache-2.0
import Foundation

/// One request per synchronous Operation. The waiting worker owns the result.
/// The lock arbitrates the first reply, cancellation and timeout. Transport
/// callbacks and cancellation can both arrive before registration returns.
public final class OperationRequest<Handle, Response>: @unchecked Sendable {
    public enum Outcome {
        case reply(Response)
        case cancelled
        case timedOut(Handle)
    }

    private enum State {
        case starting
        case running(Handle)
        case replied(Response)
        case cancelled
        case finished
    }

    private let lock = NSLock()
    private let signal = DispatchSemaphore(value: 0)
    private var state = State.starting

    public init() {}

    /// Call once on the worker, before wait. False means the caller must
    /// cancel the new handle. A synchronous reply has already retired it.
    public func register(_ handle: Handle) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        switch state {
        case .starting:
            state = .running(handle)
            return true
        case .replied: return true
        case .cancelled: return false
        case .running, .finished: preconditionFailure("Request registered twice")
        }
    }

    public func complete(_ reply: Response) {
        _ = resolve(.replied(reply))
    }

    /// Cancel the returned handle outside the lock. Wake the worker even
    /// when the transport doesn't issue a completion on cancellation.
    public func cancel() -> Handle? {
        resolve(.cancelled)
    }

    private func resolve(_ next: State) -> Handle? {
        lock.lock()
        let handle: Handle?
        switch state {
        case .starting: handle = nil
        case let .running(active): handle = active
        case .replied, .cancelled, .finished:
            lock.unlock()
            return nil
        }
        state = next
        lock.unlock()
        signal.signal()
        return handle
    }

    /// At the deadline a reply may already own the lock but not yet have
    /// signalled. Consume the winning state, retiring its handle exactly once.
    public func wait(until deadline: DispatchTime = .distantFuture) -> Outcome {
        _ = signal.wait(timeout: deadline)
        lock.lock()
        defer { lock.unlock() }
        let outcome: Outcome
        switch state {
        case let .replied(reply): outcome = .reply(reply)
        case .cancelled: outcome = .cancelled
        case let .running(handle): outcome = .timedOut(handle)
        case .starting, .finished: preconditionFailure("Wait once after registration")
        }
        state = .finished
        return outcome
    }
}
