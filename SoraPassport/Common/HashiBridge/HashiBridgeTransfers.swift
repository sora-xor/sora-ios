// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation

enum HashiBridgeDirection: String, Codable, Equatable {
    case outgoing
    case incoming
}

/// Outgoing: soraSubmitted → soraIncluded → waitingApprovals → readyToClaim →
/// claimSubmitted → done | failed. Incoming: approveSubmitted →
/// depositSubmitted → depositConfirmed → waitingSora → done | failed.
enum HashiBridgeState: String, Codable, Equatable, CaseIterable {
    case soraSubmitted
    case soraIncluded
    case waitingApprovals
    case readyToClaim
    case claimSubmitted
    case approveSubmitted
    case depositSubmitted
    case depositConfirmed
    case waitingSora
    case done
    case failed

    var isTerminal: Bool { self == .done || self == .failed }
}

/// One Ethereum transaction intent at one nonce, with every signed attempt
/// (the first, and same-nonce speed-ups). Signed bytes are public once
/// broadcast; they are kept so the identical bytes can be rebroadcast.
struct HashiBridgeEthereumSend: Codable, Equatable {
    enum Intent: String, Codable, Equatable {
        case approveZero
        case approve
        case deposit
        case claim
    }

    struct Attempt: Codable, Equatable {
        let hash: String
        let raw: String
        let maxFeePerGas: String
        let maxPriorityFeePerGas: String
        let gasLimit: String
    }

    enum Outcome: String, Codable, Equatable {
        case succeeded
        /// Mined with status 0 (the nonce is consumed by our own failed transaction).
        case reverted
        /// The nonce was consumed by a transaction that is none of ours.
        case replaced
    }

    let intent: Intent
    let nonce: String
    var attempts: [Attempt]
    var outcome: Outcome?
    var minedHash: String?
    /// The Ethereum block of the mined attempt (decimal), for counting confirmations.
    var minedBlock: String?
    /// The Ethereum head (decimal) when the nonce was first seen used with no receipt of ours.
    var nonceTakenAt: String?
    /// When a node refused the first broadcast. The send stays watched; it is let go only if
    /// its nonce stays free with no receipt for a while.
    var refusedAt: Date?

    var hashes: [String] { attempts.map(\.hash) }
}

/// A bridge transfer as this iPhone remembers it, per SORA account. Holds
/// public data only: hashes, addresses, amounts, signed transactions.
///
/// The record is read back after an app update, so decoding never needs a
/// key that an older build did not write: everything added after the first
/// fields is optional or has a default (`HashiBridgeStoreFormatTests`).
struct HashiBridgeTransfer: Codable, Equatable, Identifiable {
    let id: UUID
    let direction: HashiBridgeDirection
    let soraAccount: String
    let assetId: String
    let symbol: String
    let assetKind: HashiBridgeAssetKind
    /// SORA base units.
    let amount: String
    /// Ethereum base units of the token (the amount the claim must carry,
    /// or the amount deposited).
    let ethAmount: String
    /// The token on Ethereum (zero for ETH).
    let ethToken: String
    /// Outgoing: the Ethereum recipient (EIP-55). Incoming: the SORA account.
    let recipient: String
    /// The in-app Ethereum account the transfer was made with.
    let ethereumAccount: String
    var soraTxHash: String?
    var soraBlockHash: String?
    /// Outgoing: from `RequestRegistered`. Incoming: `loadToIncomingRequestHash(0, ethTxHash)`.
    var requestHash: String?
    var ethereumSends: [HashiBridgeEthereumSend] = []
    var state: HashiBridgeState
    var error: String?
    /// The bridge's own status when it is Frozen or Broken (not final; still watched).
    var bridgeStatus: String?
    /// The bridge's errors for a Failed or Broken request, as the chain names them.
    var bridgeErrors: String?
    var alreadyReceived: Bool = false
    /// The node answered the SORA submission with this transfer's hash.
    var soraAccepted: Bool = false
    /// The SORA blocks the signed transfer could enter (its mortal era).
    var soraEraStart: Int?
    var soraEraEnd: Int?
    var soraScanNext: Int?
    /// Incoming: the approvals still to send, in order (decimal strings).
    var pendingApprovals: [String] = []
    /// Incoming: Ethereum blocks on top of the deposit, while the bridge has not imported it.
    var ethereumConfirmations: Int?
    /// The SORA asset's precision, for display.
    var soraPrecision: Int?
    /// The token's Ethereum decimals, for display.
    var ethDecimals: Int?
    /// Counts the saves of this record: a save made from an older copy is refused.
    var revision: Int = 0
    let createdAt: Date
    var updatedAt: Date

