// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SSFCrypto

// The Ethereum encodings the HASHI bridge needs, written here so that no
// third-party Ethereum library is linked: strict hex, EIP-55 addresses, RLP
// and the Solidity ABI for the bridge and ERC-20 calls. Every encoder is
// pinned byte for byte by HashiBridgeVectorTests (ethers 6.13.4 vectors and
// real mainnet transaction inputs).

enum EthereumCodingError: Error, Equatable {
    case invalidHex
    case invalidLength(expected: Int, actual: Int)
    case invalidAddress
    case badChecksum
    case valueTooLarge
    case invalidABIResult
}

enum EthereumHex {
    /// Strict hex: optional `0x`, an even number of hex digits.
    static func data(_ value: String) throws -> Data {
        var digits = Substring(value)
        if digits.hasPrefix("0x") || digits.hasPrefix("0X") { digits = digits.dropFirst(2) }
        guard digits.utf8.count.isMultiple(of: 2) else { throw EthereumCodingError.invalidHex }
        var result = Data(capacity: digits.utf8.count / 2)
        var high: UInt8?
        for byte in digits.utf8 {
            let nibble: UInt8
            switch byte {
            case 48 ... 57: nibble = byte - 48
            case 65 ... 70: nibble = byte - 55
            case 97 ... 102: nibble = byte - 87
            default: throw EthereumCodingError.invalidHex
            }
            if let value = high {
                result.append(value << 4 | nibble)
                high = nil
            } else {
                high = nibble
            }
        }
        return result
    }

    static func data(_ value: String, length: Int) throws -> Data {
        let bytes = try data(value)
        guard bytes.count == length else {
            throw EthereumCodingError.invalidLength(expected: length, actual: bytes.count)
        }
        return bytes
    }

    static func string(_ data: Data, prefix: Bool = true) -> String {
        let digits = data.map { String(format: "%02x", $0) }.joined()
        return prefix ? "0x" + digits : digits
    }

    /// A JSON-RPC quantity: `0x` and the value without leading zeros (`0x0` for zero).
    static func quantity(_ value: BigUInt) -> String {
        "0x" + String(value, radix: 16)
    }

    static func parseQuantity(_ value: String) throws -> BigUInt {
        guard value.hasPrefix("0x") || value.hasPrefix("0X") else { throw EthereumCodingError.invalidHex }
        let digits = value.dropFirst(2)
        guard !digits.isEmpty, digits.count <= 64,
              digits.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) }),
              let parsed = BigUInt(String(digits), radix: 16) else {
            throw EthereumCodingError.invalidHex
        }
        return parsed
    }
}

/// A 20-byte Ethereum address. Mixed-case input must carry a valid EIP-55
/// checksum; all-lowercase or all-uppercase input carries none.
struct EthereumAddress: Hashable, Codable, CustomStringConvertible {
    let data: Data

    static let zero = EthereumAddress(unchecked: Data(repeating: 0, count: 20))

    init(data: Data) throws {
        guard data.count == 20 else { throw EthereumCodingError.invalidAddress }
        self.data = data
    }

    private init(unchecked data: Data) { self.data = data }

    /// An address the app pins in its source, checked exactly like typed
    /// input: mixed case must carry a valid EIP-55 checksum. It never traps:
    /// text that fails the check becomes the zero address, which equals no
    /// contract, so every check against it refuses (no signing). A unit test
    /// holds each pinned text to its exact EIP-55 form.
    init(pinned text: String) {
        self = (try? EthereumAddress(string: text)) ?? .zero
    }

    init(string: String) throws {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("0x") || trimmed.hasPrefix("0X") else { throw EthereumCodingError.invalidAddress }
        let digits = String(trimmed.dropFirst(2))
        guard digits.utf8.count == 40, let bytes = try? EthereumHex.data(digits) else {
            throw EthereumCodingError.invalidAddress
        }
        let address = EthereumAddress(unchecked: bytes)
        let hasLower = digits.contains { $0.isLowercase }
        let hasUpper = digits.contains { $0.isUppercase }
        if hasLower && hasUpper {
            guard address.checksummed == "0x" + digits else { throw EthereumCodingError.badChecksum }
        }
        self = address
    }

    var lowercased: String { EthereumHex.string(data) }

