// SPDX-License-Identifier: Apache-2.0
import Foundation

private enum Invalid: Error { case payload }
private func require(_ ok: Bool) throws {
    guard ok else { throw Invalid.payload }
}

private func polymod(_ words: [Int]) -> Int {
    let generators = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]
    var residue = 1
    for word in words {
        let top = residue >> 25
        residue = ((residue & 0x1ffffff) << 5) ^ word
        for i in 0..<5 where top & (1 << i) != 0 { residue ^= generators[i] }
    }
    return residue ^ 0x2bc830a3
}

public enum ConnectIdentity {
    public static func controller(_ key: Data) throws -> Data {
        // Connect signs with Ed25519 only.
        guard let key = NexusPublicKey(key, .ed25519) else { throw NexusTransferCodec.Error.invalidKey }
        return NexusAccountID(key).bytes
    }

    public static func taira(_ id: Data) throws -> String {
        try require(id.count == 50 && id.first != 0)
        let symbols = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyzｲﾛﾊﾆﾎﾍﾄﾁﾘﾇﾙｦﾜｶﾖﾀﾚｿﾂﾈﾅﾗﾑｳヰﾉｵｸﾔﾏｹﾌｺｴﾃｱｻｷﾕﾒﾐｼヱﾋﾓｾｽ")
        var digits = [Int]()
        var words = [3, 3, 3, 0, 19, 14, 24]
        var bits = 0, buffer = 0
        for byte in id {
            var carry = Int(byte)
            for i in digits.indices {
                carry += digits[i] * 256
                digits[i] = carry % symbols.count
                carry /= symbols.count
            }
            while carry != 0 {
                digits.append(carry % symbols.count)
                carry /= symbols.count
            }
            buffer = (buffer << 8 | Int(byte)) & 4095
            bits += 8
            while bits >= 5 {
                bits -= 5
                words.append(buffer >> bits & 31)
            }
        }
        let check = polymod(words + Array(repeating: 0, count: 6))
        let suffix = (0..<6).reversed().map { symbols[(check >> (5 * $0)) & 31] }
        return "test" + String(digits.reversed().map { symbols[$0] } + suffix)
    }

    static func vault(_ address: String) throws -> Data {
        try require(address.utf8.count == 60 && address.hasPrefix("irohac1"))
        let table = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
        let words = address.utf8.dropFirst(7).compactMap { table.firstIndex(of: $0) }
        let prefix = Array("irohac".utf8)
        let hrp = prefix.map { Int($0 >> 5) } + [0] + prefix.map { Int($0 & 31) }
        try require(words.count == 53 && polymod(hrp + words) == 0 && words[46] & 7 == 0)
        // ContractAddress V1 followed by the universal dataspace (u64 zero).
        try require(words[0] == 0 && words[1] == 4 && words[2..<14].allSatisfy { $0 == 0 } && words[14] < 8)
        func size(_ n: Int) -> Data { withUnsafeBytes(of: UInt64(n).bigEndian) { Data($0) } }
        func framed(_ s: String) -> Data { size(s.utf8.count) + Data(s.utf8) }
        let input = Data([20]) + framed("iroha:contract-subject:v1") + size(1) + framed(address)
        return Data([20, 0]) + Blake2b.hash384(input, personal: NexusAccountID.personalization)
    }
}

