// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A transaction whose only instruction is one `RecordSccpMessage`, read from the bytes that the wallet signs.
/// Every length, number, header and checksum has one accepted spelling, so bytes that differ anywhere either
/// show other values or are refused.
public struct ConnectBridgeTransfer: Equatable {
    public enum Target { case ton, solana, ethereum }
    public let target: Target
    public let symbol: String
    public let amount: String
    /// A TON account of workchain 0, a Solana account or an Ethereum address.
    public let recipient: Data
    /// In XOR.
    public let maximumFee: String
    public let routeRevision: UInt32
    /// More than the network first takes in one transfer. Its Parliament can change that, so this only informs.
    public let isAboveFirstLimit: Bool
    /// The bridge page gives every transfer a random one, so that two equal transfers stay two transactions.
    public let nonce: UInt32?
    public let signingDigest: Data

    // First 16 bytes of SHA-256("norito:v1:type-name\0" + "iroha_data_model::isi::sccp::RecordSccpMessage").
    private static let schema = "f126bbb2dfdc572548752e32de11607f"

    public init(payload: Data, controllerKey: Data, network: Data, now: UInt64) throws {
        try require(payload.count <= 4096 && network.count == 32)
        let header = try ConnectHeader(payload: payload, controllerKey: controllerKey, network: network, now: now)
        try require(header.metadata == Data(count: 8))
        nonce = header.nonce
        let executable = Archive(header.executable)
        try executable.match([0, 0, 0, 0])
        let instructions = try Archive(executable.one())
        try require(try instructions.le(8) == 1)
        let instruction = try Archive(instructions.one()).fields(2)
        try require(try Archive(instruction[0]).one() == Data("iroha.instruction.v1::sccp::RecordSccpMessage".utf8))
        let message = try Archive(Archive(instruction[1]).vec()).frame(Self.schema).fields(4)

        // The testnet routes by their `SccpNetworkV1` tag, with the token each locks. Every other tag is refused.
        // The bridge counts in 10^-9, in as many bits as the token of that network can hold.
        let recipientBytes: Int, largestAmount: String
        switch try message[0].uint(4) {
        case 69: (target, symbol) = (.ton, "XOR")
        case 70: (target, symbol) = (.ton, "KUSD")
        case 71: (target, symbol) = (.solana, "XOR")
        case 72: (target, symbol) = (.ethereum, "XOR")
        default: throw Invalid.payload
        }
        switch target {
        case .ton: (recipientBytes, largestAmount) = (36, "79228162514264337593543950335")
        case .solana: (recipientBytes, largestAmount) = (32, "18446744073709551615")
        case .ethereum: (recipientBytes, largestAmount) = (20, "340282366920938463463374607431768211455")
        }
        routeRevision = try UInt32(message[1].uint(4))
        try require(routeRevision > 0)

        amount = try ConnectFees.quantity(message[2])
        let units = Self.units(amount)
        try require(!Self.isGreater(units, than: largestAmount))
        isAboveFirstLimit = Self.isGreater(units, than: "1000000000000")

        var bytes = try Archive(message[3]).vec()
        try require(bytes.count == recipientBytes)
        if target == .ton {
            try require(bytes.prefix(4).allSatisfy { $0 == 0 }) // The bridge pays only accounts of workchain 0.
            bytes = Data(bytes.dropFirst(4))
        }
        try require(bytes.contains { $0 != 0 })
        recipient = bytes
        maximumFee = try ConnectFees(header.fees).total()
        signingDigest = payload.markedDigest
    }

    /// The amount in 10^-9, as decimal digits without leading zeros.
    private static func units(_ amount: String) -> String {
        let parts = amount.split(separator: ".")
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        return String((parts[0] + fraction + String(repeating: "0", count: 9 - fraction.count)).drop { $0 == "0" })
    }

    private static func isGreater(_ left: String, than right: String) -> Bool {
        left.count == right.count ? left > right : left.count > right.count
    }
}

