// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import secp256k1

/// Single-key profiles admitted by the wallet. Norito algorithm tags and
/// I105 curve IDs are different registries. Never interchange them.
public enum NexusKeyAlgorithm: UInt8, CaseIterable, Sendable {
    case ed25519 = 0
    case secp256k1 = 1
    case mlDSA65 = 4
    case mlDSA87 = 11

    public var publicKeySize: Int {
        switch self {
        case .ed25519: return 32
        case .secp256k1: return 33
        case .mlDSA65: return 1952
        case .mlDSA87: return 2592
        }
    }

    public var signatureSize: Int {
        switch self {
        case .ed25519, .secp256k1: return 64
        case .mlDSA65: return 3309
        case .mlDSA87: return 4627
        }
    }

    /// Each admitted algorithm has a unique raw key width. Only use this
    /// adapter at boundaries where the original tag has been stripped.
    public init?(publicKeySize size: Int) {
        guard let algorithm = Self.allCases.first(where: { $0.publicKeySize == size }) else { return nil }
        self = algorithm
    }

    public var isSupported: Bool {
        if #available(iOS 26, macOS 26, *) { return true }
        return self == .ed25519 || self == .secp256k1
    }

    public var isPostQuantum: Bool {
        self == .mlDSA65 || self == .mlDSA87
    }

    public var signingName: String {
        switch self {
        case .ed25519: return "ed25519"
        case .secp256k1: return "secp256k1"
        case .mlDSA65: return "ml-dsa"
        case .mlDSA87: return "ml-dsa-87"
        }
    }

    public var curveID: UInt8 {
        switch self {
        case .ed25519: return 1
        case .secp256k1: return 4
        case .mlDSA65: return 2
        case .mlDSA87: return 16
        }
    }

    public func accepts(_ publicKey: Data) -> Bool {
        guard publicKey.count == publicKeySize, publicKey.contains(where: { $0 != 0 }) else { return false }
        guard self == .secp256k1 else { return true }
        guard let context = secp256k1_context_create(0x0101) else { return false }
        defer { secp256k1_context_destroy(context) }
        var point = secp256k1_pubkey()
        return secp256k1_ec_pubkey_parse(context, &point, Array(publicKey), publicKeySize) == 1
    }

    /// The network's text form of a public key: multicodec and size as lowercase
    /// hex, the key itself as uppercase hex.
    func text(_ publicKey: Data) -> String {
        let codec: String
        switch self {
        case .ed25519: codec = "ed0120"
        case .secp256k1: codec = "e70121"
        case .mlDSA65: codec = "ee01a00f"
        case .mlDSA87: codec = "9224a014"
        }
        return codec + publicKey.hexadecimal.uppercased()
    }

    static func admitsTairaKey(_ key: Data, policy: TairaSigningPolicy = .baseline) -> Bool {
        guard let algorithm = Self(publicKeySize: key.count), policy.allows(algorithm) else { return false }
        return algorithm.accepts(key)
    }

    public func verifies(_ signature: Data, for message: Data, publicKey: Data) -> Bool {
        guard publicKey.count == publicKeySize, signature.count == signatureSize else { return false }
        switch self {
        case .ed25519:
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
            return key?.isValidSignature(signature, for: message) == true
        case .secp256k1:
            // Iroha uses SHA-256(message) and compact low-S r || s.
            guard let context = secp256k1_context_create(0x0101) else { return false }
            defer { secp256k1_context_destroy(context) }
            var point = secp256k1_pubkey()
            var compact = secp256k1_ecdsa_signature()
            return secp256k1_ec_pubkey_parse(context, &point, Array(publicKey), publicKeySize) == 1 &&
                secp256k1_ecdsa_signature_parse_compact(context, &compact, Array(signature)) == 1 &&
                secp256k1_ecdsa_verify(context, &compact, Array(SHA256.hash(data: message)), &point) == 1
        case .mlDSA65:
            guard #available(iOS 26, macOS 26, *) else { return false }
            let key = try? MLDSA65.PublicKey(rawRepresentation: publicKey)
            return key?.isValidSignature(signature, for: message) == true
        case .mlDSA87:
            guard #available(iOS 26, macOS 26, *) else { return false }
            let key = try? MLDSA87.PublicKey(rawRepresentation: publicKey)
            return key?.isValidSignature(signature, for: message) == true
        }
    }
}

/// Admission is separate from key validity. A retained key remains identifiable
/// after a policy change. Only an observed intersection can extend the baseline.
public struct TairaSigningPolicy: Equatable, Sendable {
    private let algorithms: Set<NexusKeyAlgorithm>
    public static let baseline = TairaSigningPolicy(algorithms: [.ed25519, .secp256k1])

    private init(algorithms: Set<NexusKeyAlgorithm>) { self.algorithms = algorithms }

    public init(nodeSigning: Set<String>, nodeCurves: Set<UInt8>,
                chainSigning: Set<String>, chainCurves: Set<UInt8>?) {
        algorithms = Set(NexusKeyAlgorithm.allCases.filter {
            nodeSigning.contains($0.signingName) && nodeCurves.contains($0.curveID) &&
                chainSigning.contains($0.signingName) && (chainCurves?.contains($0.curveID) ?? true)
        })
    }

    public func allows(_ algorithm: NexusKeyAlgorithm) -> Bool {
        algorithms.contains(algorithm)
    }
}