    var activeSend: HashiBridgeEthereumSend? { ethereumSends.last { $0.outcome == nil } }

    /// Signed, and its bytes seen by a SORA node (for its fee or its dry run), but not sent by the app: the
    /// cost rose after the sheet, the dry run refused it, or the node gave no answer. Should a node send it
    /// anyway it can still enter a block until its era ends, so it is watched by its hash until then.
    var isWithheld: Bool {
        direction == .outgoing && state == .soraSubmitted && !soraAccepted && (error?.hasPrefix("code:") ?? false)
    }

    /// The recorded error says a node refused one of the transfer's Ethereum broadcasts (the first send of a
    /// step, or a step of an incoming run). While the send is still watched, nothing about it is final.
    var hasRefusalNote: Bool {
        guard let error else { return false }
        return error.hasPrefix("notSent") || error.hasPrefix("code:ethereumRefused:")
    }

    /// An Ethereum → SORA step whose signed bytes the app is not sending (again) for now, because what was true
    /// when it was signed no longer is (the bridge paused, the token's registration or backing changed). Not a
    /// failure: the step is looked at again on every look, and its bytes go out when the reason has cleared.
    static let holdPrefix = "code:held:"
    var isHeld: Bool { error?.hasPrefix(Self.holdPrefix) ?? false }

    var ethTxHash: String? {
        let send = ethereumSends.last { $0.intent == (direction == .outgoing ? .claim : .deposit) }
        return send?.minedHash ?? send?.attempts.last?.hash
    }

    /// What must never belong to two transfers: the SORA extrinsic, the
    /// bridge request and every signed Ethereum transaction.
    var identities: Set<String> {
        var result = Set(ethereumSends.flatMap(\.hashes).map { "eth:" + $0.lowercased() })
        if let soraTxHash { result.insert("sora:" + soraTxHash.lowercased()) }
        if let requestHash { result.insert("request:\(direction.rawValue):" + requestHash.lowercased()) }
        return result
    }
}