/// What every transaction that Connect signs has in common: this network and account, a short life and
/// no attachments.
struct ConnectHeader {
    let authority: Data
    let executable: Data
    let fees: Data
    let metadata: Data
    let expires: UInt64
    let nonce: UInt32?

    init(payload: Data, controllerKey: Data, network: Data, now: UInt64) throws {
        let tx = try Archive(payload).fields(9)
        try require(tx[0] == Data([0, 0, 0, 0, 32]) + network)
        try require(try Archive(tx[1]).vec() == ConnectIdentity.controller(controllerKey))
        let created = try tx[2].uint(8)
        let expiry = Archive(tx[4])
        try expiry.match([1])
        let ttl = try expiry.one().uint(8)
        try require(ttl > 0 && ttl <= 900000 && created <= UInt64.max - ttl)
        try require(created > 0 && (created <= now || created - now <= 15000) && now < created + ttl)
        try require(tx[8] == Data([0]))
        if tx[5] == Data([0]) { nonce = nil } else {
            let option = Archive(tx[5])
            try option.match([1])
            nonce = try UInt32(option.one().uint(4))
            try require(nonce != 0)
        }
        (authority, executable, fees, metadata, expires) = (tx[1], tx[3], tx[6], tx[7], created + ttl)
    }
}

/// The most that the signer lets the network charge, each in XOR. The account itself pays.
struct ConnectFees {
    static let xor = "0187015a010d01fb0159019801410167019201b1016e0130018201950137012d"
    let caps: [(isNexus: Bool, amount: String)]
    let gas: UInt64?

    init(_ bytes: Data) throws {
        let policy = Archive(bytes)
        try policy.match([0, 0, 0, 0])
        let payment = try Archive(policy.one()).fields(2)
        let list = Archive(payment[0])
        let count = try list.le(8)
        try require(count <= 2)
        var caps = [(isNexus: Bool, amount: String)]()
        var previous = -1
        for _ in 0..<count {
            let item = try Archive(list.field()).fields(3)
            let kind = try item[0].uint(4)
            try require(kind <= 1 && Int(kind) > previous && item[1].hexValue == Self.xor)
            previous = Int(kind)
            caps.append((kind == 0, try Self.quantity(item[2])))
        }
        try list.end()
        self.caps = caps
        let option = Archive(payment[1])
        switch try option.le(1) {
        case 0:
            try option.end()
            gas = nil
        case 1:
            let limit = try option.one().uint(8)
            try require(limit > 0 && limit <= 9_007_199_254_740_991)
            gas = limit
        default:
            throw Invalid.payload
        }
    }

    /// A positive decimal with at most nine places (XOR_QUANTITY_SCALE in iroha_primitives) and no trailing zero.
    static func quantity(_ bytes: Data) throws -> String {
        let fields = try Archive(bytes).fields(2)
        let scale = try fields[1].uint(4)
        try require(scale <= 9)
        let value = try Archive(fields[0]).decimal(scale: scale)
        try require(value != "0")
        return value
    }

    /// Both caps together. Nothing near 2^64 units of 10^-9 XOR is a fee, so that is refused.
    func total() throws -> String {
        var units: UInt64 = 0
        for cap in caps {
            let parts = cap.amount.split(separator: ".")
            let fraction = parts.count == 2 ? String(parts[1]) : ""
            guard let value = UInt64(parts[0] + fraction + String(repeating: "0", count: 9 - fraction.count)) else {
                throw Invalid.payload
            }
            let sum = units.addingReportingOverflow(value)
            try require(!sum.overflow)
            units = sum.partialValue
        }
        let whole = String(units / 1_000_000_000)
        var fraction = String(String(units % 1_000_000_000 + 1_000_000_000).dropFirst())
        while fraction.last == "0" { fraction.removeLast() }
        return fraction.isEmpty ? whole : whole + "." + fraction
    }
}
