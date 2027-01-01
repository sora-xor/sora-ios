// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import BigInt
import Foundation
import SSFUtils
import XCTest
@testable import SoraPassport

final class RuntimeIntegerBoundaryTests: XCTestCase {
    private static func makeCoder(spec: UInt32, tx: UInt32) throws -> RuntimeCoderFactory {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let chain = PIIndexerClient.soraMainnetGenesis
        let file = root.appendingPathComponent("Fixtures/Modernization/sora2-metadata-spec\(spec).scale")
        let snapshot = try RuntimeSnapshotFactory.makeOwnTypesSnapshot(
            chainId: chain,
            runtimeMetadataItem: SoraPassport.RuntimeMetadataItem(
                chain: chain, version: spec, txVersion: tx, metadata: Data(contentsOf: file), resolver: nil
            ),
            ownTypes: Data(contentsOf: root.appendingPathComponent("SoraPassport/Resources/runtime-sora.json")),
            dataHasher: .twox256
        )
        return RuntimeCoderFactory(
            catalog: snapshot.typeRegistryCatalog, specVersion: spec, txVersion: tx, metadata: snapshot.metadata
        )
    }

    private static let coder = Result { try makeCoder(spec: 133, tx: 131) }
    private static let stakingCoders = Result {
        try [makeCoder(spec: 130, tx: 130), coder.get(), HashiBridgeFixture.spec142Factory()]
    }
    private func encode(_ value: String, type: String) throws -> Data { let encoder = try Self.coder.get().createEncoder(); try encoder.append(value, ofType: type); return try encoder.encode() }
    private func decode(_ data: Data, type: String) throws -> String? { let decoder = try Self.coder.get().createDecoder(from: data); let value = try decoder.read(type: type); XCTAssertEqual(decoder.remained, 0); return value.stringValue }
    private func unsigned(_ bits: Int) throws {
        let type = "u\(bits)", bytes = bits / 8, limit = BigUInt(1) << bits
        XCTAssertEqual(try encode("0", type: type), Data(repeating: 0, count: bytes))
        XCTAssertEqual(try encode(String(limit - 1), type: type), Data(repeating: 255, count: bytes))
        XCTAssertEqual(try decode(Data(repeating: 255, count: bytes), type: type), String(limit - 1))
        for invalid in [String(limit), "-1", "1.5", "1suffix"] { XCTAssertThrowsError(try encode(invalid, type: type), "\(type): \(invalid)") }
    }
    private func signedEncoding(_ bits: Int) throws {
        let type = "i\(bits)", bytes = bits / 8, edge = BigInt(1) << (bits - 1)
        XCTAssertEqual(try encode("-1", type: type), Data(repeating: 255, count: bytes))
        XCTAssertEqual(try encode(String(-edge), type: type), Data(repeating: 0, count: bytes - 1) + Data([128]))
        XCTAssertEqual(try encode(String(edge - 1), type: type), Data(repeating: 255, count: bytes - 1) + Data([127]))
        for invalid in [String(edge), String(-edge - 1), "-1.5", "1suffix"] { XCTAssertThrowsError(try encode(invalid, type: type), "\(type): \(invalid)") }
    }
    private func signedDecoding(_ bits: Int) throws {
        let type = "i\(bits)", bytes = bits / 8, edge = BigInt(1) << (bits - 1)
        XCTAssertEqual(try decode(Data(repeating: 255, count: bytes), type: type), "-1")
        XCTAssertEqual(try decode(Data(repeating: 0, count: bytes - 1) + Data([128]), type: type), String(-edge))
        XCTAssertEqual(try decode(Data(repeating: 255, count: bytes - 1) + Data([127]), type: type), String(edge - 1))
        XCTAssertEqual(try decode(Data(repeating: 0, count: bytes), type: type), "0")
        XCTAssertThrowsError(try decode(Data(repeating: 0, count: bytes - 1), type: type))
    }
    func testUnsignedWidthAndOverflow8() throws { try unsigned(8) }
    func testSignedTwosComplementEncoding8() throws { try signedEncoding(8) }
    func testSignedTwosComplementDecoding8() throws { try signedDecoding(8) }
    func testUnsignedWidthAndOverflow16() throws { try unsigned(16) }
    func testSignedTwosComplementEncoding16() throws { try signedEncoding(16) }
    func testSignedTwosComplementDecoding16() throws { try signedDecoding(16) }
    func testUnsignedWidthAndOverflow32() throws { try unsigned(32) }
    func testSignedTwosComplementEncoding32() throws { try signedEncoding(32) }
    func testSignedTwosComplementDecoding32() throws { try signedDecoding(32) }
    func testUnsignedWidthAndOverflow64() throws { try unsigned(64) }
    func testSignedTwosComplementEncoding64() throws { try signedEncoding(64) }
    func testSignedTwosComplementDecoding64() throws { try signedDecoding(64) }
    func testUnsignedWidthAndOverflow128() throws { try unsigned(128) }
    func testSignedTwosComplementEncoding128() throws { try signedEncoding(128) }
    func testSignedTwosComplementDecoding128() throws { try signedDecoding(128) }
    func testUnsignedWidthAndOverflow256() throws { try unsigned(256) }
    func testSignedTwosComplementEncoding256() throws { try signedEncoding(256) }
    func testSignedTwosComplementDecoding256() throws { try signedDecoding(256) }
    func testFailedUnsignedAppendDoesNotPoisonFollowingBytes() throws {
        let encoder = try Self.coder.get().createEncoder(); try encoder.append("1", ofType: "u8")
        XCTAssertThrowsError(try encoder.append("256", ofType: "u8"))
        try encoder.append("2", ofType: "u8"); XCTAssertEqual(try encoder.encode(), Data([1, 2]))
    }
    func testFailedSignedAppendDoesNotPoisonFollowingBytes() throws {
        let encoder = try Self.coder.get().createEncoder(); try encoder.append("1", ofType: "i8")
        XCTAssertThrowsError(try encoder.append("128", ofType: "i8"))
        try encoder.append("-1", ofType: "i8"); XCTAssertEqual(try encoder.encode(), Data([1, 255]))
    }
    func testMixedSignedAndUnsignedFieldsPreserveExactWidthsAndCursor() throws {
        let coder = try Self.coder.get(), encoder = coder.createEncoder()
        try encoder.append("-2", ofType: "i16"); try encoder.append("16909060", ofType: "u32"); try encoder.append("-128", ofType: "i8")
        let wire = try encoder.encode(); XCTAssertEqual(wire, Data([254, 255, 4, 3, 2, 1, 128]))
        let decoder = try coder.createDecoder(from: wire)
        XCTAssertEqual(try decoder.read(type: "i16").stringValue, "-2"); XCTAssertEqual(try decoder.read(type: "u32").stringValue, "16909060"); XCTAssertEqual(try decoder.read(type: "i8").stringValue, "-128"); XCTAssertEqual(decoder.remained, 0)
    }

