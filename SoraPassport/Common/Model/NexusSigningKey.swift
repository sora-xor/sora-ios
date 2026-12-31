// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation
import NexusTransferCodec

extension NexusKeyAlgorithm {
    /// Local derivation format, independent of the signature and address tags.
    /// Version 1 is the original, unmodified SLIP-0010 account.
    var derivationVersion: Int {
        switch self {
        case .ed25519: return 1
        case .secp256k1: return 2
        case .mlDSA65: return 65
        case .mlDSA87: return 87
        default: return 100 + Int(rawValue)
        }
    }

    init?(derivationVersion: Int) {
        guard let algorithm = Self.allCases.first(where: { $0.derivationVersion == derivationVersion }) else { return nil }
        self = algorithm
    }

    func path(in profile: NexusDerivationProfile) -> String {
        self == .ed25519 ? profile.derivationPath : "\(profile.derivationPath)/\(rawValue)'"
    }

    /// Iroha's keypair_from_seed, applied to a separate hardened child for
    /// each suite. CryptoKit imports the resulting FIPS 204 seed directly. The
    /// signing library takes the child itself.
    func signingSeed(from child: Data) throws -> Data {
        guard child.count == 32, child.contains(where: { $0 != 0 }) else {
            throw WalletNetworkMigrationError.invalidPrivateKey
        }
        guard isPostQuantum, !usesSigningLibrary else { return child }
        let info = self == .mlDSA65 ? "iroha:ml-dsa:fips204:keypair" : "iroha:ml-dsa-87:fips204:keypair"
        let seed = HKDF<SHA512>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: child),
            salt: Data("iroha:ml-dsa:keygen:v1".utf8),
            info: Data(info.utf8), outputByteCount: 32
        )
        return seed.withUnsafeBytes { Data($0) }
    }

    func publicKey(seed: Data) throws -> Data {
        switch self {
        case .ed25519:
            return try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        case .secp256k1:
            guard seed.count == 32 else { throw WalletNetworkMigrationError.invalidPrivateKey }
            return try seed.withUnsafeBytes { bytes in
                try HashiBridgeOwnedKeys.publicKey(of: bytes.bindMemory(to: UInt8.self).baseAddress!).compressed
            }
        case .mlDSA65:
            if #available(iOS 26, *) {
                return try MLDSA65.PrivateKey(seedRepresentation: seed, publicKey: nil).publicKey.rawRepresentation
            }
        case .mlDSA87:
            if #available(iOS 26, *) {
                return try MLDSA87.PrivateKey(seedRepresentation: seed, publicKey: nil).publicKey.rawRepresentation
            }
        default:
            break
        }
        return try NexusSigningLibrary.publicKey(self, secret: seed)
    }

    func sign(_ message: Data, seed: Data, publicKey: Data) throws -> Data {
        let signature: Data
        switch self {
        case .ed25519:
            signature = try Curve25519.Signing.PrivateKey(rawRepresentation: seed).signature(for: message)
        case .secp256k1:
            signature = try HashiBridgeOwnedKeys.sign(hash: Data(SHA256.hash(data: message)), privateKey: seed).rs
        case .mlDSA65:
            if #available(iOS 26, *) {
                signature = try MLDSA65.PrivateKey(seedRepresentation: seed, publicKey: nil).signature(for: message)
            } else {
                signature = try NexusSigningLibrary.sign(message, self, secret: seed)
            }
        case .mlDSA87:
            if #available(iOS 26, *) {
                signature = try MLDSA87.PrivateKey(seedRepresentation: seed, publicKey: nil).signature(for: message)
            } else {
                signature = try NexusSigningLibrary.sign(message, self, secret: seed)
            }
        default:
            signature = try NexusSigningLibrary.sign(message, self, secret: seed)
        }
        guard verifies(signature, for: message, publicKey: publicKey) else {
            throw WalletNetworkMigrationError.invalidPrivateKey
        }
        return signature
    }
}

extension NetworkAccount {
    /// Several algorithms share one key size, so only the saved derivation names the algorithm.
    var nexusAlgorithm: NexusKeyAlgorithm? {
        guard networkId != .sora2,
              let algorithm = NexusKeyAlgorithm(derivationVersion: derivationVersion),
              publicKey.count == algorithm.publicKeySize else { return nil }
        return algorithm
    }

