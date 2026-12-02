// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// How far a confirmed send has come. Reported in this order, each at most
/// once; `received` and `checking` may be left out.
enum NexusSendStep: Equatable {
    /// The fresh checks passed; the transaction is being signed.
    case signing
    /// Its hash is in the journal and its bytes are on their way.
    case sending
    /// The node answered for this hash, with nothing final yet.
    case received
    /// The submission call failed after the bytes had left. Whether the
    /// transaction arrived is being read from the node.
    case checking
    /// The node applied it. Everything after this is bookkeeping.
    case applied(NexusPendingTransaction)
}

/// When the status of a handed-over transaction is read, and for how long.
struct NexusSendTracking {
    /// How long to wait before the next status read, `elapsed` seconds after
    /// the hand-over.
    let delay: @Sendable (_ elapsed: TimeInterval) -> TimeInterval
    /// After this many seconds the transaction can no longer enter a block:
    /// the 100 s a signed transfer lives, and some for the clocks.
    let lifetime: TimeInterval
    /// How long to go on looking after the node itself answered the call with
    /// an error: it has said what it has to say, so this is short.
    let lookAfterAnswer: TimeInterval
    /// How long one status read may take before another is made.
    let readLimit: TimeInterval
    /// How long the reads before the hand-over may take, all together.
    let checksLimit: TimeInterval
    let now: @Sendable () -> TimeInterval
    let sleep: @Sendable (TimeInterval) async throws -> Void

    static let standard = NexusSendTracking(
        delay: standardDelay,
        lifetime: 120,
        lookAfterAnswer: 20,
        readLimit: 5,
        checksLimit: 25,
        now: { ProcessInfo.processInfo.systemUptime },
        sleep: { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    )

    /// Runs `work` within the limit for the checks before a hand-over, in real
    /// time. Past it the work is cancelled and `error` is thrown.
    func withDeadline<Value: Sendable>(
        _ error: Error,
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await Self.run(within: checksLimit, else: error, work)
    }

    static func run<Value: Sendable>(
        within limit: TimeInterval,
        else error: Error,
        _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await withThrowingTaskGroup(of: Value.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
                throw error
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw error }
            return first
        }
    }

    /// Whether the node itself answered the call that failed. Without an
    /// answer the bytes may still be on their way.
    static func isAnswer(_ error: Error) -> Bool {
        guard let error = error as? NexusToriiError else { return false }
        switch error {
        case .deploymentUnavailable: return false
        // A gateway in front of the node, which may have passed it on.
        case let .httpStatus(code): return code < 500
        default: return true
        }
    }

    /// A block takes a quarter of a second, so the reads start close together
    /// and spread out only for a send that takes unusually long.
    static func standardDelay(elapsed: TimeInterval) -> TimeInterval {
        switch elapsed {
        case ..<0.1: return 0.15
        case ..<10: return 0.25
        case ..<30: return 0.5
        default: return 1
        }
    }
}

/// Follows one handed-over transaction to its end. The submission call and
/// the status reads beside it run together, and the first of them to show the
/// end decides: the call can hang or fail although the node has long applied
/// the transaction. It signs nothing and submits nothing itself.
struct NexusSendFollower {
    enum Outcome: Equatable {
        case applied(blockHeight: Int64)
        case rejected
        case expired
        /// The node took it. Nothing follows it here (SORA Nexus).
        case handedOver
        /// The call failed, and no read showed what became of it in time.
        case unanswered
    }

    enum Report {
        case received
        case submissionFailed(Error)
    }

    let expectedHash: String
    let tracking: NexusSendTracking
    /// False for a network whose submission answers with a receipt only.
    let readsStatus: Bool

    private enum Signal {
        case submitted(Int64?)
        case submissionFailed(Error)
        case status(NexusPipelineStatus)
        case lifetimeOver
    }

    /// `submission` answers with the block that applied the transaction, or
    /// with nil for a receipt. `report` runs in between, before the next
    /// signal is looked at.
    func follow(
        submission: @escaping @Sendable () async throws -> Int64?,
        status: @escaping @Sendable () async throws -> NexusPipelineStatus,
        report: (Report) async -> Void
    ) async -> Outcome {
        let (signals, feed) = AsyncStream<Signal>.makeStream()
        // Not a child task: once a status read has shown the end, the call is
        // left to finish on its own.
        Task {
            do {
                feed.yield(.submitted(try await submission()))
            } catch {
                feed.yield(.submissionFailed(error))
            }
        }
        let ending = Ending(after: tracking.lifetime)
        let reads = readsStatus ? Task { await readStatus(status, until: ending, into: feed) } : nil
        defer {
            reads?.cancel()
            feed.finish()
        }

        var submissionFailed = false
        var lifetimeIsOver = false
        var received = false
        for await signal in signals {
            switch signal {
            case let .submitted(height):
                return height.map { .applied(blockHeight: $0) } ?? .handedOver
            case let .submissionFailed(error):
                submissionFailed = true
                // A node that knows the transaction is asked to the end.
                if !received, NexusSendTracking.isAnswer(error) {
                    ending.shorten(to: tracking.lookAfterAnswer, from: tracking.now())
                }
                await report(.submissionFailed(error))
                if lifetimeIsOver || !readsStatus {
                    return .unanswered
                }
            case let .status(status):
                switch status.ending(ofTransaction: expectedHash) {
                case let .applied(height):
                    return .applied(blockHeight: height)
                case .rejected:
                    return .rejected
                case .expired:
                    return .expired
                case nil:
                    if !received, status.isOf(transaction: expectedHash) {
                        received = true
                        ending.restore()
                        await report(.received)
                    }
                }
            case .lifetimeOver:
                lifetimeIsOver = true
                if submissionFailed {
                    return .unanswered
                }
            }
        }
        return .unanswered
    }

    /// One read at a time. A read that fails, or a node that does not know
    /// the transaction yet, is read again: neither says anything about it.
    private func readStatus(
        _ status: @escaping @Sendable () async throws -> NexusPipelineStatus,
        until ending: Ending,
        into feed: AsyncStream<Signal>.Continuation
    ) async {
        let start = tracking.now()
        ending.begin(at: start)
        while !Task.isCancelled {
            let elapsed = tracking.now() - start
            guard tracking.now() < ending.time else {
                feed.yield(.lifetimeOver)
                return
            }
            do {
                try await tracking.sleep(tracking.delay(elapsed))
            } catch {
                return
            }
            // A read that hangs must not hold up the next one.
            let answer = try? await NexusSendTracking.run(
                within: tracking.readLimit,
                else: URLError(.timedOut),
                status
            )
            if let answer {
                feed.yield(.status(answer))
            }
        }
    }

    /// When the reads stop. Set by the reads' start, and moved nearer once the
    /// node has answered the call with an error.
    private final class Ending: @unchecked Sendable {
        private let lock = NSLock()
        private let lifetime: TimeInterval
        private var last = TimeInterval.infinity
        private var full = TimeInterval.infinity

        init(after lifetime: TimeInterval) {
            self.lifetime = lifetime
        }

        var time: TimeInterval { lock.withLock { last } }

        func begin(at start: TimeInterval) {
            lock.withLock {
                full = start + lifetime
                last = min(last, full)
            }
        }

        func shorten(to seconds: TimeInterval, from now: TimeInterval) {
            lock.withLock { last = min(last, now + seconds) }
        }

        func restore() {
            lock.withLock { last = full }
        }
    }
}