extension HashiBridgeTransfer {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        direction = try values.decode(HashiBridgeDirection.self, forKey: .direction)
        soraAccount = try values.decode(String.self, forKey: .soraAccount)
        assetId = try values.decode(String.self, forKey: .assetId)
        symbol = try values.decode(String.self, forKey: .symbol)
        assetKind = try values.decode(HashiBridgeAssetKind.self, forKey: .assetKind)
        amount = try values.decode(String.self, forKey: .amount)
        ethAmount = try values.decode(String.self, forKey: .ethAmount)
        ethToken = try values.decode(String.self, forKey: .ethToken)
        recipient = try values.decode(String.self, forKey: .recipient)
        ethereumAccount = try values.decode(String.self, forKey: .ethereumAccount)
        soraTxHash = try values.decodeIfPresent(String.self, forKey: .soraTxHash)
        soraBlockHash = try values.decodeIfPresent(String.self, forKey: .soraBlockHash)
        requestHash = try values.decodeIfPresent(String.self, forKey: .requestHash)
        ethereumSends = try values.decodeIfPresent([HashiBridgeEthereumSend].self, forKey: .ethereumSends) ?? []
        state = try values.decode(HashiBridgeState.self, forKey: .state)
        error = try values.decodeIfPresent(String.self, forKey: .error)
        bridgeStatus = try values.decodeIfPresent(String.self, forKey: .bridgeStatus)
        bridgeErrors = try values.decodeIfPresent(String.self, forKey: .bridgeErrors)
        alreadyReceived = try values.decodeIfPresent(Bool.self, forKey: .alreadyReceived) ?? false
        soraAccepted = try values.decodeIfPresent(Bool.self, forKey: .soraAccepted) ?? false
        soraEraStart = try values.decodeIfPresent(Int.self, forKey: .soraEraStart)
        soraEraEnd = try values.decodeIfPresent(Int.self, forKey: .soraEraEnd)
        soraScanNext = try values.decodeIfPresent(Int.self, forKey: .soraScanNext)
        pendingApprovals = try values.decodeIfPresent([String].self, forKey: .pendingApprovals) ?? []
        ethereumConfirmations = try values.decodeIfPresent(Int.self, forKey: .ethereumConfirmations)
        soraPrecision = try values.decodeIfPresent(Int.self, forKey: .soraPrecision)
        ethDecimals = try values.decodeIfPresent(Int.self, forKey: .ethDecimals)
        revision = try values.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
    }
}

enum HashiBridgeEvent: Equatable {
    /// The node answered the submission with the transfer's hash.
    case soraAccepted
    case soraIncluded(blockHash: String, requestHash: String)
    case soraFailed(reason: String)
    case soraNotIncluded
    /// `requestStatuses` of the outgoing request (nil: not registered yet).
    case requestStatus(HashiBridgeRequestStatus?)
    case alreadyReceived
    case ethereumSent(HashiBridgeEthereumSend)
    /// The active send of this intent got another attempt (same nonce).
    case ethereumAttempt(HashiBridgeEthereumSend.Attempt)
    case ethereumSucceeded(hash: String, block: String? = nil)
    case ethereumReverted(hash: String)
    case ethereumReplaced
    /// The signed transaction was refused before any node took it.
    case ethereumNotSent(reason: String)
    /// Incoming request hash learned from `loadToIncomingRequestHash`.
    case incomingRequest(hash: String)
    /// `requestStatuses` of the incoming transfer request (nil: not imported yet).
    case incomingStatus(HashiBridgeRequestStatus?)
}

