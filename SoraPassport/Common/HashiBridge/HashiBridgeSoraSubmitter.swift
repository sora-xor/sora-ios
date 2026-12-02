// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SoraKeystore
import SSFUtils

enum HashiBridgeRPC {
    static let getRegisteredAssets = "ethBridge_getRegisteredAssets"
    static let getApprovedRequests = "ethBridge_getApprovedRequests"
    static let getRequests = "ethBridge_getRequests"
    static let getAccountRequests = "ethBridge_getAccountRequests"
    static let dryRun = "system_dryRun"
}

enum HashiBridgeSoraSubmission: Equatable {
    case sent(hash: String)
    /// The node may have taken the transfer; look for it by this hash.
    case unknown(hash: String)
    /// Nothing reached the network.
    case notSent(reason: String)
}

struct HashiBridgeEra: Equatable {
    let start: Int
    let endExclusive: Int
}

/// A signed `transferToSidechain` that passed its dry run and has not been sent.
final class HashiBridgePreparedTransfer {
    let fee: BigUInt
    /// The extrinsic hash, known before anything is sent.
    let hash: String
    /// The blocks the signed extrinsic can enter.
    let era: HashiBridgeEra?
    fileprivate let prepared: PreparedExtrinsicSubmission?
    fileprivate let rawFee: String

    init(fee: BigUInt, hash: String, era: HashiBridgeEra?, prepared: PreparedExtrinsicSubmission?, rawFee: String) {
        self.fee = fee
        self.hash = hash
        self.era = era
        self.prepared = prepared
        self.rawFee = rawFee
    }

    func discard() { prepared?.discard() }
}

/// A transfer that was signed, and whose bytes a SORA node has seen (its fee query, its dry run), that is
/// not sent: the dry run refused it, or the node gave no usable answer. `reason` is why; the hash and era
/// let the transfer be tracked, since a node that keeps the bytes could still send them until the era ends.
struct HashiBridgeWithheldSubmission: Error {
    let hash: String
    let era: HashiBridgeEra?
    let reason: Error
}

protocol HashiBridgeSoraSubmitting: AnyObject {
    func estimateFee(assetId: String, to: EthereumAddress, amount: BigUInt) async throws -> BigUInt
    /// Signs (the owner has already confirmed with PIN or biometrics), then asks the node for the fee and a
    /// dry run of those exact bytes; nothing is sent.
    ///
    /// `signed` is called once, with the signed transfer's hash and era, after signing and before any node
    /// sees the signed bytes: the caller saves its record there. If it throws, the bytes are dropped unseen
    /// and its error comes back as it is. A failure after that (the fee, the dry run, no answer) comes as
    /// `HashiBridgeWithheldSubmission`, with the same hash and era: the node has seen the bytes.
    func prepareAndDryRun(assetId: String, to: EthereumAddress, amount: BigUInt,
                          signed: (_ hash: String, _ era: HashiBridgeEra?) throws -> Void) async throws -> HashiBridgePreparedTransfer
    func submit(_ prepared: HashiBridgePreparedTransfer) async -> HashiBridgeSoraSubmission
    func era(of extrinsicHash: String) -> HashiBridgeEra?
}

/// `transferToSidechain` through the app's own extrinsic service: the
/// reviewed runtime checks, the identity-checked SORA signer and the
/// pending-submission journal, plus `system_dryRun` of the exact signed bytes.
final class HashiBridgeExtrinsicSubmitter: HashiBridgeSoraSubmitting {
    private let service: ExtrinsicService
    private let signer: SigningWrapper
    private let reader: HashiBridgeSoraRPC
    private let pendingStore: Sora2PendingSubmissionStore?

    init(account: AccountItem, engine: JSONRPCEngine, runtime: RuntimeCodingServiceProtocol,
         keystore: KeystoreProtocol = Keychain(), pendingStore: Sora2PendingSubmissionStore? = try? Sora2PendingSubmissionStore()) {
        service = ExtrinsicService(address: account.address, cryptoType: account.cryptoType, runtimeRegistry: runtime,
                                   engine: engine, operationManager: OperationManagerFacade.sharedManager)
        signer = SigningWrapper(keystore: keystore, account: account)
        reader = HashiBridgeSoraRPC(engine: engine, runtime: runtime)
        self.pendingStore = pendingStore
    }

    private static func closure(assetId: String, to: EthereumAddress, amount: BigUInt) -> ExtrinsicBuilderClosure {
        { builder in
            try builder.adding(call: RuntimeCall.ethBridgeTransferToSidechain(assetId: assetId, to: to, amount: amount))
        }
    }

