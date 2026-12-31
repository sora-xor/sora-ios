// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation
import IrohaCrypto
import NexusTransferCodec

/// Faucet claims use only a public receive address. The pending hash is saved
/// before dispatch so reopening the screen checks that claim instead of minting
/// again after a lost response.
protocol TairaFaucetServing: Sendable {
    func hasPending(account: String) async throws -> Bool
    func request(
        account: NetworkAccount,
        configuration: NexusNetworkConfiguration,
        contextIsCurrent: @escaping @Sendable () async -> Bool,
        progress: @escaping @Sendable (TairaFaucetService.Phase) async -> Void
    ) async throws -> TairaFaucetClient.Outcome
}

actor TairaFaucetService: TairaFaucetServing {
    static let shared = TairaFaucetService()

    enum Phase { case preparing, submitting, checking }
    enum Failure: Error { case busy, wrongAccount, unreadableRequest }

    struct PendingClaim: Codable, Equatable {
        let network: String
        let account: String
        let transactionHash: String
        let amount: String
        /// Unix milliseconds after which no block can take the claim. Records saved by earlier versions lack it.
        var expiresAt: UInt64?
    }

    private let client: TairaFaucetClient
    private let admission: TairaKeyAdmission
    private let directory: URL?
    private let checkTimeout: TimeInterval
    private var active: Set<String> = []

    init(client: TairaFaucetClient? = nil, directory: URL? = nil, admission: TairaKeyAdmission = TairaKeyAdmission(),
         checkTimeout: TimeInterval = 45) {
        self.admission = admission
        self.checkTimeout = checkTimeout
        self.client = client ?? TairaFaucetClient(scrypt: { nonce, salt, cost, blockSize, parallelism in
            try Self.scrypt(nonce, salt, cost, blockSize, parallelism)
        })
        self.directory = directory ?? FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first?.appendingPathComponent("SORA/TairaFaucet", isDirectory: true)
    }

    /// scrypt with N = `cost`, r = `blockSize` and p = `parallelism`.
    nonisolated static func scrypt(
        _ nonce: Data, _ salt: Data, _ cost: UInt64, _ blockSize: UInt32, _ parallelism: UInt32
    ) throws -> Data {
        try autoreleasepool {
            try IRScryptKeyDeriviation().deriveKey(
                from: nonce, salt: salt, scryptN: UInt(cost),
                scryptP: UInt(parallelism), scryptR: UInt(blockSize), length: 32
            )
        }
    }

    nonisolated static func validatedPublicKey(
        account: NetworkAccount, configuration: NexusNetworkConfiguration
    ) throws -> Data {
        guard account.networkId == .taira, configuration.networkId == .taira,
              configuration.isLive, configuration.satisfiesCurrentTairaContract else {
            throw Failure.wrongAccount
        }
        let address = try IrohaAddressCodec.parse(
            account.address, expectedDiscriminant: configuration.i105Discriminant
        )
        guard address.algorithm == account.nexusAlgorithm,
              try IrohaAddressCodec.encode(publicKey: account.publicKey,
                                           chainDiscriminant: configuration.i105Discriminant) == account.address else {
            throw Failure.wrongAccount
        }
        return account.publicKey
    }

    func hasPending(account: String) throws -> Bool {
        if active.contains(account) { return true }
        return try load(account: account) != nil
    }

    func request(
        account: NetworkAccount,
        configuration: NexusNetworkConfiguration,
        contextIsCurrent: @escaping @Sendable () async -> Bool,
        progress: @escaping @Sendable (Phase) async -> Void
    ) async throws -> TairaFaucetClient.Outcome {
        let key = try Self.validatedPublicKey(account: account, configuration: configuration)
        guard active.insert(account.address).inserted else { throw Failure.busy }
        defer { active.remove(account.address) }
        try Task.checkCancellation()
        guard await contextIsCurrent() else { throw Failure.wrongAccount }

        if let pending = try load(account: account.address) {
            await progress(.checking)
            let outcome = try await check(pending)
            finish(outcome, account: account.address)
            return outcome
        }

        await progress(.preparing)
        guard let algorithm = account.nexusAlgorithm else { throw Failure.wrongAccount }
        let signingPolicy = try await admission.require(algorithm)
        let prepared = try await client.prepare(account: account.address, publicKey: key, signingPolicy: signingPolicy)
        // Proof of work may span a policy change. Recheck before journaling.
        try await admission.require(algorithm)
        await progress(.submitting)
        try Task.checkCancellation()
        guard await contextIsCurrent() else { throw Failure.wrongAccount }
        let pending = PendingClaim(network: TairaClient.networkLiteral, account: account.address,
            transactionHash: prepared.transactionHash, amount: prepared.amount, expiresAt: prepared.expiresAt)
        try save(pending)
        let submitted: TairaFaucetClient.Outcome
        do {
            submitted = try await client.submit(prepared)
        } catch {
            // These failures are definitive: cancellation/expiry happen before
            // dispatch, and HTTP 429 rejects the request without accepting it.
            var notSubmitted = error is CancellationError
            if let failure = error as? TairaFaucetClient.Failure {
                switch failure {
                case .expired, .rateLimited: notSubmitted = true
                default: break
                }
            }
            if notSubmitted, let url = try? path(account: account.address) {
                try? FileManager.default.removeItem(at: url)
            }
            throw error
        }
        switch submitted.state {
        case .applied, .rejected, .neverIncluded:
            finish(submitted, account: account.address)
            return submitted
        case .pending:
            await progress(.checking)
            let outcome = try await check(pending)
            finish(outcome, account: account.address)
            return outcome
        }
    }

    private func check(_ pending: PendingClaim) async throws -> TairaFaucetClient.Outcome {
        try await client.resume(transactionHash: pending.transactionHash, amount: pending.amount,
                                expiresAt: pending.expiresAt ?? savedExpiry(account: pending.account), timeout: checkTimeout)
    }

    /// A claim lives 100 seconds and is saved right after it is prepared, so the file's own date gives the expiry
    /// of a record saved without one.
    private func savedExpiry(account: String) -> UInt64? {
        guard let url = try? path(account: account),
              let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              saved.timeIntervalSince1970 > 0 else { return nil }
        return UInt64(saved.timeIntervalSince1970 * 1000) + 100_000
    }

    private func path(account: String) throws -> URL {
        guard let directory else { throw Failure.unreadableRequest }
        let name = SHA256.hash(data: Data((TairaClient.networkLiteral + "\n" + account).utf8))
            .map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json")
    }

    private func load(account: String) throws -> PendingClaim? {
        let url = try path(account: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.count <= IrohaAddressCodec.maximumAddressBytes + 1024,
              let pending = try? JSONDecoder().decode(PendingClaim.self, from: data),
              pending.network == TairaClient.networkLiteral, pending.account == account,
              pending.amount == TairaFaucetClient.amount,
              pending.transactionHash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw Failure.unreadableRequest
        }
        return pending
    }

    private func save(_ pending: PendingClaim) throws {
        let url = try path(account: pending.account)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(pending).write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func finish(_ outcome: TairaFaucetClient.Outcome, account: String) {
        switch outcome.state {
        case .pending: break
        case .applied, .rejected, .neverIncluded:
            if let url = try? path(account: account) { try? FileManager.default.removeItem(at: url) }
        }
    }
}
