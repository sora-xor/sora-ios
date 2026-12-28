// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import XCTest
@testable import NexusTransferCodec

final class NexusKeyAlgorithmTests: XCTestCase {
    func testMLDSASignatureSizesAndNetworkAdmission() throws {
        guard #available(macOS 26, iOS 26, *) else { throw XCTSkip("Requires CryptoKit ML-DSA") }
        let k65 = try MLDSA65.PrivateKey()
        let k87 = try MLDSA87.PrivateKey()
        let recipient = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
        for (algorithm, pub) in [(NexusKeyAlgorithm.mlDSA65, k65.publicKey.rawRepresentation),
                                 (.mlDSA87, k87.publicKey.rawRepresentation)] {
            let payload = try NexusTransferCodec.payload(network: TairaClient.networkBytes, authorityKey: pub,
                recipientKey: recipient, assetDefinition: TairaClient.xorDefinition, amount: "1", creationTimeMs: 1)
            let digest = NexusTransferCodec.signingMessage(payload)
            let signature = try algorithm == .mlDSA65 ? k65.signature(for: digest) : k87.signature(for: digest)
            XCTAssertEqual(signature.count, algorithm.signatureSize)
            XCTAssertEqual(pub.count, algorithm.publicKeySize)
            XCTAssertNoThrow(try NexusTransferCodec.envelope(payload: payload, signature: signature, publicKey: pub))
            XCTAssertThrowsError(try NexusTransferCodec.envelope(payload: payload + Data([1]), signature: signature, publicKey: pub))
            XCTAssertFalse(algorithm.verifies(signature.dropLast(), for: digest, publicKey: pub))
            XCTAssertFalse(NexusKeyAlgorithm.admitsTairaKey(pub))
            let names: Set<String> = ["ed25519", algorithm.signingName]
            let curves: Set<UInt8> = [1, algorithm.curveID]
            let policy = TairaSigningPolicy(nodeSigning: names, nodeCurves: curves,
                                            chainSigning: names, chainCurves: nil)
            for denied in [
                TairaSigningPolicy(nodeSigning: ["ed25519"], nodeCurves: curves, chainSigning: names, chainCurves: nil),
                TairaSigningPolicy(nodeSigning: names, nodeCurves: [1], chainSigning: names, chainCurves: nil),
                TairaSigningPolicy(nodeSigning: names, nodeCurves: curves, chainSigning: ["ed25519"], chainCurves: nil),
                TairaSigningPolicy(nodeSigning: names, nodeCurves: curves, chainSigning: names, chainCurves: [1])
            ] {
                XCTAssertFalse(NexusKeyAlgorithm.admitsTairaKey(pub, policy: denied))
            }
            for (from, to) in [(pub, recipient), (recipient, pub)] {
                XCTAssertNoThrow(try TairaClient.Draft(authority: "test", authorityHeader: "0x02",
                    authorityKey: from, recipientKey: to, amount: "1", policy: policy))
                XCTAssertThrowsError(try TairaClient.Draft(authority: "test", authorityHeader: "0x02",
                    authorityKey: from, recipientKey: to, amount: "1"))
            }
            let account = try NexusTransferCodec.account(pub)
            let tagged = Data([algorithm == .mlDSA65 ? 4 : 11]) + pub
            let bytes = Data(tagged.flatMap { [UInt8(1), $0] })
            let key = NexusTransferCodec.u64(UInt64(tagged.count)) + bytes
            XCTAssertEqual(account, Data(repeating: 0, count: 4) + NexusTransferCodec.field(key))
        }
    }

    func testSecp256k1ChecksCompressedPointAndIrohaCompactSignature() throws {
        let pub = Data(hexadecimal: "0279be667ef9dcbbac55a06295ce870b07029bfcdb2dce28d959f2815b16f81798")!
        XCTAssertTrue(NexusKeyAlgorithm.admitsTairaKey(pub))
        XCTAssertFalse(NexusKeyAlgorithm.admitsTairaKey(Data([2]) + Data(repeating: 255, count: 32)))
        XCTAssertFalse(NexusKeyAlgorithm.admitsTairaKey(Data(repeating: 1, count: 33)))
        let tagged = Data([1]) + pub
        let bytes = Data(tagged.flatMap { [UInt8(1), $0] })
        let account = try NexusTransferCodec.account(pub)
        XCTAssertEqual(account, Data([0, 0, 0, 0, 76]) + NexusTransferCodec.u64(34) + bytes)
        XCTAssertFalse(NexusKeyAlgorithm.secp256k1.verifies(Data(repeating: 0, count: 64), for: Data(), publicKey: pub))
    }
}
