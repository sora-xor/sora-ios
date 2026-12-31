import CryptoKit
import Foundation
import XCTest
@testable import NexusTransferCodec

final class TransferTests: XCTestCase {
    private let sender = Data(hex: "c050c5637a44fa8629fff3cccce2300cb362a63d99d95fc54145266f4332445a")
    private let recipient = Data(hex: "2012cb90ca60e8e5d8daf66e2272d2233e0486d557e8c66141ed8920177d7eb7")
    private let network = Data(hex: "32c903e5b3497e34c2b844ebfe8a39c19e6cf8f95d44c1ffb8ba9dcb42f91149")

    private func fixturePayload(fees: [NexusTransferCodec.FeeLimit] = []) throws -> Data {
        try NexusTransferCodec.payload(network: network, authority: NexusAccountID(publicKey: sender),
            recipient: NexusAccountID(publicKey: recipient), assetDefinition: "53SSUt68Qn5PdKMMrViDK57X6DG2", amount: "12.34", creationTimeMs: 1_700_000_000_000,
            ttlMs: 30_000, nonce: 7, fees: fees, metadata: ["purpose": "nexus-app-fixture"])
    }

    func testCurrentSDKTransferVector() throws {
        let data = try Data(contentsOf: Bundle.module.url(forResource: "transfer", withExtension: "json")!)
        let fixture = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let expected = fixture["expected"] as! [String: Any]
        let payload = try fixturePayload()
        XCTAssertEqual(payload.hex, expected["payload_bytes_hex"] as? String)
        XCTAssertEqual(NexusTransferCodec.signingMessage(payload).hex, expected["payload_hash_hex"] as? String)
        XCTAssertEqual(NexusTransferCodec.transactionHash(payload).hex, expected["signed_transaction_hash_hex"] as? String)
        let signature = Data(hex: expected["wallet_signature_hex"] as! String)
        let wire = try NexusTransferCodec.envelope(payload: payload, signature: signature, publicKey: sender)
        XCTAssertEqual(wire.first, 1)
        XCTAssertThrowsError(try NexusTransferCodec.envelope(payload: payload + Data([0]), signature: signature, publicKey: sender))
        XCTAssertThrowsError(try NexusTransferCodec.envelope(payload: payload, signature: signature, publicKey: recipient))
    }

    /// The same transfer from an ML-DSA-65 account, with its whole signed wire.
    func testMLDSASDKTransferVector() throws {
        guard #available(macOS 26, iOS 26, *) else { throw XCTSkip("Requires CryptoKit ML-DSA") }
        let data = try Data(contentsOf: Bundle.module.url(forResource: "transfer-ml-dsa", withExtension: "json")!)
        let fixture = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let expected = fixture["expected"] as! [String: Any]
        let approval = (fixture["connect"] as! [String: Any])["approval_frame"] as! [String: Any]
        let key = Data(hex: approval["signing_public_key_hex"] as! String)
        let payload = try NexusTransferCodec.payload(network: network, authority: NexusAccountID(publicKey: key),
            recipient: NexusAccountID(publicKey: recipient), assetDefinition: "53SSUt68Qn5PdKMMrViDK57X6DG2",
            amount: "12.34", creationTimeMs: 1_700_000_000_000, ttlMs: 30_000, nonce: 7,
            metadata: ["purpose": "nexus-app-fixture"])
        XCTAssertEqual(payload.hex, expected["payload_bytes_hex"] as? String)
        XCTAssertEqual(NexusTransferCodec.signingMessage(payload).hex, expected["payload_hash_hex"] as? String)
        XCTAssertEqual(NexusTransferCodec.transactionHash(payload).hex, expected["signed_transaction_hash_hex"] as? String)
        let wire = try NexusTransferCodec.envelope(payload: payload,
            signature: Data(hex: expected["wallet_signature_hex"] as! String), publicKey: key)
        XCTAssertEqual(wire.hex, expected["signed_transaction_versioned_hex"] as? String)
    }

