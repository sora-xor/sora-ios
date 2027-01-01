// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import XCTest
@testable import NexusTransferCodec

/// `iroha-signatures.json` was printed by Iroha's own `KeyPair::try_from_seed` and `Signature::try_new`
/// (release c1fa3a7f). It is `VendorPackages/NexusSigning/reference.json`.
final class NexusKeyAlgorithmTests: XCTestCase {
    private struct Row: Decodable {
        let tag: UInt8, name: String, seed: String, publicKey: String, text: String, message: String, signature: String
    }

    private func rows() throws -> [Row] {
        try JSONDecoder().decode([Row].self, from: Data(contentsOf: XCTUnwrap(
            Bundle.module.url(forResource: "iroha-signatures", withExtension: "json"))))
    }

    func testEveryAlgorithmHasIrohasTagNameSizesAndText() throws {
        var checked: Set<NexusKeyAlgorithm> = []
        for row in try rows() {
            let algorithm = try XCTUnwrap(NexusKeyAlgorithm(rawValue: row.tag), row.name)
            let key = try XCTUnwrap(Data(hexadecimal: row.publicKey)), message = try XCTUnwrap(Data(hexadecimal: row.message))
            let signature = try XCTUnwrap(Data(hexadecimal: row.signature))
            XCTAssertEqual(algorithm.signingName, row.name)
            XCTAssertEqual(algorithm.publicKeySize, key.count, row.name)
            XCTAssertEqual(algorithm.signatureSize, signature.count, row.name)
            XCTAssertEqual(algorithm.text(key), row.text, row.name)
            XCTAssertNotNil(NexusPublicKey(key, algorithm), row.name)
            XCTAssertTrue(algorithm.verifies(signature, for: message, publicKey: key), row.name)
            XCTAssertFalse(algorithm.verifies(signature, for: message + [0], publicKey: key), row.name)
            XCTAssertFalse(algorithm.verifies(signature.dropLast(), for: message, publicKey: key), row.name)
            for index in [0, signature.count / 2, signature.count - 1] {
                var changed = signature; changed[index] ^= 1
                XCTAssertFalse(algorithm.verifies(changed, for: message, publicKey: key), "\(row.name) byte \(index)")
            }
            for other in NexusKeyAlgorithm.allCases where other != algorithm {
                XCTAssertFalse(other.verifies(signature, for: message, publicKey: key), "\(row.name) as \(other.signingName)")
            }
            checked.insert(algorithm)
        }
        XCTAssertEqual(checked, Set(NexusKeyAlgorithm.allCases))
        XCTAssertEqual(Set(NexusKeyAlgorithm.allCases.map(\.curveID)).count, NexusKeyAlgorithm.allCases.count)
    }

    func testTheSigningLibraryMakesIrohasKeysAndSignatures() throws {
        for row in try rows() where row.tag > 1 {
            let algorithm = try XCTUnwrap(NexusKeyAlgorithm(rawValue: row.tag)), seed = try XCTUnwrap(Data(hexadecimal: row.seed))
            let message = try XCTUnwrap(Data(hexadecimal: row.message))
            let key = try NexusSigningLibrary.publicKey(algorithm, secret: seed)
            XCTAssertEqual(key.hexadecimal, row.publicKey, row.name)
            let signature = try NexusSigningLibrary.sign(message, algorithm, secret: seed)
            XCTAssertTrue(algorithm.verifies(signature, for: message, publicKey: key), row.name)
        }
        XCTAssertThrowsError(try NexusSigningLibrary.publicKey(.ed25519, secret: Data(repeating: 1, count: 32)))
        for secret in [Data(), Data(count: 32), Data(repeating: 1, count: 31)] {
            XCTAssertThrowsError(try NexusSigningLibrary.publicKey(.sm2, secret: secret))
            XCTAssertThrowsError(try NexusSigningLibrary.sign(Data([1]), .sm2, secret: secret))
        }
    }

    /// CryptoKit makes ML-DSA keys since iOS 26. Older systems use the library: one phrase, one account.
    func testMLDSAOfTheLibraryAndOfCryptoKitAreTheSameAccount() throws {
        guard #available(macOS 26, iOS 26, *) else { throw XCTSkip("Requires CryptoKit ML-DSA") }
        let child = Data((0..<32).map { UInt8($0) }), message = Data("message".utf8)
        func seed(_ info: String) -> Data {
            HKDF<SHA512>.deriveKey(inputKeyMaterial: SymmetricKey(data: child), salt: Data("iroha:ml-dsa:keygen:v1".utf8),
                                   info: Data(info.utf8), outputByteCount: 32).withUnsafeBytes { Data($0) }
        }
        let k65 = try MLDSA65.PrivateKey(seedRepresentation: seed("iroha:ml-dsa:fips204:keypair"), publicKey: nil)
        let k87 = try MLDSA87.PrivateKey(seedRepresentation: seed("iroha:ml-dsa-87:fips204:keypair"), publicKey: nil)
        XCTAssertEqual(try NexusSigningLibrary.publicKey(.mlDSA65, secret: child), k65.publicKey.rawRepresentation)
        XCTAssertEqual(try NexusSigningLibrary.publicKey(.mlDSA87, secret: child), k87.publicKey.rawRepresentation)
        XCTAssertTrue(k65.publicKey.isValidSignature(try NexusSigningLibrary.sign(message, .mlDSA65, secret: child), for: message))
        XCTAssertTrue(k87.publicKey.isValidSignature(try NexusSigningLibrary.sign(message, .mlDSA87, secret: child), for: message))
        XCTAssertTrue(NexusSigningLibrary.verifies(try k65.signature(for: message), for: message,
                                                   publicKey: k65.publicKey.rawRepresentation, algorithm: .mlDSA65))
        XCTAssertTrue(NexusSigningLibrary.verifies(try k87.signature(for: message), for: message,
                                                   publicKey: k87.publicKey.rawRepresentation, algorithm: .mlDSA87))
    }

