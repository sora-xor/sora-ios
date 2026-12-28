// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Shared by the async and callback adapters in SSFUtils and SSFStorageQueryKit.
/// The lock protects lifecycle decisions and task ownership. Never call KVO
/// observers, client code, or a cancellation handler while holding it.
open class RobinHoodAsyncOperation<Output>: BaseOperation<Output>, @unchecked Sendable {
    public typealias Completion = (Result<Output, Error>) -> Void

    private enum Phase {
        case ready, starting, configuring, running, finishing, finished
    }

    private let stateLock = NSLock()
    private var phase: Phase = .ready
    private var cancelledWork = false
    private var worker: Task<Void, Never>?
    private let work: (@escaping Completion) async -> Void
    private let cancelWork: () -> Void

    public init(
        start: @escaping (@escaping Completion) async -> Void,
        cancel: @escaping () -> Void = {}
    ) {
        work = start
        cancelWork = cancel
    }

    public final override var isAsynchronous: Bool { true }

    public final override var isExecuting: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return phase == .configuring || phase == .running || phase == .finishing
    }

    public final override var isFinished: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return phase == .finished
    }

    public final override func start() {
        main()
    }

    public final override func main() {
        stateLock.lock()
        guard phase == .ready else {
            stateLock.unlock()
            return
        }
        phase = .starting
        stateLock.unlock()

        // A cancelled operation may still be added to a queue. Only finish
        // it once start is called, without ever publishing isExecuting.
        guard !isCancelled else {
            publishFinish(wasExecuting: false)
            return
        }

        willChangeValue(forKey: "isExecuting")
        stateLock.lock()
        phase = .configuring
        stateLock.unlock()
        didChangeValue(forKey: "isExecuting")
        super.main()

        let needsWork = !isCancelled && result == nil
        stateLock.lock()
        guard needsWork, !cancelledWork else {
            phase = .finishing
            stateLock.unlock()
            publishFinish(wasExecuting: true)
            return
        }

        phase = .running
        let launch = work
        worker = Task { [weak self] in
            guard self?.isCancelled == false else { return }
            await launch { [weak self] response in self?.complete(response) }
        }
        stateLock.unlock()
    }

    private func complete(_ response: Result<Output, Error>) {
        stateLock.lock()
        guard phase == .running else {
            stateLock.unlock()
            return
        }
        phase = .finishing
        worker = nil
        stateLock.unlock()

        if !isCancelled { result = response }
        publishFinish(wasExecuting: true)
    }

    public final override func cancel() {
        super.cancel()
        stateLock.lock()
        guard !cancelledWork, phase != .finished, phase != .finishing else {
            stateLock.unlock()
            return
        }
        cancelledWork = true
        let running = phase == .running
        if running { phase = .finishing }
        let task = worker
        worker = nil
        stateLock.unlock()

        task?.cancel()
        cancelWork()
        // Before the work is launched, main owns the transition to finished.
        if running { publishFinish(wasExecuting: true) }
    }

    private func publishFinish(wasExecuting: Bool) {
        willChangeValue(forKey: "isFinished")
        if wasExecuting { willChangeValue(forKey: "isExecuting") }
        stateLock.lock()
        phase = .finished
        stateLock.unlock()
        if wasExecuting { didChangeValue(forKey: "isExecuting") }
        didChangeValue(forKey: "isFinished")
    }
}
