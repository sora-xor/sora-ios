// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import XCTest
@testable import NexusTransferCodec

/// On a network with the bridge the wallet reads a transaction both as an Uranai order and as a bridge transfer.
/// Exactly one of the two may accept it, and neither may accept a mixture.
final class ConnectTransactionKindTests: XCTestCase {
    private let now: UInt64 = 1_800_000_000_000
    private let network = TairaClient.networkBytes
    private var key = Data()
    private var buy = Data(), sell = Data(), transfer = Data(), otherRoute = Data()
    /// A transaction is: network, account, creation time, executable, lifetime, nonce, fees, metadata, attachments.
    private let executable = 3

    override func setUpWithError() throws {
        func file(_ name: String) throws -> [String: Any] {
            let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        }
        func bytes(_ source: [String: Any], _ name: String) throws -> Data {
            try XCTUnwrap(Data(base64Encoded: XCTUnwrap(source[name] as? String)))
        }
        let orders = try file("uranai-orders"), transfers = try file("bridge-transfer")
        key = try Curve25519.Signing.PrivateKey(rawRepresentation: bytes(orders, "seed")).publicKey.rawRepresentation
        // All of them from the test account on the wallet's network. Nothing inside them binds the two.
        func own(_ payload: Data) throws -> Data {
            var fields = try Archive(payload).fields(9)
            fields[0] = Data(count: 4) + field(network)
            fields[1] = try Archive(buy.isEmpty ? payload : buy).fields(9)[1]
            return join(fields)
        }
        buy = try own(bytes(orders, "buy"))
        sell = try own(bytes(orders, "sell"))
        transfer = try own(bytes(transfers, "payload"))
        otherRoute = try own(bytes(transfers, "otherRoute"))
    }

    private func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private func field(_ bytes: Data) -> Data {
        (bytes.count < 128 ? Data([UInt8(bytes.count)]) : Data([UInt8(bytes.count & 127 | 128), UInt8(bytes.count >> 7)])) + bytes
    }
    private func join(_ fields: [Data]) -> Data { fields.reduce(Data()) { $0 + field($1) } }

    /// Whether the two readers accept it: as an order, and as a bridge transfer.
    private func readings(_ payload: Data) -> [Bool] {
        [(try? ConnectOrder(payload: payload, controllerKey: key, network: network, now: now)) != nil,
         (try? ConnectBridgeTransfer(payload: payload, controllerKey: key, network: network, now: now)) != nil]
    }

    func testEveryAcceptedTransactionHasOneReading() {
        XCTAssertEqual(readings(buy), [true, false])
        XCTAssertEqual(readings(sell), [true, false])
        XCTAssertEqual(readings(transfer), [false, true])
        XCTAssertEqual(readings(otherRoute), [false, false])
    }

    func testAMixtureOfAnOrderAndABridgeTransferHasNoReading() throws {
        let order = try Archive(buy).fields(9), sale = try Archive(sell).fields(9), bridge = try Archive(transfer).fields(9)
        XCTAssertEqual(join(order), buy)
        // An order is a batch of instructions and calls, and a transfer a list with one instruction.
        func batch(_ items: [Data]) -> Data { little(UInt32(4)) + field(little(UInt64(items.count)) + join(items)) }
        func list(_ items: [Data]) -> Data { little(UInt32(0)) + field(little(UInt64(items.count)) + join(items)) }
        func items(_ executable: Data) throws -> [Data] {
            let reader = Archive(executable)
            _ = try reader.take(4)
            let inner = try Archive(reader.one())
            return try inner.fields(Int(inner.le(8)))
        }
        let bought = try items(order[executable])
        let (deposit, buyCall) = (bought[0], bought[1])
        let sellCall = try items(sale[executable])[0]
        let record = try items(bridge[executable])[0]
        let recordInBatch = little(UInt32(0)) + field(record)
        let depositInstruction = try Archive(Data(deposit.dropFirst(4))).one()
        // The same helpers write the two accepted forms.
        XCTAssertEqual(batch([deposit, buyCall]), order[executable])
        XCTAssertEqual(list([record]), bridge[executable])

        let mixtures = [
            batch([recordInBatch, deposit, buyCall]), batch([deposit, buyCall, recordInBatch]), batch([deposit, recordInBatch, buyCall]),
            batch([recordInBatch, buyCall]), batch([recordInBatch, sellCall]), batch([sellCall, recordInBatch]), batch([recordInBatch]),
            batch([deposit, recordInBatch]), batch([sellCall, sellCall]), batch([deposit, buyCall, sellCall]),
            list([record, depositInstruction]), list([depositInstruction, record]), list([depositInstruction]), list([record, record]),
            list([]), batch([]),
        ]
        for (index, mixture) in mixtures.enumerated() {
            for (name, envelope) in [("buy", order), ("sale", sale), ("transfer", bridge)] {
                var fields = envelope
                fields[executable] = mixture
                XCTAssertEqual(readings(join(fields)), [false, false], "\(index) in the envelope of the \(name)")
            }
        }
        // Either one in the envelope of the other.
        for (outside, inside) in [(order, bridge), (sale, bridge), (bridge, order), (bridge, sale)] {
            var fields = outside
            fields[executable] = inside[executable]
            XCTAssertEqual(readings(join(fields)), [false, false])
        }
    }
}