    /// Written by the Iroha release that runs Taira, for each algorithm the wallet signs with:
    /// payload, hashes, signed envelope and the body of the fee quote.
    func testReleaseVectorsForEveryAlgorithm() throws {
        let data = try Data(contentsOf: Bundle.module.url(forResource: "taira-transfers", withExtension: "json")!)
        let root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        XCTAssertEqual(root["network"] as? String, TairaClient.networkLiteral)
        XCTAssertEqual(root["network_hex"] as? String, TairaClient.networkBytes.hexadecimal)
        var algorithms: Set<String> = []
        for transfer in root["transfers"] as! [[String: Any]] {
            let name = transfer["name"] as! String
            let sender = transfer["sender"] as! [String: Any], recipient = transfer["recipient"] as! [String: Any]
            let key = Data(hex: sender["public_key_hex"] as! String)
            let authority = try NexusAccountID(publicKey: key)
            let receiver = try NexusAccountID(publicKey: Data(hex: recipient["public_key_hex"] as! String))
            XCTAssertEqual("0x" + authority.bytes.hex, sender["account_id_hex"] as? String, name)
            XCTAssertEqual(NexusTransferCodec.account(authority).hex, sender["account_id_bare_hex"] as? String, name)
            XCTAssertEqual(NexusTransferCodec.account(receiver).hex, recipient["account_id_bare_hex"] as? String, name)
            XCTAssertEqual(try NexusTransferCodec.witness(key).hex, sender["witness_bare_hex"] as? String, name)
            XCTAssertEqual(try NexusTransferCodec.witnessJSON(key), sender["witness_json"] as? [String: String], name)
            let created = (transfer["creation_time_ms"] as! NSNumber).uint64Value
            let fees = (transfer["fees"] as! [[String: Any]]).map {
                NexusTransferCodec.FeeLimit(kind: ($0["kind"] as! NSNumber).uint32Value,
                                            assetDefinition: TairaClient.xorDefinition, maximum: $0["maximum"] as! String)
            }
            let payload = try NexusTransferCodec.payload(network: TairaClient.networkBytes, authority: authority, recipient: receiver,
                assetDefinition: transfer["asset_definition"] as! String, amount: transfer["amount"] as! String,
                creationTimeMs: created, ttlMs: (transfer["ttl_ms"] as! NSNumber).uint64Value,
                nonce: (transfer["nonce"] as? NSNumber)?.uint32Value, fees: fees,
                metadata: transfer["metadata"] as! [String: String])
            XCTAssertEqual(payload.hex, transfer["payload_hex"] as? String, name)
            XCTAssertEqual(NexusTransferCodec.signingMessage(payload).hex, transfer["payload_hash_hex"] as? String, name)
            XCTAssertEqual(NexusTransferCodec.transactionHash(payload).hex, transfer["transaction_hash_hex"] as? String, name)
            algorithms.insert(sender["algorithm"] as! String)
            if NexusKeyAlgorithm(publicKeySize: key.count)!.isSupported {
                let wire = try NexusTransferCodec.envelope(payload: payload,
                    signature: Data(hex: transfer["signature_hex"] as! String), publicKey: key)
                XCTAssertEqual(wire.hex, transfer["envelope_hex"] as? String, name)
            }
            guard transfer["asset_definition"] as? String == TairaClient.xorDefinition,
                  transfer["ttl_ms"] as? Int == 100_000, let nonce = transfer["nonce"] as? NSNumber else { continue }
            let all: Set<String> = Set(NexusKeyAlgorithm.allCases.map(\.signingName))
            let curves = Set(NexusKeyAlgorithm.allCases.map(\.curveID))
            let draft = try TairaClient.Draft(authority: sender["taira"] as! String, authorityKey: key, recipient: receiver,
                amount: transfer["amount"] as! String, createdAt: created, nonce: nonce.uint32Value,
                policy: TairaSigningPolicy(nodeSigning: all, nodeCurves: curves, chainSigning: all, chainCurves: curves))
            XCTAssertEqual(try draft.payload(fees: fees), payload, name)
            let body = try JSONSerialization.jsonObject(with: draft.quoteBody()) as! NSDictionary
            XCTAssertEqual(body, transfer["quote_request"] as? NSDictionary, name)
        }
        XCTAssertEqual(algorithms, ["ed25519", "secp256k1", "ml-dsa", "ml-dsa-87"])
    }

    func testEnvelopeCarriesOnlyTheKeyOfThePayloadsAccount() throws {
        let owner = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey()
        let payload = try payload(sender: owner.publicKey.rawRepresentation)
        let message = NexusTransferCodec.signingMessage(payload)
        XCTAssertNoThrow(try NexusTransferCodec.envelope(payload: payload, signature: owner.signature(for: message),
                                                         publicKey: owner.publicKey.rawRepresentation))
        // A valid signature by a key that is not the account's would be refused by the network.
        XCTAssertThrowsError(try NexusTransferCodec.envelope(payload: payload, signature: other.signature(for: message),
                                                             publicKey: other.publicKey.rawRepresentation))
        XCTAssertThrowsError(try NexusTransferCodec.envelope(payload: Data(), signature: owner.signature(for: Data()),
                                                             publicKey: owner.publicKey.rawRepresentation))
    }

