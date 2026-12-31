// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import NexusTransferCodec

enum IrohaNetworkKind: String, Codable, Equatable {
    case taira
    case minamoto
    case development
    case custom
}

enum IrohaAddressErrorCode: String, Equatable {
    case invalidLength
    case checksumMismatch
    case invalidHexAddress
    case missingI105Sentinel
    case i105TooShort
    case invalidI105Base
    case invalidI105Char
    case invalidI105Digit
    case unsupportedAddressFormat
    case unexpectedNetworkPrefix
    case invalidI105Prefix
    case invalidHeaderVersion
    case invalidNormVersion
    case unknownAddressClass
    case unexpectedExtensionFlag
    case unknownControllerTag
    case unknownCurve
    case invalidCurveByte
    case unexpectedTrailingBytes
}

struct IrohaAddressError: Error, Equatable {
    let code: IrohaAddressErrorCode
}

struct IrohaAddressDetails: Equatable {
    let chainDiscriminant: Int
    let network: IrohaNetworkKind
    /// Nil for an account no wallet key can own: multisig, one of the network's own, or
    /// another curve. History names such accounts, but a transfer never goes to one.
    let algorithm: NexusKeyAlgorithm?
    let canonicalHex: String
    /// Nil where the address commits to its key and does not contain it.
    let publicKeyHex: String?
    /// The account ID where addresses are commitments.
    let accountID: NexusAccountID?
    let i105: String
}

/// I105 codec for the account addresses of the Iroha networks.
///
/// The text form is the same on every network, but the bytes in it are not. Since
/// 2026-12-11 Taira addresses hold an account ID that commits to the key. Minamoto and
/// the other networks still take the older form, which holds the key, and refuse the new one.
///
/// Parsing is deliberately strict: an address must round-trip to the exact
/// supplied string and callers can require the selected network discriminant.
enum IrohaAddressCodec {
    static let tairaDiscriminant = 369
    static let minamotoDiscriminant = 753