    /// EIP-55: a hex letter is upper case where the matching nibble of
    /// keccak256(lowercase hex, as ASCII) is 8 or more.
    var checksummed: String {
        let lower = EthereumHex.string(data, prefix: false)
        guard let hash = try? Data(lower.utf8).keccak256() else { return "0x" + lower }
        var result = "0x"
        for (index, character) in lower.enumerated() {
            let byte = hash[hash.startIndex + index / 2]
            let nibble = index.isMultiple(of: 2) ? byte >> 4 : byte & 0x0F
            result.append(nibble >= 8 ? Character(character.uppercased()) : character)
        }
        return result
    }

    var description: String { checksummed }

    var isZero: Bool { data.allSatisfy { $0 == 0 } }

    init(from decoder: Decoder) throws {
        try self.init(string: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(checksummed)
    }
}

// MARK: - RLP

enum EthereumRLP {
    indirect enum Item: Equatable {
        case bytes(Data)
        case list([Item])

        static func uint(_ value: BigUInt) -> Item {
            // Minimal big-endian; zero is the empty string.
            .bytes(value.isZero ? Data() : value.serialize())
        }
    }

    static func encode(_ item: Item) -> Data {
        switch item {
        case let .bytes(bytes):
            if bytes.count == 1, bytes[bytes.startIndex] < 0x80 { return bytes }
            return header(length: bytes.count, offset: 0x80) + bytes
        case let .list(items):
            let payload = items.reduce(into: Data()) { $0.append(encode($1)) }
            return header(length: payload.count, offset: 0xC0) + payload
        }
    }

    private static func header(length: Int, offset: UInt8) -> Data {
        if length <= 55 { return Data([offset + UInt8(length)]) }
        let lengthBytes = BigUInt(length).serialize()
        return Data([offset + 55 + UInt8(lengthBytes.count)]) + lengthBytes
    }
}

// MARK: - ABI

enum EthereumABI {
    enum Value: Equatable {
        case address(EthereumAddress)
        case uint(BigUInt)
        case bytes32(Data)
        case uint8Array([UInt8])
        case bytes32Array([Data])

        var isDynamic: Bool {
            switch self {
            case .uint8Array, .bytes32Array: return true
            default: return false
            }
        }
    }

    static let maxUInt256 = (BigUInt(1) << 256) - 1

    static func selector(_ signature: String) throws -> Data {
        try Data(signature.utf8).keccak256().prefix(4)
    }

    static func encodeCall(_ signature: String, _ arguments: [Value]) throws -> Data {
        try selector(signature) + encode(arguments)
    }

    /// Head/tail encoding of a tuple of the supported types.
    static func encode(_ arguments: [Value]) throws -> Data {
        var head = Data()
        var tail = Data()
        let headSize = arguments.count * 32
        for argument in arguments {
            if argument.isDynamic {
                head += try word(BigUInt(headSize + tail.count))
                tail += try encodeDynamic(argument)
            } else {
                head += try encodeStatic(argument)
            }
        }
        return head + tail
    }

    static func word(_ value: BigUInt) throws -> Data {
        guard value <= maxUInt256 else { throw EthereumCodingError.valueTooLarge }
        let bytes = value.serialize()
        return Data(repeating: 0, count: 32 - bytes.count) + bytes
    }

    private static func encodeStatic(_ value: Value) throws -> Data {
        switch value {
        case let .address(address):
            return Data(repeating: 0, count: 12) + address.data
        case let .uint(number):
            return try word(number)
        case let .bytes32(bytes):
            guard bytes.count == 32 else { throw EthereumCodingError.invalidLength(expected: 32, actual: bytes.count) }
            return bytes
        case .uint8Array, .bytes32Array:
            throw EthereumCodingError.invalidABIResult
        }
    }

    private static func encodeDynamic(_ value: Value) throws -> Data {
        switch value {
        case let .uint8Array(values):
            var result = try word(BigUInt(values.count))
            for item in values { result += try word(BigUInt(item)) }
            return result
        case let .bytes32Array(values):
            var result = try word(BigUInt(values.count))
            for item in values {
                guard item.count == 32 else { throw EthereumCodingError.invalidLength(expected: 32, actual: item.count) }
                result += item
            }
            return result
        default:
            throw EthereumCodingError.invalidABIResult
        }
    }

    // MARK: Results