    func testAssetChecksumAndCanonicalAmount() throws {
        XCTAssertNotNil(AssetDefinitionAddressCodec.uuidBytes("6TEAJqbb8oEPmLncoNiMRbLEK6tw"))
        XCTAssertNil(AssetDefinitionAddressCodec.uuidBytes("6TEAJqbb8oEPmLncoNiMRbLEK6tx"))
        XCTAssertEqual(try NexusTransferCodec.canonicalQuantity("1.230000000"), "1.23")
        for invalid in ["0", "-1", "01", "1e2", "0.0000000001", "1.", " 1"] {
            XCTAssertThrowsError(try NexusTransferCodec.canonicalQuantity(invalid))
        }
        XCTAssertEqual(try NexusTransferCodec.canonicalQuantity("0", allowZero: true), "0")
    }

    func testCanonicalQuantityRejectsTrailingLineTerminatorsAndEmbeddedWhitespace() {
        for invalid in ["1\n", "1\r", "1\r\n", "1\u{0085}", "1\u{2028}", "1\u{2029}",
                        "1\t", "1 ", "1\n2", "1\0", "١", "１", "+1", "NaN"] {
            XCTAssertThrowsError(try NexusTransferCodec.canonicalQuantity(invalid), "Accepted \(invalid.debugDescription)")
            XCTAssertThrowsError(try NexusTransferCodec.canonicalQuantity(invalid, allowZero: true),
                                 "Fee amount accepted \(invalid.debugDescription)")
        }
    }

    func testQuantityCanonicalizationPreservesSmallestUnitAndRejectsZeroTransfers() throws {
        XCTAssertEqual(try NexusTransferCodec.canonicalQuantity("0.000000001"), "0.000000001")
        XCTAssertEqual(try NexusTransferCodec.canonicalQuantity("100.000000000"), "100")
        XCTAssertEqual(try NexusTransferCodec.canonicalQuantity("0.000000000", allowZero: true), "0")
        XCTAssertThrowsError(try NexusTransferCodec.canonicalQuantity("0.000000000"))
        XCTAssertThrowsError(try NexusTransferCodec.canonicalQuantity(String(repeating: "9", count: 165)))
        XCTAssertEqual(try NexusTransferCodec.quantity("1.230000000", allowZero: false),
                       try NexusTransferCodec.quantity("1.23", allowZero: false))
    }

    func testQuantityEncodingUsesMinimalPositiveSignedMagnitude() throws {
        // Each magnitude is framed as a four-byte byte count plus little-endian signed bytes,
        // followed by the four-byte decimal scale. 128 needs an extra zero sign byte.
        XCTAssertEqual(try NexusTransferCodec.quantity("127", allowZero: false),
                       Data([5, 1, 0, 0, 0, 127, 4, 0, 0, 0, 0]))
        XCTAssertEqual(try NexusTransferCodec.quantity("128", allowZero: false),
                       Data([6, 2, 0, 0, 0, 128, 0, 4, 0, 0, 0, 0]))
        XCTAssertEqual(try NexusTransferCodec.quantity("0.000000001", allowZero: false),
                       Data([5, 1, 0, 0, 0, 1, 4, 9, 0, 0, 0]))
        XCTAssertEqual(try NexusTransferCodec.quantity("0", allowZero: true),
                       Data([5, 1, 0, 0, 0, 0, 4, 0, 0, 0, 0]))
    }

    func testQuantityEncodingHonorsSigned512BitBoundary() throws {
        let largest = "6703903964971298549787012499102923063739682910296196688861780721860882015036773488400937149083451713845015929093243025426876941405973284973216824503042047"
        let overflow = "6703903964971298549787012499102923063739682910296196688861780721860882015036773488400937149083451713845015929093243025426876941405973284973216824503042048"
        let expected = Data([68, 64, 0, 0, 0]) + Data(repeating: 255, count: 63)
            + Data([127, 4, 0, 0, 0, 0])
        XCTAssertEqual(try NexusTransferCodec.quantity(largest, allowZero: false), expected)
        XCTAssertThrowsError(try NexusTransferCodec.quantity(overflow, allowZero: false))
        XCTAssertThrowsError(try NexusTransferCodec.quantity(String(repeating: "9", count: 164), allowZero: false))
    }

