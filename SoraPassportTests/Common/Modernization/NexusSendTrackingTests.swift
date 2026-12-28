// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest

@testable import SoraPassport

/// The submission call and the status reads beside it, on a clock held by hand: whichever shows the
/// end first decides, and nothing that is not the end can.
final class NexusSendTrackingTests: XCTestCase {
  private let txHash = String(repeating: "a", count: 64)
  private struct Failure: Error {}

  /// Time goes by only while something sleeps.
  private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 100
    private(set) var sleeps: [TimeInterval] = []
    func now() -> TimeInterval { lock.withLock { seconds } }
    func sleep(_ time: TimeInterval) async throws {
      try Task.checkCancellation()
      lock.withLock {
        seconds += time
        sleeps.append(time)
      }
      // Long enough for what it fed to be looked at.
      try await Task.sleep(nanoseconds: 500_000)
    }
    var tracking: NexusSendTracking {
      NexusSendTracking(
        delay: { NexusSendTracking.standardDelay(elapsed: $0) }, lifetime: 120, lookAfterAnswer: 20, readLimit: 0.2, checksLimit: 0.2,
        now: { self.now() }, sleep: { try await self.sleep($0) })
    }
  }

  private final class Answers: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Result<NexusPipelineStatus, Error>]
    private let last: Result<NexusPipelineStatus, Error>
    private(set) var reads = 0
    init(_ queue: [Result<NexusPipelineStatus, Error>], then last: Result<NexusPipelineStatus, Error>) {
      self.queue = queue
      self.last = last
    }
    func next() async throws -> NexusPipelineStatus {
      try lock.withLock { () -> Result<NexusPipelineStatus, Error> in
        reads += 1
        return queue.isEmpty ? last : queue.removeFirst()
      }.get()
    }
  }

  private func status(
    _ kind: String, from source: String = "state", scope: String = "global", height: Int64? = 10,
    hash: String? = nil
  ) -> NexusPipelineStatus {
    var status: [String: Any] = ["kind": kind]
    if let height { status["block_height"] = height }
    let body: [String: Any] = ["hash": hash ?? self.txHash, "scope": scope, "resolved_from": source, "status": status]
    return try! JSONDecoder().decode(
      NexusPipelineStatus.self, from: JSONSerialization.data(withJSONObject: body))
  }

  private func never() async throws -> Int64? {
    try await Task.sleep(nanoseconds: 60_000_000_000)
    return nil
  }

  private func follow(
    _ clock: Clock, readsStatus: Bool = true, answers: Answers,
    reports: @escaping (NexusSendFollower.Report) async -> Void = { _ in },
    submission: @escaping @Sendable () async throws -> Int64?
  ) async -> NexusSendFollower.Outcome {
    await NexusSendFollower(expectedHash: txHash, tracking: clock.tracking, readsStatus: readsStatus)
      .follow(submission: submission, status: { try await answers.next() }, report: reports)
  }

  // MARK: What ends a send

  func testOnlyAnAppliedStateOfThisTransactionIsSuccess() {
    XCTAssertEqual(status("Applied").ending(ofTransaction: txHash), .applied(blockHeight: 10))
    XCTAssertEqual(status("applied").ending(ofTransaction: "0x" + txHash.uppercased()), .applied(blockHeight: 10))
    for wrong in [
      status("Applied", from: "cache"), status("Applied", from: "queue"), status("Applied", height: nil),
      status("Applied", height: 0), status("Applied", scope: "local"),
      status("Applied", hash: String(repeating: "b", count: 64)),
      status("Committed"), status("Approved"), status("Queued"), status("Submitted"), status("Unheard"),
    ] {
      XCTAssertNil(wrong.ending(ofTransaction: txHash), "\(wrong)")
    }
    XCTAssertNil(status("Applied").ending(ofTransaction: "nonsense"))
  }

  /// A cached `Expired` of 2026-11-09 belonged to a transaction that was in a block.
  func testOnlyStateResolvedFailuresAreFailures() {
    XCTAssertEqual(status("Rejected").ending(ofTransaction: txHash), .rejected)
    XCTAssertEqual(status("Expired", height: nil).ending(ofTransaction: txHash), .expired)
    for wrong in [status("Rejected", from: "cache"), status("Expired", from: "cache"), status("Expired", from: "queue"),
      status("Rejected", hash: String(repeating: "b", count: 64))] {
      XCTAssertNil(wrong.ending(ofTransaction: txHash))
    }
  }

  // MARK: Whoever knows first

  func testAStatusReadShowsSuccessWhileTheCallStillHangs() async {
    let clock = Clock()
    let answers = Answers([.failure(Failure()), .success(status("Queued", from: "queue", height: nil))], then: .success(status("Applied")))
    var reports: [String] = []
    let outcome = await follow(clock, answers: answers, reports: { reports.append("\($0)") }, submission: { try await self.never() })
    XCTAssertEqual(outcome, .applied(blockHeight: 10))
    XCTAssertEqual(reports, ["received"])
    XCTAssertGreaterThanOrEqual(answers.reads, 3)
    XCTAssertLessThan(answers.reads, 30, "It stops soon after")
  }

  func testTheCallShowsSuccessWhileEveryReadFails() async {
    let clock = Clock()
    let answers = Answers([], then: .failure(Failure()))
    let outcome = await follow(clock, answers: answers, submission: {
      for _ in 0..<20 { await Task.yield() }
      return 42
    })
    XCTAssertEqual(outcome, .applied(blockHeight: 42))
  }

  func testASendWhoseCallFailedIsStillFoundApplied() async {
    let clock = Clock()
    let answers = Answers([.failure(Failure()), .failure(Failure())], then: .success(status("Applied", height: 77)))
    var reports: [String] = []
    let outcome = await follow(clock, answers: answers, reports: {
      if case .submissionFailed = $0 { reports.append("failed") } else { reports.append("received") }
    }, submission: { throw Failure() })
    XCTAssertEqual(outcome, .applied(blockHeight: 77))
    XCTAssertEqual(reports, ["failed"])
  }

  func testAStateResolvedRejectionOrExpiryEndsIt() async {
    let rejected = await follow(Clock(), answers: Answers([], then: .success(status("Rejected"))), submission: { try await self.never() })
    XCTAssertEqual(rejected, .rejected)
    let expired = await follow(Clock(), answers: Answers([], then: .success(status("Expired", height: nil))), submission: { throw Failure() })
    XCTAssertEqual(expired, .expired)
  }

  func testACachedExpiryIsReadOnPast() async {
    let clock = Clock()
    let answers = Answers([.success(status("Expired", from: "cache", height: nil)), .success(status("Committed", from: "cache"))],
                          then: .success(status("Applied")))
    var received = 0
    let outcome = await follow(clock, answers: answers, reports: { if case .received = $0 { received += 1 } },
                               submission: { throw Failure() })
    XCTAssertEqual(outcome, .applied(blockHeight: 10))
    XCTAssertEqual(received, 1, "Said once, however many answers there were")
  }

  func testAnotherTransactionsAnswerIsNoAnswer() async {
    let clock = Clock()
    let other = String(repeating: "b", count: 64)
    let answers = Answers([.success(status("Applied", hash: other)), .success(status("Rejected", hash: other))],
                          then: .success(status("Applied")))
    var received = 0
    let outcome = await follow(clock, answers: answers, reports: { if case .received = $0 { received += 1 } },
                               submission: { try await self.never() })
    XCTAssertEqual(outcome, .applied(blockHeight: 10))
    XCTAssertEqual(received, 0)
  }

  // MARK: When nobody knows

  func testASendNobodyCanFindIsUnansweredOnceItCanNoLongerArrive() async {
    let clock = Clock()
    let answers = Answers([], then: .failure(Failure()))
    let outcome = await follow(clock, answers: answers, submission: { throw Failure() })
    XCTAssertEqual(outcome, .unanswered)
    XCTAssertGreaterThanOrEqual(clock.now() - 100, 120)
    XCTAssertLessThan(clock.now() - 100, 122)
  }

  /// The node said no, and does not know the transaction: there is nothing to wait two minutes for.
  func testAnAnswerThatIsAnErrorIsNotLookedPastForLong() async {
    for error in [NexusToriiError.server, .httpStatus(400), .mcpContractMismatch, .transactionHashMismatch] {
      let clock = Clock()
      let outcome = await follow(clock, answers: Answers([], then: .failure(NexusToriiError.server)), submission: { throw error })
      XCTAssertEqual(outcome, .unanswered)
      XCTAssertGreaterThanOrEqual(clock.now() - 100, 20, "\(error)")
      XCTAssertLessThan(clock.now() - 100, 25, "\(error)")
    }
    // The same refusal comes back for a transfer the node took, while its own look at the result fails.
    // Only a node that answers that it does not know it uses the twenty seconds up: silence does not.
    for silence: Error in [URLError(.timedOut), Failure(), NexusToriiError.httpStatus(502)] {
      let clock = Clock()
      _ = await follow(clock, answers: Answers([], then: .failure(silence)), submission: { throw NexusToriiError.server })
      XCTAssertGreaterThanOrEqual(clock.now() - 100, 120, "\(silence)")
    }
    // No answer, or a gateway's: the bytes may be under way.
    for error: Error in [URLError(.timedOut), NexusToriiError.httpStatus(502), NexusToriiError.deploymentUnavailable] {
      let clock = Clock()
      _ = await follow(clock, answers: Answers([], then: .failure(Failure())), submission: { throw error })
      XCTAssertGreaterThanOrEqual(clock.now() - 100, 120, "\(error)")
    }
  }

  func testATransactionTheNodeKnowsIsFollowedToTheEnd() async {
    let clock = Clock()
    let known = [Result<NexusPipelineStatus, Error>](repeating: .success(status("Queued", from: "queue", height: nil)), count: 100)
    let outcome = await follow(clock, answers: Answers(known, then: .success(status("Applied"))), submission: { throw NexusToriiError.server })
    XCTAssertEqual(outcome, .applied(blockHeight: 10), "A hundred reads are more than twenty seconds")
  }

  /// The call may be out for longer than the transaction can live: the reads go on, and the screen says so.
  func testTheReadsGoOnForAsLongAsTheCallIsOut() async {
    let clock = Clock()
    let silent = [Result<NexusPipelineStatus, Error>](repeating: .failure(Failure()), count: 190)
    var reports: [String] = []
    let outcome = await follow(clock, answers: Answers(silent, then: .success(status("Applied"))), reports: {
      if case .overdue = $0 { reports.append("overdue") } else { reports.append("other") }
    }, submission: { try await self.never() })
    XCTAssertEqual(outcome, .applied(blockHeight: 10))
    XCTAssertEqual(reports, ["overdue"])
    XCTAssertGreaterThan(clock.now() - 100, 120)
  }

  func testAReadThatHangsDoesNotHoldUpTheNext() async {
    let clock = Clock()
    let calls = Answers([], then: .success(status("Applied")))
    let first = Answers([.failure(Failure())], then: .failure(Failure()))
    let started = Date()
    let outcome = await NexusSendFollower(expectedHash: txHash, tracking: clock.tracking, readsStatus: true).follow(
      submission: { try await self.never() },
      status: {
        if first.reads == 0 {
          _ = try? await first.next()
          try await Task.sleep(nanoseconds: 60_000_000_000)
        }
        return try await calls.next()
      },
      report: { _ in })
    XCTAssertEqual(outcome, .applied(blockHeight: 10))
    XCTAssertLessThan(Date().timeIntervalSince(started), 20)
  }

  func testADeadlineCancelsWhatItGivesUpOn() async {
    let started = Date()
    do {
      _ = try await NexusSendTracking.run(within: 0.05, else: URLError(.timedOut)) { () -> Int in
        try await Task.sleep(nanoseconds: 60_000_000_000)
        return 1
      }
      XCTFail("It waited for ever")
    } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    XCTAssertLessThan(Date().timeIntervalSince(started), 20)
    let value = try? await NexusSendTracking.run(within: 30, else: URLError(.timedOut)) { 7 }
    XCTAssertEqual(value, 7)
  }

  func testTheReadsStartCloseTogetherAndSpreadOut() async {
    let clock = Clock()
    let answers = Answers([], then: .failure(Failure()))
    _ = await follow(clock, answers: answers, submission: { throw Failure() })
    XCTAssertEqual(clock.sleeps.first, 0.15)
    XCTAssertEqual(clock.sleeps.dropFirst().first, 0.25)
    XCTAssertEqual(clock.sleeps.last, 1)
    // 1 + 40 in the first ten seconds, 40 in the next twenty, 90 in the rest.
    XCTAssertEqual(answers.reads, 171, accuracy: 3)
  }

  func testANetworkWithoutStatusReadsEndsWithItsReceiptOrItsFailure() async {
    let answers = Answers([], then: .success(status("Applied")))
    let taken = await follow(Clock(), readsStatus: false, answers: answers, submission: { nil })
    XCTAssertEqual(taken, .handedOver)
    let failed = await follow(Clock(), readsStatus: false, answers: answers, submission: { throw Failure() })
    XCTAssertEqual(failed, .unanswered)
    XCTAssertEqual(answers.reads, 0)
  }

  func testTheReadsStopOnceTheEndIsKnown() async throws {
    let clock = Clock()
    let answers = Answers([], then: .failure(Failure()))
    _ = await follow(clock, answers: answers, submission: { 1 })
    try await Task.sleep(nanoseconds: 50_000_000)
    let reads = answers.reads
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertEqual(answers.reads, reads)
  }
}