enum HashiBridgeStateMachine {
    struct IllegalTransition: Error, Equatable {
        let state: HashiBridgeState
        let event: HashiBridgeEvent
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func apply(_ event: HashiBridgeEvent, to transfer: HashiBridgeTransfer, at now: Date = Date()) throws -> HashiBridgeTransfer {
        var next = transfer
        next.updatedAt = now
        let illegal = IllegalTransition(state: transfer.state, event: event)
        switch (transfer.state, event) {
        case (.soraSubmitted, .soraAccepted):
            next.soraAccepted = true
        case let (.soraSubmitted, .soraIncluded(blockHash, requestHash)):
            next.state = .soraIncluded
            next.soraBlockHash = blockHash
            next.requestHash = requestHash
            // In a block: whatever kept the app from sending it (a fee that rose, say) no longer matters.
            next.error = nil
        case let (.soraSubmitted, .soraFailed(reason)):
            next.state = .failed
            next.error = reason
        case (.soraSubmitted, .soraNotIncluded):
            next.state = .failed
            next.error = "notIncluded"
        case let (.soraIncluded, .requestStatus(status)), let (.waitingApprovals, .requestStatus(status)),
             let (.readyToClaim, .requestStatus(status)), let (.claimSubmitted, .requestStatus(status)):
            applyOutgoing(status, to: &next)
        case (.readyToClaim, .alreadyReceived), (.claimSubmitted, .alreadyReceived):
            next.state = .done
            next.alreadyReceived = true
            next.error = nil
        case let (.readyToClaim, .ethereumSent(send)) where send.intent == .claim:
            next.ethereumSends.append(send)
            next.state = .claimSubmitted
            next.error = nil
        case let (.approveSubmitted, .ethereumSent(send)) where send.intent != .claim:
            next.ethereumSends.append(send)
            if send.intent == .deposit {
                next.state = .depositSubmitted
                next.pendingApprovals = []
            }
        case let (.claimSubmitted, .ethereumAttempt(attempt)), let (.approveSubmitted, .ethereumAttempt(attempt)),
             let (.depositSubmitted, .ethereumAttempt(attempt)):
            guard let index = next.ethereumSends.lastIndex(where: { $0.outcome == nil }) else { throw illegal }
            next.ethereumSends[index].attempts.append(attempt)
        case let (.claimSubmitted, .ethereumSucceeded(hash, block)):
            try settle(&next, outcome: .succeeded, hash: hash, block: block, illegal: illegal)
            next.state = .done
            next.error = nil
        case let (.approveSubmitted, .ethereumSucceeded(hash, block)):
            try settle(&next, outcome: .succeeded, hash: hash, block: block, illegal: illegal)
            next.pendingApprovals = Array(next.pendingApprovals.dropFirst())
            next.error = nil
        case let (.depositSubmitted, .ethereumSucceeded(hash, block)):
            try settle(&next, outcome: .succeeded, hash: hash, block: block, illegal: illegal)
            next.state = .depositConfirmed
            next.error = nil
        case let (.claimSubmitted, .ethereumReverted(hash)):
            try settle(&next, outcome: .reverted, hash: hash, illegal: illegal)
            next.state = .readyToClaim
            next.error = "claimReverted"
        case let (.approveSubmitted, .ethereumReverted(hash)), let (.depositSubmitted, .ethereumReverted(hash)):
            try settle(&next, outcome: .reverted, hash: hash, illegal: illegal)
            next.state = .failed
            next.error = transfer.state == .approveSubmitted ? "approveReverted" : "depositReverted"
        case (.claimSubmitted, .ethereumReplaced):
            try settle(&next, outcome: .replaced, hash: nil, illegal: illegal)
            next.state = .readyToClaim
            next.error = "replaced"
        case (.approveSubmitted, .ethereumReplaced), (.depositSubmitted, .ethereumReplaced):
            try settle(&next, outcome: .replaced, hash: nil, illegal: illegal)
            next.state = .failed
            next.error = "replaced"
        case let (.claimSubmitted, .ethereumNotSent(reason)):
            next.ethereumSends.removeLast()
            next.state = .readyToClaim
            next.error = reason
        case let (.approveSubmitted, .ethereumNotSent(reason)), let (.depositSubmitted, .ethereumNotSent(reason)):
            next.ethereumSends.removeLast()
            next.state = .failed
            next.error = reason
        case let (.depositConfirmed, .incomingRequest(hash)), let (.waitingSora, .incomingRequest(hash)):
            next.requestHash = hash
            next.state = .waitingSora
        case let (.depositConfirmed, .incomingStatus(status)), let (.waitingSora, .incomingStatus(status)):
            applyIncoming(status, to: &next)
        default:
            throw illegal
        }
        return next
    }

    private static func settle(_ transfer: inout HashiBridgeTransfer, outcome: HashiBridgeEthereumSend.Outcome,
                               hash: String?, block: String? = nil, illegal: IllegalTransition) throws {
        guard let index = transfer.ethereumSends.lastIndex(where: { $0.outcome == nil }) else { throw illegal }
        if let hash {
            guard transfer.ethereumSends[index].hashes.contains(hash) else { throw illegal }
            transfer.ethereumSends[index].minedHash = hash
            transfer.ethereumSends[index].minedBlock = block
        }
        transfer.ethereumSends[index].outcome = outcome
    }