    func testPayloadRejectsInvalidLifetimeAndOverflow() throws {
        for (creation, ttl, nonce) in [(UInt64(0), UInt64(1), UInt32?.none),
                                      (1, 0, nil), (1, 100_001, nil), (1, 1, 0),
                                      (UInt64.max, 1, nil), (UInt64.max - 99_999, 100_000, nil)] {
            XCTAssertThrowsError(try payload(creation: creation, ttl: ttl, nonce: nonce))
        }
        XCTAssertNoThrow(try payload(creation: 1, ttl: 1, nonce: nil))
        XCTAssertNoThrow(try payload(creation: UInt64.max - 100_000, ttl: 100_000, nonce: UInt32.max))
    }

    func testPayloadRejectsInvalidNetworkAndAccountKeys() throws {
        for invalid in [Data(), Data(repeating: 1, count: 31), Data(repeating: 1, count: 33),
                        Data(repeating: 2, count: 32)] {
            XCTAssertThrowsError(try payload(network: invalid))
        }
        for invalid in [Data(), Data(repeating: 1, count: 31), Data(repeating: 1, count: 33),
                        Data(repeating: 0, count: 32)] {
            XCTAssertThrowsError(try payload(sender: invalid))
            XCTAssertThrowsError(try payload(recipient: invalid))
        }
    }

    func testMetadataIsDeterministicAndInvalidNamesAreRejected() throws {
        var left: [String: String] = [:]
        left["z"] = "last"; left["a"] = "first"
        var right: [String: String] = [:]
        right["a"] = "first"; right["z"] = "last"
        XCTAssertEqual(try payload(metadata: left), try payload(metadata: right))
        XCTAssertNotEqual(try payload(metadata: left), try payload(metadata: ["z": "changed", "a": "first"]))
        XCTAssertNoThrow(try payload(metadata: [String(repeating: "a", count: 255): ""]))
        for name in ["", " ", "a b", "a#b", "a$b", "a@b", "a\n", "日本語", String(repeating: "a", count: 256)] {
            XCTAssertThrowsError(try payload(metadata: [name: "value"]), "Accepted \(name.debugDescription)")
        }
    }

    func testFeeOrderingAndInvalidAssetsAreRejected() throws {
        let asset = "6TEAJqbb8oEPmLncoNiMRbLEK6tw"
        let nexus = NexusTransferCodec.FeeLimit(kind: 0, assetDefinition: asset, maximum: "0")
        let gas = NexusTransferCodec.FeeLimit(kind: 1, assetDefinition: asset, maximum: "1")
        XCTAssertNoThrow(try fixturePayload(fees: [nexus, gas]))
        XCTAssertThrowsError(try fixturePayload(fees: [gas, nexus]))
        XCTAssertThrowsError(try fixturePayload(fees: [.init(kind: 0, assetDefinition: asset, maximum: "-1")]))
        XCTAssertThrowsError(try fixturePayload(fees: [.init(kind: 0, assetDefinition: asset + "x", maximum: "1")]))
        XCTAssertThrowsError(try NexusTransferCodec.transferFrame(authority: NexusAccountID(publicKey: sender),
                                                                 recipient: NexusAccountID(publicKey: recipient),
                                                                 assetDefinition: asset + "x", amount: "1"))
    }

    private func payload(network: Data? = nil, sender: Data? = nil, recipient: Data? = nil,
                         creation: UInt64 = 1_700_000_000_000, ttl: UInt64 = 30_000,
                         nonce: UInt32? = 7, metadata: [String: String] = [:]) throws -> Data {
        try NexusTransferCodec.payload(network: network ?? self.network,
                                       authority: NexusAccountID(publicKey: sender ?? self.sender),
                                       recipient: NexusAccountID(publicKey: recipient ?? self.recipient),
                                       assetDefinition: "53SSUt68Qn5PdKMMrViDK57X6DG2", amount: "12.34",
                                       creationTimeMs: creation, ttlMs: ttl, nonce: nonce, metadata: metadata)
    }

    func testFeesAreSignedAndKindsCannotRepeat() throws {
        let fee = NexusTransferCodec.FeeLimit(kind: 0, assetDefinition: "6TEAJqbb8oEPmLncoNiMRbLEK6tw", maximum: "0.01")
        XCTAssertNotEqual(try fixturePayload(), try fixturePayload(fees: [fee]))
        XCTAssertThrowsError(try fixturePayload(fees: [fee, fee]))
        XCTAssertThrowsError(try fixturePayload(fees: [.init(kind: 2, assetDefinition: fee.assetDefinition, maximum: "1")]))
    }
}

private extension Data {
    init(hex: String) { self.init(stride(from: 0, to: hex.count, by: 2).map { i in
        let start = hex.index(hex.startIndex, offsetBy: i)
        return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    }) }
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