    static func decodeUInt(_ data: Data, word index: Int = 0) throws -> BigUInt {
        let start = data.startIndex + index * 32
        guard data.count >= (index + 1) * 32 else { throw EthereumCodingError.invalidABIResult }
        return BigUInt(data[start ..< start + 32])
    }

    static func decodeAddress(_ data: Data) throws -> EthereumAddress {
        guard data.count >= 32, data.prefix(12).allSatisfy({ $0 == 0 }) else { throw EthereumCodingError.invalidABIResult }
        return try EthereumAddress(data: Data(data[data.startIndex + 12 ..< data.startIndex + 32]))
    }

    static func decodeBool(_ data: Data) throws -> Bool {
        let value = try decodeUInt(data)
        guard value <= 1 else { throw EthereumCodingError.invalidABIResult }
        return value == 1
    }

    /// The message of a Solidity `Error(string)` revert, if `data` is one.
    static func revertReason(_ data: Data) -> String? {
        guard data.count >= 4 + 64, data.prefix(4) == Data([0x08, 0xC3, 0x79, 0xA0]) else { return nil }
        let body = Data(data.dropFirst(4))
        guard let offset = try? decodeUInt(body), offset == 32,
              let length = try? decodeUInt(body, word: 1), length <= BigUInt(body.count - 64) else { return nil }
        let bytes = body[body.startIndex + 64 ..< body.startIndex + 64 + Int(length)]
        return String(data: Data(bytes), encoding: .utf8)
    }
}

/// The contract functions the bridge uses, by their exact Solidity signatures.
enum HashiBridgeABI {
    static let approve = "approve(address,uint256)"
    static let allowance = "allowance(address,address)"
    static let balanceOf = "balanceOf(address)"
    static let decimals = "decimals()"
    static let used = "used(bytes32)"
    static let sidechainTokens = "_sidechainTokens(bytes32)"
    static let sidechainTokensByAddress = "_sidechainTokensByAddress(address)"
    static let acceptedEthTokens = "acceptedEthTokens(address)"
    static let sendERC20ToSidechain = "sendERC20ToSidechain(bytes32,uint256,address)"
    static let sendEthToSidechain = "sendEthToSidechain(bytes32)"
    static let receiveByEthereumAssetAddress =
        "receiveByEthereumAssetAddress(address,uint256,address,address,bytes32,uint8[],bytes32[],bytes32[])"
    static let receiveBySidechainAssetId =
        "receiveBySidechainAssetId(bytes32,uint256,address,address,bytes32,uint8[],bytes32[],bytes32[])"
    static let mintTokensByPeers =
        "mintTokensByPeers(address,uint256,address,bytes32,uint8[],bytes32[],bytes32[],address)"

    static func approveCall(spender: EthereumAddress, amount: BigUInt) throws -> Data {
        try EthereumABI.encodeCall(approve, [.address(spender), .uint(amount)])
    }

    static func allowanceCall(owner: EthereumAddress, spender: EthereumAddress) throws -> Data {
        try EthereumABI.encodeCall(allowance, [.address(owner), .address(spender)])
    }

    static func balanceOfCall(_ owner: EthereumAddress) throws -> Data {
        try EthereumABI.encodeCall(balanceOf, [.address(owner)])
    }

    static func decimalsCall() throws -> Data { try EthereumABI.encodeCall(decimals, []) }

    static func usedCall(_ txHash: Data) throws -> Data {
        try EthereumABI.encodeCall(used, [.bytes32(txHash)])
    }

    static func sidechainTokensCall(_ assetId: Data) throws -> Data {
        try EthereumABI.encodeCall(sidechainTokens, [.bytes32(assetId)])
    }

    static func sidechainTokensByAddressCall(_ token: EthereumAddress) throws -> Data {
        try EthereumABI.encodeCall(sidechainTokensByAddress, [.address(token)])
    }

    static func acceptedEthTokensCall(_ token: EthereumAddress) throws -> Data {
        try EthereumABI.encodeCall(acceptedEthTokens, [.address(token)])
    }

    static func sendERC20Call(soraAccountId: Data, amount: BigUInt, token: EthereumAddress) throws -> Data {
        try EthereumABI.encodeCall(sendERC20ToSidechain, [.bytes32(soraAccountId), .uint(amount), .address(token)])
    }

    static func sendEthCall(soraAccountId: Data) throws -> Data {
        try EthereumABI.encodeCall(sendEthToSidechain, [.bytes32(soraAccountId)])
    }
}