    /// Frozen and Broken are not final: the transfer stays watched with the
    /// bridge's status shown. Failed ends it (the SORA balance tells whether
    /// tokens came back; no status is a refund proof).
    private static func applyOutgoing(_ status: HashiBridgeRequestStatus?, to transfer: inout HashiBridgeTransfer) {
        switch status {
        case .none:
            break
        case .pending?:
            transfer.bridgeStatus = nil
            if transfer.state == .soraIncluded { transfer.state = .waitingApprovals }
        case .frozen?, .broken?:
            transfer.bridgeStatus = status?.rawValue
            if transfer.state == .soraIncluded { transfer.state = .waitingApprovals }
        case .approvalsReady?:
            transfer.bridgeStatus = nil
            if [.soraIncluded, .waitingApprovals].contains(transfer.state) { transfer.state = .readyToClaim }
        case .done?:
            transfer.bridgeStatus = nil
            transfer.state = .done
            transfer.error = nil
        case .failed?:
            if transfer.state != .claimSubmitted {
                transfer.state = .failed
                transfer.error = "bridgeFailed"
            }
        }
    }

    private static func applyIncoming(_ status: HashiBridgeRequestStatus?, to transfer: inout HashiBridgeTransfer) {
        switch status {
        case .none:
            // Not imported yet: the deposit still waits for its confirmations.
            transfer.state = transfer.requestHash == nil ? .depositConfirmed : .waitingSora
            transfer.bridgeStatus = nil
        case .pending?, .approvalsReady?:
            transfer.state = .waitingSora
            transfer.bridgeStatus = nil
        case .frozen?, .broken?:
            transfer.state = .waitingSora
            transfer.bridgeStatus = status?.rawValue
        case .done?:
            transfer.state = .done
            transfer.bridgeStatus = nil
            transfer.error = nil
        case .failed?:
            transfer.state = .failed
            transfer.error = "bridgeFailed"
        }
    }
}

/// What reopening the app does for a transfer. Nothing here signs: a claim,
/// an approval or a deposit always waits for the owner's tap and PIN.
/// Watching an Ethereum send may rebroadcast its identical signed bytes.
enum HashiBridgeResumeAction: Equatable {
    case none
    case findSoraInclusion
    case pollOutgoingRequest
    case waitForOwner
    case watchEthereumSend
    case pollIncomingRequest
}

enum HashiBridgeResumePolicy {
    static func action(for transfer: HashiBridgeTransfer) -> HashiBridgeResumeAction {
        switch transfer.state {
        case .soraSubmitted: return .findSoraInclusion
        case .soraIncluded, .waitingApprovals: return .pollOutgoingRequest
        case .readyToClaim: return .waitForOwner
        case .claimSubmitted, .depositSubmitted: return transfer.activeSend == nil ? .waitForOwner : .watchEthereumSend
        case .approveSubmitted: return transfer.activeSend == nil ? .waitForOwner : .watchEthereumSend
        case .depositConfirmed, .waitingSora: return .pollIncomingRequest
        case .done, .failed: return .none
        }
    }

    /// Whether the intent may be signed again at a new nonce: only after its
    /// nonce is consumed by a transaction that is none of ours, or by ours
    /// with receipt status 0.
    static func maySignAgain(_ send: HashiBridgeEthereumSend?) -> Bool {
        guard let send else { return true }
        return send.outcome == .replaced || send.outcome == .reverted
    }
}

/// The one-line status of a transfer, for the history list and the status screen.
enum HashiBridgeStatusKind: String, Equatable, CaseIterable {
    /// Handed to the network; no answer about it yet.
    case submitted
    /// Signed but not sent by the app (`HashiBridgeTransfer.isWithheld`); watched until it can no longer go through.
    case notSentWatched
    /// SORA: accepted, waiting to be final. Ethereum: mined, waiting for the bridge's confirmations.
    case waitingConfirmations
    case waitingSigners
    /// The bridge froze the request (not final).
    case pausedByBridge
    /// The bridge marked the request Broken: only its operators can move it.
    case needsOperators
    case readyToClaim
    case claiming
    case claimed
    /// The payout was already on Ethereum when the app looked.
    case alreadyClaimed
    case approving
    /// An authorized step was interrupted: the next one needs the owner's tap.
    case waitingForOwner
    case receivedOnSora
    case failed

