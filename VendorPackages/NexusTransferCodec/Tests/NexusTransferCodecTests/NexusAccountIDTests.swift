// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import NexusTransferCodec

/// `account-ids.json` is Iroha's own `fixtures/account/id_commitment_vectors.json`.
final class NexusAccountIDTests: XCTestCase {
    private func vectors(_ name: String) throws -> [[String: Any]] {
        let data = try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "account-ids", withExtension: "json")))
        return try XCTUnwrap((JSONSerialization.jsonObject(with: data) as? [String: Any])?[name] as? [[String: Any]])
    }

    func testEverySingleKeyTheWalletHoldsHasTheNetworksID() throws {
        var checked: Set<NexusKeyAlgorithm> = []
        for vector in try vectors("positive") {
            guard let controller = vector["controller"] as? [String: Any], controller["kind"] as? String == "single",
                  let algorithm = NexusKeyAlgorithm.allCases.first(where: { $0.signingName == controller["algorithm"] as? String })
            else { continue }
            let key = try XCTUnwrap(Data(hexadecimal: XCTUnwrap(controller["public_key_hex"] as? String)))
            let id = try NexusAccountID(publicKey: key)
            XCTAssertEqual(id.bytes.hexadecimal, vector["id_hex"] as? String)
            XCTAssertEqual(id.algorithm, algorithm)
            XCTAssertEqual(id.controller, .singleKey(curve: algorithm.curveID))
            checked.insert(algorithm)
        }
        XCTAssertEqual(checked, Set(NexusKeyAlgorithm.allCases))
    }

    func testParserReadsEveryAccountClass() throws {
        for vector in try vectors("positive") {
            let bytes = try XCTUnwrap(Data(hexadecimal: XCTUnwrap(vector["id_hex"] as? String)))
            let id = try NexusAccountID(bytes: bytes)
            XCTAssertEqual(id.bytes, bytes)
            // A slice does not start at index 0.
            XCTAssertEqual(try NexusAccountID(bytes: (Data([9]) + bytes).dropFirst()), id)
            switch vector["class"] as? String {
            case "single":
                let curve = try XCTUnwrap((vector["controller"] as? [String: Any])?["curve_id"] as? Int)
                XCTAssertEqual(id.controller, .singleKey(curve: UInt8(curve)))
            case "multisig": XCTAssertEqual(id.controller, .multisig); XCTAssertNil(id.algorithm)
            case "protocol": XCTAssertEqual(id.controller, .protocolOwned); XCTAssertNil(id.algorithm)
            default: XCTFail("Unknown class")
            }
        }
    }

    func testParserRefusesWhatTheNetworkRefuses() throws {
        let names: [String: NexusAccountID.Failure] = [
            "ERR_INVALID_LENGTH": .invalidLength, "ERR_UNEXPECTED_EXTENSION_FLAG": .unexpectedExtensionFlag,
            "ERR_INVALID_NORM_VERSION": .retiredLayout, "ERR_INVALID_HEADER_VERSION": .invalidHeaderVersion,
            "ERR_UNKNOWN_ADDRESS_CLASS": .unknownAddressClass, "ERR_INVALID_CURVE_BYTE": .invalidCurveByte,
        ]
        var refused = 0
        for vector in try vectors("negative") where vector["layer"] as? String == "id_bytes" {
            let bytes = try XCTUnwrap(Data(hexadecimal: XCTUnwrap(vector["input_hex"] as? String)))
            if vector["outcome"] as? String == "parses" {
                XCTAssertNoThrow(try NexusAccountID(bytes: bytes))
                continue
            }
            let expected = try XCTUnwrap(names[XCTUnwrap(vector["expected_error"] as? String)])
            XCTAssertThrowsError(try NexusAccountID(bytes: bytes)) { XCTAssertEqual($0 as? NexusAccountID.Failure, expected) }
            refused += 1
        }
        XCTAssertGreaterThanOrEqual(refused, 9)
    }

    func testRetiredKeyLayoutIsRecognizedByItsFirstByte() {
        let key = Data(repeating: 7, count: 32)
        XCTAssertThrowsError(try NexusAccountID(bytes: Data([2, 0, 1, 32]) + key)) {
            XCTAssertEqual($0 as? NexusAccountID.Failure, .retiredLayout)
        }
    }

    func testUnusableKeysHaveNoAccount() {
        for key in [Data(), Data(repeating: 0, count: 32), Data(repeating: 1, count: 31), Data(repeating: 1, count: 33),
                    Data(repeating: 0, count: 1952), Data(repeating: 0, count: 2592)] {
            XCTAssertThrowsError(try NexusAccountID(publicKey: key))
        }
    }
}
