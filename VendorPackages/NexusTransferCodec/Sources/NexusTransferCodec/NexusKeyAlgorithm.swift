// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import secp256k1

/// Every signing algorithm of Iroha. The raw values are Norito algorithm tags.
/// I105 curve IDs are a different registry. Never interchange them.
public enum NexusKeyAlgorithm: UInt8, CaseIterable, Sendable {
    // The order in which people choose. The tags are not in order.
    case ed25519 = 0
    case secp256k1 = 1
    case mlDSA65 = 4
    case mlDSA87 = 11
    case aigis = 12
    case blsNormal = 2
    case blsSmall = 3
    case sm2 = 10
    case gost256A = 5
    case gost256B = 6
    case gost256C = 7
    case gost512A = 8
    case gost512B = 9

    /// Several algorithms share one size, so a size never names an algorithm.
    public var publicKeySize: Int {
        switch self {
        case .ed25519: return 32
        case .secp256k1: return 33
        case .mlDSA65: return 1952
        case .mlDSA87: return 2592
        case .aigis: return 1312
        case .blsNormal: return 48
        case .blsSmall: return 96
        // The length and text of the signer's identity stand before the point.
        case .sm2: return 2 + 16 + 65
        case .gost256A, .gost256B, .gost256C: return 64
        case .gost512A, .gost512B: return 128
        }
    }

    public var signatureSize: Int {
        switch self {
        case .ed25519, .secp256k1, .sm2, .gost256A, .gost256B, .gost256C: return 64
        case .mlDSA65: return 3309
        case .mlDSA87: return 4627
        case .aigis: return 2445
        case .blsNormal: return 96
        case .blsSmall: return 48
        case .gost512A, .gost512B: return 128
        }
    }

    public var isPostQuantum: Bool {
        switch self {
        case .mlDSA65, .mlDSA87, .aigis: return true
        default: return false
        }
    }

    /// The name in the network's policy and in a node's capabilities.
    public var signingName: String {
        switch self {
        case .ed25519: return "ed25519"
        case .secp256k1: return "secp256k1"
        case .mlDSA65: return "ml-dsa"
        case .mlDSA87: return "ml-dsa-87"
        case .aigis: return "aigis-sig2-sm3"
        case .blsNormal: return "bls_normal"
        case .blsSmall: return "bls_small"
        case .sm2: return "sm2"
        case .gost256A: return "gost3410-2012-256-paramset-a"
        case .gost256B: return "gost3410-2012-256-paramset-b"
        case .gost256C: return "gost3410-2012-256-paramset-c"
        case .gost512A: return "gost3410-2012-512-paramset-a"
        case .gost512B: return "gost3410-2012-512-paramset-b"
        }
    }

    public var curveID: UInt8 {
        switch self {
        case .ed25519: return 1
        case .mlDSA65: return 2
        case .blsNormal: return 3
        case .secp256k1: return 4
        case .blsSmall: return 5
        case .gost256A: return 10
        case .gost256B: return 11
        case .gost256C: return 12
        case .gost512A: return 13
        case .gost512B: return 14
        case .sm2: return 15
        case .mlDSA87: return 16
        case .aigis: return 17
        }
    }

    public init?(curveID: UInt8) {
        guard let algorithm = Self.allCases.first(where: { $0.curveID == curveID }) else { return nil }
        self = algorithm
    }

    /// How an address names a single key before the key itself: a short form for
    /// keys up to 255 bytes and one with a two-byte size.
    public var controllerHeader: Data {
        let size = publicKeySize
        return size <= 255
            ? Data([0, curveID, UInt8(size)])
            : Data([2, curveID, UInt8(size >> 8), UInt8(size & 255)])
    }

    /// Making one computes a large table, and every read of the saved accounts checks their keys.
    /// Checks only read it, so all threads share it.
    private static let secp256k1Verifier = secp256k1_context_create(0x0101)