    static func kind(for transfer: HashiBridgeTransfer, isRunning: Bool = false) -> HashiBridgeStatusKind {
        if !transfer.state.isTerminal {
            if transfer.bridgeStatus == HashiBridgeRequestStatus.frozen.rawValue { return .pausedByBridge }
            if transfer.bridgeStatus == HashiBridgeRequestStatus.broken.rawValue { return .needsOperators }
        }
        switch transfer.state {
        case .soraSubmitted:
            if transfer.isWithheld { return .notSentWatched }
            return transfer.soraAccepted ? .waitingConfirmations : .submitted
        case .soraIncluded, .waitingApprovals, .waitingSora: return .waitingSigners
        case .readyToClaim: return .readyToClaim
        // In a block that Ethereum has not finalized yet: nothing is final, and it says so.
        case .claimSubmitted: return transfer.activeSend?.minedBlock != nil ? .waitingConfirmations : .claiming
        case .approveSubmitted: return transfer.activeSend == nil && !isRunning ? .waitingForOwner : .approving
        case .depositSubmitted: return .submitted
        case .depositConfirmed: return .waitingConfirmations
        case .done:
            if transfer.direction == .incoming { return .receivedOnSora }
            return transfer.alreadyReceived ? .alreadyClaimed : .claimed
        case .failed: return .failed
        }
    }
}

/// The transfers of one SORA account, in a file in Application Support.
///
/// The file must outlive app updates and must never be the reason a transfer
/// disappears: a record this build cannot read (written by a newer build, or
/// damaged) is kept as a JSON value and written back; a file that is not JSON at
/// all is set aside under another name, never deleted.
final class HashiBridgeStore {
    enum StoreError: Error, Equatable {
        /// Another transfer already owns this SORA extrinsic, bridge request or Ethereum transaction.
        case duplicate(String)
        /// The record was saved by someone else since this copy was read.
        case stale
        /// A file or record cannot be read or updated unambiguously.
        case unreadable(String)
    }

    private let directory: URL
    /// One lock per folder for every store in the app: two screens' stores never
    /// interleave a read, the revision check and the write.
    private let lock: NSLock
    private static let locksLock = NSLock()
    private static var locks: [String: NSLock] = [:]

    private static func sharedLock(for directory: URL) -> NSLock {
        locksLock.lock()
        defer { locksLock.unlock() }
        let key = directory.standardizedFileURL.path
        if let lock = locks[key] { return lock }
        let lock = NSLock()
        locks[key] = lock
        return lock
    }
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static let maximumKept = 200