    private static let devDiscriminant = 0
    private static let discriminantMaximum = 0x3FFF
    private static let checksumLength = 6
    private static let base = 105
    // Extended single-key addresses have up to 2,597 canonical bytes.
    private static let maximumAddressCharacters = 3_200
    static let maximumAddressBytes = 9_600
    private static let bech32mConstant: UInt32 = 0x2BC8_30A3
    private static let checksumHrp = "snx"
    private static let extendedKeyTag: UInt8 = 2
    private static let base58Alphabet = Array(
        "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    )
    private static let poemAlphabet: [Character] = [
        "\u{ff72}", "\u{ff9b}", "\u{ff8a}", "\u{ff86}", "\u{ff8e}", "\u{ff8d}",
        "\u{ff84}", "\u{ff81}", "\u{ff98}", "\u{ff87}", "\u{ff99}", "\u{ff66}",
        "\u{ff9c}", "\u{ff76}", "\u{ff96}", "\u{ff80}", "\u{ff9a}", "\u{ff7f}",
        "\u{ff82}", "\u{ff88}", "\u{ff85}", "\u{ff97}", "\u{ff91}", "\u{ff73}",
        "\u{30f0}", "\u{ff89}", "\u{ff75}", "\u{ff78}", "\u{ff94}", "\u{ff8f}",
        "\u{ff79}", "\u{ff8c}", "\u{ff7a}", "\u{ff74}", "\u{ff83}", "\u{ff71}",
        "\u{ff7b}", "\u{ff77}", "\u{ff95}", "\u{ff92}", "\u{ff90}", "\u{ff7c}",
        "\u{30f1}", "\u{ff8b}", "\u{ff93}", "\u{ff7e}", "\u{ff7d}"
    ]
    private static let bech32Generators: [UInt32] = [
        0x3B6A_57B2, 0x2650_8E6D, 0x1EA1_19FA, 0x3D42_33DD, 0x2A14_62B3
    ]

    private static let alphabet = base58Alphabet + poemAlphabet
    private static let digitTable = Dictionary(
        uniqueKeysWithValues: alphabet.enumerated().map { ($0.element, $0.offset) }
    )

    static func canonicalHex(publicKeyHex: String, chainDiscriminant: Int) throws -> String {
        try canonicalBytes(publicKey(publicKeyHex), chainDiscriminant: chainDiscriminant).hexString()
    }

    static func encode(publicKeyHex: String, chainDiscriminant: Int) throws -> String {
        try encode(publicKey: publicKey(publicKeyHex), chainDiscriminant: chainDiscriminant)
    }

    /// The address Taira takes now for the account that a Taira address from before
    /// 2026-12-11 names. Both belong to the same key. Nil when `address` is not such an address.
    static func replacement(forRetired address: String) -> String? {
        guard isPlainText(address), let decoded = try? decodeLiteral(address),
              decoded.chainDiscriminant == tairaDiscriminant,
              let (_, publicKeyHex) = try? decodeCanonicalKey(decoded.canonicalBytes),
              (try? encodeLiteral(chainDiscriminant: tairaDiscriminant,
                                  canonicalBytes: decoded.canonicalBytes)) == address else { return nil }
        return try? encode(publicKeyHex: publicKeyHex, chainDiscriminant: tairaDiscriminant)
    }

    /// The current address of a saved Taira account. Only the retired address of this very key
    /// is replaced; every other text stays as it is, for the checks that follow.
    static func currentTairaAddress(_ address: String, publicKey: Data) -> String {
        guard let current = try? encode(publicKey: publicKey, chainDiscriminant: tairaDiscriminant), address != current,
              let bytes = try? embeddedKeyBytes(Array(publicKey)),
              (try? literal(tairaDiscriminant, bytes)) == address else { return address }
        return current
    }

    /// `address` as the network takes it now. Anything but a retired Taira address is unchanged.
    static func current(_ address: String) -> String {
        replacement(forRetired: address) ?? address
    }

    // Every wallet-store read revalidates retained snapshots. Cache the
    // expensive base conversion for repeated public keys, never admission
    // decisions or a supplied address. Changes to any key byte miss the cache.
    private static let extendedAddresses: NSCache<NSData, NSString> = {
        let cache = NSCache<NSData, NSString>()
        cache.countLimit = 32
        return cache
    }()

    static func encode(publicKey: Data, chainDiscriminant: Int) throws -> String {
        let network = try resolveDiscriminant(chainDiscriminant)
        return try literal(network, canonicalBytes(publicKey, chainDiscriminant: network))
    }

    private static func literal(_ network: Int, _ bytes: [UInt8]) throws -> String {
        guard bytes.count > 255 else {
            return try encodeLiteral(chainDiscriminant: network, canonicalBytes: bytes)
        }
        let key = Data([UInt8(network >> 8), UInt8(network & 255)] + bytes) as NSData
        if let cached = extendedAddresses.object(forKey: key) { return cached as String }
        let address = try encodeLiteral(chainDiscriminant: network, canonicalBytes: bytes)
        extendedAddresses.setObject(address as NSString, forKey: key)
        return address
    }

    static func encodeCanonicalHex(_ canonicalHex: String, chainDiscriminant: Int) throws -> String {
        try encodeLiteral(
            chainDiscriminant: resolveDiscriminant(chainDiscriminant),
            canonicalBytes: normalizeHexBytes(canonicalHex)
        )
    }

    private static func isPlainText(_ address: String) -> Bool {
        !address.isEmpty &&
            address.utf8.count <= maximumAddressBytes &&
            address.count <= maximumAddressCharacters &&
            address.trimmingCharacters(in: .whitespacesAndNewlines) == address &&
            !address.hasPrefix("0x") &&
            !address.hasPrefix("0X")
    }

    static func parse(_ address: String, expectedDiscriminant: Int? = nil) throws -> IrohaAddressDetails {
        guard isPlainText(address) else {
            throw IrohaAddressError(code: .unsupportedAddressFormat)
        }

        let decoded = try decodeLiteral(address)
        if let expected = try expectedDiscriminant.map(resolveDiscriminant),
           decoded.chainDiscriminant != expected {
            throw IrohaAddressError(code: .unexpectedNetworkPrefix)
        }

        let algorithm: NexusKeyAlgorithm?, publicKeyHex: String?, accountID: NexusAccountID?
        if holdsAccountID(decoded.chainDiscriminant) {
            let id = try decodeAccountID(decoded.canonicalBytes)
            (algorithm, publicKeyHex, accountID) = (id.algorithm, nil, id)
        } else {
            let key = try decodeCanonicalKey(decoded.canonicalBytes)
            (algorithm, publicKeyHex, accountID) = (key.0, key.1, nil)
        }
        let canonicalAddress = try encodeLiteral(
            chainDiscriminant: decoded.chainDiscriminant,
            canonicalBytes: decoded.canonicalBytes
        )
        guard canonicalAddress == address else {
            throw IrohaAddressError(code: .unsupportedAddressFormat)
        }

        return IrohaAddressDetails(
            chainDiscriminant: decoded.chainDiscriminant,
            network: network(for: decoded.chainDiscriminant),
            algorithm: algorithm,
            canonicalHex: decoded.canonicalBytes.hexString(),
            publicKeyHex: publicKeyHex,
            accountID: accountID,
            i105: canonicalAddress
        )
    }

    static func isValid(_ address: String, expectedDiscriminant: Int? = nil) -> Bool {
        (try? parse(address, expectedDiscriminant: expectedDiscriminant)) != nil
    }

    private static func resolveDiscriminant(_ value: Int) throws -> Int {
        guard (0 ... discriminantMaximum).contains(value) else {
            throw IrohaAddressError(code: .invalidI105Prefix)
        }
        return value
    }

    private static func network(for discriminant: Int) -> IrohaNetworkKind {
        switch discriminant {
        case minamotoDiscriminant:
            return .minamoto
        case tairaDiscriminant:
            return .taira
        case devDiscriminant:
            return .development
        default:
            return .custom
        }
    }

    private static func holdsAccountID(_ discriminant: Int) -> Bool {
        discriminant == tairaDiscriminant
    }

    private static func decodeAccountID(_ bytes: [UInt8]) throws -> NexusAccountID {
        do { return try NexusAccountID(bytes: Data(bytes)) } catch let failure as NexusAccountID.Failure {
            let code: IrohaAddressErrorCode
            switch failure {
            case .invalidLength: code = .invalidLength
            case .unexpectedExtensionFlag: code = .unexpectedExtensionFlag
            case .unknownAddressClass: code = .unknownAddressClass
            case .invalidHeaderVersion: code = .invalidHeaderVersion
            case .retiredLayout: code = .invalidNormVersion
            case .invalidCurveByte: code = .invalidCurveByte
            }
            throw IrohaAddressError(code: code)
        }
    }

    private static func sentinel(for discriminant: Int) -> String {
        switch discriminant {
        case minamotoDiscriminant:
            return "sora"
        case tairaDiscriminant:
            return "test"
        case devDiscriminant:
            return "dev"
        default:
            return "n\(discriminant)"
        }
    }

    private static func discriminant(from input: String) -> Int? {
        if input.hasPrefix("sora") {
            return minamotoDiscriminant
        }
        if input.hasPrefix("test") {
            return tairaDiscriminant
        }
        if input.hasPrefix("dev") {
            return devDiscriminant
        }
        guard input.hasPrefix("n") else {
            return nil
        }

        let digits = input.dropFirst().prefix(5).prefix { character in
            character.unicodeScalars.count == 1 &&
                character.unicodeScalars.first.map { (48 ... 57).contains(Int($0.value)) } == true
        }
        guard
            !digits.isEmpty,
            let value = Int(String(digits)),
            value <= discriminantMaximum
        else {
            return nil
        }
        return value
    }

    private static func encodeLiteral(
        chainDiscriminant: Int,
        canonicalBytes: [UInt8]
    ) throws -> String {
        let payload = try encodeBaseN(bytes: canonicalBytes, base: base)
        let checksum = checksumDigits(canonicalBytes)
        let symbols = try (payload + checksum).map { String(try digitSymbol($0)) }
        return ([sentinel(for: chainDiscriminant)] + symbols).joined()
    }

    private static func decodeLiteral(
        _ input: String
    ) throws -> (chainDiscriminant: Int, canonicalBytes: [UInt8]) {
        guard let value = discriminant(from: input) else {
            throw IrohaAddressError(code: .missingI105Sentinel)
        }
        let prefix = sentinel(for: value)
        guard input.hasPrefix(prefix) else {
            throw IrohaAddressError(code: .unsupportedAddressFormat)
        }
        return (value, try decodePayload(String(input.dropFirst(prefix.count))))
    }

    private static func decodePayload(_ payload: String) throws -> [UInt8] {
        let table = digitTable
        let digits = try payload.map { character in
            guard let digit = table[character] else {
                throw IrohaAddressError(code: .invalidI105Char)
            }
            return digit
        }
        guard digits.count > checksumLength else {
            throw IrohaAddressError(code: .i105TooShort)
        }

        let splitIndex = digits.count - checksumLength
        let canonicalBytes = try decodeBaseN(
            digits: Array(digits[..<splitIndex]),
            base: base
        )
        guard Array(digits[splitIndex...]) == checksumDigits(canonicalBytes) else {
            throw IrohaAddressError(code: .checksumMismatch)
        }
        return canonicalBytes
    }

    private static func digitSymbol(_ digit: Int) throws -> Character {
        guard alphabet.indices.contains(digit) else {
            throw IrohaAddressError(code: .invalidI105Digit)
        }
        return alphabet[digit]
    }

    // Convert nine base-105 digits per machine word. Byte-by-byte long
    // division is prohibitively expensive for a history of ML-DSA accounts.
    private static let chunkSize = 9
    private static let chunkRadix = BigUInt(base).power(chunkSize)

    private static func encodeBaseN(bytes: [UInt8], base: Int) throws -> [Int] {
        guard base == Self.base else { throw IrohaAddressError(code: .invalidI105Base) }
        var value = BigUInt(Data(bytes))
        var digits: [Int] = []
        while !value.isZero {
            let (quotient, remainder) = value.quotientAndRemainder(dividingBy: chunkRadix)
            var word = Int(remainder)
            for _ in 0 ..< chunkSize {
                digits.append(word % base)
                word /= base
                if word == 0 && quotient.isZero { break }
            }
            value = quotient
        }
        digits.append(contentsOf: repeatElement(0, count: bytes.prefix { $0 == 0 }.count))
        return digits.isEmpty ? [0] : digits.reversed()
    }

    private static func decodeBaseN(digits: [Int], base: Int) throws -> [UInt8] {
        guard base == Self.base else { throw IrohaAddressError(code: .invalidI105Base) }
        guard !digits.isEmpty else { throw IrohaAddressError(code: .invalidLength) }
        var value = BigUInt()
        var word = 0
        for (index, digit) in digits.enumerated() {
            guard (0 ..< base).contains(digit) else { throw IrohaAddressError(code: .invalidI105Digit) }
            word = word * base + digit
            if (digits.count - index - 1) % chunkSize == 0 {
                value = value * chunkRadix + BigUInt(word)
                word = 0
            }
        }
        return [UInt8](repeating: 0, count: digits.prefix { $0 == 0 }.count) + Array(value.serialize())
    }

    private static func checksumDigits(_ bytes: [UInt8]) -> [Int] {
        let values = expandHrp(checksumHrp) +
            convertToBase32(bytes) +
            Array(repeating: 0, count: checksumLength)
        let value = polymod(values) ^ bech32mConstant
        return (0 ..< checksumLength).map { index in
            Int((value >> UInt32(5 * (checksumLength - 1 - index))) & 0x1F)
        }
    }

    private static func convertToBase32(_ bytes: [UInt8]) -> [Int] {
        var accumulator = 0
        var bitCount = 0
        var result: [Int] = []
        for byte in bytes {
            accumulator = ((accumulator << 8) | Int(byte)) & 0xFFF
            bitCount += 8
            while bitCount >= 5 {
                bitCount -= 5
                result.append((accumulator >> bitCount) & 0x1F)
            }
        }
        if bitCount > 0 {
            result.append((accumulator << (5 - bitCount)) & 0x1F)
        }
        return result
    }

    private static func polymod(_ values: [Int]) -> UInt32 {
        var checksum: UInt32 = 1
        for value in values {
            let top = checksum >> 25
            checksum = ((checksum & 0x1FFFFFF) << 5) ^ UInt32(value)
            for (index, generator) in bech32Generators.enumerated()
                where ((top >> UInt32(index)) & 1) == 1 {
                checksum ^= generator
            }
        }
        return checksum
    }

    private static func expandHrp(_ hrp: String) -> [Int] {
        hrp.utf8.map { Int($0 >> 5) } + [0] + hrp.utf8.map { Int($0 & 31) }
    }

    private static func decodeCanonicalKey(_ bytes: [UInt8]) throws -> (NexusKeyAlgorithm, String) {
        guard let header = bytes.first else {
            throw IrohaAddressError(code: .invalidLength)
        }
        if header & 1 == 1 {
            throw IrohaAddressError(code: .unexpectedExtensionFlag)
        }
        if header >> 5 != 0 {
            throw IrohaAddressError(code: .invalidHeaderVersion)
        }
        if (header >> 1) & 0b11 != 1 {
            throw IrohaAddressError(code: .invalidNormVersion)
        }
        if (header >> 3) & 0b11 != 0 {
            throw IrohaAddressError(code: .unknownAddressClass)
        }
        guard bytes.count >= 4 else {
            throw IrohaAddressError(code: .invalidLength)
        }
        let algorithm: NexusKeyAlgorithm
        let offset: Int
        let length: Int
        switch bytes[1] {
        case 0:
            switch bytes[2] {
            case 1: algorithm = .ed25519
            case 4: algorithm = .secp256k1
            default: throw IrohaAddressError(code: .unknownCurve)
            }
            length = Int(bytes[3])
            offset = 4
        case extendedKeyTag:
            guard bytes.count >= 5 else { throw IrohaAddressError(code: .invalidLength) }
            switch bytes[2] {
            case 2: algorithm = .mlDSA65
            case 16: algorithm = .mlDSA87
            default: throw IrohaAddressError(code: .unknownCurve)
            }
            length = Int(bytes[3]) << 8 | Int(bytes[4])
            offset = 5
        default:
            throw IrohaAddressError(code: .unknownControllerTag)
        }
        guard length == algorithm.publicKeySize, bytes.count >= offset + length else {
            throw IrohaAddressError(code: .invalidLength)
        }
        guard bytes.count == offset + length else {
            throw IrohaAddressError(code: .unexpectedTrailingBytes)
        }
        let key = Array(bytes.dropFirst(offset))
        if algorithm != .ed25519, !algorithm.accepts(Data(key)) {
            throw IrohaAddressError(code: .invalidHexAddress)
        }
        return (algorithm, String(key.hexString().dropFirst(2)))
    }

    private static func publicKey(_ hex: String) throws -> Data {
        guard hex.utf8.count <= 2 * NexusKeyAlgorithm.mlDSA87.publicKeySize + 2 else {
            throw IrohaAddressError(code: .invalidLength)
        }
        return try Data(normalizeHexBytes(hex))
    }

    private static func canonicalBytes(_ key: Data, chainDiscriminant: Int) throws -> [UInt8] {
        let bytes = try embeddedKeyBytes(Array(key))
        guard holdsAccountID(chainDiscriminant) else { return bytes }
        guard let id = try? NexusAccountID(publicKey: key) else { throw IrohaAddressError(code: .invalidHexAddress) }
        return Array(id.bytes)
    }

    private static func embeddedKeyBytes(_ key: [UInt8]) throws -> [UInt8] {
        guard let algorithm = NexusKeyAlgorithm(publicKeySize: key.count) else {
            throw IrohaAddressError(code: .invalidLength)
        }
        switch algorithm {
        case .ed25519:
            return [0x02, 0, 1, UInt8(key.count)] + key
        case .secp256k1:
            guard algorithm.accepts(Data(key)) else { throw IrohaAddressError(code: .invalidHexAddress) }
            return [0x02, 0, 4, UInt8(key.count)] + key
        case .mlDSA65, .mlDSA87:
            guard algorithm.accepts(Data(key)) else { throw IrohaAddressError(code: .invalidHexAddress) }
            let curve: UInt8 = algorithm == .mlDSA65 ? 2 : 16
            return [0x02, extendedKeyTag, curve, UInt8(key.count >> 8), UInt8(key.count & 255)] + key
        }
    }

    private static func normalizeHexBytes(
        _ value: String
    ) throws -> [UInt8] {
        let hex = value.hasPrefix("0x") || value.hasPrefix("0X")
            ? String(value.dropFirst(2))
            : value
        guard
            !hex.isEmpty,
            hex.count % 2 == 0,
            hex.range(of: "^[0-9a-fA-F]+$", options: .regularExpression) != nil
        else {
            throw IrohaAddressError(code: .invalidHexAddress)
        }

        var result: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(String(hex[index ..< next]), radix: 16) else {
                throw IrohaAddressError(code: .invalidHexAddress)
            }
            result.append(byte)
            index = next
        }
        return result
    }
}

private extension Array where Element == UInt8 {
    func hexString() -> String {
        let digits = [UInt8]("0123456789abcdef".utf8)
        var result = [UInt8]("0x".utf8)
        result.reserveCapacity(count * 2 + 2)
        for byte in self {
            result.append(digits[Int(byte >> 4)])
            result.append(digits[Int(byte & 15)])
        }
        return String(decoding: result, as: UTF8.self)
    }
}
