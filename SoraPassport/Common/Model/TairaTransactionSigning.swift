// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import NexusTransferCodec

/// Taira's current protocol is encoded locally. Only public transaction data
/// and signatures leave the wallet; key access uses the existing identity-
/// checked, scoped wallet signing provider.
actor TairaTransactionSigner: NexusTransactionSigning {
    private let client: TairaClient
    private let admission: TairaKeyAdmission
    private let signMessage: (Data, IrohaConnectWalletContext) throws -> Data
    private var cached: [(request: NexusTransferRequest, draft: TairaClient.Draft, quote: TairaClient.Quote?)] = []

    init(
        client: TairaClient = TairaClient(session: NexusToriiClient.productionSession),
        admission: TairaKeyAdmission = TairaKeyAdmission(),
        signMessage: @escaping (Data, IrohaConnectWalletContext) throws -> Data = {
            try IrohaConnectWalletProvider().sign($0, context: $1)
        }
    ) {
        self.client = client
        self.admission = admission
        self.signMessage = signMessage
    }

    nonisolated func isQualified(for configuration: NexusNetworkConfiguration) -> Bool {
        configuration.networkId == .taira && configuration.isLive && configuration.satisfiesCurrentTairaContract
    }

    func quoteTransfer(_ request: NexusTransferRequest, assetDefinitionID: String,
                       configuration: NexusNetworkConfiguration) async throws -> NexusTransferFeeQuote {
        guard isQualified(for: configuration), request.networkId == .taira,
              assetDefinitionID == TairaClient.xorDefinition else { throw NexusToriiError.wrongWalletOrNetwork }
        let (sender, receiver) = try algorithms(of: request, configuration: configuration)
        guard let key = NexusPublicKey(request.senderPublicKey, sender),
              try IrohaAddressCodec.encode(key, chainDiscriminant: configuration.i105Discriminant) == request.sender,
              let recipient = try IrohaAddressCodec.parse(request.receiver, expectedDiscriminant: configuration.i105Discriminant).accountID else {
            throw NexusToriiError.wrongWalletOrNetwork
        }
        let policy = try await currentPolicy(for: request, sender: sender, receiver: receiver)
        let context = IrohaConnectWalletContext(walletId: request.walletId, networkId: request.networkId,
                                              accountId: request.sender, publicKey: key.bytes)
        cached.removeAll { (try? $0.draft.requireFresh()) == nil }
        let draft: TairaClient.Draft
        if let prior = cached.first(where: { $0.request == request }) {
            draft = prior.draft
        } else {
            draft = try TairaClient.Draft(authority: request.sender,
                authorityKey: key, recipient: recipient, amount: request.amount.rawValue, policy: policy)
            if cached.count >= 8 { cached.removeFirst() }
            cached.append((request, draft, nil))
        }
        let result = try await client.quote(draft) { try signMessage($0, context) }
        guard let index = cached.firstIndex(where: { $0.request == request && $0.draft.createdAt == draft.createdAt && $0.draft.nonce == draft.nonce }) else {
            throw NexusToriiError.quoteChanged
        }
        cached[index].quote = result
        return try quoteModel(result, request: request, asset: assetDefinitionID)
    }

    func signTransfer(_ request: NexusTransferRequest, assetDefinitionID: String, quote: NexusTransferFeeQuote,
                      configuration: NexusNetworkConfiguration) async throws -> NexusSignedTransaction {
        guard isQualified(for: configuration), assetDefinitionID == TairaClient.xorDefinition,
              let entry = cached.first(where: { $0.request == request }), let result = entry.quote,
              try quoteModel(result, request: request, asset: assetDefinitionID) == quote else {
            throw NexusToriiError.quoteChanged
        }
        try await revalidateAdmission(request, configuration: configuration)
        guard cached.contains(where: { $0.request == request && $0.quote?.identity == result.identity }) else {
            throw NexusToriiError.quoteChanged
        }
        try entry.draft.requireFresh()
        let context = IrohaConnectWalletContext(walletId: request.walletId, networkId: request.networkId,
            accountId: request.sender, publicKey: entry.draft.authorityKey.bytes)
        let signature = try signMessage(NexusTransferCodec.signingMessage(result.payload), context)
        let signed = try NexusTransferCodec.envelope(payload: result.payload, signature: signature, key: entry.draft.authorityKey)
        cached.removeAll { $0.request == request }
        return NexusSignedTransaction(payload: signed, pipelineHash: NexusTransferCodec.transactionHash(result.payload).map { String(format: "%02x", $0) }.joined())
    }

    func revalidateAdmission(_ request: NexusTransferRequest,
                             configuration: NexusNetworkConfiguration) async throws {
        guard isQualified(for: configuration), request.networkId == .taira else {
            throw NexusToriiError.wrongWalletOrNetwork
        }
        let (sender, receiver) = try algorithms(of: request, configuration: configuration)
        _ = try await currentPolicy(for: request, sender: sender, receiver: receiver)
    }

    /// An address names its curve, so the policy also covers a recipient whose key is not known.
    private func algorithms(of request: NexusTransferRequest, configuration: NexusNetworkConfiguration) throws
        -> (sender: NexusKeyAlgorithm, receiver: NexusKeyAlgorithm) {
        func algorithm(_ address: String) throws -> NexusKeyAlgorithm {
            guard let algorithm = try IrohaAddressCodec.parse(address, expectedDiscriminant: configuration.i105Discriminant).algorithm else {
                throw IrohaAddressError(code: .unknownCurve)
            }
            return algorithm
        }
        return (try algorithm(request.sender), try algorithm(request.receiver))
    }

    private func currentPolicy(for request: NexusTransferRequest,
                               sender: NexusKeyAlgorithm, receiver: NexusKeyAlgorithm) async throws -> TairaSigningPolicy {
        do {
            return try await admission.require(sender, receiver)
        } catch {
            // A withdrawn or unverifiable policy invalidates the review. Even
            // if support returns, require a new quote before signing.
            cached.removeAll { $0.request == request }
            throw error
        }
    }

    private func quoteModel(_ result: TairaClient.Quote, request: NexusTransferRequest, asset: String) throws -> NexusTransferFeeQuote {
        var units = BigInt(0)
        for maximum in result.maxima {
            guard let decimal = NexusExactDecimal(maximum), decimal.unscaled >= 0, decimal.scale <= 9 else { throw NexusToriiError.invalidResponse }
            units += decimal.unscaled * BigInt(10).power(9 - decimal.scale)
        }
        let digits = String(units)
        let padded = String(repeating: "0", count: max(0, 10 - digits.count)) + digits
        let cut = padded.index(padded.endIndex, offsetBy: -9)
        var total = String(padded[..<cut]) + "." + String(padded[cut...])
        while total.last == "0" { total.removeLast() }
        if total.last == "." { total.removeLast() }
        return NexusTransferFeeQuote(networkId: .taira, authority: request.sender, receiver: request.receiver,
            assetDefinitionId: asset, amount: request.amount, fee: try PIQuantity(total),
            quoteIdentity: result.identity, validUntilBlock: nil)
    }
}

/// HTTPS Torii confirmation policy for the public testnet. This reader binds
/// the response to Taira's genesis and a fresh challenge; it does not claim
/// independent cryptographic consensus verification or enable production.
struct TairaToriiConfirmationReader: NexusFinalityReading {
    let client: TairaClient
    init(client: TairaClient = TairaClient(session: NexusToriiClient.productionSession)) { self.client = client }
    func isQualified(for configuration: NexusNetworkConfiguration) -> Bool {
        configuration.networkId == .taira && configuration.isLive && configuration.satisfiesCurrentTairaContract
    }
    func finalizedCheckpoint(for configuration: NexusNetworkConfiguration) async throws -> NexusFinalityCheckpoint {
        guard isQualified(for: configuration) else { throw NexusToriiError.finalizedHeadUnavailable }
        let checkpoint = try await client.checkpoint()
        return NexusFinalityCheckpoint(networkId: .taira, chainId: configuration.chainId,
            finalizedBlockHeight: checkpoint.height, finalizedBlockHash: checkpoint.hash)
    }
}