    func testOnlyAnObservedPolicyAdmitsMoreThanTheBaseline() throws {
        let owner = NexusPublicKey(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation, .ed25519)!
        var seen: Set<NexusKeyAlgorithm> = []
        for row in try rows() where row.tag > 1 {
            let algorithm = try XCTUnwrap(NexusKeyAlgorithm(rawValue: row.tag))
            guard seen.insert(algorithm).inserted else { continue }
            let key = try XCTUnwrap(NexusPublicKey(XCTUnwrap(Data(hexadecimal: row.publicKey)), algorithm))
            let names: Set<String> = ["ed25519", algorithm.signingName], curves: Set<UInt8> = [1, algorithm.curveID]
            XCTAssertFalse(TairaSigningPolicy.baseline.allows(algorithm), row.name)
            for denied in [
                TairaSigningPolicy(nodeSigning: ["ed25519"], nodeCurves: curves, chainSigning: names, chainCurves: nil),
                TairaSigningPolicy(nodeSigning: names, nodeCurves: [1], chainSigning: names, chainCurves: nil),
                TairaSigningPolicy(nodeSigning: names, nodeCurves: curves, chainSigning: ["ed25519"], chainCurves: nil),
                TairaSigningPolicy(nodeSigning: names, nodeCurves: curves, chainSigning: names, chainCurves: [1])
            ] {
                XCTAssertFalse(denied.allows(algorithm), row.name)
                XCTAssertTrue(denied.allows(.ed25519))
            }
            let policy = TairaSigningPolicy(nodeSigning: names, nodeCurves: curves, chainSigning: names, chainCurves: nil)
            XCTAssertEqual(NexusKeyAlgorithm.allCases.filter(policy.allows), [.ed25519, algorithm])
            for (from, to) in [(key, owner), (owner, key)] {
                XCTAssertNoThrow(try TairaClient.Draft(authority: "test", authorityKey: from, recipient: NexusAccountID(to),
                                                       amount: "1", policy: policy))
                XCTAssertThrowsError(try TairaClient.Draft(authority: "test", authorityKey: from, recipient: NexusAccountID(to),
                                                           amount: "1"))
            }
            XCTAssertEqual(NexusTransferCodec.witness(key), Data(repeating: 0, count: 4) + Data([4, algorithm.rawValue, 0, 0, 0])
                + NexusTransferCodec.field(NexusTransferCodec.u64(UInt64(key.bytes.count)) + key.bytes))
        }
        XCTAssertEqual(seen.count, 11)
    }

    func testSecp256k1ChecksCompressedPointAndIrohaCompactSignature() throws {
        let bytes = Data(hexadecimal: "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798")!
        let key = try XCTUnwrap(NexusPublicKey(bytes, .secp256k1))
        XCTAssertTrue(TairaSigningPolicy.baseline.allows(.secp256k1))
        XCTAssertNil(NexusPublicKey(Data([2]) + Data(repeating: 255, count: 32), .secp256k1))
        XCTAssertNil(NexusPublicKey(Data(repeating: 1, count: 33), .secp256k1))
        XCTAssertEqual(NexusTransferCodec.witness(key),
                       Data([0, 0, 0, 0, 4, 1, 0, 0, 0, 41]) + NexusTransferCodec.u64(33) + bytes)
        XCTAssertFalse(NexusKeyAlgorithm.secp256k1.verifies(Data(repeating: 0, count: 64), for: Data(), publicKey: bytes))
    }

    /// Wallet work runs on background threads, whose stack on iOS is 512 KiB.
    func testEveryAlgorithmOfTheLibraryWorksOnASmallThread() {
        let finished = expectation(description: "signed")
        let thread = Thread {
            for algorithm in NexusKeyAlgorithm.allCases where ![.ed25519, .secp256k1].contains(algorithm) {
                do {
                    let key = try NexusSigningLibrary.publicKey(algorithm, secret: Data(repeating: 7, count: 32))
                    let signature = try NexusSigningLibrary.sign(Data("small".utf8), algorithm, secret: Data(repeating: 7, count: 32))
                    XCTAssertTrue(NexusSigningLibrary.verifies(signature, for: Data("small".utf8), publicKey: key, algorithm: algorithm))
                } catch { XCTFail("\(algorithm): \(error)") }
            }
            finished.fulfill()
        }
        thread.stackSize = 128 << 10
        thread.start()
        wait(for: [finished], timeout: 60)
    }
}