// Bounded reader for compact Norito. Every sub-reader must be exhausted.
private final class Archive {
    private var data: Data
    init(_ data: Data) { self.data = data }
    func take(_ n: Int) throws -> Data {
        try require(n >= 0 && data.count >= n)
        defer { data.removeFirst(n) }
        return Data(data.prefix(n))
    }
    func end() throws { try require(data.isEmpty) }
    func match(_ b: [UInt8]) throws { try require(try take(b.count) == Data(b)) }
    func le(_ n: Int) throws -> UInt64 {
        try require(n <= 8)
        return try take(n).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
    func field() throws -> Data {
        var n = 0
        for shift in [0, 7, 14] {
            let byte = Int(try le(1))
            n |= (byte & 127) << shift
            if byte < 128 {
                try require(shift == 0 || byte != 0)
                return try take(n)
            }
        }
        throw Invalid.payload
    }
    func fields(_ count: Int) throws -> [Data] {
        let values = try (0..<count).map { _ in try field() }
        try end()
        return values
    }
    func one() throws -> Data { try fields(1)[0] }
    func vec() throws -> Data {
        let n = try le(8)
        try require(n == UInt64(data.count))
        return data
    }
    // Preserve the exact 512-bit mantissa for fees, shares and sale proceeds.
    // Convert base 256 to decimal without floating point or truncation.
    func decimal(scale: UInt64 = 0) throws -> String {
        let n = try le(4)
        try require(n == UInt64(data.count) && n <= 64 && scale <= 28)
        if let high = data.last {
            try require(high < 128 && (high != 0 || (data.count > 1 && data[data.endIndex - 2] >= 128)))
        }
        var digits = [0]
        for byte in data.reversed() {
            var carry = Int(byte)
            for i in digits.indices {
                carry += digits[i] * 256
                digits[i] = carry % 10
                carry /= 10
            }
            while carry > 0 { digits.append(carry % 10); carry /= 10 }
        }
        try require(scale == 0 || digits[0] != 0)
        while digits.count <= Int(scale) { digits.append(0) }
        var display = digits.reversed().map(String.init).joined()
        if scale != 0 { display.insert(".", at: display.index(display.endIndex, offsetBy: -Int(scale))) }
        return display
    }
    func number() throws -> UInt64 {
        let n = try le(4)
        try require(n == UInt64(data.count) && n <= 8)
        if let high = data.last {
            try require(high < 128 && (high != 0 || (data.count > 1 && data[data.endIndex - 2] >= 128)))
        }
        let value = try le(Int(n))
        try require(value <= 9_007_199_254_740_991)
        return value
    }
    func frame(_ schema: String, flags: UInt8 = 2) throws -> Archive {
        try match([78, 82, 84, 48, 0, 0])
        try require(try take(16).hexValue == schema)
        try match([0])
        let size = try le(8), crc = try le(8)
        try match([flags])
        try require(size == UInt64(data.count))
        try require(Self.crc(data) == crc)
        return Archive(data)
    }
    static func crc(_ data: Data) -> UInt64 {
        var value = UInt64.max
        for byte in data {
            value ^= UInt64(byte)
            for _ in 0..<8 { value = (value >> 1) ^ (value & 1 == 1 ? 0xc96c5795d7870f42 : 0) }
        }
        return ~value
    }
    func atom(name: Bool = false) throws -> Archive {
        try match([2, 0, 0, 0])
        let tlv = try Archive(Archive(one()).vec())
        try tlv.match([0, name ? 3 : 17, 1])
        let n = try tlv.take(4).reduce(0) { $0 << 8 | Int($1) }
        let inner = try tlv.take(n)
        try require(try tlv.take(32) == inner.markedDigest)
        try tlv.end()
        return try Archive(inner).frame(name ? "b73a6bf4d29e5b67bc7360d7dc5ea5b9" : "07c039457363b9e1d36bbd31d93dec4a",
                                         flags: name ? 2 : 0)
    }
}

private extension Data {
    var hexValue: String { map { String(format: "%02x", $0) }.joined() }
    var markedDigest: Data {
        var hash = Blake2b.hash256(self)
        hash[31] |= 1
        return hash
    }
    func ascii() throws -> String {
        try require(!isEmpty && allSatisfy { (33...126).contains($0) })
        return String(decoding: self, as: UTF8.self)
    }
    func uint(_ size: Int) throws -> UInt64 {
        try require(count == size)
        return try Archive(self).le(size)
    }
}

// Only a transfer plus buy or one sell call is eligible. Unknown fields, fee
// sponsors, alternate assets, extra calls and malformed archives fail closed.
public struct ConnectOrder {
    public enum Side { case buy, sell }
    public let side: Side
    public let message: String
    public let signingDigest: Data
    public static let codeHash = "11ce5227443125c771356e8e2f62f48d73ef023becb419ce22cf0dcb8fd15181"
    public static let abiHash = "53704f53d8ca5eef21077f3f678b89dcd3d248a7ad25eb5e33514743dcd72ca5"
    private static let asset = "0187015a010d01fb0159019801410167019201b1016e0130018201950137012d"