    func estimateFee(assetId: String, to: EthereumAddress, amount: BigUInt) async throws -> BigUInt {
        let closure = Self.closure(assetId: assetId, to: to, amount: amount)
        return try await withCheckedThrowingContinuation { continuation in
            service.estimateFee(closure, runningIn: .global()) { result in
                switch result {
                case let .success(fee):
                    guard let value = BigUInt(fee) else {
                        continuation.resume(throwing: HashiBridgeError.malformedResponse("fee"))
                        return
                    }
                    continuation.resume(returning: value)
                case let .failure(error):
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func prepareAndDryRun(assetId: String, to: EthereumAddress, amount: BigUInt,
                          signed: (_ hash: String, _ era: HashiBridgeEra?) throws -> Void) async throws -> HashiBridgePreparedTransfer {
        let closure = Self.closure(assetId: assetId, to: to, amount: amount)
        // Built and signed without touching the transport (the same reviewed builder, runtime checks and signer
        // as a signed fee query): the hash and era are known, and saved by the caller, before a node sees the bytes.
        let prepared: PreparedExtrinsicSubmission = try await withCheckedThrowingContinuation { continuation in
            service.prepare(closure, signer: signer, runningIn: .global()) { continuation.resume(with: $0) }
        }
        let hash = Sora2PendingSubmissionStore.normalizedHash(prepared.hash) ?? prepared.hash
        let era = prepared.recoveryContext.map {
            HashiBridgeEra(start: $0.eraBirthBlock, endExclusive: $0.eraDeathBlockExclusive)
        }
        do {
            try signed(hash, era)
        } catch {
            prepared.discard()
            throw error
        }
        do {
            let hex = try prepared.hexForPreflight()
            // The fee of these exact bytes, as the signed fee query read it.
            let details: InclusionFeeInfo = try await reader.call(RPCMethod.feeDetails, [hex])
            let rawFee = details.fee
            guard let fee = BigUInt(rawFee), fee > 0 else { throw HashiBridgeError.malformedResponse("fee") }
            let result: String = try await reader.call(HashiBridgeRPC.dryRun, [hex])
            _ = try? await reader.coderFactory()
            let outcome = try HashiBridgeDryRun.decode(result, moduleName: { reader.moduleName($0) },
                                                       moduleError: { reader.moduleError($0, $1) })
            if let refusal = HashiBridgeDryRun.error(for: outcome) { throw refusal }
            return HashiBridgePreparedTransfer(fee: fee, hash: hash, era: era, prepared: prepared, rawFee: rawFee)
        } catch {
            prepared.discard()
            // The node has seen these signed bytes (fee query, dry run): the caller tracks them by their hash.
            throw HashiBridgeWithheldSubmission(hash: hash, era: era, reason: error)
        }
    }

    func submit(_ prepared: HashiBridgePreparedTransfer) async -> HashiBridgeSoraSubmission {
        guard let submission = prepared.prepared else { return .notSent(reason: "notSent") }
        let localHash = Sora2PendingSubmissionStore.normalizedHash(submission.hash) ?? submission.hash
        return await withCheckedContinuation { continuation in
            _ = service.submitPrepared(submission, retainingTransportWitness: false, expectedRawFee: prepared.rawFee,
                                       preTransportValidation: {}, runningIn: .global()) { result in
                switch result {
                case let .success(hash):
                    continuation.resume(returning: .sent(hash: Sora2PendingSubmissionStore.normalizedHash(hash) ?? localHash))
                case let .failure(error):
                    if case PreparedExtrinsicTransportError.failedBeforeTransport = error {
                        continuation.resume(returning: .notSent(reason: Self.reason(error)))
                    } else {
                        continuation.resume(returning: .unknown(hash: localHash))
                    }
                }
            }
        }
    }

    func era(of extrinsicHash: String) -> HashiBridgeEra? {
        guard let normalized = Sora2PendingSubmissionStore.normalizedHash(extrinsicHash),
              let entry = try? pendingStore?.all().first(where: { $0.extrinsicHash == normalized }),
              let context = entry.recoveryContext else {
            return nil
        }
        return HashiBridgeEra(start: context.eraBirthBlock, endExclusive: context.eraDeathBlockExclusive)
    }

    static func reason(_ error: Error) -> String {
        if case let PreparedExtrinsicTransportError.failedBeforeTransport(inner) = error {
            return reason(inner)
        }
        if let message = Sora2BoundedHTTPJSONRPCError.signingRouteUserMessage(for: error) { return message }
        if let local = (error as? LocalizedError)?.errorDescription { return local }
        return "notSent"
    }
}