    var nexusKey: NexusPublicKey? { nexusAlgorithm.flatMap { NexusPublicKey(publicKey, $0) } }
}

enum NexusKeyChangeError: Error {
    case unavailable, pending
}

/// Fetch a fresh policy before each sensitive operation. Only MCP schema
/// discovery is cached. Failed reads never grant an additional algorithm.
struct TairaKeyAdmission: Sendable {
    enum Failure: LocalizedError {
        case notAdmitted(NexusKeyAlgorithm)
        case unavailable

        var errorDescription: String? {
            switch self {
            case let .notAdmitted(algorithm):
                return WalletUX.format("Taira does not currently accept %@.", algorithm.name)
            case .unavailable:
                return WalletUX.text("Couldn’t verify Taira’s signing policy. Check your connection and try again.")
            }
        }
    }

    var load: @Sendable () async throws -> TairaSigningPolicy = {
        try await NexusToriiClient().signingPolicy()
    }

    @discardableResult
    func require(_ algorithms: NexusKeyAlgorithm...) async throws -> TairaSigningPolicy {
        guard algorithms.contains(where: { !TairaSigningPolicy.baseline.allows($0) }) else { return .baseline }
        let current: TairaSigningPolicy
        do {
            current = try await load()
        } catch {
            try Task.checkCancellation()
            throw Failure.unavailable
        }
        try Task.checkCancellation()
        for algorithm in algorithms where !current.allows(algorithm) {
            throw Failure.notAdmitted(algorithm)
        }
        return current
    }

    /// On retained Taira, the genesis manifest stays in the raw parameters even
    /// after a V1 update. As in StateParameters.crypto_policy, the explicit
    /// policy takes precedence. An invalid V1 must never trigger a fallback.
    static func parse(node: NexusJSONValue, parameters: NexusJSONValue) throws -> TairaSigningPolicy {
        let invalid = NexusToriiError.invalidResponse
        func strings(_ value: NexusJSONValue?) throws -> Set<String> {
            guard let array = value?.arrayValue, !array.isEmpty, array.count <= 256 else { throw invalid }
            var result = Set<String>()
            for item in array {
                guard case let .string(name) = item, !name.isEmpty, name.utf8.count <= 128,
                      name == name.trimmingCharacters(in: .whitespacesAndNewlines),
                      result.insert(name).inserted else { throw invalid }
            }
            return result
        }
        func curves(_ value: NexusJSONValue?) throws -> Set<UInt8> {
            guard let array = value?.arrayValue, !array.isEmpty, array.count <= 256 else { throw invalid }
            var result = Set<UInt8>()
            for item in array {
                guard case let .number(raw) = item, let id = UInt8(raw), id != 0, String(id) == raw,
                      result.insert(id).inserted else { throw invalid }
            }
            return result
        }
        let modern = "crypto_admission_policy_v1"
        let legacy = "crypto_manifest_meta"
        guard let crypto = node.objectValue?["crypto"]?.objectValue,
              let custom = parameters.objectValue?["custom"]?.objectValue else { throw invalid }
        let id = custom[modern] == nil ? legacy : modern
        guard let entry = custom[id]?.objectValue, entry["id"] == .string(id),
              let policy = entry["payload"]?.objectValue,
              id != modern || Set(policy.keys) == ["allowed_algorithms"] else { throw invalid }
        let field = id == modern ? "allowed_algorithms" : "allowed_signing"
        let allowed = try strings(policy[field])
        if id == modern {
            // V1 is a strictly ordered subset of Iroha's canonical tag registry.
            let registry = NexusKeyAlgorithm.allCases.sorted { $0.rawValue < $1.rawValue }.map(\.signingName)
            let canonical = registry.filter(allowed.contains).map(NexusJSONValue.string)
            guard policy[field] == .array(canonical) else { throw invalid }
        }
        return try TairaSigningPolicy(
            nodeSigning: strings(crypto["sm"]?.objectValue?["allowed_signing"]),
            nodeCurves: curves(crypto["curves"]?.objectValue?["allowed_curve_ids"]),
            chainSigning: allowed,
            chainCurves: id == modern ? nil : curves(policy["allowed_curve_ids"])
        )
    }
}