    init(directory: URL? = nil) throws {
        if let directory {
            self.directory = directory
        } else {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            self.directory = support.appendingPathComponent("HashiBridge", isDirectory: true)
        }
        lock = Self.sharedLock(for: self.directory)
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    func fileURL(account: String) -> URL {
        let safe = account.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
        return directory.appendingPathComponent("transfers-\(String(String.UnicodeScalarView(safe))).json")
    }

    func transfers(account: String) throws -> [HashiBridgeTransfer] {
        lock.lock()
        defer { lock.unlock() }
        return try loadUnlocked(account: account).transfers
    }

    /// Every transfer of `account`, for a decision that must not miss one (removing the account): a file that is
    /// not a list, or a row that cannot be read, throws `unreadable` instead of being set aside or passed over.
    func everyTransfer(account: String) throws -> [HashiBridgeTransfer] {
        lock.lock()
        defer { lock.unlock() }
        return try everyTransferUnlocked(account: account)
    }

    private func everyTransferUnlocked(account: String) throws -> [HashiBridgeTransfer] {
        let url = fileURL(account: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            throw StoreError.unreadable(url.lastPathComponent)
        }
        return try rows.map { row in
            guard JSONSerialization.isValidJSONObject(row), let rowData = try? JSONSerialization.data(withJSONObject: row),
                  let transfer = try? decoder.decode(HashiBridgeTransfer.self, from: rowData), transfer.soraAccount == account else {
                throw StoreError.unreadable(url.lastPathComponent)
            }
            return transfer
        }
    }

    /// Deletes a removed account's file, only when every row in it can be read and is finished; any doubt keeps
    /// it. An account that stays may have the same Ethereum account, and chooses its nonce from this file until
    /// the nodes know the last send. A file that was set aside is never touched.
    @discardableResult
    func removeFinished(account: String, othersRemain: Bool, now: Date = Date()) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let url = fileURL(account: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        guard try everyTransferUnlocked(account: account).allSatisfy({
            Self.isRemovable(isTerminal: $0.state.isTerminal, updatedAt: $0.updatedAt, othersRemain: othersRemain, now: now)
        }) else { return false }
        try FileManager.default.removeItem(at: url)
        return true
    }

    static func isRemovable(isTerminal: Bool, updatedAt: Date, othersRemain: Bool, now: Date) -> Bool {
        isTerminal && (!othersRemain || now.timeIntervalSince(updatedAt) >= setAsideHold)
    }

    func transfer(id: UUID, account: String) throws -> HashiBridgeTransfer? {
        try transfers(account: account).first { $0.id == id }
    }

    /// Every transfer made with one in-app Ethereum account, whichever SORA account's file it
    /// is in. Two SORA accounts made from the same phrase (another key type or derivation
    /// path) have the same Ethereum account, so they share its nonces: the choice of a nonce
    /// must see the sends of both. Fails closed: a file, or a record, that may hold this
    /// account's sends and cannot be read stops the caller (`unreadable`), so no nonce is chosen
    /// without it. What cannot be this account's (another address, nothing that names it) is passed over.
    ///
    /// A file that was set aside as unreadable (`loadUnlocked`) may hold a send of this account that no node has
    /// seen yet. For `setAsideHold` after it was set aside, such a file naming this account stops the caller too;
    /// after that, a send it held is either known to the nodes (their pending count covers its nonce) or gone.
    func transfers(ethereumAccount: String, now: Date = Date()) throws -> [HashiBridgeTransfer] {
        lock.lock()
        defer { lock.unlock() }
        let wanted = ethereumAccount.lowercased()
        var result: [HashiBridgeTransfer] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        where name.hasPrefix("transfers-") && name.hasSuffix(".json") {
            if let setAside = Self.setAsideTime(of: name) {
                guard now.timeIntervalSince(setAside) < Self.setAsideHold,
                      let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { continue }
                if String(decoding: data, as: UTF8.self).lowercased().contains(String(wanted.dropFirst(2))) {
                    throw StoreError.unreadable(name)
                }
                continue
            }
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
                // Not a list: if it names this account at all, its sends may be in it.
                let text = String(decoding: data, as: UTF8.self).lowercased()
                if text.contains(String(wanted.dropFirst(2))) { throw StoreError.unreadable(name) }
                continue
            }
            for row in rows {
                guard JSONSerialization.isValidJSONObject(row), let rowData = try? JSONSerialization.data(withJSONObject: row),
                      let transfer = try? decoder.decode(HashiBridgeTransfer.self, from: rowData) else {
                    // A record this build cannot read (written by a newer one, or damaged) that is this
                    // account's may hold a nonce.
                    if ((row as? [String: Any])?["ethereumAccount"] as? String)?.lowercased() == wanted {
                        throw StoreError.unreadable(name)
                    }
                    continue
                }
                guard transfer.ethereumAccount.lowercased() == wanted,
                      fileURL(account: transfer.soraAccount).lastPathComponent == name else { continue }
                result.append(transfer)
            }
        }
        return result
    }