    public init(payload: Data, controllerKey: Data, network: Data, now: UInt64) throws {
        try require(payload.count <= 16384 && network == TairaClient.networkBytes)
        let tx = try Archive(payload).fields(9)
        try require(tx[0] == Data([0,0,0,0,32]) + network)
        try require(try Archive(tx[1]).vec() == ConnectIdentity.controller(controllerKey))
        let created = try tx[2].uint(8)
        let expiry = Archive(tx[4])
        try expiry.match([1])
        let ttl = try expiry.one().uint(8)
        try require(ttl > 0 && ttl <= 900000 && created <= UInt64.max - ttl)
        try require(created > 0 && (created <= now || created - now <= 15000) && now < created + ttl && tx[5] == Data([0]) && tx[8] == Data([0]))
        let exec = Archive(tx[3])
        try exec.match([4,0,0,0])
        let batch = try Archive(exec.one())
        let count = try batch.le(8)
        try require(count == 1 || count == 2)
        let entries = try batch.fields(Int(count))
        side = count == 2 ? .buy : .sell
        let call = Archive(entries[Int(count) - 1])
        try call.match([1,0,0,0])
        let action = try Archive(call.one()).fields(4)
        let address = try Archive(action[0]).one().ascii()
        let vault = try ConnectIdentity.vault(address)
        try require(action[1].hexValue == Self.codeHash)
        try require(try Archive(action[2]).one().ascii() == (side == .buy ? "buy" : "sell"))
        let args = Archive(action[3])
        try args.match([1])
        let record = try Archive(args.one()).vec()
        let body = try Archive(record).frame("87eabd05a0dae4719e421ca815f34449").fields(2)
        let schema = side == .buy
            ? "9cae63ee265fc5c61d4f9887de67e453c5d90bb545c050ab417b101dc6e667ef"
            : "49ce652a06d5f4f286fb43652751c12269e7107b84f156010026c93ee3eab0e5"
        try require(body[0].hexValue == schema)
        let list = Archive(body[1])
        try require(try list.le(8) == 4)
        let values = try list.fields(4)
        let market = try Archive(values[0]).atom(name: true).one().ascii()
        try require(market.utf8.count <= 255 && market.range(of: #"^[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil)
        let outcome = try Archive(values[1]).atom().number()
        let instruction: Data?
        let details: String
        let payloadJSON: String
        switch side {
        case .buy:
            let cash = try Archive(values[2]).atom().number()
            let minimum = try Archive(values[3]).atom().decimal()
            try require(outcome < 32 && cash > 0)

            let transfer = Archive(entries[0])
            try transfer.match([0,0,0,0])
            let instructionBytes = try transfer.one()
            instruction = instructionBytes
            let instr = try Archive(instructionBytes).fields(2)
            try require(try Archive(instr[0]).one().ascii() == "iroha.transfer")
            let wire = try Archive(Archive(instr[1]).vec()).frame("a4174c78d6341f8f98fc2adae8ed67b9")
            try wire.match([2,0,0,0])
            let payment = try Archive(wire.one()).fields(3)
            let source = try Archive(payment[0]).fields(3)
            try require(source[0] == tx[1] && source[1].hexValue == Self.asset && source[2] == Data(count: 4))
            let amount = try Archive(payment[1]).fields(2)
            try require(try Archive(amount[0]).number() == cash && amount[1] == Data(count: 4))
            try require(try Archive(payment[2]).vec() == vault)
            payloadJSON = #"{"collateral_in":"\#(cash)","market_id":"\#(market)","min_shares_out":"\#(minimum)","outcome_index":"\#(outcome)"}"#
            details = "Transfer: \(cash) XOR\nMinimum shares: \(minimum)\nVault: \(try ConnectIdentity.taira(vault))"
        case .sell:
            let shares = try Archive(values[2]).atom().decimal()
            let minimum = try Archive(values[3]).atom().decimal()
            try require(outcome < 32 && shares != "0" && minimum != "0")
            instruction = nil
            payloadJSON = #"{"market_id":"\#(market)","min_collateral_out":"\#(minimum)","outcome_index":"\#(outcome)","shares_in":"\#(shares)"}"#
            details = "Shares to sell: \(shares)\nMinimum proceeds: \(minimum) XOR before fees"
        }
        let fee = try Self.fee(tx[6])
        let sourceLabel = try Self.metadata(tx[7], address: address, instruction: instruction, record: record, payload: payloadJSON)
        signingDigest = payload.markedDigest
        message = """
        Uranai · \(side == .buy ? "Buy" : "Sell") on Taira
        Market: \(market)
        Outcome index: \(outcome)
        \(details)
        \(fee)
        Asset (XOR): 6TEAJqbb8oEPmLncoNiMRbLEK6tw
        Contract: \(address)
        Code: \(Self.codeHash)
        ABI: \(Self.abiHash)
        Expires (Unix ms): \(created + ttl)
        Transaction digest: \(signingDigest.hexValue)\(sourceLabel)
        """
    }

    private static func fee(_ bytes: Data) throws -> String {
        let policy = Archive(bytes)
        try policy.match([0,0,0,0])
        let payment = try Archive(policy.one()).fields(2)
        let fees = Archive(payment[0])
        let count = try fees.le(8)
        try require(count <= 2)
        var caps = [String]()
        var previous = -1
        for _ in 0..<count {
            let item = try Archive(fees.field()).fields(3)
            let kind = try item[0].uint(4)
            try require(kind <= 1 && Int(kind) > previous && item[1].hexValue == asset)
            previous = Int(kind)
            let quantity = try Archive(item[2]).fields(2)
            let scale = try quantity[1].uint(4)
            try require(scale <= 9) // XOR_QUANTITY_SCALE in iroha_primitives.
            let value = try Archive(quantity[0]).decimal(scale: scale)
            try require(value != "0")
            caps.append((kind == 0 ? "Nexus fee cap: " : "Pipeline gas fee cap: ") + value)
        }
        try fees.end()
        if caps.isEmpty { caps.append("Fee cap: 0") }
        let gas = Archive(payment[1])
        try gas.match([1])
        let limit = try gas.one().uint(8)
        try require(limit > 0 && limit <= 9_007_199_254_740_991)
        caps.append("Gas limit: \(limit)")
        return caps.joined(separator: "\n")
    }

    private static func metadata(_ bytes: Data, address: String, instruction: Data?, record: Data, payload: String) throws -> String {
        func digest(_ data: Data) throws -> String {
            guard let hash = AssetDefinitionAddressBlake3.hashSingleChunk(data) else { throw Invalid.payload }
            return hash.hexValue
        }
        func le(_ n: UInt64) -> Data { withUnsafeBytes(of: n.littleEndian) { Data($0) } }
        let prefix: String
        if let instruction {
            var framed = Data([78,82,84,48,0,0,134,42,125,119,7,93,77,35,255,108,18,97,219,2,120,17,0])
            framed += le(UInt64(instruction.count)) + le(Archive.crc(instruction)) + Data([2]) + instruction
            let transferHash = try digest(Data("iroha:contract-call-batch-instruction:v1\0".utf8) + framed)
            prefix = #"{"index":0,"instruction_digest_hex":"\#(transferHash)","kind":"instruction","wire_id":"iroha.transfer"},"#
        } else {
            prefix = ""
        }
        let selector = instruction == nil ? "sell" : "buy"
        let index = instruction == nil ? 0 : 1
        let argumentsHash = try digest(Data("iroha:contract-call-batch-arguments:v1\0".utf8) + Data([1]) + record)
        let payloadHash = try digest(Data(payload.utf8))
        // All string substitutions have already passed escape-free ASCII checks.
        let last = #"{"abi_hash_hex":"\#(abiHash)","arguments_digest_hex":"\#(argumentsHash)","code_hash_hex":"\#(codeHash)","contract_address":"\#(address)","dataspace":"universal","entrypoint":"\#(selector)","index":\#(index),"kind":"contract_call","payload_digest_hex":"\#(payloadHash)"}"#
        let binding = #"{"items":[\#(prefix)\#(last)],"version":1}"#
        let hash = try digest(Data(("iroha:contract-call-batch-binding:v1\0" + binding).utf8))
        let expected = #"{"binding":\#(binding),"binding_digest_hex":"\#(hash)"}"#
        let meta = Archive(bytes)
        let n = try meta.le(8)
        try require(n == 1 || n == 2)
        func entry(_ name: String) throws -> Data {
            let pair = try Archive(meta.field()).fields(2)
            try require(try Archive(pair[0]).one().ascii() == name)
            return try Archive(Archive(pair[1]).one()).one()
        }
        try require(try entry("contract_batch_binding_v1") == Data(expected.utf8))
        var label = ""
        if n == 2 {
            let source = try entry("source").ascii()
            try require(source.range(of: #"^"[a-zA-Z0-9_.-]{1,64}"$"#, options: .regularExpression) != nil)
            label = "\nSource metadata: \(source)"
        }
        try meta.end()
        return label
    }
}