/// One discovery for reads made together, and nobody held by one they did not want.
final class NexusTairaDiscoveryQueueTests: XCTestCase {
  private struct Failure: Error {}
  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
  }

  func testEveryWaiterOfAFailedDiscoveryFailsWithIt() async {
    let queue = NexusTairaDiscoveryQueue(), runs = Counter(), failed = Counter()
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<6 {
        group.addTask {
          do {
            try await queue.run(unless: { false }) {
              runs.add()
              try await Task.sleep(nanoseconds: 100_000_000)
              throw Failure()
            }
          } catch { failed.add() }
        }
      }
    }
    XCTAssertEqual(runs.count, 1, "One read of a node that does not answer, not one after another")
    XCTAssertEqual(failed.count, 6)
  }

  func testACancelledWaiterLeavesAtOnceAndTheDiscoveryGoesOn() async throws {
    let queue = NexusTairaDiscoveryQueue(), finished = Counter()
    let first = Task {
      try await queue.run(unless: { finished.count > 0 }) {
        try await Task.sleep(nanoseconds: 400_000_000)
        finished.add()
      }
    }
    try await Task.sleep(nanoseconds: 50_000_000)
    let second = Task { try await queue.run(unless: { finished.count > 0 }) { finished.add() } }
    try await Task.sleep(nanoseconds: 50_000_000)
    second.cancel()
    let result = await second.result
    XCTAssertEqual(finished.count, 0, "It did not wait for the other's discovery")
    guard case let .failure(error) = result else { return XCTFail("A cancelled read returned") }
    XCTAssertTrue(error is CancellationError)
    // Not even the one whose discovery it is takes it down with it.
    first.cancel()
    _ = await first.result
    try await Task.sleep(nanoseconds: 600_000_000)
    XCTAssertEqual(finished.count, 1)
  }

  func testACancelledReadStartsNothing() async {
    let queue = NexusTairaDiscoveryQueue(), runs = Counter()
    let task = Task {
      try? await Task.sleep(nanoseconds: 50_000_000)
      try await queue.run(unless: { false }) { runs.add() }
    }
    task.cancel()
    _ = await task.result
    XCTAssertEqual(runs.count, 0)
  }

  func testADiscoveryThatFailedOverAnotherToolIsNotThisReadsFailure() async throws {
    let queue = NexusTairaDiscoveryQueue(), own = Counter()
    let other = Task {
      try await queue.run(unless: { false }) {
        try await Task.sleep(nanoseconds: 150_000_000)
        throw NexusToriiError.mcpContractMismatch
      }
    }
    try await Task.sleep(nanoseconds: 50_000_000)
    try await queue.run(unless: { false }) { own.add() }
    XCTAssertEqual(own.count, 1)
    guard case .failure = await other.result else { return XCTFail("Its own failure stays its own") }
  }

  func testWhatIsDoneIsNotDoneAgain() async throws {
    let queue = NexusTairaDiscoveryQueue(), runs = Counter()
    for _ in 0..<3 { try await queue.run(unless: { runs.count > 0 }) { runs.add() } }
    XCTAssertEqual(runs.count, 1)
  }
}