    /// How long a file set aside as unreadable keeps this Ethereum account from choosing a nonce.
    static let setAsideHold: TimeInterval = HashiBridgeContract.refusedReleaseSeconds

    /// When a file was set aside (`transfers-<account>.unreadable-<seconds>.json`); nil for an ordinary file.
    static func setAsideTime(of name: String) -> Date? {
        guard let marker = name.range(of: ".unreadable-"), name.hasSuffix(".json"),
              let seconds = TimeInterval(name[marker.upperBound...].dropLast(".json".count)) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Inserts, or replaces the record with the same id, and returns what was
    /// saved. A hash that another transfer already owns is refused (one
    /// request, one record), and so is a copy older than the saved one (two
    /// writers never overwrite each other's step).
    @discardableResult
    func put(_ transfer: HashiBridgeTransfer) throws -> HashiBridgeTransfer {
        lock.lock()
        defer { lock.unlock() }
        let loaded = try loadUnlocked(account: transfer.soraAccount)
        var all = loaded.transfers
        let identities = transfer.identities
        if let clash = all.first(where: { $0.id != transfer.id && !$0.identities.isDisjoint(with: identities) }) {
            throw StoreError.duplicate(clash.id.uuidString)
        }
        var saved = transfer
        if let index = all.firstIndex(where: { $0.id == transfer.id }) {
            guard !all[(index + 1)...].contains(where: { $0.id == transfer.id }) else {
                throw StoreError.unreadable(fileURL(account: transfer.soraAccount).lastPathComponent)
            }
            guard all[index].revision == transfer.revision else { throw StoreError.stale }
            guard saved.revision < Int.max else {
                throw StoreError.unreadable(fileURL(account: transfer.soraAccount).lastPathComponent)
            }
            saved.revision += 1
            all[index] = saved
        } else {
            all.insert(saved, at: 0)
        }
        // The limit is soft. Keep the saved row even when every other row is pending.
        while all.count > Self.maximumKept,
              let index = all.lastIndex(where: { $0.id != saved.id && $0.state.isTerminal }) {
            all.remove(at: index)
        }
        var objects: [Any] = []
        // What is returned is the record exactly as it reads back from the file (dates are kept to
        // the second), so a copy in hand always equals the saved one.
        var stored: HashiBridgeTransfer?
        for item in all.sorted(by: { $0.createdAt > $1.createdAt }) {
            let encoded = try encoder.encode(item)
            if item.id == saved.id { stored = try decoder.decode(HashiBridgeTransfer.self, from: encoded) }
            objects.append(try JSONSerialization.jsonObject(with: encoded))
        }
        guard let stored else {
            throw StoreError.unreadable(fileURL(account: transfer.soraAccount).lastPathComponent)
        }
        objects.append(contentsOf: loaded.unread)
        let data = try JSONSerialization.data(withJSONObject: objects, options: [.sortedKeys])
        try data.write(to: fileURL(account: transfer.soraAccount),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return stored
    }

    private func loadUnlocked(account: String) throws -> (transfers: [HashiBridgeTransfer], unread: [Any]) {
        let url = fileURL(account: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], []) }
        let data = try Data(contentsOf: url)
        guard let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
            // Not a list at all: keep it under another name and start a new file.
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: url, to: aside)
            return ([], [])
        }
        var transfers: [HashiBridgeTransfer] = []
        var unread: [Any] = []
        for row in rows {
            if JSONSerialization.isValidJSONObject(row), let rowData = try? JSONSerialization.data(withJSONObject: row),
               let transfer = try? decoder.decode(HashiBridgeTransfer.self, from: rowData), transfer.soraAccount == account {
                transfers.append(transfer)
            } else {
                unread.append(row)
            }
        }
        return (transfers, unread)
    }
}
