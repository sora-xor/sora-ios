// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// A SORA2 transfer that was handed to the network, as its status screen shows it.
struct Sora2SendStatus {
    /// "12.5 XOR".
    let amount: String
    let tokenImage: UIImage?
    let recipient: String
    let transactionHash: String
    let status: TransactionBase.Status
    /// The call that sent it failed after the bytes were on their way: it may have arrived.
    let isUncertain: Bool
}

/// Follows a SORA2 transfer to its block and tells the status screen. It listens to what the wallet already
/// hears from the chain: the transfers found in new blocks, and the passes over the sent ones it keeps.
final class Sora2SendTracker: EventVisitorProtocol {
    /// A block comes every six seconds. After this long the screen says that nobody can tell yet; an answer
    /// that comes later still changes it.
    static let patience: TimeInterval = 90

    private let hash: String
    private let journalOutcome: (String) -> SubmittedTransaction.Outcome?
    private let eventCenter: EventCenterProtocol
    private let onStep: (SendStatusStep) -> Void
    private var isOver = false
    private var hasCheckedJournal = false
    private var timer: DispatchWorkItem?

    init(hash: String,
         patience: TimeInterval = Sora2SendTracker.patience,
         eventCenter: EventCenterProtocol = EventCenter.shared,
         journalOutcome: @escaping (String) -> SubmittedTransaction.Outcome? = ActivityDetailsViewModel.journalReader(),
         onStep: @escaping (SendStatusStep) -> Void) {
        self.hash = hash
        self.eventCenter = eventCenter
        self.journalOutcome = journalOutcome
        self.onStep = onStep
        eventCenter.add(observer: self, dispatchIn: .main)
        let timer = DispatchWorkItem { [weak self] in
            guard let self, !self.isOver else { return }
            self.onStep(.unknown(WalletUX.statusDetail(.submissionUnknown)))
        }
        self.timer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + patience, execute: timer)
        // The reconciler can finish before the status screen subscribes.
        onMain { tracker in
            if !tracker.hasCheckedJournal { tracker.checkJournal() }
        }
    }

    deinit {
        timer?.cancel()
        eventCenter.remove(observer: self)
    }

    func processNewTransaction(event: WalletNewTransactionInserted) {
        let key = TransactionBase.hashKey(hash)
        guard let item = event.items.first(where: {
            TransactionBase.hashKey($0.extrinsicHash.toHex(includePrefix: true)) == key
        }) else { return }
        let succeeded = item.processingResult.isSuccess
        let end: SendStatusStep = succeeded ? .succeeded : .rejected(SubmittedTransaction.Outcome.failed.explanation)
        onMain { $0.end(end) }
    }

    func processPendingSubmissionsResolved(event _: Sora2PendingSubmissionsResolved) {
        checkJournal()
    }

    private func checkJournal() {
        guard !isOver, !hash.isEmpty else { return }
        hasCheckedJournal = true
        let hash = hash, journalOutcome = journalOutcome
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let outcome = journalOutcome(hash) else { return }
            self?.onMain { tracker in
                switch outcome {
                case .succeeded: tracker.end(.succeeded)
                case .failed: tracker.end(.rejected(outcome.explanation))
                case .notIncluded: tracker.end(.expired(outcome.explanation))
                case .pending: break
                }
            }
        }
    }

    private func onMain(_ body: @escaping (Sora2SendTracker) -> Void) {
        DispatchQueue.main.async { [weak self] in
            if let self { body(self) }
        }
    }

    private func end(_ step: SendStatusStep) {
        guard !isOver else { return }
        isOver = true
        timer?.cancel()
        onStep(step)
    }
}