    // MARK: - Staking calls

    private func checkStakingCall<T: Codable>(_ call: RuntimeCall<T>, wire: Data) throws {
        let json = JSONEncoder.scaleCompatible()
        json.outputFormatting = .sortedKeys
        for factory in try Self.stakingCoders.get() {
            let encoder = factory.createEncoder()
            try encoder.append(call, ofType: GenericType.call.name)
            XCTAssertEqual(try encoder.encode(), wire, "spec \(factory.specVersion)")
            let decoder = try factory.createDecoder(from: wire)
            let decoded: RuntimeCall<T> = try decoder.read(of: GenericType.call.name)
            XCTAssertEqual(decoder.remained, 0)
            XCTAssertEqual(try json.encode(decoded), try json.encode(call))
        }
    }

    func testStakingBondPayeesHaveNoSeparateControllerArgument() throws {
        let account = Data(0..<32)
        let payees: [(RewardDestinationArg, Data)] = [
            (.staked, Data([0])), (.stash, Data([1])), (.controller, Data([2])),
            (.account(account), Data([3]) + account), (.none, Data([4]))
        ]
        for (payee, suffix) in payees {
            let call = RuntimeCall<BondCall>.bond(BondCall(value: 64, payee: payee))
            try checkStakingCall(call, wire: Data([17, 0, 1, 1]) + suffix)
        }
    }