    public func accepts(_ publicKey: Data) -> Bool {
        guard publicKey.count == publicKeySize, publicKey.contains(where: { $0 != 0 }) else { return false }
        switch self {
        case .ed25519, .mlDSA65, .mlDSA87:
            return true
        case .secp256k1:
            guard let context = Self.secp256k1Verifier else { return false }
            var point = secp256k1_pubkey()
            return secp256k1_ec_pubkey_parse(context, &point, Array(publicKey), publicKeySize) == 1
        default:
            return NexusSigningLibrary.accepts(publicKey, algorithm: self)
        }
    }

    /// The multicodec of a public key in the network's text form.
    private var multicodec: Int {
        switch self {
        case .ed25519: return 0xED
        case .secp256k1: return 0xE7
        case .mlDSA65: return 0xEE
        case .mlDSA87: return 0x1212
        case .aigis: return 0x300011
        case .blsNormal: return 0xEA
        case .blsSmall: return 0xEB
        case .sm2: return 0x1306
        case .gost256A: return 0x1200
        case .gost256B: return 0x1201
        case .gost256C: return 0x1202
        case .gost512A: return 0x1203
        case .gost512B: return 0x1204
        }
    }

    /// The network's text form of a public key: multicodec and size as lowercase
    /// hex, the key itself as uppercase hex.
    func text(_ publicKey: Data) -> String {
        func varint(_ value: Int) -> Data {
            var rest = value, bytes = Data()
            while rest > 127 { bytes.append(UInt8(rest & 127) | 128); rest >>= 7 }
            return bytes + [UInt8(rest)]
        }
        return (varint(multicodec) + varint(publicKeySize)).hexadecimal + publicKey.hexadecimal.uppercased()
    }

    /// Whether the wallet's own library makes this algorithm's keys and signatures. iOS has
    /// Ed25519, and ML-DSA since iOS 26.
    public var usesSigningLibrary: Bool {
        switch self {
        case .ed25519, .secp256k1: return false
        case .mlDSA65, .mlDSA87:
            if #available(iOS 26, macOS 26, *) { return false }
            return true
        default: return true
        }
    }

    public func verifies(_ signature: Data, for message: Data, publicKey: Data) -> Bool {
        guard publicKey.count == publicKeySize, signature.count == signatureSize else { return false }
        switch self {
        case .ed25519:
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
            return key?.isValidSignature(signature, for: message) == true
        case .secp256k1:
            // Iroha uses SHA-256(message) and compact low-S r || s.
            guard let context = Self.secp256k1Verifier else { return false }
            var point = secp256k1_pubkey()
            var compact = secp256k1_ecdsa_signature()
            return secp256k1_ec_pubkey_parse(context, &point, Array(publicKey), publicKeySize) == 1 &&
                secp256k1_ecdsa_signature_parse_compact(context, &compact, Array(signature)) == 1 &&
                secp256k1_ecdsa_verify(context, &compact, Array(SHA256.hash(data: message)), &point) == 1
        case .mlDSA65:
            if #available(iOS 26, macOS 26, *) {
                let key = try? MLDSA65.PublicKey(rawRepresentation: publicKey)
                return key?.isValidSignature(signature, for: message) == true
            }
        case .mlDSA87:
            if #available(iOS 26, macOS 26, *) {
                let key = try? MLDSA87.PublicKey(rawRepresentation: publicKey)
                return key?.isValidSignature(signature, for: message) == true
            }
        default:
            break
        }
        return NexusSigningLibrary.verifies(signature, for: message, publicKey: publicKey, algorithm: self)
    }
}

/// A public key and the algorithm it belongs to. The bytes alone do not tell.
public struct NexusPublicKey: Hashable, Sendable {
    public let algorithm: NexusKeyAlgorithm
    public let bytes: Data

    public init?(_ bytes: Data, _ algorithm: NexusKeyAlgorithm) {
        guard algorithm.accepts(bytes) else { return nil }
        self.algorithm = algorithm
        self.bytes = bytes
    }

    func verifies(_ signature: Data, for message: Data) -> Bool {
        algorithm.verifies(signature, for: message, publicKey: bytes)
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
