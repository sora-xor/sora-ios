// SPDX-License-Identifier: Apache-2.0
import Foundation
import XCTest
@testable import NexusTransferCodec

/// `bridge-transfer.json` comes from the encoder of the TONSWAP website, by way of Fearless Wallet.
final class ConnectBridgeTransferTests: XCTestCase {
    private var vector: [String: Any] = [:]
    private var key = Data()
    private let network = Data(repeating: 0x11, count: 32)
    private let now: UInt64 = 1_800_000_000_000
    private var transfer = Data()

    // Offsets inside the message.
    private let networkTag = 1, revision = 6, mantissa = 16, scale = 19

    override func setUpWithError() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "bridge-transfer", withExtension: "json"))
        vector = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        key = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(vector["publicKey"] as? String)))
        XCTAssertEqual(vector["networkIdHex"] as? String, network.hexValue)
        XCTAssertEqual((vector["created"] as? NSNumber)?.uint64Value, now)
        transfer = try payload("payload")
    }

    private func payload(_ name: String, of route: String? = nil) throws -> Data {
        let source = try route.map { try XCTUnwrap(vector[$0] as? [String: Any]) } ?? vector
        return try XCTUnwrap(Data(base64Encoded: XCTUnwrap(source[name] as? String)))
    }

    private func review(_ payload: Data, key: Data? = nil, network: Data? = nil, now: UInt64? = nil) -> ConnectBridgeTransfer? {
        try? ConnectBridgeTransfer(payload: payload, controllerKey: key ?? self.key,
                                   network: network ?? self.network, now: now ?? self.now)
    }

    /// Changes the message inside its frame and gives the frame a right checksum again.
    private func edited(_ original: Data? = nil, _ change: (inout [UInt8]) -> Void) -> Data {
        var bytes = [UInt8](original ?? transfer)
        let start = bytes.indices.first { bytes[$0...].starts(with: Array("NRT0".utf8)) }!
        let body = start + 40 ..< start + 40 + Int(bytes[start + 23])
        var message = Array(bytes[body])
        change(&message)
        XCTAssertEqual(message.count, body.count)
        bytes.replaceSubrange(body, with: message)
        let checksum = Archive.crc(Data(message))
        for index in 0 ..< 8 { bytes[start + 31 + index] = UInt8(truncatingIfNeeded: checksum >> (8 * UInt64(index))) }
        return Data(bytes)
    }

    func testEveryRouteShowsWhatItsBytesSay() throws {
        XCTAssertEqual(edited { _ in }, transfer)
        for (route, name, target, symbol, hash) in [
            (nil, "payload", ConnectBridgeTransfer.Target.ton, "XOR", "signingHash"),
            (nil, "kusd", .ton, "KUSD", "kusdSigningHash"),
            ("solana", "payload", .solana, "XOR", "signingHash"),
            ("ethereum", "payload", .ethereum, "XOR", "signingHash"),
        ] as [(String?, String, ConnectBridgeTransfer.Target, String, String)] {
            let shown = try XCTUnwrap(review(payload(name, of: route)))
            XCTAssertEqual(shown.target, target)
            XCTAssertEqual(shown.symbol, symbol)
            XCTAssertEqual(shown.amount, "12.375")
            XCTAssertEqual(shown.maximumFee, "0.25")
            XCTAssertEqual(shown.routeRevision, 3)
            XCTAssertEqual(shown.nonce, 7)
            XCTAssertFalse(shown.isAboveFirstLimit)
            XCTAssertEqual(shown.recipient.count, target == .ethereum ? 20 : 32)
            let source = route.flatMap { vector[$0] as? [String: Any] } ?? vector
            XCTAssertEqual(shown.signingDigest.hexValue, source[hash] as? String)
        }
    }

    func testAnAmountAboveTheFirstLimitIsMarkedAndNotRefused() throws {
        let above = try XCTUnwrap(review(payload("aboveLimit")))
        XCTAssertTrue(above.isAboveFirstLimit)
        let limit = try XCTUnwrap(review(payload("atLimit")))
        XCTAssertEqual(limit.amount, "1000")
        XCTAssertFalse(limit.isAboveFirstLimit)
    }

    func testOnlyTheFourTestnetRoutesAreKnown() throws {
        let forms = try [(transfer, [69, 70]), (payload("payload", of: "solana"), [71]), (payload("payload", of: "ethereum"), [72])]
        for tag in 0 ... 255 {
            for (payload, tags) in forms {
                let shown = review(edited(payload) { $0[networkTag] = UInt8(tag) })
                XCTAssertEqual(shown != nil, tags.contains(tag), "tag \(tag)")
            }
        }
        for byte in 1 ... 3 { XCTAssertNil(review(edited { $0[networkTag + byte] = 1 })) }
        XCTAssertNil(try review(payload("otherRoute")))
        // The tag alone says which token is locked, so a wallet can never show another one for it.
        XCTAssertEqual(review(edited { $0[networkTag] = 70 })?.symbol, "KUSD")
        XCTAssertEqual(try review(edited(payload("kusd")) { $0[networkTag] = 69 })?.symbol, "XOR")
    }

    func testARecipientThatTheBridgeCannotPayIsRefused() throws {
        for name in ["masterchain", "emptyAccount", "shortRecipient"] { XCTAssertNil(try review(payload(name)), name) }
        for (route, size) in [("solana", 32), ("ethereum", 20)] {
            XCTAssertNil(try review(edited(payload("payload", of: route)) { message in
                message.replaceSubrange(message.count - size ..< message.count, with: repeatElement(0, count: size))
            }), route)
        }
    }

    func testAnAmountOrRevisionThatTheBridgeCannotCarryIsRefused() {
        func amount(_ value: Int16) -> Data {
            edited { $0[mantissa] = UInt8(truncatingIfNeeded: value); $0[mantissa + 1] = UInt8(truncatingIfNeeded: value >> 8) }
        }
        XCTAssertEqual(review(edited { $0[scale] = 4 })?.amount, "1.2375")
        XCTAssertEqual(review(edited { $0[scale] = 9 })?.amount, "0.000012375")
        XCTAssertNil(review(edited { $0[scale] = 10 }))
        XCTAssertNil(review(amount(12_370))) // 12.370
        XCTAssertNil(review(amount(0)))
        XCTAssertNil(review(amount(-12_375)))
        XCTAssertNil(review(amount(75))) // 75 needs one byte only
        XCTAssertNil(review(edited { $0.replaceSubrange(revision ..< revision + 4, with: [0, 0, 0, 0]) }))
        XCTAssertEqual(review(edited { $0[revision] = 4 })?.routeRevision, 4)
    }

    /// What a target can take is counted in 10^-9: 96 bits on TON, 64 on Solana and 128 on Ethereum.
    func testEachNetworkHasItsOwnLargestAmount() throws {
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        func field(_ bytes: Data) -> Data {
            (bytes.count < 128 ? Data([UInt8(bytes.count)]) : Data([UInt8(bytes.count & 127 | 128), UInt8(bytes.count >> 7)])) + bytes
        }
        func vector(_ bytes: Data) -> Data { little(UInt64(bytes.count)) + bytes }
        func payload(_ tag: UInt32, _ units: Data, _ recipient: Data) -> Data {
            let message = field(little(tag)) + field(little(UInt32(3))) +
                field(field(little(UInt32(units.count)) + units) + field(little(UInt32(9)))) + field(vector(recipient))
            let frame = Data("NRT0".utf8) + Data([0, 0]) +
                Data([0xf1, 0x26, 0xbb, 0xb2, 0xdf, 0xdc, 0x57, 0x25, 0x48, 0x75, 0x2e, 0x32, 0xde, 0x11, 0x60, 0x7f, 0]) +
                little(UInt64(message.count)) + little(Archive.crc(message)) + Data([2]) + message
            let instruction = field(field(Data("iroha.instruction.v1::sccp::RecordSccpMessage".utf8))) + field(vector(frame))
            let executable = little(UInt32(0)) + field(little(UInt64(1)) + field(instruction))
            // The first three fields and everything after the executable stay as the website wrote them.
            let head = 1 + 37 + 1 + 58 + 1 + 8
            let length = Int(transfer[head] & 127) | Int(transfer[head + 1]) << 7
            return Data(transfer[..<head]) + field(executable) + Data(transfer[(head + 2 + length)...])
        }
        let account = Data(repeating: 7, count: 32)
        for (tag, bytes, recipient, largest) in [
            (69, 12, Data(count: 4) + account, "79228162514264337593.543950335"),
            (70, 12, Data(count: 4) + account, "79228162514264337593.543950335"),
            (71, 8, account, "18446744073.709551615"),
            (72, 16, Data(repeating: 7, count: 20), "340282366920938463463374607431.768211455"),
        ] as [(UInt32, Int, Data, String)] {
            let maximum = Data(repeating: 0xff, count: bytes) + Data([0])
            XCTAssertEqual(review(payload(tag, maximum, recipient))?.amount, largest)
            // One unit more ends in a 6, so it has no trailing zero either.
            XCTAssertNil(review(payload(tag, Data(count: bytes) + Data([1]), recipient)), "tag \(tag)")
        }
    }

    func testEveryAlteredMissingOrExtraByteIsRefusedOrShown() throws {
        let original = try XCTUnwrap(review(transfer))
        // Eight bytes each: when it was created and how long it lives, which stands right before the nonce.
        let nonce = try nonceField()
        let clock = Array(98 ..< 106) + Array(nonce - 8 ..< nonce)
        // One bit says whether the cap is for the network's own fee or for gas. The account pays at most the same amount.
        let feeKind = nonce + 24
        XCTAssertEqual(transfer[feeKind - 1 ..< feeKind + 4], Data([4, 0, 0, 0, 0]))
        for index in transfer.indices {
            for bit in 0 ..< 8 {
                var bytes = transfer
                bytes[index] ^= 1 << UInt8(bit)
                guard let changed = review(bytes) else { continue }
                // Only the clock, the nonce and the fee have no checksum of their own. The fee is on the screen, the
                // clock is limited, and the nonce moves nothing.
                XCTAssertNotEqual(changed.signingDigest, original.signingDigest)
                XCTAssertTrue(changed.maximumFee != original.maximumFee || changed.nonce != original.nonce || clock.contains(index) ||
                    (index == feeKind && bit == 0), "byte \(index)")
                XCTAssertEqual([changed.amount, changed.symbol, changed.recipient.hexValue], [original.amount, original.symbol, original.recipient.hexValue])
                XCTAssertEqual(changed.target, original.target)
                XCTAssertEqual(changed.routeRevision, original.routeRevision)
            }
        }
        for size in 0 ..< transfer.count { XCTAssertNil(review(Data(transfer.prefix(size)))) }
        for extra in [0, 1, 255] as [UInt8] { XCTAssertNil(review(transfer + Data([extra]))) }
        // With a right checksum a changed message is another transfer, and the review says so.
        for index in 0 ..< 68 {
            for bit in 0 ..< 8 {
                guard let changed = review(edited { $0[index] ^= 1 << UInt8(bit) }) else { continue }
                XCTAssertTrue(changed.amount != original.amount || changed.symbol != original.symbol ||
                    changed.recipient != original.recipient || changed.routeRevision != original.routeRevision, "message byte \(index)")
            }
        }
    }

    /// The field after the lifetime: its length 6, present, length 4, then the number 7 of the fixture.
    private func nonceField() throws -> Int {
        let field = Data([6, 1, 4, 7, 0, 0, 0])
        let places = (0 ... transfer.count - field.count).filter { transfer[$0 ..< $0 + field.count] == field }
        XCTAssertEqual(places.count, 1)
        return try XCTUnwrap(places.first)
    }

    func testATransferMayCarryANonceOtherThanZero() throws {
        let at = try nonceField()
        func with(_ option: [UInt8]) -> ConnectBridgeTransfer? {
            review(Data(transfer[..<at]) + Data(option) + Data(transfer[(at + 7)...]))
        }
        XCTAssertEqual(with([6, 1, 4, 7, 0, 0, 0])?.nonce, 7)
        XCTAssertEqual(with([6, 1, 4, 255, 255, 255, 255])?.nonce, .max)
        let none = try XCTUnwrap(with([1, 0]))
        XCTAssertNil(none.nonce)
        XCTAssertEqual(none.amount, "12.375")
        for bad in [[6, 1, 4, 0, 0, 0, 0], [6, 2, 4, 7, 0, 0, 0], [5, 1, 3, 7, 0, 0], [2, 0, 0]] as [[UInt8]] {
            XCTAssertNil(with(bad), "\(bad)")
        }
    }

    func testOnlyACurrentTransferOfThisAccountOnThisNetworkCanBeReviewed() {
        XCTAssertNil(review(transfer, key: Data(repeating: 1, count: 32)))
        XCTAssertNil(review(transfer, network: Data(repeating: 0x13, count: 32)))
        XCTAssertNotNil(review(transfer, now: now + 119_999))
        XCTAssertNil(review(transfer, now: now + 120_000))
        XCTAssertNotNil(review(transfer, now: now - 15_000))
        XCTAssertNil(review(transfer, now: now - 15_001))
    }

    func testBothFeeCapsAreAddedExactly() throws {
        func fees(_ caps: [(UInt32, UInt8, UInt32)], gas: Data = Data([0])) -> Data {
            func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
            func field(_ bytes: Data) -> Data { Data([UInt8(bytes.count)]) + bytes }
            let xor = Data(stride(from: 0, to: ConnectFees.xor.count, by: 2).map { offset -> UInt8 in
                let start = ConnectFees.xor.index(ConnectFees.xor.startIndex, offsetBy: offset)
                return UInt8(ConnectFees.xor[start ..< ConnectFees.xor.index(start, offsetBy: 2)], radix: 16)!
            })
            var list = little(UInt64(caps.count))
            for (kind, value, scale) in caps {
                list += field(field(little(kind)) + field(xor) + field(field(little(UInt32(1)) + Data([value])) + field(little(scale))))
            }
            return Data(count: 4) + field(field(list) + field(gas))
        }
        XCTAssertEqual(try ConnectFees(fees([])).total(), "0")
        XCTAssertEqual(try ConnectFees(fees([(0, 25, 2)])).total(), "0.25")
        XCTAssertEqual(try ConnectFees(fees([(0, 25, 2), (1, 5, 9)])).total(), "0.250000005")
        XCTAssertEqual(try ConnectFees(fees([(0, 25, 2), (1, 75, 2)])).total(), "1")
        XCTAssertThrowsError(try ConnectFees(fees([(1, 25, 2), (0, 5, 9)])))
        XCTAssertThrowsError(try ConnectFees(fees([(0, 25, 2), (0, 5, 9)])))
        XCTAssertThrowsError(try ConnectFees(fees([(2, 25, 2)])))
        XCTAssertThrowsError(try ConnectFees(fees([(0, 50, 2)])))
        XCTAssertThrowsError(try ConnectFees(fees([(0, 5, 10)])))
        XCTAssertThrowsError(try ConnectFees(fees([], gas: Data([2]))))
        XCTAssertThrowsError(try ConnectFees(fees([], gas: Data([0, 0]))))
    }
}