    func testStakingBondCompactAmountsThroughUInt128Max() throws {
        let amounts: [(BigUInt, Data)] = [
            (0, Data([0])), (63, Data([252])), (16383, Data([253, 255])),
            (16384, Data([2, 0, 1, 0])), (BigUInt(1) << 30, Data([3, 0, 0, 0, 64])),
            ((BigUInt(1) << 128) - 1, Data([51]) + Data(repeating: 255, count: 16))
        ]
        for (amount, compact) in amounts {
            let call = RuntimeCall<BondCall>.bond(BondCall(value: amount, payee: .staked))
            try checkStakingCall(call, wire: Data([17, 0]) + compact + Data([0]))
        }
    }

    func testStakingNominationPreservesEachAccountInOrder() throws {
        let first = Data(0..<32)
        let second = Data(32..<64)
        let pair = NominateCall(targets: [second, first])
        try checkStakingCall(RuntimeCall<NominateCall>.nominate(pair), wire: Data([17, 5, 8]) + second + first)
        let empty = NominateCall(targets: [])
        try checkStakingCall(RuntimeCall<NominateCall>.nominate(empty), wire: Data([17, 5, 0]))
    }

    func testStakingBondAndNominationInAtomicBatch() throws {
        let account = Data(0..<32)
        let bond = RuntimeCall<BondCall>.bond(BondCall(value: 1, payee: .account(account)))
        let nominate = RuntimeCall<NominateCall>.nominate(NominateCall(targets: [account]))
        let encoder = JSONEncoder.scaleCompatible()
        let decoder = JSONDecoder.scaleCompatible(snakeCase: false)
        let calls = try [encoder.encode(bond), encoder.encode(nominate)].map { try decoder.decode(JSON.self, from: $0) }
        let batch = RuntimeCall(moduleName: "Utility", callName: "batch_all", args: BatchArgs(calls: calls))
        let expected = Data([11, 2, 8, 17, 0, 4, 3]) + account + Data([17, 5, 4]) + account
        for factory in try Self.stakingCoders.get() {
            let writer = factory.createEncoder()
            try writer.append(batch, ofType: GenericType.call.name)
            XCTAssertEqual(try writer.encode(), expected, "spec \(factory.specVersion)")
        }
    }

    func testStakingBondRejectsOverflowAndInvalidPayeeWidths() throws {
        let overflow = BigUInt(1) << 128
        let invalid = [BondCall(value: overflow, payee: .stash)] + [0, 31, 33].map {
            BondCall(value: 1, payee: .account(Data(repeating: 1, count: $0)))
        }
        let writer = try Self.coder.get().createEncoder()
        for args in invalid {
            XCTAssertThrowsError(try writer.append(RuntimeCall<BondCall>.bond(args), ofType: GenericType.call.name))
        }
        XCTAssertEqual(try writer.encode(), Data())
        let decoder = JSONDecoder.scaleCompatible()
        let tooLarge = Data(#"{"value":"340282366920938463463374607431768211456","payee":["Stash",null]}"#.utf8)
        let short = Data(#"{"value":"1","payee":["Account",["1"]]}"#.utf8)
        XCTAssertThrowsError(try decoder.decode(BondCall.self, from: tooLarge))
        XCTAssertThrowsError(try decoder.decode(BondCall.self, from: short))
    }

    func testStakingNominationRejectsInvalidPartitionsBeforeWriting() throws {
        let bytes = Data(0..<64)
        let writer = try Self.coder.get().createEncoder()
        let decoder = JSONDecoder.scaleCompatible()
        // All partitions concatenate to the same 64 bytes as a valid account pair.
        for cut in [0, 31, 33, 64] {
            let targets = [Data(bytes.prefix(cut)), Data(bytes.dropFirst(cut))]
            let call = RuntimeCall<NominateCall>.nominate(NominateCall(targets: targets))
            XCTAssertThrowsError(try writer.append(call, ofType: GenericType.call.name))
            let raw = try JSONEncoder.scaleCompatible().encode(["targets": targets])
            XCTAssertThrowsError(try decoder.decode(NominateCall.self, from: raw))
        }
        XCTAssertEqual(try writer.encode(), Data())
    }
}
