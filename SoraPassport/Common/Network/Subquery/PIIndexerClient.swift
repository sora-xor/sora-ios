// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Darwin
import Foundation
import UIKit

final class PIRedirectRejectingDelegate: NSObject, URLSessionTaskDelegate {
    static let shared = PIRedirectRejectingDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Streams responses into Data in blocks. A known identity-encoded length
/// must match exactly, even if a shorter body would also decode as JSON.
struct BoundedHTTPBody {
    private let limit: Int
    private let hasLength: Bool
    private let overflow: Error
    private let invalidResponse: Error

    /// Bridge reads require a direct 200 response from the requested endpoint.
    static func load(
        _ request: URLRequest, using session: URLSession, maximumBytes: Int, failure: Error
    ) async throws -> Data {
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request, delegate: PIRedirectRejectingDelegate.shared)
        do {
            guard let http = response as? HTTPURLResponse, http.url == request.url, http.statusCode == 200 else {
                throw failure
            }
            let reader = try Self(response: http, maximumBytes: maximumBytes, tooLarge: failure, invalidResponse: failure)
            return try await reader.read(bytes)
        } catch {
            bytes.task.cancel()
            throw error
        }
    }

    init(response: HTTPURLResponse, maximumBytes: Int, tooLarge: Error, invalidResponse: Error) throws {
        // URLSession delivers decompressed bytes. Cap both the advertised wire
        // size and the decoded stream, but only compare lengths for identity.
        let length = response.expectedContentLength
        guard length <= Int64(maximumBytes) else { throw tooLarge }
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding")?
            .trimmingCharacters(in: .whitespaces).lowercased()
        let decodedLength: Int64
        switch encoding {
        case nil, "identity": decodedLength = length
        case "gzip", "x-gzip", "br", "deflate", "zstd": decodedLength = -1
        default: throw invalidResponse
        }
        try self.init(expectedLength: decodedLength, maximumBytes: maximumBytes,
                      tooLarge: tooLarge, invalidResponse: invalidResponse)
    }

    init(expectedLength: Int64, maximumBytes: Int, tooLarge: Error, invalidResponse: Error) throws {
        guard maximumBytes >= 0, expectedLength <= Int64(maximumBytes) else {
            throw tooLarge
        }
        hasLength = expectedLength >= 0
        limit = hasLength ? Int(expectedLength) : maximumBytes
        overflow = limit == maximumBytes ? tooLarge : invalidResponse
        self.invalidResponse = invalidResponse
    }

    func read(_ bytes: URLSession.AsyncBytes) async throws -> Data {
        try Task.checkCancellation()
        let blockSize = 16 * 1_024
        var block = [UInt8]()
        // Unknown-length responses include many small health checks.
        block.reserveCapacity(min(limit, hasLength ? blockSize : 1_024))
        var data = Data()
        var remaining = limit
        for try await byte in bytes {
            guard remaining > 0 else { throw overflow }
            remaining -= 1
            block.append(byte)
            if block.count == blockSize {
                try Task.checkCancellation()
                // Wait for a full block before reserving the advertised size.
                if data.isEmpty && hasLength { data.reserveCapacity(limit) }
                data.append(contentsOf: block)
                block.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        guard !hasLength || remaining == 0 else { throw invalidResponse }
        data.append(contentsOf: block)
        return data
    }
}

enum PIStrictJSONAdmission {
    static let maximumBytes = 4 * 1024 * 1024
    static let maximumDepth = 64
    static let maximumTokens = 500_000
    static let maximumHealthIntegerBytes = 4_096

    private static let healthIntegerFieldNames: Set<String> = [
        "latestIndexedBlock",
        "latestIndexedAt",
        "workerLatestFinalizedBlock",
        "workerLatestIndexedBlock",
        "workerLag",
        "workerLastSuccessfulIndexTimestamp",
        "workerLastErrorTimestamp",
    ]

    static func validate(_ data: Data) throws {
        try validate(
            data,
            maximumBytes: maximumBytes,
            maximumDepth: maximumDepth,
            maximumTokens: maximumTokens
        )
    }

    static func validate(
        _ data: Data,
        maximumBytes: Int,
        maximumDepth: Int,
        maximumTokens: Int
    ) throws {
        _ = try parse(
            data,
            maximumBytes: maximumBytes,
            maximumDepth: maximumDepth,
            maximumTokens: maximumTokens,
            numberLimit: 0
        )
    }

    static let maximumCollectedNumberLexemes = 100_000

    /// Validate once, retaining the original text only for JSON numbers.
    /// A value beyond the collection limit cannot be used as a quantity.
    static func numberLexemesByPath(in data: Data) throws -> PINumberLexemes? {
        try parse(
            data,
            maximumBytes: maximumBytes,
            maximumDepth: maximumDepth,
            maximumTokens: maximumTokens,
            numberLimit: maximumCollectedNumberLexemes
        )
    }

    private static func parse(
        _ data: Data,
        maximumBytes: Int,
        maximumDepth: Int,
        maximumTokens: Int,
        numberLimit: Int
    ) throws -> PINumberLexemes? {
        guard maximumBytes > 0, maximumDepth > 0, maximumTokens > 0, data.count <= maximumBytes else {
            throw PIIndexerError.invalidResponse
        }
        // The parser borrows the response only during this call. Keys and
        // number text in the returned tree are owned Swift strings.
        return try data.withUnsafeBytes { bytes in
            var parser = Parser(
                bytes: bytes,
                maximumDepth: maximumDepth,
                maximumTokens: maximumTokens,
                numbersRemaining: numberLimit
            )
            return try parser.parseDocument()
        }
    }

    private struct Parser {
        let bytes: UnsafeRawBufferPointer
        let maximumDepth: Int
        let maximumTokens: Int
        var numbersRemaining: Int
        var index = 0
        var tokenCount = 0

        mutating func parseDocument() throws -> PINumberLexemes? {
            skipWhitespace()
            let numbers = try parseValue(
                depth: 1,
                memberName: nil,
                enforceCanonicalHealthIntegers: false
            )
            skipWhitespace()
            guard index == bytes.count else { try invalid() }
            return numbers
        }

        private mutating func parseValue(
            depth: Int,
            memberName: String?,
            enforceCanonicalHealthIntegers: Bool
        ) throws -> PINumberLexemes? {
            guard depth <= maximumDepth else { try invalid() }
            try admitToken()
            guard let byte = peek() else { try invalid() }
            let requiresCanonicalHealthInteger =
                enforceCanonicalHealthIntegers && (
                    memberName.map {
                        PIStrictJSONAdmission.healthIntegerFieldNames.contains($0)
                    } ?? false
                )
            switch byte {
            case 0x7B: // {
                guard !requiresCanonicalHealthInteger else {
                    try invalidHealthInteger()
                }
                return try parseObject(depth: depth, objectName: memberName)
            case 0x5B: // [
                guard !requiresCanonicalHealthInteger else {
                    try invalidHealthInteger()
                }
                return try parseArray(depth: depth)
            case 0x22: // "
                let value = try parseString(
                    capturingValue: requiresCanonicalHealthInteger
                )
                if requiresCanonicalHealthInteger {
                    try requireCanonicalHealthInteger(value)
                }
            case 0x74: // true
                guard !requiresCanonicalHealthInteger else {
                    try invalidHealthInteger()
                }
                try consumeLiteral([0x74, 0x72, 0x75, 0x65])
            case 0x66: // false
                guard !requiresCanonicalHealthInteger else {
                    try invalidHealthInteger()
                }
                try consumeLiteral([0x66, 0x61, 0x6C, 0x73, 0x65])
            case 0x6E: // null
                try consumeLiteral([0x6E, 0x75, 0x6C, 0x6C])
            case 0x2D, 0x30 ... 0x39: // - or digit
                let start = index
                try parseNumber()
                if requiresCanonicalHealthInteger {
                    try requireCanonicalHealthInteger(
                        bytes[start ..< index]
                    )
                }
                guard numbersRemaining > 0 else { return nil }
                numbersRemaining -= 1
                return .number(String(decoding: bytes[start ..< index], as: UTF8.self))
            default:
                try invalid()
            }
            return nil
        }

        private mutating func parseObject(
            depth: Int,
            objectName: String?
        ) throws -> PINumberLexemes? {
            try consume(0x7B)
            skipWhitespace()
            if consumeIfPresent(0x7D) { return nil }
            var names = Set<String>()
            var numbers: [String: PINumberLexemes] = [:]
            let membersAreHealthIntegers =
                objectName == "_health" || objectName == "health"
            while true {
                guard peek() == 0x22 else { try invalid() }
                try admitToken()
                let name = try parseString(capturingValue: true)
                guard names.insert(name).inserted else { try invalid() }
                skipWhitespace()
                try consume(0x3A) // :
                skipWhitespace()
                if let child = try parseValue(
                    depth: depth + 1,
                    memberName: name,
                    enforceCanonicalHealthIntegers: membersAreHealthIntegers
                ) {
                    numbers[name] = child
                }
                skipWhitespace()
                if consumeIfPresent(0x7D) { break }
                try consume(0x2C) // ,
                skipWhitespace()
            }
            return numbers.isEmpty ? nil : .object(numbers)
        }

        private mutating func parseArray(depth: Int) throws -> PINumberLexemes? {
            try consume(0x5B)
            skipWhitespace()
            if consumeIfPresent(0x5D) { return nil }
            var numbers: [Int: PINumberLexemes] = [:]
            var element = 0
            while true {
                if let child = try parseValue(
                    depth: depth + 1,
                    memberName: nil,
                    enforceCanonicalHealthIntegers: false
                ) {
                    numbers[element] = child
                }
                element += 1
                skipWhitespace()
                if consumeIfPresent(0x5D) { break }
                try consume(0x2C)
                skipWhitespace()
            }
            return numbers.isEmpty ? nil : .array(numbers)
        }

        private mutating func parseString(capturingValue: Bool) throws -> String {
            try consume(0x22)
            var decoded = ""
            var chunkStart = index
            var hasNonASCII = false
            while index < bytes.count {
                let byte = bytes[index]
                if byte == 0x22, capturingValue, !hasNonASCII, decoded.isEmpty {
                    // Nearly all keys are unescaped ASCII. Already validated
                    // by this loop, they need no UTF-8 check or append.
                    let chunk = bytes[chunkStart ..< index]
                    index += 1
                    return String(decoding: chunk, as: UTF8.self)
                }
                if byte == 0x22 || byte == 0x5C { // quote or backslash
                    // Ordinary string values only need validation. An ASCII
                    // run is already valid UTF-8, so avoid a temporary String.
                    if capturingValue || hasNonASCII {
                        try appendUTF8Chunk(
                            from: chunkStart,
                            to: index,
                            capturingValue: capturingValue,
                            decoded: &decoded
                        )
                    }
                    index += 1
                    if byte == 0x22 { return decoded }
                    guard index < bytes.count else { try invalid() }
                    let escaped = bytes[index]
                    index += 1
                    try appendEscape(escaped, capturingValue: capturingValue, decoded: &decoded)
                    chunkStart = index
                    hasNonASCII = false
                    continue
                }
                guard byte >= 0x20 else { try invalid() }
                if byte >= 0x80 { hasNonASCII = true }
                index += 1
            }
            try invalid()
        }

        /// Decodes one escape; `escaped` is the byte after the backslash and
        /// `index` points just past it.
        private mutating func appendEscape(_ escaped: UInt8, capturingValue: Bool, decoded: inout String) throws {
            switch escaped {
            case 0x22, 0x5C, 0x2F:
                if capturingValue {
                    guard let scalar = UnicodeScalar(UInt32(escaped)) else { try invalid() }
                    decoded.append(contentsOf: String(scalar))
                }
            case 0x75:
                let scalar = try parseEscapedUnicodeScalar()
                if capturingValue { decoded.append(contentsOf: String(scalar)) }
            default:
                try appendControlEscape(escaped, capturingValue: capturingValue, decoded: &decoded)
            }
        }

        /// \b, \f, \n, \r and \t. Any other escape is invalid, whether or not
        /// the value is captured.
        private func appendControlEscape(_ escaped: UInt8, capturingValue: Bool, decoded: inout String) throws {
            let control: String
            switch escaped {
            case 0x62: control = "\u{08}"
            case 0x66: control = "\u{0C}"
            case 0x6E: control = "\n"
            case 0x72: control = "\r"
            case 0x74: control = "\t"
            default: try invalid()
            }
            if capturingValue { decoded.append(control) }
        }

        private mutating func appendUTF8Chunk(
            from start: Int,
            to end: Int,
            capturingValue: Bool,
            decoded: inout String
        ) throws {
            guard let chunk = String(
                bytes: bytes[start ..< end],
                encoding: .utf8
            ) else {
                try invalid()
            }
            if capturingValue { decoded.append(chunk) }
        }

        private mutating func parseEscapedUnicodeScalar() throws -> UnicodeScalar {
            let first = try consumeHexQuad()
            let scalarValue: UInt32
            if (0xD800 ... 0xDBFF).contains(first) {
                try consume(0x5C)
                try consume(0x75)
                let second = try consumeHexQuad()
                guard (0xDC00 ... 0xDFFF).contains(second) else { try invalid() }
                scalarValue = 0x1_0000 +
                    (UInt32(first - 0xD800) << 10) +
                    UInt32(second - 0xDC00)
            } else {
                guard !(0xDC00 ... 0xDFFF).contains(first) else { try invalid() }
                scalarValue = UInt32(first)
            }
            guard let scalar = UnicodeScalar(scalarValue) else { try invalid() }
            return scalar
        }

        private mutating func consumeHexQuad() throws -> UInt16 {
            var value: UInt16 = 0
            for _ in 0 ..< 4 {
                guard let byte = peek(), let digit = hexDigit(byte) else { try invalid() }
                value = (value << 4) | UInt16(digit)
                index += 1
            }
            return value
        }

        private func hexDigit(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30 ... 0x39: return byte - 0x30
            case 0x41 ... 0x46: return byte - 0x41 + 10
            case 0x61 ... 0x66: return byte - 0x61 + 10
            default: return nil
            }
        }

        private mutating func parseNumber() throws {
            if consumeIfPresent(0x2D), !isDigit(peek()) { try invalid() }
            if consumeIfPresent(0x30) {
                if isDigit(peek()) { try invalid() }
            } else {
                guard let byte = peek(), (0x31 ... 0x39).contains(byte) else {
                    try invalid()
                }
                consumeDigits()
            }
            if consumeIfPresent(0x2E) {
                guard isDigit(peek()) else { try invalid() }
                consumeDigits()
            }
            var hasExponent = consumeIfPresent(0x65)
            if !hasExponent {
                hasExponent = consumeIfPresent(0x45)
            }
            if hasExponent {
                if !consumeIfPresent(0x2B) {
                    _ = consumeIfPresent(0x2D)
                }
                guard isDigit(peek()) else { try invalid() }
                consumeDigits()
            }
        }

        private mutating func consumeDigits() {
            while isDigit(peek()) { index += 1 }
        }

        private func isDigit(_ byte: UInt8?) -> Bool {
            guard let byte else { return false }
            return (0x30 ... 0x39).contains(byte)
        }

        private mutating func consumeLiteral(_ literal: [UInt8]) throws {
            guard index + literal.count <= bytes.count else { try invalid() }
            for expected in literal {
                try consume(expected)
            }
        }

        private mutating func consume(_ expected: UInt8) throws {
            guard peek() == expected else { try invalid() }
            index += 1
        }

        private mutating func consumeIfPresent(_ expected: UInt8) -> Bool {
            guard peek() == expected else { return false }
            index += 1
            return true
        }

        private func requireCanonicalHealthInteger(_ value: String) throws {
            try requireCanonicalHealthInteger(value.utf8)
        }

        private func requireCanonicalHealthInteger<Bytes: Collection>(
            _ value: Bytes
        ) throws where Bytes.Element == UInt8 {
            guard
                !value.isEmpty,
                value.count <= PIStrictJSONAdmission.maximumHealthIntegerBytes,
                let first = value.first,
                first == 0x30 || (0x31 ... 0x39).contains(first),
                (first != 0x30 || value.count == 1),
                value.allSatisfy({ (0x30 ... 0x39).contains($0) })
            else {
                try invalidHealthInteger()
            }
        }

        private mutating func admitToken() throws {
            tokenCount += 1
            guard tokenCount <= maximumTokens else { try invalid() }
        }

        private mutating func skipWhitespace() {
            while let byte = peek(), [0x20, 0x09, 0x0A, 0x0D].contains(byte) {
                index += 1
            }
        }

        private func peek() -> UInt8? {
            index < bytes.count ? bytes[index] : nil
        }

        private func invalid() throws -> Never {
            throw PIIndexerError.invalidResponse
        }

        private func invalidHealthInteger() throws -> Never {
            // Never retain the rejected server lexeme in an Error value.
            throw PIIndexerError.invalidQuantity
        }
    }
}

struct PIQuantity: Codable, Equatable, Hashable, CustomStringConvertible, Sendable {
    static let maximumWireBytes = 4_096

    let rawValue: String

    var description: String { rawValue }

    init(_ rawValue: String) throws {
        self.rawValue = try Self.parseDecimal(rawValue, allowingExponent: false)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string: String
        do {
            string = try container.decode(String.self)
        } catch let stringError as DecodingError {
            // The deployed PI sends some quantities as decimal strings and
            // others (computed USD volumes) as JSON numbers. JSONDecoder
            // exposes a number only after converting it to Double or Decimal,
            // which cannot keep every digit, so a number is read from the
            // exact text of the response instead. Without that text (a plain
            // JSONDecoder) a numeric token still fails closed.
            guard
                case .typeMismatch = stringError,
                let lexemes = decoder.userInfo[PINumberLexemes.userInfoKey]
                    as? PINumberLexemes,
                let lexeme = lexemes.lexeme(at: decoder.codingPath)
            else {
                throw stringError
            }
            rawValue = try Self.plainDecimal(fromJSONNumber: lexeme)
            return
        }
        rawValue = try Self.parseDecimal(string, allowingExponent: false)
    }

    /// Rewrites a JSON number (`-?int[.frac][e[+-]exp]`) as the plain decimal
    /// this type stores, digit for digit: `1.5e3` is `1500`, `1e-7` is
    /// `0.0000001`. Only the position of the decimal point changes.
    static func plainDecimal(fromJSONNumber lexeme: String) throws -> String {
        try parseDecimal(lexeme, allowingExponent: true)
    }

    /// Quoted quantities and JSON numbers share the same ASCII mantissa.
    /// Preserve its spelling unless an unquoted number needs a point shift.
    private static func parseDecimal(_ text: String, allowingExponent: Bool) throws -> String {
        guard text.utf8.count <= maximumWireBytes else { throw PIIndexerError.invalidQuantity }
        var input = text
        return try input.withUTF8 { bytes in
            try validateAndExpand(bytes, allowingExponent: allowingExponent) ?? text
        }
    }

    /// Return a replacement only when the exponent moves the decimal point.
    private static func validateAndExpand(
        _ bytes: UnsafeBufferPointer<UInt8>,
        allowingExponent: Bool
    ) throws -> String? {
        var cursor = bytes.startIndex

        func take(_ byte: UInt8) -> Bool {
            guard cursor != bytes.endIndex, bytes[cursor] == byte else { return false }
            bytes.formIndex(after: &cursor)
            return true
        }

        func digits() throws -> Range<Int> {
            let start = cursor
            while cursor != bytes.endIndex, (0x30 ... 0x39).contains(bytes[cursor]) {
                bytes.formIndex(after: &cursor)
            }
            guard start != cursor else { throw PIIndexerError.invalidQuantity }
            return start ..< cursor
        }

        let negative = take(0x2D) // -
        let integer = try digits()
        guard bytes[integer.lowerBound] != 0x30 || bytes[integer].count == 1 else {
            throw PIIndexerError.invalidQuantity
        }
        let fraction = take(0x2E) ? try digits() : cursor ..< cursor
        if cursor == bytes.endIndex { return nil }

        guard allowingExponent, take(0x65) || take(0x45) else { throw PIIndexerError.invalidQuantity }
        let shiftLeft = take(0x2D)
        if !shiftLeft { _ = take(0x2B) }
        // Bound each step before the next multiplication, even for long,
        // zero-padded exponents that would overflow a direct Int conversion.
        guard cursor != bytes.endIndex else { throw PIIndexerError.invalidQuantity }
        var magnitude = 0
        for digit in bytes[cursor...] {
            guard (0x30 ... 0x39).contains(digit) else { throw PIIndexerError.invalidQuantity }
            magnitude = magnitude * 10 + Int(digit - 0x30)
            guard magnitude <= maximumWireBytes else { throw PIIndexerError.invalidQuantity }
        }

        var mantissa = Array(bytes[integer])
        let point = mantissa.count + (shiftLeft ? -magnitude : magnitude)
        mantissa.append(contentsOf: bytes[fraction])
        return try shifted(mantissa, point: point, negative: negative)
    }

    private static func shifted(_ digits: [UInt8], point: Int, negative: Bool) throws -> String {
        let sign = negative ? "-" : ""
        guard let first = digits.firstIndex(where: { $0 != 0x30 }),
              let last = digits.lastIndex(where: { $0 != 0x30 }) else { return sign + "0" }

        // Strip insignificant zeros before sizing the result. Integer zeros
        // required by the new point position are restored below.
        let significant = digits[first ... last]
        let split = point - first
        let fractionCount = max(0, significant.count - split)
        let size = sign.utf8.count + max(1, split) + (fractionCount > 0 ? 1 + fractionCount : 0)
        guard size <= maximumWireBytes else { throw PIIndexerError.invalidQuantity }

        if split <= 0 {
            return sign + "0." + String(repeating: "0", count: -split)
                + String(decoding: significant, as: UTF8.self)
        }
        if split >= significant.count {
            return sign + String(decoding: significant, as: UTF8.self)
                + String(repeating: "0", count: split - significant.count)
        }
        return sign + String(decoding: significant.prefix(split), as: UTF8.self) + "."
            + String(decoding: significant.dropFirst(split), as: UTF8.self)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    /// The value is zero, however it is written (`0`, `0.00`, `-0.0`).
    var isZero: Bool {
        rawValue.utf8.allSatisfy { $0 == 0x30 || $0 == 0x2E || $0 == 0x2D }
    }

    /// Floating point conversion is deliberately available only to chart and
    /// presentation adapters. Balances, fees, quotes and transaction inputs
    /// retain `rawValue` through validation and signing.
    var finiteDoubleForRendering: Double? {
        let value = NSDecimalNumber(
            string: rawValue,
            locale: Locale(identifier: "en_US_POSIX")
        ).doubleValue
        return value.isFinite ? value : nil
    }

    var unitIntervalDoubleForRendering: Double? {
        guard
            !rawValue.hasPrefix("-"),
            let value = finiteDoubleForRendering,
            (0 ... 1).contains(value)
        else {
            return nil
        }
        return value
    }

    /// PI's canonical Polkamarkt `probability` field is a percentage in the
    /// closed interval 0...100, while `priceYes` and `priceNo` are unit values.
    /// Convert only at the chart/presentation boundary.
    var percentageFractionForRendering: Double? {
        guard
            !rawValue.hasPrefix("-"),
            let value = finiteDoubleForRendering,
            (0 ... 100).contains(value)
        else {
            return nil
        }
        return value / 100
    }

    /// Bounded Foundation decimal conversion for existing presentation-only
    /// fiat/APY consumers. The authoritative PI value remains `rawValue`;
    /// transaction, balance, fee, and quote paths never use this adapter.
    var decimalValue: Decimal? {
        Decimal(
            string: rawValue,
            locale: Locale(identifier: "en_US_POSIX")
        )
    }
}

/// Sparse mirror of the response. Only numbers and their ancestors are
/// retained. Numeric member names and array indices remain distinct even
/// when a dictionary CodingKey reports both a string and an integer.
enum PINumberLexemes: Sendable {
    case number(String)
    case object([String: PINumberLexemes])
    case array([Int: PINumberLexemes])

    static let userInfoKey = CodingUserInfoKey(
        rawValue: "jp.co.soramitsu.sora.pi.number-lexemes"
    )!

    func lexeme(at codingPath: [CodingKey]) -> String? {
        var node = self
        for key in codingPath {
            switch node {
            case let .object(members):
                guard let child = members[key.stringValue] else { return nil }
                node = child
            case let .array(elements):
                guard let index = key.intValue, let child = elements[index] else { return nil }
                node = child
            case .number:
                return nil
            }
        }
        guard case let .number(token) = node else { return nil }
        return token
    }
}

enum PIJSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case string(String)
    case number(String)
    case array([PIJSONValue])
    case object([String: PIJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        let numbers = decoder.userInfo[PINumberLexemes.userInfoKey] as? PINumberLexemes
        if let token = numbers?.lexeme(at: decoder.codingPath) {
            // Even an integer decode can round a nearby fractional token.
            self = .number(try PIQuantity.plainDecimal(fromJSONNumber: token))
        } else if numbers == nil, let value = try? container.decode(Int64.self) {
            // Plain decoders (including the history cache) have no response
            // index. Keep their existing bounded integer representation.
            self = .number(String(value))
        } else if numbers == nil, let value = try? container.decode(UInt64.self) {
            self = .number(String(value))
        } else if let value = try? container.decode([String: PIJSONValue].self) {
            self = .object(value)
        } else if let value = try? container.decode([PIJSONValue].self) {
            self = .array(value)
        } else {
            // Never fall back to a rounded value for an unindexed token.
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription:
                    "PI generic numeric values must be encoded as strings."
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case let .bool(value):
            try container.encode(value)
        case let .string(value):
            try container.encode(value)
        case let .number(value):
            if let signed = Int64(value), String(signed) == value {
                try container.encode(signed)
            } else if let unsigned = UInt64(value),
                      String(unsigned) == value {
                try container.encode(unsigned)
            } else if (try? PIQuantity(value)) != nil {
                // JSONEncoder has no exact form for a fractional or
                // unbounded number either. It is written as its decimal
                // text, which every reader of these values treats like the
                // number: they are shown or compared as text, never
                // calculated with. The validated history cache therefore
                // reads it back as the same text.
                try container.encode(value)
            } else {
                throw PIIndexerError.invalidQuantity
            }
        case let .array(value):
            try container.encode(value)
        case let .object(value):
            try container.encode(value)
        }
    }
}

struct PIGraphQLError: Equatable {
    let message: String
    let path: [PIJSONValue]?
    /// `extensions.code`, when PI sent one. It tells a query PI refused
    /// (`BAD_USER_INPUT`) from a failure on PI's side
    /// (`INTERNAL_SERVER_ERROR`); both arrive with HTTP 200.
    var code: String? = nil

    /// PI could not answer for a reason of its own: a database error, a
    /// timeout, too much load. The same query may succeed a moment later.
    var isServiceFailure: Bool {
        guard let code = code?.uppercased() else {
            return false
        }
        return [
            "INTERNAL_SERVER_ERROR",
            "SERVICE_UNAVAILABLE",
            "UNAVAILABLE",
            "TOO_MANY_REQUESTS",
            "RATE_LIMITED",
        ].contains(code) ||
            code.contains("TIMEOUT") ||
            code.contains("TIMED_OUT")
    }

    /// PI is between two blocks: its asset and pool views are rebuilt for
    /// each one, and for about half a second they belong to neither. It says
    /// so with a code of its own (`STATS_CORE_NOT_READY`), and the same query
    /// succeeds a moment later.
    var isBetweenCheckpoints: Bool {
        guard let code = code?.uppercased() else {
            return false
        }
        return code == "STATS_CORE_NOT_READY" ||
            code == "CHECKPOINT_VIEW_UNAVAILABLE"
    }
}

extension PIGraphQLError: Decodable {
    private enum CodingKeys: String, CodingKey {
        case message
        case path
        case extensions
    }

    private enum ExtensionKeys: String, CodingKey {
        case code
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = try container.decode(String.self, forKey: .message)
        path = try container.decodeIfPresent(
            [PIJSONValue].self,
            forKey: .path
        )
        // Only a string code is used; anything else in `extensions` is
        // ignored and never makes the response undecodable.
        code = (try? container.nestedContainer(
            keyedBy: ExtensionKeys.self,
            forKey: .extensions
        )).flatMap { try? $0.decode(String.self, forKey: .code) }
    }
}

enum PIIndexerError: LocalizedError {
    case invalidResponse
    case requestTooLarge
    case responseTooLarge
    case httpStatus(Int)
    case graphQLErrors
    /// PI answered that it failed on its own side (GraphQL errors whose
    /// codes are all service failures). Unlike `graphQLErrors`, the query
    /// was not refused.
    case serviceFailure
    /// The answer is not a JSON document, so it did not come from PI's
    /// GraphQL service: the sign-in page of a Wi-Fi network, or a page of a
    /// proxy or firewall in between.
    case foreignResponse
    case missingData
    // Keep malformed server/user wire text out of Error reflection and generic
    // logging. Callers only need the privacy-safe protocol class.
    case invalidQuantity
    case invalidServiceIdentity
    case invalidChainIdentity
    case missingChainIdentityCapability
    case staleCheckpoint
    case invalidPageSize
    case paginationLimit
    // PI cursors are opaque and may encode account-bound query state. Do not
    // retain them in an Error that generic infrastructure can reflect or log.
    case repeatedCursor
    case repeatedPage
    case typedAccountBalancesUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "PI returned an invalid response."
        case .requestTooLarge:
            return "The PI request exceeded the bounded mobile request limit."
        case .responseTooLarge:
            return "PI returned more data than the mobile response limit."
        case let .httpStatus(code):
            return "PI returned HTTP \(code)."
        case .graphQLErrors:
            // GraphQL messages can echo filters or account identifiers. Keep
            // them available only for in-memory protocol diagnosis and never
            // surface or log the raw server text.
            return "PI rejected the requested operation."
        case .serviceFailure:
            return "PI reported a failure on its side."
        case .foreignResponse:
            return "The answer did not come from PI."
        case .missingData:
            return "PI returned no data."
        case .invalidQuantity:
            return "PI returned an invalid precise quantity."
        case .invalidServiceIdentity:
            return "PI service identity did not match the reviewed production service."
        case .invalidChainIdentity:
            return "PI is not indexed from SORA mainnet."
        case .missingChainIdentityCapability:
            return "PI does not expose the reviewed SORA2 genesis and finalized checkpoint identity required by this release."
        case .staleCheckpoint:
            return "PI has no finalized indexing checkpoint."
        case .invalidPageSize:
            return "The requested PI page size is outside the mobile limit."
        case .paginationLimit:
            return "PI pagination exceeded the bounded mobile limit."
        case .repeatedCursor:
            return "PI repeated a pagination cursor."
        case .repeatedPage:
            return "PI repeated a page without making pagination progress."
        case .typedAccountBalancesUnavailable:
            return "PI schema v1 does not expose a reviewed typed account-balance contract."
        }
    }

    /// Failures after which the last good validated value may be shown
    /// instead of nothing. They have one thing in common: PI gave no answer
    /// to the query. It is unreachable or overloaded, it failed on its own
    /// side, something between the phone and PI answered in its place, or
    /// PI could not give one consistent, fresh checkpoint even after the
    /// bounded retry.
    ///
    /// An answer from PI that the client cannot use (it does not decode,
    /// fails validation, or refuses the query) is never hidden by older
    /// data.
    var allowsOfflineFallback: Bool {
        switch self {
        case .staleCheckpoint, .serviceFailure, .foreignResponse:
            return true
        case let .httpStatus(code):
            switch code {
            case 200 ... 299:
                // 200 never reaches here; any other success status is an
                // answer the client does not know how to use.
                return false
            case 400, 422:
                // PI's GraphQL endpoint refusing the request as it is
                // formed (see `indicatesUnsupportedSchema`).
                return false
            default:
                // A redirect (never followed), 401, 403, 404 and the like
                // from a proxy, firewall or sign-in page, 408, 429 and
                // every 5xx: no working PI answered.
                return true
            }
        default:
            return false
        }
    }

    /// One request failed in a way that often does not repeat: PI or a
    /// gateway in front of it failed for a moment.
    var isWorthAnotherTry: Bool {
        switch self {
        case .serviceFailure:
            return true
        case let .httpStatus(code):
            return [500, 502, 503, 504].contains(code)
        default:
            return false
        }
    }
}

struct PIPageInfo: Decodable, Equatable {
    let hasNextPage: Bool
    let hasPreviousPage: Bool
    let startCursor: String?
    let endCursor: String?
}

private struct PICanonicalHealthInteger: Decodable {
    let value: Int

    init(from decoder: Decoder) throws {
        let container: SingleValueDecodingContainer
        do {
            container = try decoder.singleValueContainer()
        } catch {
            throw PIIndexerError.invalidQuantity
        }

        if let rawValue = try? container.decode(String.self) {
            guard
                rawValue.utf8.count <=
                    PIStrictJSONAdmission.maximumHealthIntegerBytes,
                !rawValue.isEmpty,
                rawValue.utf8.allSatisfy({ (0x30 ... 0x39).contains($0) }),
                rawValue == "0" || rawValue.first != "0",
                let exactValue = Int(rawValue),
                exactValue >= 0
            else {
                throw PIIndexerError.invalidQuantity
            }
            value = exactValue
            return
        }

        // PIStrictJSONAdmission validates the original numeric token before
        // Foundation can normalize an exponent or fractional spelling. These
        // bounded conversions only project that already-canonical unsigned
        // lexeme into the health domain's Int representation.
        if let signedValue = try? container.decode(Int.self) {
            guard signedValue >= 0 else {
                throw PIIndexerError.invalidQuantity
            }
            value = signedValue
            return
        }
        if
            let unsignedValue = try? container.decode(UInt64.self),
            let exactValue = Int(exactly: unsignedValue)
        {
            value = exactValue
            return
        }
        throw PIIndexerError.invalidQuantity
    }
}

/// What PI says it can vouch for (`indexerCapabilities`). While it rebuilds
/// its account views, PI reports `ok: false` on purpose and certifies its
/// price statistics and history here instead.
struct PIIndexerCapabilities: Codable, Equatable {
    let schemaVersion: Int
    let genesisHash: String?
    let mode: String
    let policyHash: String?
    let statsReady: Bool
    let historyReady: Bool
    let coreViewsReady: Bool

    /// The one partial mode this build knows, and the policy it was
    /// reviewed with. Another mode or policy may mean something else by
    /// "ready", so it opens nothing.
    static let certifiedMode = "canonical-stats-history"
    static let certifiedPolicyHash =
        "0x1f4e11427a9c0a61a4868af40c9e0bdf263bb44a9ee59886a537c52164f3cdbb"

    private var isReviewedPartialMode: Bool {
        schemaVersion == 1 &&
            genesisHash == PIIndexerClient.soraMainnetGenesis &&
            mode == Self.certifiedMode &&
            policyHash == Self.certifiedPolicyHash
    }

    /// Whether PI vouches for these reads although it is not `ok` as a whole.
    func certifies(_ access: PIReadAccess) -> Bool {
        guard isReviewedPartialMode else { return false }
        switch access {
        case .everything: return false
        case .core: return statsReady && coreViewsReady
        case .statistics: return statsReady
        case .history: return historyReady
        }
    }
}

/// What a read needs PI to be ready for.
enum PIReadAccess {
    /// Rewards, configuration, Polkamarkt: only an indexer that is `ok`.
    case everything
    /// Token prices and pools.
    case core
    /// Price and network snapshots.
    case statistics
    /// An account's transfers and swaps.
    case history
}

struct PIHealth: Equatable {
    let ok: Bool
    let repositoryReady: Bool
    let service: String
    let serviceId: String
    let schemaVersion: Int
    let ecosystem: String
    let chainId: String
    let network: String
    let publicBaseUrl: URL?
    let readOnly: Bool
    let genesisHash: String?
    let latestIndexedBlock: Int?
    let latestIndexedBlockHash: String?
    let latestIndexedAt: Int?
    let workerAvailable: Bool
    let workerReady: Bool?
    let workerReadinessReason: String?
    let workerLifecycle: String?
    let workerStartupComplete: Bool?
    let workerLatestFinalizedBlock: Int?
    let workerLatestIndexedBlock: Int?
    let workerLag: Int?
    let workerLastSuccessfulIndexTimestamp: Int?
    let workerLastError: String?
    let workerLastErrorTimestamp: Int?
    /// `nil` when the server does not know the field.
    var capabilities: PIIndexerCapabilities?

    var finalizedCheckpoint: Int? {
        latestIndexedBlock ?? workerLatestIndexedBlock
    }
}

extension PIHealth: Codable {
    private enum CodingKeys: String, CodingKey {
        case ok
        case repositoryReady
        case service
        case serviceId
        case schemaVersion
        case ecosystem
        case chainId
        case network
        case publicBaseUrl
        case readOnly
        case genesisHash
        case latestIndexedBlock
        case latestIndexedBlockHash
        case latestIndexedAt
        case workerAvailable
        case workerReady
        case workerReadinessReason
        case workerLifecycle
        case workerStartupComplete
        case workerLatestFinalizedBlock
        case workerLatestIndexedBlock
        case workerLag
        case workerLastSuccessfulIndexTimestamp
        case workerLastError
        case workerLastErrorTimestamp
        case capabilities
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decode(Bool.self, forKey: .ok)
        repositoryReady = try container.decode(
            Bool.self,
            forKey: .repositoryReady
        )
        service = try container.decode(String.self, forKey: .service)
        serviceId = try container.decode(String.self, forKey: .serviceId)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        ecosystem = try container.decode(String.self, forKey: .ecosystem)
        chainId = try container.decode(String.self, forKey: .chainId)
        network = try container.decode(String.self, forKey: .network)
        publicBaseUrl = try container.decodeIfPresent(
            URL.self,
            forKey: .publicBaseUrl
        )
        readOnly = try container.decode(Bool.self, forKey: .readOnly)
        genesisHash = try container.decodeIfPresent(
            String.self,
            forKey: .genesisHash
        )
        latestIndexedBlock = try Self.decodeInteger(
            from: container,
            forKey: .latestIndexedBlock
        )
        latestIndexedBlockHash = try container.decodeIfPresent(
            String.self,
            forKey: .latestIndexedBlockHash
        )
        latestIndexedAt = try Self.decodeInteger(
            from: container,
            forKey: .latestIndexedAt
        )
        workerAvailable = try container.decode(
            Bool.self,
            forKey: .workerAvailable
        )
        workerReady = try container.decodeIfPresent(
            Bool.self,
            forKey: .workerReady
        )
        workerReadinessReason = try container.decodeIfPresent(
            String.self,
            forKey: .workerReadinessReason
        )
        workerLifecycle = try container.decodeIfPresent(
            String.self,
            forKey: .workerLifecycle
        )
        workerStartupComplete = try container.decodeIfPresent(
            Bool.self,
            forKey: .workerStartupComplete
        )
        workerLatestFinalizedBlock = try Self.decodeInteger(
            from: container,
            forKey: .workerLatestFinalizedBlock
        )
        workerLatestIndexedBlock = try Self.decodeInteger(
            from: container,
            forKey: .workerLatestIndexedBlock
        )
        workerLag = try Self.decodeInteger(
            from: container,
            forKey: .workerLag
        )
        workerLastSuccessfulIndexTimestamp = try Self.decodeInteger(
            from: container,
            forKey: .workerLastSuccessfulIndexTimestamp
        )
        workerLastError = try container.decodeIfPresent(
            String.self,
            forKey: .workerLastError
        )
        workerLastErrorTimestamp = try Self.decodeInteger(
            from: container,
            forKey: .workerLastErrorTimestamp
        )
        // Only in a record this app saved; PI sends it beside `_health`.
        capabilities = try container.decodeIfPresent(
            PIIndexerCapabilities.self,
            forKey: .capabilities
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(ok, forKey: .ok)
        try container.encode(repositoryReady, forKey: .repositoryReady)
        try container.encode(service, forKey: .service)
        try container.encode(serviceId, forKey: .serviceId)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(ecosystem, forKey: .ecosystem)
        try container.encode(chainId, forKey: .chainId)
        try container.encode(network, forKey: .network)
        try container.encodeIfPresent(publicBaseUrl, forKey: .publicBaseUrl)
        try container.encode(readOnly, forKey: .readOnly)
        try container.encodeIfPresent(genesisHash, forKey: .genesisHash)
        try container.encodeIfPresent(
            latestIndexedBlock,
            forKey: .latestIndexedBlock
        )
        try container.encodeIfPresent(
            latestIndexedBlockHash,
            forKey: .latestIndexedBlockHash
        )
        try container.encodeIfPresent(latestIndexedAt, forKey: .latestIndexedAt)
        try container.encode(workerAvailable, forKey: .workerAvailable)
        try container.encodeIfPresent(workerReady, forKey: .workerReady)
        try container.encodeIfPresent(
            workerReadinessReason,
            forKey: .workerReadinessReason
        )
        try container.encodeIfPresent(
            workerLifecycle,
            forKey: .workerLifecycle
        )
        try container.encodeIfPresent(
            workerStartupComplete,
            forKey: .workerStartupComplete
        )
        try container.encodeIfPresent(
            workerLatestFinalizedBlock,
            forKey: .workerLatestFinalizedBlock
        )
        try container.encodeIfPresent(
            workerLatestIndexedBlock,
            forKey: .workerLatestIndexedBlock
        )
        try container.encodeIfPresent(workerLag, forKey: .workerLag)
        try container.encodeIfPresent(
            workerLastSuccessfulIndexTimestamp,
            forKey: .workerLastSuccessfulIndexTimestamp
        )
        try container.encodeIfPresent(
            workerLastError,
            forKey: .workerLastError
        )
        try container.encodeIfPresent(
            workerLastErrorTimestamp,
            forKey: .workerLastErrorTimestamp
        )
        try container.encodeIfPresent(capabilities, forKey: .capabilities)
    }

    private static func decodeInteger(
        from container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> Int? {
        try container.decodeIfPresent(
            PICanonicalHealthInteger.self,
            forKey: key
        )?.value
    }
}

struct PIReadQualification: Equatable {
    enum Source: Equatable {
        case live
        case cache
    }

    let health: PIHealth
    let source: Source
}

struct PIQualifiedRead<Value> {
    let value: Value
    let qualification: PIReadQualification?
    /// For a value taken from the last good snapshot: when that snapshot
    /// was saved. `nil` for a live read.
    var savedAt: Date? = nil
    /// PI's health record changed between this read's own preflight and
    /// postflight. A multi-page read then treats a changed count or a
    /// repeated row as "the indexer moved, read again", not as a broken
    /// response.
    var checkpointAdvanced = false

    /// The same read with another view of its value.
    func map<Other>(_ transform: (Value) -> Other) -> PIQualifiedRead<Other> {
        PIQualifiedRead<Other>(
            value: transform(value),
            qualification: qualification,
            savedAt: savedAt,
            checkpointAdvanced: checkpointAdvanced
        )
    }
}

struct PIMobileChainNode: Decodable, Equatable {
    let name: String
    let address: URL
}

/// The `mobileConfig` fields every deployed PI schema serves.
struct PIMobileConfigBase: Decodable, Equatable {
    let blockExplorerUrl: URL
    let substrateTypesUrl: URL?
    let nodes: [PIMobileChainNode]

    /// The PI cannot confirm any optional feature, so all stay off.
    var withEveryFeatureOff: PIMobileConfig {
        PIMobileConfig(
            blockExplorerUrl: blockExplorerUrl,
            substrateTypesUrl: substrateTypesUrl,
            nodes: nodes,
            nexusAvailable: false,
            nexusSendsAvailable: false,
            polkamarktVisible: false,
            polkamarktMutationsAvailable: false,
            tairaDefaultVisible: false
        )
    }
}

struct PIMobileConfig: Decodable, Equatable {
    let blockExplorerUrl: URL
    let substrateTypesUrl: URL?
    let nodes: [PIMobileChainNode]
    let nexusAvailable: Bool
    let nexusSendsAvailable: Bool
    let polkamarktVisible: Bool
    let polkamarktMutationsAvailable: Bool
    let tairaDefaultVisible: Bool

    /// PI schema v1 exposes only `account(id): JSON`. Balances remain unavailable until PI
    /// publishes a typed, account/asset/checkpoint-bound wire contract; runtime RPC stays
    /// authoritative meanwhile.
    var typedAccountBalancesAvailable: Bool { false }
}

/// The asset fields the wallet shows: the USD price, the pooled liquidity
/// behind the market cap, and the 24-hour price change. PI also publishes
/// supply, order-book liquidity, the weekly change and USD volumes; nothing
/// in the app reads them, so they are not requested.
struct PIAsset: Codable, Equatable {
    let id: String
    let priceUSD: PIQuantity?
    let liquidity: PIQuantity?
    let priceChangeDay: Double?

    init(
        id: String,
        priceUSD: PIQuantity?,
        liquidity: PIQuantity?,
        priceChangeDay: Double?
    ) {
        self.id = id
        self.priceUSD = priceUSD
        self.liquidity = liquidity
        self.priceChangeDay = priceChangeDay
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case priceUSD
        case liquidity
        case priceChangeDay
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        priceUSD = try container.decodeIfPresent(
            PIQuantity.self,
            forKey: .priceUSD
        )
        liquidity = try container.decodeIfPresent(
            PIQuantity.self,
            forKey: .liquidity
        )
        // A presentation-only percentage. PI sends a JSON number today; a
        // decimal string, the form its other decimals use, reads the same.
        do {
            priceChangeDay = try container.decodeIfPresent(
                Double.self,
                forKey: .priceChangeDay
            )
        } catch DecodingError.typeMismatch {
            let quantity = try container.decode(
                PIQuantity.self,
                forKey: .priceChangeDay
            )
            guard let value = quantity.finiteDoubleForRendering else {
                throw PIIndexerError.invalidQuantity
            }
            priceChangeDay = value
        }
    }
}

struct PIPoolXYK: Codable, Equatable, Identifiable {
    let id: String
    let baseAssetId: String?
    let targetAssetId: String?
    let baseAssetReserves: PIQuantity?
    let targetAssetReserves: PIQuantity?
    let priceUSD: PIQuantity?
    let strategicBonusApy: PIQuantity?
    let poolTokenSupply: PIQuantity?
    let poolTokenPriceUSD: PIQuantity?
    let liquidityUSD: PIQuantity?
}

struct PIReferrerReward: Codable, Equatable, Identifiable {
    let id: String
    let referral: String?
    let referrer: String?
    let blockHeight: String?
    let timestamp: Int?
    let amount: PIQuantity?
}

struct PIHistoryElement: Codable, Equatable {
    struct CallConnection: Codable, Equatable {
        struct Call: Codable, Equatable {
            let module: String?
            let method: String?
            let data: PIJSONValue?
        }

        let nodes: [Call]
    }

    let id: String
    let type: String?
    let timestamp: Int?
    let blockHash: String?
    let blockHeight: Int?
    let module: String?
    let method: String?
    let address: String?
    let networkFee: PIQuantity?
    let execution: PIJSONValue?
    let data: PIJSONValue?
    let dataFrom: String?
    let dataTo: String?
    let dataAssets: [String]?
    let callNames: [String]?
    let calls: CallConnection?
}

struct PIMarket: Decodable, Equatable, Identifiable {
    let id: String
    let marketId: Int?
    let conditionId: Int?
    let title: String?
    let category: String?
    let tags: String?
    let description: String?
    let metadataUri: URL?
    let rulesUri: URL?
    let resolutionSource: String?
    let closeBlock: Int?
    let status: String?
    let mechanism: String?
    let creator: String?
    let collateralAsset: String?
    let creatorFees: PIQuantity?
    let liquidityUSD: PIQuantity?
    let volumeUSD: PIQuantity?
    let probability: PIQuantity?
    let priceYes: PIQuantity?
    let priceNo: PIQuantity?
    let virtualDepth: PIQuantity?
    let dpmCollateral: PIQuantity?
    let realYesShares: PIQuantity?
    let realNoShares: PIQuantity?
    let marginalYesPriceBps: Int?
    let marginalNoPriceBps: Int?
    let collateral: PIQuantity?
    let yesShares: PIQuantity?
    let noShares: PIQuantity?
    let resolutionOutcome: String?
    let resolutionEvidenceUri: URL?
    let cancellationEvidenceUri: URL?
    let governanceUrl: URL?
    let updatedAtBlock: Int?
    let timestamp: Int?
}

struct PIMarketSnapshot: Decodable, Equatable, Identifiable {
    let id: String
    let marketId: Int?
    let timestamp: Int?
    let blockHeight: Int?
    let type: String?
    let probability: PIQuantity?
    let priceYes: PIQuantity?
    let priceNo: PIQuantity?
    let virtualDepth: PIQuantity?
    let dpmCollateral: PIQuantity?
    let realYesShares: PIQuantity?
    let realNoShares: PIQuantity?
    let collateral: PIQuantity?
    let yesShares: PIQuantity?
    let noShares: PIQuantity?
    let liquidityUSD: PIQuantity?
    let volumeUSD: PIQuantity?
    let status: String?
}

struct PIAccountPosition: Decodable, Equatable, Identifiable {
    let id: String
    let account: String?
    let marketId: Int?
    let outcome: String?
    let shares: PIQuantity?
    let yesShares: PIQuantity?
    let noShares: PIQuantity?
    let netCollateralPaid: PIQuantity?
    let costBasisUsd: PIQuantity?
    let marketValueUsd: PIQuantity?
    let realizedPnlUsd: PIQuantity?
    let unrealizedPnlUsd: PIQuantity?
    let claimablePayoutUsd: PIQuantity?
    let isCreator: Bool?
    let status: String?
    let updatedAt: String?
    let market: PIMarket?
}

struct PIAccountTrade: Decodable, Equatable, Identifiable {
    let id: String
    let account: String?
    let marketId: Int?
    let marketIds: [Int]?
    let side: String?
    let outcome: String?
    let collateralUsd: PIQuantity?
    let shares: PIQuantity?
    let sharesIn: PIQuantity?
    let sharesOut: PIQuantity?
    let executionPrice: PIQuantity?
    let feeUsd: PIQuantity?
    let realizedPnlUsd: PIQuantity?
    let timestamp: String?
    let blockNumber: Int?
    let blockHash: String?
    let extrinsicHash: String?
    let market: PIMarket?

    func includesMarket(_ marketId: UInt32) -> Bool {
        let wireMarketId = Int(marketId)
        return marketIds?.contains(wireMarketId) == true ||
            self.marketId == wireMarketId
    }
}

struct PIPolkamarktSignals: Decodable, Equatable {
    struct Point: Decodable, Equatable {
        let label: String
        let value: PIQuantity
    }

    struct Answer: Decodable, Equatable {
        let answer: String
        let volumeUsd: PIQuantity
        let markets: Int
    }

    struct AccuracySummary: Decodable, Equatable {
        let accuracyPercent: Double
    }

    let totalVolumeUsd: PIQuantity
    let activeMarkets: Int
    let activeAccounts: Int
    let liquidityUsd: PIQuantity
    let liquiditySeries: [Point]
    let answerBreakdown: [Answer]
    let accuracySummary: AccuracySummary?
}

struct PIConnection<Node: Decodable & Equatable>: Decodable, Equatable {
    struct Edge: Decodable, Equatable {
        let cursor: String?
        let node: Node
    }

    let nodes: [Node]?
    let edges: [Edge]?
    let pageInfo: PIPageInfo
    let totalCount: Int

    /// Check the page limit before copying an edge list into a node array.
    var valueCount: Int {
        nodes?.count ?? edges?.count ?? 0
    }

    var values: [Node] {
        nodes ?? edges?.map(\.node) ?? []
    }
}

private struct PIGraphQLResponse<DataType: Decodable>: Decodable {
    let data: DataType?
    let errors: [PIGraphQLError]?
}

/// The wire bytes and their validated number text travel together. The
/// cache still stores only the original base64 payload. Reading it rebuilds
/// the index from the bytes on disk, never from cached validation state.
private struct PIResponseDocument: Codable, Sendable {
    let data: Data
    let numbers: PINumberLexemes?

    init(_ data: Data) throws {
        numbers = try PIResponseCacheAdmission.validatePayload(data)
        self.data = data
    }

    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(Data.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(data)
    }
}

enum PIResponseCacheAdmission {
    static let maximumEnvelopeBytes = 8 * 1_024 * 1_024

    @discardableResult
    static func validatePayload(_ data: Data) throws -> PINumberLexemes? {
        try PIStrictJSONAdmission.numberLexemesByPath(in: data)
    }

    static func validateEnvelope(_ data: Data) throws {
        try PIStrictJSONAdmission.validate(
            data,
            maximumBytes: maximumEnvelopeBytes,
            maximumDepth: 8,
            maximumTokens: 256
        )
    }
}

/// Disk operations shared by the two PI caches. Each actor owns a separate
/// directory and retains its own admission rules and eviction limits.
struct PICacheFiles {
    let directory: URL
    let fileManager: FileManager
    let maximumEntryBytes: Int
    let maximumTotalBytes: Int
    let maximumEntries: Int
    let maximumAge: TimeInterval?

    private struct Candidate {
        let name: String
        let bytes: Int
        let modified: TimeInterval
    }

    /// Keep the existing file names and envelope digests byte-for-byte.
    private static let hex = Array("0123456789abcdef".utf8)
    static func digest(_ data: Data) -> String {
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            bytes.append(hex[Int(byte >> 4)])
            bytes.append(hex[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // A cache folder can be replaced after initialization. Open it afresh
    // and resolve reads and removals relative to that directory only.
    private func openDirectory() -> Int32 {
        Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    private func isEntry(_ name: String) -> Bool {
        name.hasSuffix(".json") && !name.hasPrefix(".") &&
            !name.utf8.contains(UInt8(ascii: "/")) && !name.utf8.contains(0)
    }

    func read(_ name: String) -> Data? {
        guard isEntry(name) else { return nil }
        let folder = openDirectory()
        guard folder >= 0 else { return nil }
        defer { Darwin.close(folder) }
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        guard info.st_size > 0, info.st_size <= maximumEntryBytes else {
            unlinkat(folder, name, 0)
            return nil
        }
        // Preserve a protected or temporarily unreadable file. A short read
        // must not be mistaken for malformed JSON and trigger eviction.
        guard let data = try? file.read(upToCount: Int(info.st_size) + 1),
              data.count == info.st_size else { return nil }
        return data
    }

    func write(_ data: Data, as name: String) {
        guard isEntry(name), !data.isEmpty, data.count <= maximumEntryBytes else { return }
        let folder = openDirectory()
        guard folder >= 0 else { return }
        defer { Darwin.close(folder) }
        var info = stat()
        if fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG else { return }
        } else if errno != ENOENT {
            return
        }
        // Stage protected bytes in the app's temporary directory. Publish
        // atomically relative to the open folder even if its path changes.
        let temporary = fileManager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try data.write(
                to: temporary,
                options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication]
            )
        } catch {
            return
        }
        guard renameat(AT_FDCWD, temporary.path, folder, name) == 0 else {
            unlink(temporary.path)
            return
        }
        prune(in: folder)
    }

    func remove(_ name: String) {
        guard isEntry(name) else { return }
        let folder = openDirectory()
        guard folder >= 0 else { return }
        defer { Darwin.close(folder) }
        var info = stat()
        guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG else { return }
        unlinkat(folder, name, 0)
    }

    func removePages(matching select: (Set<String>) -> Set<String>) {
        let folder = openDirectory()
        guard folder >= 0 else { return }
        defer { Darwin.close(folder) }
        prune(in: folder) { select(Set($0.map(\.name))) }
    }

    private func prune(in folder: Int32, matching select: ([Candidate]) -> Set<String> = { _ in [] }) {
        guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { return }
        let expiry = maximumAge.map { Date().timeIntervalSince1970 - $0 } ?? -.infinity
        var candidates: [Candidate] = []
        var bytes = 0
        for name in names where isEntry(name) {
            var info = stat()
            guard fstatat(folder, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { continue }
            let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
            guard info.st_size > 0, info.st_size <= maximumEntryBytes, modified >= expiry else {
                unlinkat(folder, name, 0)
                continue
            }
            let size = Int(info.st_size)
            candidates.append(Candidate(name: name, bytes: size, modified: modified))
            bytes += size
        }
        guard !candidates.isEmpty else { return }
        let removed = select(candidates)
        if !removed.isEmpty {
            candidates.removeAll { file in
                guard removed.contains(file.name), unlinkat(folder, file.name, 0) == 0 else { return false }
                bytes -= file.bytes
                return true
            }
        }
        guard candidates.count > maximumEntries || bytes > maximumTotalBytes else { return }
        candidates.sort { $0.modified < $1.modified }
        var count = candidates.count
        for file in candidates {
            guard count > maximumEntries || bytes > maximumTotalBytes else { break }
            if unlinkat(folder, file.name, 0) == 0 {
                count -= 1
                bytes -= file.bytes
            }
        }
    }
}

private actor PIResponseCache {
    private static let maximumEntryBytes =
        PIResponseCacheAdmission.maximumEnvelopeBytes
    private static let maximumTotalBytes = 64 * 1_024 * 1_024
    private static let maximumEntries = 128

    struct Entry: Codable {
        let savedAt: Date
        let payload: PIResponseDocument
        let health: PIHealth?
        /// Seconds the PI server's clock was ahead of this device's clock
        /// when the entry was saved (negative when behind). `health` carries
        /// server timestamps and `savedAt` is device time, so replay compares
        /// them through this offset. Absent in entries from older builds.
        let clockSkewSeconds: Int?
    }

    private let files: PICacheFiles
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(fileManager: FileManager = .default, directory: URL? = nil) {
        let folder: URL
        if let directory {
            folder = directory
        } else {
            let base = (try? fileManager.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )) ?? fileManager.temporaryDirectory
            folder = base.appendingPathComponent("PIIndexer", isDirectory: true)
        }
        files = PICacheFiles(directory: folder, fileManager: fileManager,
                             maximumEntryBytes: Self.maximumEntryBytes, maximumTotalBytes: Self.maximumTotalBytes,
                             maximumEntries: Self.maximumEntries, maximumAge: nil)
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func save(
        _ document: PIResponseDocument,
        health: PIHealth?,
        key: String,
        clockSkewSeconds: Int? = nil
    ) {
        guard
            let encoded = try? encoder.encode(
                Entry(
                    savedAt: Date(),
                    payload: document,
                    health: health,
                    clockSkewSeconds: clockSkewSeconds
                )
            ),
            encoded.count <= Self.maximumEntryBytes,
            (try? PIResponseCacheAdmission.validateEnvelope(encoded)) != nil
        else {
            return
        }
        files.write(encoded, as: filename(for: key))
    }

    func load(key: String, maximumAge: TimeInterval) -> Entry? {
        let name = filename(for: key)
        guard maximumAge >= 0, let data = files.read(name) else { return nil }
        guard
            data.count <= Self.maximumEntryBytes,
            (try? PIResponseCacheAdmission.validateEnvelope(data)) != nil,
            let entry = try? decoder.decode(Entry.self, from: data)
        else {
            files.remove(name)
            return nil
        }
        let age = Date().timeIntervalSince(entry.savedAt)
        guard age >= 0, age <= maximumAge else {
            files.remove(name)
            return nil
        }
        return entry
    }

    func remove(key: String) {
        files.remove(filename(for: key))
    }

    private func filename(for key: String) -> String {
        let safeKey = key.unicodeScalars.prefix(180).map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(String(scalar)) : "_"
        }
        return String(safeKey) + ".json"
    }
}

/// Which account roles a PI history read covers.
enum PIHistoryCoverage: String, Codable, Equatable {
    /// Operations the account signed, and transfers it sent or received.
    case allRoles
    /// Only operations the account signed. The deployed PI's public query
    /// plan requires an exact `address` match outside any OR and rejects the
    /// all-roles filter, so transfers that others sent to the account are not
    /// listed. Balances are read from the chain and are not affected.
    case signedByAccount
}

/// Remembers, for this app run, that PI rejected the all-roles history
/// filter, so later reads use the accepted shape directly instead of being
/// rejected first. The all-roles filter is tried again after a while, so an
/// upgraded indexer is picked up without an app update.
final class PIHistoryShapeMemory {
    static let shared = PIHistoryShapeMemory()
    static let retryInterval: TimeInterval = 30 * 60

    private let lock = NSLock()
    private var allRolesRejectedAt: Date?

    func preferredCoverage(now: Date = Date()) -> PIHistoryCoverage {
        lock.lock()
        defer { lock.unlock() }
        guard
            let rejectedAt = allRolesRejectedAt,
            now.timeIntervalSince(rejectedAt) < Self.retryInterval,
            now >= rejectedAt
        else {
            return .allRoles
        }
        return .signedByAccount
    }

    func rememberAllRolesRejected(now: Date = Date()) {
        lock.lock()
        allRolesRejectedAt = now
        lock.unlock()
    }

    func reset() {
        lock.lock()
        allRolesRejectedAt = nil
        lock.unlock()
    }
}

/// One history page and the account roles it covers.
struct PIHistoryPageRead {
    let read: PIQualifiedRead<PIConnection<PIHistoryElement>>
    let coverage: PIHistoryCoverage
}

/// The `MobileHealth` query's data: `_health` and, from the same moment,
/// what PI certifies.
private struct PIHealthPayload: Decodable {
    let health: PIHealth

    private enum CodingKeys: String, CodingKey {
        case health = "_health"
        case indexerCapabilities
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var health = try container.decode(PIHealth.self, forKey: .health)
        // Capabilities can only open a read, so a record that does not
        // decode counts as none.
        health.capabilities = try? container.decodeIfPresent(
            PIIndexerCapabilities.self,
            forKey: .indexerCapabilities
        )
        self.health = health
    }
}

/// Remembers for a while that the server does not know
/// `indexerCapabilities`, so an older server costs one refused query and not
/// one before every read.
final class PICapabilityMemory {
    static let shared = PICapabilityMemory()
    static let duration = TimeInterval(10 * 60)

    private let lock = NSLock()
    private var refusedAt: TimeInterval?

    func isRefused(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return refusedAt.map { now - $0 < Self.duration } ?? false
    }

    func recordRefusal(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        refusedAt = now
        lock.unlock()
    }
}

final class PIIndexerClient {
    static let endpoint = URL(string: "https://pi.soramitsu.io/graphql")!
    static let soraMainnetGenesis =
        "0x7e4e32d0feafd4f9c9414b0be86373f9a1efa904809b683453a9af6856d38ad5"

    /// The client behind the shared price and pool catalogs.
    static let shared = PIIndexerClient(session: catalogSession)

    /// One session for every production client, so a multi-page read reuses
    /// its connection instead of opening a new one per client.
    private static let productionSession = makeProductionSession(
        waitsForConnectivity: true
    )

    /// The session of the shared catalogs. With no connection a catalog
    /// read fails at once instead of waiting 30 s for one: the catalog
    /// store has the last good catalog to show and its own retry schedule,
    /// and screens must not sit behind a request that cannot start.
    static let catalogSession = makeProductionSession(
        waitsForConnectivity: false
    )

    private static func makeProductionSession(
        waitsForConnectivity: Bool
    ) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = waitsForConnectivity
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(
            configuration: configuration,
            delegate: PIRedirectRejectingDelegate.shared,
            delegateQueue: nil
        )
    }

    #if DEBUG
    private static let debugTreatsProductionAsUnreachable =
        ProcessInfo.processInfo.environment[
            "SORA_DEBUG_PI_UNREACHABLE"
        ] == "1"
    #endif

    /// A read that hit `staleCheckpoint` is tried again this many times
    /// before the last good value is used.
    static let maximumStaleCheckpointRetries = 2
    static let staleCheckpointRetryDelay: TimeInterval = 0.4
    /// Catalog snapshots (assets, pools, referral rewards) older than this
    /// are not shown.
    static let lastGoodCatalogMaximumAge = TimeInterval(24 * 60 * 60)

    /// The device clock offset the most recent live response showed.
    private final class ClockSkew {
        private let lock = NSLock()
        private var value: Int?

        var seconds: Int? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func record(_ seconds: Int) {
            lock.lock()
            value = seconds
            lock.unlock()
        }
    }

    private let endpoint: URL
    private let session: URLSession
    private let historyShapeMemory: PIHistoryShapeMemory
    private let capabilityMemory: PICapabilityMemory
    private let cache: PIResponseCache
    private let lastClockSkew = ClockSkew()
    private let retryPause: (TimeInterval) async throws -> Void
    private static let maximumRequestBytes = 256 * 1024
    static let maximumResponseBytes = 4 * 1024 * 1024
    static let maximumCursorBytes = 4_096
    private static let maximumItemIdentityBytes = 4_096
    static let maximumHistoryPages = 20
    private let maximumPageSize = 100

    init(
        endpoint: URL = PIIndexerClient.endpoint,
        session: URLSession? = nil,
        historyShapeMemory: PIHistoryShapeMemory = .shared,
        capabilityMemory: PICapabilityMemory = .shared,
        cacheDirectory: URL? = nil,
        retryPause: @escaping (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
    ) {
        self.endpoint = endpoint
        self.historyShapeMemory = historyShapeMemory
        self.capabilityMemory = capabilityMemory
        self.session = session ?? Self.productionSession
        self.retryPause = retryPause
        cache = PIResponseCache(directory: cacheDirectory)
    }

    static func validateProductionEndpoint(_ candidate: URL) throws {
        guard
            candidate == endpoint,
            candidate.absoluteString == endpoint.absoluteString
        else {
            throw PIIndexerError.invalidServiceIdentity
        }
    }

    static func validateRequestBody(_ body: Data) throws {
        guard body.count <= maximumRequestBytes else {
            throw PIIndexerError.requestTooLarge
        }
    }

    @discardableResult
    static func validateExpectedResponseLength(_ length: Int64) throws -> BoundedHTTPBody {
        try BoundedHTTPBody(
            expectedLength: length,
            maximumBytes: maximumResponseBytes,
            tooLarge: PIIndexerError.responseTooLarge,
            invalidResponse: PIIndexerError.invalidResponse
        )
    }

    static func validateCursor(_ cursor: String?) throws {
        guard Self.isBoundedCursor(cursor) else {
            throw PIIndexerError.invalidResponse
        }
    }

    static func validateHistoryPagination(after: String?) throws {
        try validateCursor(after)
    }

    static func validateHistoryPage(
        _ page: Int,
        maximumPages: Int = maximumHistoryPages
    ) throws {
        guard
            (1 ... 100).contains(maximumPages),
            (1 ... maximumPages).contains(page)
        else {
            throw PIIndexerError.paginationLimit
        }
    }

    /// PI's health now, checked for what the caller is about to read.
    /// Use a current answer by default. An older status cannot attest to
    /// the capabilities advertised for a new checkpoint.
    func health(
        requireLive: Bool = true,
        access: PIReadAccess = .everything
    ) async throws -> PIHealth {
        if !capabilityMemory.isRefused() {
            do {
                return try await healthRead(
                    requireLive: requireLive,
                    access: access,
                    asksForCapabilities: true
                )
            } catch let error as PIIndexerError where
                Self.indicatesUnsupportedSchema(error)
            {
                // An older server. It is asked the older question, and then
                // has to be `ok`.
                capabilityMemory.recordRefusal()
            }
        }
        return try await healthRead(
            requireLive: requireLive,
            access: access,
            asksForCapabilities: false
        )
    }

    private func healthRead(
        requireLive: Bool,
        access: PIReadAccess,
        asksForCapabilities: Bool
    ) async throws -> PIHealth {
        let capabilities = asksForCapabilities ? """
        indexerCapabilities {
                schemaVersion genesisHash mode policyHash
                statsReady historyReady coreViewsReady
              }
        """ : ""
        let result: PIHealthPayload = try await execute(
            operationName: "MobileHealth",
            query: """
            query MobileHealth {
              \(capabilities)
              _health {
                ok repositoryReady service serviceId schemaVersion ecosystem
                chainId network publicBaseUrl readOnly
                workerAvailable
                workerReady workerLatestFinalizedBlock workerLatestIndexedBlock workerLag
                workerReadinessReason workerLifecycle workerStartupComplete
                workerLastSuccessfulIndexTimestamp workerLastError workerLastErrorTimestamp
              }
            }
            """,
            cachePolicy: requireLive || access != .everything
                ? .none
                : .offline(maximumAge: TimeInterval(24 * 60 * 60)),
            validateAtResponseTime: { payload, nowEpochSeconds in
                // Freshness is judged against the time PI's own `Date`
                // header reports, so a device clock that is somewhat wrong
                // does not make a healthy indexer look stale.
                try Self.validateHealth(
                    payload.health,
                    nowEpochSeconds: nowEpochSeconds,
                    access: access
                )
            }
        )
        return result.health
    }

    /// The time to judge one response's freshness against, and how far the
    /// device clock is from it.
    struct ResponseClock: Equatable {
        let nowEpochSeconds: Int
        /// Server minus device, in seconds; 0 when the server time is not
        /// used.
        let deviceSkewSeconds: Int
    }

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss 'GMT'"
        formatter.isLenient = false
        return formatter
    }()

    /// Parses an HTTP `Date` header in the IMF-fixdate form every current
    /// server sends (`Sun, 11 Oct 2026 00:34:40 GMT`).
    static func httpDate(_ value: String?) -> Date? {
        guard let value, value.utf8.count == 29 else {
            return nil
        }
        return httpDateFormatter.date(from: value)
    }

    /// Uses the server's `Date` whenever the header is present and well
    /// formed, however far the device clock is from it; otherwise the
    /// device clock.
    ///
    /// PI's timestamps are compared with the time PI itself reports in the
    /// same response, over the same TLS connection. Whoever could forge that
    /// header could forge the timestamps next to it, so a limit on the
    /// distance to the device clock would add no safety. It would only keep
    /// prices and Activity from a phone whose date was set by hand.
    static func responseClock(
        dateHeader: String?,
        deviceNow: Date = Date()
    ) -> ResponseClock {
        let device = Int(
            deviceNow.timeIntervalSince1970.rounded(.towardZero)
        )
        guard
            let server = httpDate(dateHeader)?.timeIntervalSince1970
        else {
            return ResponseClock(
                nowEpochSeconds: device,
                deviceSkewSeconds: 0
            )
        }
        let now = Int(server.rounded(.towardZero))
        return ResponseClock(
            nowEpochSeconds: now,
            deviceSkewSeconds: now - device
        )
    }

    static func validateHealth(
        _ health: PIHealth,
        nowEpochSeconds: Int = Int(Date().timeIntervalSince1970),
        access: PIReadAccess = .everything
    ) throws {
        // Who answered: these never change for the reviewed production
        // service, so a mismatch is another service and is never papered
        // over with older data.
        guard
            health.service == "polkaswap-indexer",
            health.serviceId == "pi.soramitsu.io",
            health.schemaVersion == 1,
            health.readOnly,
            health.ecosystem == "sora2",
            health.chainId == "sora:mainnet",
            health.network == "mainnet",
            health.publicBaseUrl == endpoint,
            health.publicBaseUrl?.absoluteString == endpoint.absoluteString
        else {
            throw PIIndexerError.invalidServiceIdentity
        }
        // Whether it is ready: the right service that is starting up,
        // restarting or reporting a problem has no usable checkpoint for
        // now. That is temporary, so it takes the bounded retry and the
        // last good value like any other missing checkpoint.
        // PI is `ok`, or it certifies the very kind of data this read is for.
        guard
            health.ok || health.capabilities?.certifies(access) == true,
            health.repositoryReady,
            health.workerAvailable,
            health.workerReady == true,
            health.workerReadinessReason == nil,
            health.workerLifecycle == "running",
            health.workerStartupComplete == true
        else {
            throw PIIndexerError.staleCheckpoint
        }
        // PI schema v1 exposes a coherent worker finalized/indexed checkpoint,
        // but not the older top-level genesis/hash aliases. The reviewed
        // endpoint/service/chain tuple above binds reads to SORA mainnet; the
        // live worker checkpoint below binds every read to fresh finality.
        if let genesisHash = health.genesisHash,
           genesisHash.caseInsensitiveCompare(Self.soraMainnetGenesis) !=
           .orderedSame {
            throw PIIndexerError.invalidChainIdentity
        }
        if let indexedHash = health.latestIndexedBlockHash,
           indexedHash.range(
               of: #"^0x[0-9a-fA-F]{64}$"#,
               options: .regularExpression
           ) == nil ||
           indexedHash ==
           "0x0000000000000000000000000000000000000000000000000000000000000000" {
            throw PIIndexerError.invalidChainIdentity
        }
        guard
            let workerIndexed = health.workerLatestIndexedBlock,
            let finalized = health.workerLatestFinalizedBlock,
            let lag = health.workerLag,
            let lastSuccessful = health.workerLastSuccessfulIndexTimestamp
        else {
            throw PIIndexerError.staleCheckpoint
        }
        let indexed = health.latestIndexedBlock ?? workerIndexed
        let indexedAt = health.latestIndexedAt ?? lastSuccessful
        let (calculatedLag, lagOverflow) =
            finalized.subtractingReportingOverflow(workerIndexed)
        let (earliestIndexedAt, lowerBoundOverflow) =
            nowEpochSeconds.subtractingReportingOverflow(5 * 60)
        let (latestIndexedAt, upperBoundOverflow) =
            nowEpochSeconds.addingReportingOverflow(30)
        guard
            !lagOverflow,
            !lowerBoundOverflow,
            !upperBoundOverflow,
            lastSuccessful >= earliestIndexedAt,
            lastSuccessful <= latestIndexedAt,
            indexedAt >= earliestIndexedAt,
            indexedAt <= latestIndexedAt,
            indexed > 0,
            finalized > 0,
            indexed == workerIndexed,
            finalized >= workerIndexed,
            lag >= 0,
            calculatedLag == lag,
            lastSuccessful > 0,
            (health.workerLastError == nil) ==
                (health.workerLastErrorTimestamp == nil),
            (health.workerLastError?.count ?? 0) <= 1_000
        else {
            throw PIIndexerError.staleCheckpoint
        }
    }

    /// The checkpoint one response is attributed to, from the health records
    /// read before and after it.
    ///
    /// PI indexes a new block about every six seconds, and its finalized
    /// head moves in between, so the two records often differ. That is
    /// normal progress: the same indexer may only have moved forward, and
    /// the response is then attributed to the later checkpoint, which bounds
    /// every row it can contain. A checkpoint that went backwards, or another
    /// service, chain or block at the same height, means a different or
    /// rolled-back indexer answered, and is rejected. This is the rule the
    /// Android client applies (`requireSettledResponseCheckpoint`).
    ///
    /// Forward progress is bounded: a postflight more than
    /// `maximumCheckpointAdvancePerRequest` blocks after the preflight means
    /// the response was received long before the postflight was read (the
    /// app was suspended in between, for example). It is then not known to
    /// be current at the later checkpoint, and the read starts again.
    static func settledResponseCheckpoint(
        preflight: PIHealth,
        postflight: PIHealth
    ) throws -> PIHealth {
        if preflight == postflight {
            return preflight
        }
        guard
            isSameIndexerAtOrAfter(preflight, postflight),
            isWithinAdvance(
                maximumCheckpointAdvancePerRequest,
                from: preflight,
                to: postflight
            )
        else {
            throw PIIndexerError.staleCheckpoint
        }
        return postflight
    }

    /// One request and its two health reads take a few hundred milliseconds
    /// and at most the 20 s request timeout each; PI indexes a block every
    /// six seconds. Twenty blocks (two minutes) is far more than a healthy
    /// read needs and far less than a suspended app loses.
    static let maximumCheckpointAdvancePerRequest = 20
    /// The same for a whole multi-page read (five minutes of blocks).
    static let maximumCheckpointAdvancePerWalk = 50

    static func isWithinAdvance(
        _ maximum: Int,
        from before: PIHealth,
        to after: PIHealth
    ) -> Bool {
        guard
            let beforeHeight = before.finalizedCheckpoint,
            let afterHeight = after.finalizedCheckpoint
        else {
            return false
        }
        let (advance, overflow) =
            afterHeight.subtractingReportingOverflow(beforeHeight)
        return !overflow && advance <= maximum
    }

    /// Pages of one live read must all lie within
    /// `maximumCheckpointAdvancePerWalk` blocks of its first page, so a read
    /// that was interrupted for a long time is never completed with old
    /// pages and labelled with a new checkpoint.
    static func validateWalkAdvance(
        first: PIReadQualification,
        current: PIReadQualification
    ) throws {
        guard
            current.source != .live || isWithinAdvance(
                maximumCheckpointAdvancePerWalk,
                from: first.health,
                to: current.health
            )
        else {
            throw PIIndexerError.staleCheckpoint
        }
    }

    static func isSameIndexerAtOrAfter(
        _ before: PIHealth,
        _ after: PIHealth
    ) -> Bool {
        guard
            let beforeHeight = before.finalizedCheckpoint,
            let afterHeight = after.finalizedCheckpoint,
            before.service == after.service,
            before.serviceId == after.serviceId,
            before.publicBaseUrl == after.publicBaseUrl,
            before.schemaVersion == after.schemaVersion,
            before.ecosystem == after.ecosystem,
            before.network == after.network,
            before.chainId.caseInsensitiveCompare(after.chainId) ==
                .orderedSame,
            hashesMatch(before.genesisHash, after.genesisHash),
            afterHeight >= beforeHeight
        else {
            return false
        }
        // One finalized height has one block.
        return afterHeight > beforeHeight || hashesMatch(
            before.latestIndexedBlockHash,
            after.latestIndexedBlockHash
        )
    }

    private static func hashesMatch(_ first: String?, _ second: String?) -> Bool {
        switch (first, second) {
        case (nil, nil):
            return true
        case let (.some(first), .some(second)):
            return first.caseInsensitiveCompare(second) == .orderedSame
        default:
            return false
        }
    }

    /// Pages of one live read may come from successive checkpoints of the
    /// same indexer while it keeps indexing. Pages replayed from the offline
    /// cache must all carry one checkpoint, and live and cached pages are
    /// never combined, so a result is never stitched together from different
    /// sessions.
    static func validatePageCheckpoint(
        previous: PIReadQualification,
        current: PIReadQualification
    ) throws {
        guard
            previous.source == current.source,
            previous.health == current.health || (
                current.source == .live &&
                    isSameIndexerAtOrAfter(previous.health, current.health)
            )
        else {
            throw PIIndexerError.staleCheckpoint
        }
    }

    static func validateResponseHeights(
        _ heights: [Int?],
        qualification: PIReadQualification?
    ) throws {
        guard
            let checkpoint = qualification?.health.finalizedCheckpoint,
            checkpoint > 0,
            heights.allSatisfy({ height in
                height.map { $0 >= 0 && $0 <= checkpoint } ?? true
            })
        else {
            throw PIIndexerError.staleCheckpoint
        }
    }

    @discardableResult
    static func validateConnectionPage<Node: Decodable & Equatable>(
        _ page: PIConnection<Node>,
        requestedSize: Int,
        hasPriorPage: Bool,
        itemIdentity: (Node) -> String
    ) throws -> [Node] {
        let count = page.valueCount
        guard
            (1 ... 100).contains(requestedSize),
            page.totalCount >= 0,
            count <= requestedSize,
            count <= page.totalCount,
            (page.nodes != nil) != (page.edges != nil),
            page.pageInfo.hasPreviousPage == hasPriorPage,
            !page.pageInfo.hasNextPage || count > 0,
            !page.pageInfo.hasNextPage ||
                !(page.pageInfo.endCursor?.isEmpty ?? true),
            Self.isBoundedCursor(page.pageInfo.startCursor),
            Self.isBoundedCursor(page.pageInfo.endCursor),
            hasPriorPage || page.pageInfo.hasNextPage || count == page.totalCount
        else {
            throw PIIndexerError.invalidResponse
        }
        let values = page.values
        var seen = Set<String>(minimumCapacity: count)
        for value in values {
            let id = itemIdentity(value)
            guard isBoundedIdentifier(id, maximumBytes: maximumItemIdentityBytes),
                  seen.insert(id).inserted else {
                throw PIIndexerError.invalidResponse
            }
        }
        return values
    }

    static func validateMarketSnapshots(
        _ values: [PIMarketSnapshot],
        marketId: Int
    ) throws {
        guard
            isRuntimeUInt32(marketId),
            Set(values.map(\.id)).count == values.count,
            isCanonicalAscendingSnapshotOrder(values),
            values.allSatisfy({
                isBoundedIdentifier($0.id) &&
                    $0.marketId == marketId &&
                    // PI persists the canonical five-minute Polkamarkt chart
                    // series as DEFAULT snapshots. BLOCK snapshots are only a
                    // network checkpoint construct and do not exist for
                    // markets.
                    $0.type == "DEFAULT" &&
                    $0.blockHeight != nil &&
                    ($0.blockHeight ?? -1) >= 0 &&
                    $0.timestamp != nil &&
                    ($0.timestamp ?? -1) >= 0 &&
                    isBoundedOptionalLabel($0.status) &&
                    isPercentage($0.probability) &&
                    isUnitInterval($0.priceYes) &&
                    isUnitInterval($0.priceNo) &&
                    [
                        $0.virtualDepth,
                        $0.dpmCollateral,
                        $0.realYesShares,
                        $0.realNoShares,
                        $0.collateral,
                        $0.yesShares,
                        $0.noShares,
                        $0.liquidityUSD,
                        $0.volumeUSD,
                    ].allSatisfy({ isNonNegative($0) })
            })
        else {
            throw PIIndexerError.invalidChainIdentity
        }
    }

    private static func isCanonicalAscendingSnapshotOrder(
        _ values: [PIMarketSnapshot]
    ) -> Bool {
        zip(values, values.dropFirst()).allSatisfy { pair in
            let (left, right) = pair
            guard
                let leftTimestamp = left.timestamp,
                let rightTimestamp = right.timestamp
            else {
                return false
            }
            return leftTimestamp < rightTimestamp ||
                (leftTimestamp == rightTimestamp && left.id < right.id)
        }
    }

    static func validateMarkets(
        _ values: [PIMarket],
        expectedStatus: PolkamarktMarketStatus? = nil
    ) throws {
        guard values.allSatisfy({ market in
            isBoundedIdentifier(market.id) &&
                (market.marketId.map(isRuntimeUInt32) ?? false) &&
                (market.conditionId.map(isRuntimeUInt32) ?? true) &&
                (market.closeBlock.map(isRuntimeUInt32) ?? true) &&
                (market.updatedAtBlock.map({ $0 >= 0 }) ?? false) &&
                (market.timestamp.map({ $0 >= 0 }) ?? true) &&
                isBoundedRequiredLabel(market.status) &&
                (expectedStatus.map({ market.status == $0.rawValue }) ?? true) &&
                isPercentage(market.probability) &&
                isUnitInterval(market.priceYes) &&
                isUnitInterval(market.priceNo) &&
                [
                    market.creatorFees,
                    market.liquidityUSD,
                    market.volumeUSD,
                    market.virtualDepth,
                    market.dpmCollateral,
                    market.realYesShares,
                    market.realNoShares,
                    market.collateral,
                    market.yesShares,
                    market.noShares,
                ].allSatisfy({ isNonNegative($0) }) &&
                isBasisPoints(market.marginalYesPriceBps) &&
                isBasisPoints(market.marginalNoPriceBps)
        }) else {
            throw PIIndexerError.invalidResponse
        }
    }

    static func validateUniqueRuntimeMarketIds(
        _ values: [PIMarket]
    ) throws {
        let marketIds = values.compactMap(\.marketId)
        guard
            marketIds.count == values.count,
            Set(marketIds).count == marketIds.count
        else {
            throw PIIndexerError.invalidChainIdentity
        }
    }

    static func validateAccountHistory(
        _ values: [PIHistoryElement],
        account: String,
        expectedTransactionHashes: Set<String>? = nil
    ) throws {
        guard isBoundedIdentifier(account) else {
            throw PIIndexerError.invalidChainIdentity
        }
        var seen = Set<String>()
        for row in values {
            guard
                row.address == account || row.dataFrom == account || row.dataTo == account,
                let timestamp = row.timestamp, timestamp >= 0,
                let height = row.blockHeight, height >= 0,
                PIHistoryCheckpointValidator.executionSucceeded(row.execution) != nil,
                PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(row.networkFee),
                let blockHash = row.blockHash,
                PIHistoryCheckpointValidator.normalizedBlockHash(blockHash) != nil
            else {
                throw PIIndexerError.invalidChainIdentity
            }

            // Pending lookups require a real, requested transaction hash. Only
            // general history admits synthetic identifiers such as bridge events.
            let identifier = expectedTransactionHashes == nil
                ? PIHistoryCheckpointValidator.canonicalHistoryIdentifier(row.id)
                : PIHistoryCheckpointValidator.normalizedTransactionHash(row.id)
            guard let identifier,
                  expectedTransactionHashes?.contains(identifier) ?? true,
                  seen.insert(identifier).inserted else {
                throw PIIndexerError.invalidChainIdentity
            }
        }
    }

    static func validateAccountPositions(
        _ values: [PIAccountPosition],
        account: String
    ) throws {
        guard
            isBoundedIdentifier(account),
            Set(values.map(\.id)).count == values.count,
            values.allSatisfy({
                isBoundedIdentifier($0.id) &&
                    $0.account == account &&
                    ($0.marketId.map(isRuntimeUInt32) ?? false) &&
                    $0.market != nil &&
                    $0.market?.marketId == $0.marketId &&
                    [
                        $0.shares,
                        $0.yesShares,
                        $0.noShares,
                        $0.netCollateralPaid,
                        $0.costBasisUsd,
                        $0.marketValueUsd,
                        $0.claimablePayoutUsd,
                    ].allSatisfy({ isNonNegative($0) }) &&
                    isBoundedOptionalLabel($0.outcome) &&
                    isBoundedOptionalLabel($0.status) &&
                    isBoundedOptionalLabel($0.updatedAt)
            })
        else {
            throw PIIndexerError.invalidChainIdentity
        }
        try validateMarkets(values.compactMap(\.market))
    }

    static func validateAccountTrades(
        _ values: [PIAccountTrade],
        account: String
    ) throws {
        guard
            isBoundedIdentifier(account),
            Set(values.map(\.id)).count == values.count,
            values.allSatisfy({
                isBoundedIdentifier($0.id) &&
                    $0.account == account &&
                    ($0.marketId.map(isRuntimeUInt32) ?? false) &&
                    isValidRuntimeUInt32List(
                        $0.marketIds,
                        primary: $0.marketId
                    ) &&
                    $0.market != nil &&
                    $0.market?.marketId == $0.marketId &&
                    [
                        $0.collateralUsd,
                        $0.shares,
                        $0.sharesIn,
                        $0.sharesOut,
                        $0.executionPrice,
                        $0.feeUsd,
                    ].allSatisfy({ isNonNegative($0) }) &&
                    ($0.blockNumber.map({ $0 >= 0 }) ?? false) &&
                    $0.blockHash.flatMap(
                        PIHistoryCheckpointValidator.normalizedBlockHash
                    ) != nil &&
                    $0.extrinsicHash.flatMap(
                        PIHistoryCheckpointValidator.normalizedTransactionHash
                    ) != nil &&
                    isBoundedOptionalLabel($0.side) &&
                    isBoundedOptionalLabel($0.outcome) &&
                    isBoundedOptionalLabel($0.timestamp)
            })
        else {
            throw PIIndexerError.invalidChainIdentity
        }
        try validateMarkets(values.compactMap(\.market))
    }

    static func validatedPendingTransactionHashes(
        _ transactionHashes: [String]
    ) throws -> [String] {
        guard (1 ... 100).contains(transactionHashes.count) else {
            throw PIIndexerError.invalidResponse
        }
        let canonicalHashes = transactionHashes.compactMap(
            PIHistoryCheckpointValidator.normalizedTransactionHash
        )
        guard
            canonicalHashes.count == transactionHashes.count,
            Set(canonicalHashes).count == canonicalHashes.count
        else {
            throw PIIndexerError.invalidResponse
        }
        return canonicalHashes
    }

    private static func isRuntimeUInt32(_ value: Int) -> Bool {
        UInt32(exactly: value) != nil
    }

    private static func isValidRuntimeUInt32List(
        _ values: [Int]?,
        primary: Int?
    ) -> Bool {
        guard let values else {
            return true
        }
        return values.count <= PolkamarktRuntimeContract.maximumBatchClaims &&
            Set(values).count == values.count &&
            values.allSatisfy(isRuntimeUInt32) &&
            (values.isEmpty || values.first == primary)
    }

    static func validateMobileConfig(_ config: PIMobileConfig) throws {
        guard
            config.blockExplorerUrl.scheme?.lowercased() == "https",
            config.blockExplorerUrl.absoluteString.utf8.count <= 2_048,
            (config.blockExplorerUrl.absoluteString.removingPercentEncoding ?? "")
                .contains("{transaction}"),
            (1 ... 100).contains(config.nodes.count),
            Set(config.nodes.map({
                "\($0.name)\u{0}\($0.address.absoluteString)"
            })).count == config.nodes.count,
            config.nodes.allSatisfy({
                !$0.name.isEmpty &&
                    $0.name ==
                        $0.name.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        ) &&
                    $0.name.utf8.count <= 256 &&
                    $0.address.scheme?.lowercased() == "wss" &&
                    $0.address.host != nil &&
                    $0.address.absoluteString.utf8.count <= 2_048
            }),
            config.substrateTypesUrl.map({
                $0.scheme?.lowercased() == "https" &&
                    $0.absoluteString.utf8.count <= 2_048
            }) ?? true,
            !config.nexusSendsAvailable || config.nexusAvailable,
            !config.polkamarktMutationsAvailable || config.polkamarktVisible
        else {
            throw PIIndexerError.invalidResponse
        }
    }

    static func validatePolkamarktSignals(
        _ signals: PIPolkamarktSignals
    ) throws {
        let pointLabels = signals.liquiditySeries.map(\.label)
        let answers = signals.answerBreakdown.map(\.answer)
        guard
            signals.activeMarkets >= 0,
            signals.activeAccounts >= 0,
            signals.accuracySummary.map({
                $0.accuracyPercent.isFinite &&
                    (0 ... 100).contains($0.accuracyPercent)
            }) ?? true,
            !signals.totalVolumeUsd.rawValue.hasPrefix("-"),
            !signals.liquidityUsd.rawValue.hasPrefix("-"),
            signals.liquiditySeries.count <= 1_000,
            signals.answerBreakdown.count <= 1_000,
            Set(pointLabels).count == pointLabels.count,
            Set(answers).count == answers.count,
            pointLabels.allSatisfy({
                !$0.isEmpty &&
                    $0 == $0.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ) &&
                    $0.utf8.count <= 256
            }),
            signals.answerBreakdown.allSatisfy({
                !$0.answer.isEmpty &&
                    $0.answer == $0.answer.trimmingCharacters(
                        in: .whitespacesAndNewlines
                    ) &&
                    $0.answer.utf8.count <= 256 &&
                    !$0.volumeUsd.rawValue.hasPrefix("-") &&
                    $0.markets >= 0
            }),
            signals.liquiditySeries.allSatisfy({
                !$0.value.rawValue.hasPrefix("-")
            })
        else {
            throw PIIndexerError.invalidResponse
        }
    }

    static func validateAssets(_ values: [PIAsset]) throws {
        guard values.allSatisfy({ asset in
            (asset.priceChangeDay?.isFinite ?? true) &&
            [
                asset.priceUSD,
                asset.liquidity,
            ].allSatisfy({ isNonNegative($0) })
        }) else {
            throw PIIndexerError.invalidQuantity
        }
    }

    static func validatePools(_ values: [PIPoolXYK]) throws {
        guard values.allSatisfy({ pool in
            [pool.baseAssetId, pool.targetAssetId].allSatisfy({
                $0.map({ isBoundedIdentifier($0) }) ?? true
            }) &&
                [
                    pool.baseAssetReserves,
                    pool.targetAssetReserves,
                    pool.priceUSD,
                    pool.strategicBonusApy,
                    pool.poolTokenSupply,
                    pool.poolTokenPriceUSD,
                    pool.liquidityUSD,
                ].allSatisfy({ isNonNegative($0) })
        }) else {
            throw PIIndexerError.invalidQuantity
        }
    }

    static func validateReferrerRewards(
        _ values: [PIReferrerReward],
        account: String,
        qualification: PIReadQualification?
    ) throws {
        guard
            isBoundedIdentifier(account),
            values.allSatisfy({
                $0.referrer == account &&
                    $0.referral.map({ isBoundedIdentifier($0) }) == true &&
                    $0.amount != nil &&
                    isNonNegative($0.amount)
            })
        else {
            throw PIIndexerError.invalidChainIdentity
        }
        // PI publishes a reward in the token's smallest unit, a whole
        // number ("183330193640403131" is 0.18 XOR). The Friends screen
        // converts it from that unit, so any other form is refused here
        // as a handled error instead of reaching the conversion.
        guard values.allSatisfy({
            PIHistoryCheckpointValidator.isNonNegativeIntegerQuantity(
                $0.amount
            )
        }) else {
            throw PIIndexerError.invalidQuantity
        }
        let heights = try values.map {
            try exactNonNegativeInt($0.blockHeight)
        }
        try validateResponseHeights(
            heights,
            qualification: qualification
        )
    }

    private static func isNonNegative(_ value: PIQuantity?) -> Bool {
        value.map { !$0.rawValue.hasPrefix("-") } ?? true
    }

    private static func isPercentage(_ value: PIQuantity?) -> Bool {
        isNonNegative(value) && isAtMost(value, integerMaximum: "100")
    }

    private static func isUnitInterval(_ value: PIQuantity?) -> Bool {
        isNonNegative(value) && isAtMost(value, integerMaximum: "1")
    }

    private static func isAtMost(
        _ value: PIQuantity?,
        integerMaximum: String
    ) -> Bool {
        guard let value else {
            return true
        }
        let parts = value.rawValue.split(
            separator: ".",
            maxSplits: 1,
            omittingEmptySubsequences: false
        )
        let integer = String(parts[0])
        let fraction: Substring = parts.count == 2 ? parts[1] : ""
        if integer.utf8.count != integerMaximum.utf8.count {
            return integer.utf8.count < integerMaximum.utf8.count
        }
        if integer != integerMaximum {
            return integer.lexicographicallyPrecedes(integerMaximum)
        }
        return fraction.allSatisfy { $0 == "0" }
    }

    private static func isBasisPoints(_ value: Int?) -> Bool {
        value.map { (0 ... 10_000).contains($0) } ?? true
    }

    private static func isBoundedOptionalLabel(_ value: String?) -> Bool {
        value.map {
            !$0.isEmpty &&
                $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) &&
                $0.utf8.count <= 512
        } ?? true
    }

    private static func isBoundedRequiredLabel(_ value: String?) -> Bool {
        guard let value else {
            return false
        }
        return isBoundedOptionalLabel(value)
    }

    private static func isBoundedIdentifier(_ value: String, maximumBytes: Int = 512) -> Bool {
        let bytes = value.utf8
        guard bytes.count <= maximumBytes, let first = bytes.first, let last = bytes.last else {
            return false
        }
        // Most IDs have printable, non-space ASCII at both ends. Only other
        // boundaries need Foundation's Unicode whitespace rules.
        if (0x21 ... 0x7E).contains(first), (0x21 ... 0x7E).contains(last) {
            return true
        }
        return value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isBoundedCursor(_ value: String?) -> Bool {
        value.map {
            !$0.isEmpty &&
                $0.utf8.count <= maximumCursorBytes &&
                $0.unicodeScalars.allSatisfy {
                    !CharacterSet.controlCharacters.contains($0)
                }
        } ?? true
    }

    private static func exactNonNegativeInt(_ value: String?) throws -> Int? {
        guard let value else {
            return nil
        }
        guard
            !value.isEmpty,
            value.utf8.count <= 19,
            value.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
            value == "0" || value.first != "0",
            let parsed = Int(value)
        else {
            throw PIIndexerError.invalidResponse
        }
        return parsed
    }

    func mobileConfig(requireLive: Bool = false) async throws -> PIMobileConfig {
        let qualified = try await qualifiedMobileConfig(
            requireLive: requireLive
        )
        return qualified.value
    }

    /// Reads `mobileConfig`. The deployed PI may run an older schema without
    /// the feature-flag fields; it rejects the full query (HTTP 200 with
    /// GraphQL errors, or HTTP 400). Then the base fields are read with a
    /// schema-compatible query and every optional feature stays off.
    func qualifiedMobileConfig(
        requireLive: Bool = false
    ) async throws -> PIQualifiedRead<PIMobileConfig> {
        do {
            return try await qualifiedFlaggedMobileConfig(
                requireLive: requireLive
            )
        } catch let error as PIIndexerError where
            Self.indicatesUnsupportedSchema(error)
        {
            return try await qualifiedBaseMobileConfig(
                requireLive: requireLive
            )
        }
    }

    static func indicatesUnsupportedSchema(_ error: PIIndexerError) -> Bool {
        switch error {
        case .graphQLErrors, .httpStatus(400):
            return true
        default:
            return false
        }
    }

    private func qualifiedBaseMobileConfig(
        requireLive: Bool
    ) async throws -> PIQualifiedRead<PIMobileConfig> {
        struct Payload: Decodable { let mobileConfig: PIMobileConfigBase }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobileConfigBase",
            query: """
            query MobileConfigBase {
              mobileConfig {
                blockExplorerUrl substrateTypesUrl
                nodes { name address }
              }
            }
            """,
            cachePolicy: requireLive
                ? .none
                : .offline(maximumAge: TimeInterval(7 * 24 * 60 * 60)),
            validateResponse: { payload, _ in
                try Self.validateMobileConfig(
                    payload.mobileConfig.withEveryFeatureOff
                )
            }
        )
        return result.map(\.mobileConfig.withEveryFeatureOff)
    }

    private func qualifiedFlaggedMobileConfig(
        requireLive: Bool
    ) async throws -> PIQualifiedRead<PIMobileConfig> {
        struct Payload: Decodable { let mobileConfig: PIMobileConfig }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobileConfig",
            query: """
            query MobileConfig {
              mobileConfig {
                blockExplorerUrl substrateTypesUrl
                nodes { name address }
                nexusAvailable nexusSendsAvailable
                polkamarktVisible polkamarktMutationsAvailable
                tairaDefaultVisible
              }
            }
            """,
            cachePolicy: requireLive
                ? .none
                : .offline(maximumAge: TimeInterval(7 * 24 * 60 * 60)),
            validateResponse: { payload, _ in
                try Self.validateMobileConfig(payload.mobileConfig)
            }
        )
        return result.map(\.mobileConfig)
    }

    func assets(first: Int = 100, after: String? = nil) async throws -> PIConnection<PIAsset> {
        try await assetsRead(first: first, after: after).value
    }

    private func assetsRead(
        first: Int,
        after: String?,
        pricedOnly: Bool = false,
        walkStep: WalkStep? = nil
    ) async throws -> PIQualifiedRead<PIConnection<PIAsset>> {
        try validate(pageSize: first)
        try Self.validateCursor(after)
        struct Payload: Decodable { let assets: PIConnection<PIAsset> }
        let filter = pricedOnly
            ? #", filter: {priceUSD: {greaterThan: "0"}}"#
            : ""
        // Only the fields the wallet shows. PI serves `volumeDayUSD` and
        // `volumeWeekUSD` as JSON numbers while its other quantities are
        // strings; nothing reads them, so they are not requested.
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobileAssets",
            query: """
            query MobileAssets($first: Int!, $after: Cursor) {
              assets(first: $first, after: $after, orderBy: [ID_ASC]\(filter)) {
                nodes { id priceUSD liquidity priceChangeDay }
                pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                totalCount
              }
            }
            """,
            variables: compact(["first": first, "after": after]),
            cachePolicy: walkStep == nil
                ? .offline(maximumAge: TimeInterval(24 * 60 * 60))
                : .none,
            access: .core,
            walkStep: walkStep,
            validateResponse: { payload, _ in
                let values = try Self.validateConnectionPage(
                    payload.assets,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: { $0.id }
                )
                try Self.validateAssets(values)
            }
        )
        return result.map(\.assets)
    }

    /// The asset and pool catalogs are read whole, and every price in the
    /// app depends on that read. Registering an asset on SORA needs no
    /// permission, so the catalog grows; its walk gets the most pages the
    /// pager allows (10,000 rows at 100 per page; 957 assets and 432 pools
    /// on 12 October 2026).
    static let maximumCatalogPages = 100

    func allAssets(
        pageSize: Int = 100,
        maximumPages: Int = maximumCatalogPages
    ) async throws -> [PIAsset] {
        try await qualifiedAllAssets(
            pageSize: pageSize,
            maximumPages: maximumPages
        ).value
    }

    /// Every asset PI has a price for. An asset that is not in it has no
    /// price: that is what callers show, never a value of zero.
    ///
    /// PI's page cursors end with every block, so a walk over the whole
    /// catalog (957 assets, ten pages) rarely gets to its end on a phone.
    /// The assets with a price (18 of them on 25 December 2026) fit in one
    /// answer. A server that refuses the filter is walked as before.
    ///
    /// A `.live` qualification is the checkpoint of the last page; `.cache`
    /// means the live read failed and this is the last good catalog.
    func qualifiedAllAssets(
        pageSize: Int = 100,
        maximumPages: Int = maximumCatalogPages
    ) async throws -> PIQualifiedRead<[PIAsset]> {
        try await lastGoodCatalog(
            name: Self.assetsCatalogName,
            access: .core,
            itemIdentity: { $0.id },
            validate: { values, _ in try Self.validateAssets(values) }
        ) {
            do {
                return try await self.walkAssets(
                    pricedOnly: true,
                    pageSize: pageSize,
                    maximumPages: maximumPages
                )
            } catch let error as PIIndexerError where
                Self.indicatesUnsupportedSchema(error)
            {
                return try await self.walkAssets(
                    pricedOnly: false,
                    pageSize: pageSize,
                    maximumPages: maximumPages
                )
            }
        }
    }

    private func walkAssets(
        pricedOnly: Bool,
        pageSize: Int,
        maximumPages: Int
    ) async throws -> PIQualifiedRead<[PIAsset]> {
        try await retryingStaleCheckpoint {
            try await self.collectCheckpointedPages(
                pageSize: pageSize,
                maximumPages: maximumPages,
                itemIdentity: { $0.id }
            ) { after, previousCheckpoint in
                try await self.assetsRead(
                    first: pageSize,
                    after: after,
                    pricedOnly: pricedOnly,
                    walkStep: WalkStep(
                        previousCheckpoint: previousCheckpoint
                    )
                )
            }
        }
    }

    func poolXYKs(
        first: Int = 100,
        after: String? = nil
    ) async throws -> PIConnection<PIPoolXYK> {
        try await poolXYKsRead(first: first, after: after).value
    }

    private func poolXYKsRead(
        first: Int,
        after: String?,
        rewardedOnly: Bool = false,
        walkStep: WalkStep? = nil
    ) async throws -> PIQualifiedRead<PIConnection<PIPoolXYK>> {
        try validate(pageSize: first)
        try Self.validateCursor(after)
        struct Payload: Decodable { let poolXYKs: PIConnection<PIPoolXYK> }
        let filter = rewardedOnly
            ? #", filter: {strategicBonusApy: {greaterThan: "0"}}"#
            : ""
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobilePoolXYKs",
            query: """
            query MobilePoolXYKs($first: Int!, $after: Cursor) {
              poolXYKs(first: $first, after: $after, orderBy: [ID_ASC]\(filter)) {
                nodes {
                  id baseAssetId targetAssetId baseAssetReserves targetAssetReserves
                  priceUSD strategicBonusApy poolTokenSupply poolTokenPriceUSD liquidityUSD
                }
                pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                totalCount
              }
            }
            """,
            variables: compact(["first": first, "after": after]),
            cachePolicy: walkStep == nil
                ? .offline(maximumAge: TimeInterval(24 * 60 * 60))
                : .none,
            access: .core,
            walkStep: walkStep,
            validateResponse: { payload, _ in
                let values = try Self.validateConnectionPage(
                    payload.poolXYKs,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: { $0.id }
                )
                try Self.validatePools(values)
            }
        )
        return result.map(\.poolXYKs)
    }

    func allPoolXYKs(
        pageSize: Int = 100,
        maximumPages: Int = maximumCatalogPages
    ) async throws -> [PIPoolXYK] {
        try await qualifiedAllPoolXYKs(
            pageSize: pageSize,
            maximumPages: maximumPages
        ).value
    }

    /// Every XYK pool that pays a bonus, which is all the app shows of a pool
    /// from PI (its reserves and share come from the chain); qualified like
    /// `qualifiedAllAssets`, and read in one request for the same reason. A
    /// pool that is not in it has no yield to show.
    func qualifiedAllPoolXYKs(
        pageSize: Int = 100,
        maximumPages: Int = maximumCatalogPages
    ) async throws -> PIQualifiedRead<[PIPoolXYK]> {
        try await lastGoodCatalog(
            name: Self.poolsCatalogName,
            access: .core,
            itemIdentity: { $0.id },
            validate: { values, _ in try Self.validatePools(values) }
        ) {
            do {
                return try await self.walkPools(
                    rewardedOnly: true,
                    pageSize: pageSize,
                    maximumPages: maximumPages
                )
            } catch let error as PIIndexerError where
                Self.indicatesUnsupportedSchema(error)
            {
                return try await self.walkPools(
                    rewardedOnly: false,
                    pageSize: pageSize,
                    maximumPages: maximumPages
                )
            }
        }
    }

    private func walkPools(
        rewardedOnly: Bool,
        pageSize: Int,
        maximumPages: Int
    ) async throws -> PIQualifiedRead<[PIPoolXYK]> {
        try await retryingStaleCheckpoint {
            try await self.collectCheckpointedPages(
                pageSize: pageSize,
                maximumPages: maximumPages,
                itemIdentity: { $0.id }
            ) { after, previousCheckpoint in
                try await self.poolXYKsRead(
                    first: pageSize,
                    after: after,
                    rewardedOnly: rewardedOnly,
                    walkStep: WalkStep(
                        previousCheckpoint: previousCheckpoint
                    )
                )
            }
        }
    }

    func referrerRewards(
        address: String,
        first: Int = 100,
        after: String? = nil
    ) async throws -> PIConnection<PIReferrerReward> {
        try await referrerRewardsRead(
            address: address,
            first: first,
            after: after
        ).value
    }

    /// The deployed PI's public query plan may not order referrer rewards by
    /// timestamp. Totals do not depend on order, so `allReferrerRewards`
    /// falls back to ID order.
    enum ReferrerRewardOrder: String {
        case newestFirst = "[TIMESTAMP_DESC, ID_DESC]"
        case identifier = "[ID_DESC]"
    }

    private func referrerRewardsRead(
        address: String,
        first: Int,
        after: String?,
        order: ReferrerRewardOrder = .newestFirst,
        walkStep: WalkStep? = nil
    ) async throws -> PIQualifiedRead<PIConnection<PIReferrerReward>> {
        let address = try validatedIdentifier(address)
        try validate(pageSize: first)
        try Self.validateCursor(after)
        struct Payload: Decodable {
            let referrerRewards: PIConnection<PIReferrerReward>
        }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobileReferrerRewards",
            query: """
            query MobileReferrerRewards(
              $first: Int!
              $after: Cursor
              $filter: ReferrerRewardFilter
            ) {
              referrerRewards(
                first: $first
                after: $after
                orderBy: \(order.rawValue)
                filter: $filter
              ) {
                nodes { id referral referrer blockHeight timestamp amount }
                pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                totalCount
              }
            }
            """,
            variables: compact([
                "first": first,
                "after": after,
                "filter": ["referrer": ["equalTo": address]]
            ]),
            cachePolicy: walkStep == nil
                ? .offline(maximumAge: TimeInterval(24 * 60 * 60))
                : .none,
            walkStep: walkStep,
            validateResponse: { payload, qualification in
                let values = try Self.validateConnectionPage(
                    payload.referrerRewards,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: { $0.id }
                )
                try Self.validateReferrerRewards(
                    values,
                    account: address,
                    qualification: qualification
                )
            }
        )
        return result.map(\.referrerRewards)
    }

    func allReferrerRewards(
        address: String,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> [PIReferrerReward] {
        let address = try validatedIdentifier(address)
        func collect(
            _ order: ReferrerRewardOrder
        ) async throws -> PIQualifiedRead<[PIReferrerReward]> {
            try await retryingStaleCheckpoint {
                try await self.collectCheckpointedPages(
                    pageSize: pageSize,
                    maximumPages: maximumPages,
                    itemIdentity: { $0.id }
                ) { after, previousCheckpoint in
                    try await self.referrerRewardsRead(
                        address: address,
                        first: pageSize,
                        after: after,
                        order: order,
                        walkStep: WalkStep(
                            previousCheckpoint: previousCheckpoint
                        )
                    )
                }
            }
        }
        return try await lastGoodCatalog(
            name: "MobileReferrerRewardsCatalog",
            scope: address,
            itemIdentity: { $0.id },
            validate: { values, qualification in
                try Self.validateReferrerRewards(
                    values,
                    account: address,
                    qualification: qualification
                )
            }
        ) {
            do {
                return try await collect(.newestFirst)
            } catch let error as PIIndexerError where
                Self.indicatesUnsupportedSchema(error)
            {
                // Cursors are tied to their ordering, so restart from the
                // first page instead of continuing the rejected walk.
                return try await collect(.identifier)
            }
        }.value
    }

    func history(
        address: String,
        first: Int,
        after: String? = nil
    ) async throws -> PIConnection<PIHistoryElement> {
        try await historyRead(
            address: address,
            first: first,
            after: after
        ).value
    }

    func qualifiedHistory(
        address: String,
        first: Int,
        after: String? = nil
    ) async throws -> PIQualifiedRead<PIConnection<PIHistoryElement>> {
        try await historyRead(
            address: address,
            first: first,
            after: after
        )
    }

    /// Compatibility adapter for the legacy numbered-page UI. PI itself is
    /// cursor-only: every requested page is reached by walking from page one,
    /// while rejecting cursor replay, item overlap, count drift, and a change
    /// of live checkpoint/provenance anywhere in the logical traversal.
    func qualifiedHistoryPage(
        address: String,
        first: Int,
        page: Int,
        maximumPages: Int = maximumHistoryPages
    ) async throws -> PIQualifiedRead<PIConnection<PIHistoryElement>> {
        try await qualifiedHistoryPageWithCoverage(
            address: address,
            first: first,
            page: page,
            maximumPages: maximumPages
        ).read
    }

    /// Like `qualifiedHistoryPage`, and reports which account roles the page
    /// covers. When the deployed PI rejects the all-roles filter (HTTP 200
    /// with GraphQL errors, or HTTP 400), the whole walk restarts from page
    /// one with the signer-only filter it accepts: cursors belong to the
    /// filter they were issued for.
    func qualifiedHistoryPageWithCoverage(
        address: String,
        first: Int,
        page: Int,
        maximumPages: Int = maximumHistoryPages
    ) async throws -> PIHistoryPageRead {
        let result = try await withHistoryCoverageFallback { coverage in
            try await self.retryingStaleCheckpoint {
                try await self.walkHistoryPage(
                    address: address,
                    first: first,
                    page: page,
                    maximumPages: maximumPages,
                    coverage: coverage
                )
            }
        }
        return PIHistoryPageRead(read: result.value, coverage: result.coverage)
    }

    private func withHistoryCoverageFallback<Value>(
        _ read: (PIHistoryCoverage) async throws -> Value
    ) async throws -> (value: Value, coverage: PIHistoryCoverage) {
        let preferred = historyShapeMemory.preferredCoverage()
        do {
            return (try await read(preferred), preferred)
        } catch let error as PIIndexerError where
            preferred == .allRoles && Self.indicatesUnsupportedSchema(error)
        {
            historyShapeMemory.rememberAllRolesRejected()
            return (try await read(.signedByAccount), .signedByAccount)
        }
    }

    private func walkHistoryPage(
        address: String,
        first: Int,
        page: Int,
        maximumPages: Int,
        coverage: PIHistoryCoverage
    ) async throws -> PIQualifiedRead<PIConnection<PIHistoryElement>> {
        try Self.validateHistoryPage(page, maximumPages: maximumPages)
        try validate(pageSize: first)

        var cursor: String?
        var seenCursors = Set<String>()
        var seenItemIdentities = Set<String>()
        var expectedTotalCount: Int?
        var expectedQualification: PIReadQualification?
        var firstQualification: PIReadQualification?
        var consumedCount = 0
        var checkpointMoved = false
        // A transaction indexed between two pages changes the count and
        // shifts the rows. After the checkpoint moved, that is a reason to
        // walk again, not a broken response.
        func inconsistent(_ error: PIIndexerError) -> PIIndexerError {
            checkpointMoved ? .staleCheckpoint : error
        }

        // As in `collectPagesCore`: a page lost on the way is asked for
        // again instead of ending the walk.
        var transientRetries = TransientRetries()
        for currentPage in 1 ... page {
            var loaded: PIQualifiedRead<PIConnection<PIHistoryElement>>?
            while loaded == nil {
                do {
                    loaded = try await historyRead(
                        address: address,
                        first: first,
                        after: cursor,
                        coverage: coverage,
                        walkStep: WalkStep(
                            previousCheckpoint: expectedQualification?.health
                        )
                    )
                } catch let error where transientRetries.shouldRetry(
                    after: error,
                    afterProgress: currentPage > 1
                ) {
                    try await retryPause(transientRetries.pause)
                }
            }
            guard let read = loaded else {
                throw PIIndexerError.invalidResponse
            }
            guard let qualification = read.qualification else {
                throw PIIndexerError.missingChainIdentityCapability
            }
            if read.checkpointAdvanced {
                // PI moved while this very page was being read, so the
                // page can already differ from the ones before it.
                checkpointMoved = true
            }
            if let previous = expectedQualification {
                // The walk may follow the indexer forward; it never mixes
                // sources, indexers or a checkpoint that went backwards.
                try Self.validatePageCheckpoint(
                    previous: previous,
                    current: qualification
                )
                if previous.health != qualification.health {
                    checkpointMoved = true
                }
            }
            if let firstQualification {
                try Self.validateWalkAdvance(
                    first: firstQualification,
                    current: qualification
                )
            } else {
                firstQualification = qualification
            }
            // The returned page is attributed to the latest checkpoint,
            // which bounds every row read so far.
            expectedQualification = qualification

            let connection = read.value
            guard
                expectedTotalCount.map({ $0 == connection.totalCount }) ?? true
            else {
                throw inconsistent(.invalidResponse)
            }
            expectedTotalCount = connection.totalCount

            for row in connection.values {
                guard let id = PIHistoryCheckpointValidator.canonicalHistoryIdentifier(row.id) else {
                    throw PIIndexerError.repeatedPage
                }
                guard seenItemIdentities.insert(id).inserted else {
                    throw inconsistent(.repeatedPage)
                }
            }
            let (nextConsumedCount, countOverflow) = consumedCount
                .addingReportingOverflow(connection.valueCount)
            guard
                !countOverflow,
                nextConsumedCount <= connection.totalCount,
                connection.pageInfo.hasNextPage
                    ? nextConsumedCount < connection.totalCount
                    : nextConsumedCount == connection.totalCount
            else {
                throw inconsistent(.invalidResponse)
            }
            consumedCount = nextConsumedCount

            if currentPage == page {
                return read
            }
            guard connection.pageInfo.hasNextPage else {
                return PIQualifiedRead(
                    value: PIConnection(
                        nodes: [],
                        edges: nil,
                        pageInfo: PIPageInfo(
                            hasNextPage: false,
                            hasPreviousPage: true,
                            startCursor: nil,
                            endCursor: nil
                        ),
                        totalCount: connection.totalCount
                    ),
                    qualification: expectedQualification
                )
            }
            guard
                let next = connection.pageInfo.endCursor,
                Self.isBoundedCursor(next),
                next != cursor,
                seenCursors.insert(next).inserted
            else {
                throw inconsistent(.repeatedCursor)
            }
            cursor = next
        }
        throw PIIndexerError.paginationLimit
    }

    private func historyRead(
        address: String,
        first: Int,
        after: String?,
        transactionHashes: [String]? = nil,
        coverage: PIHistoryCoverage = .allRoles,
        walkStep: WalkStep? = nil
    ) async throws -> PIQualifiedRead<PIConnection<PIHistoryElement>> {
        let address = try validatedIdentifier(address)
        try validate(pageSize: first)
        try Self.validateHistoryPagination(after: after)
        var filter: [String: Any?] = [
            "id": transactionHashes.map { ["in": $0] },
            "type": [
                "in": [
                    "CALL",
                    "TRANSFER",
                    "SWAP",
                    "LIQUIDITY",
                    "REFERRAL",
                    "REWARD"
                ]
            ]
        ]
        switch coverage {
        case .allRoles:
            // Bind public timestamp-ordered history to every exact account
            // role PI indexes. Incoming transfers and synthetic bridge mints
            // may identify the wallet only through dataFrom/dataTo.
            filter["or"] = [
                ["address": ["equalTo": address]],
                ["dataFrom": ["equalTo": address]],
                ["dataTo": ["equalTo": address]],
            ]
        case .signedByAccount:
            // The shape the deployed public query plan accepts: exact
            // signer equality outside any OR, ordered by timestamp.
            filter["address"] = ["equalTo": address]
        }
        struct Payload: Decodable { let historyElements: PIConnection<PIHistoryElement> }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobileHistory",
            query: """
            query MobileHistory(
              $first: Int!
              $after: Cursor
              $filter: HistoryElementFilter
            ) {
              historyElements(
                first: $first
                after: $after
                orderBy: [TIMESTAMP_DESC, ID_DESC]
                filter: $filter
              ) {
                nodes {
                  id type timestamp blockHash blockHeight module method address
                  networkFee execution data dataFrom dataTo dataAssets callNames
                  calls { nodes { module method data } }
                }
                pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                totalCount
              }
            }
            """,
            variables: compact([
                "first": first,
                "after": after,
                "filter": compact(filter)
            ]),
            // History has a separate account-bound cache that is persisted
            // only after canonical SORA RPC block-hash validation. Reusing a
            // raw GraphQL page here would lose that proof and could bind it to
            // a different concurrent health checkpoint.
            cachePolicy: .none,
            // Looking up this app's own pending transactions settles what
            // the owner is told about them, so it needs an indexer that is
            // `ok`. Reading history to show it needs certified history.
            access: transactionHashes == nil ? .history : .everything,
            walkStep: walkStep,
            validateResponse: { payload, qualification in
                let rows = try Self.validateConnectionPage(
                    payload.historyElements,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: {
                        PIHistoryCheckpointValidator
                            .canonicalHistoryIdentifier($0.id) ?? ""
                    }
                )
                try Self.validateAccountHistory(
                    rows,
                    account: address,
                    expectedTransactionHashes: transactionHashes.map {
                        Set($0)
                    }
                )
                if coverage == .signedByAccount {
                    // The signer-only filter returns only rows this account
                    // signed.
                    guard rows.allSatisfy({
                        $0.address == address
                    }) else {
                        throw PIIndexerError.invalidChainIdentity
                    }
                }
                try Self.validateResponseHeights(
                    rows.map(\.blockHeight),
                    qualification: qualification
                )
            }
        )
        return result.map(\.historyElements)
    }

    /// Looks up only the bounded pending hash set for one exact account.
    ///
    /// Restart recovery must not depend on exhausting a trader's lifetime
    /// history, which can legitimately exceed the mobile pagination limit.
    func qualifiedHistoryByTransactionHashes(
        address: String,
        transactionHashes: [String]
    ) async throws -> PIQualifiedRead<[PIHistoryElement]> {
        guard
            !address.isEmpty,
            address == address.trimmingCharacters(
                in: .whitespacesAndNewlines
            ),
            address.utf8.count <= 512
        else {
            throw PIIndexerError.invalidResponse
        }
        let canonicalHashes =
            try Self.validatedPendingTransactionHashes(transactionHashes)
        let read = try await historyRead(
            address: address,
            first: canonicalHashes.count,
            after: nil,
            transactionHashes: canonicalHashes
        )
        let page = read.value
        guard
            page.totalCount == page.valueCount,
            !page.pageInfo.hasNextPage,
            !page.pageInfo.hasPreviousPage
        else {
            throw PIIndexerError.invalidChainIdentity
        }
        let values = page.values
        try Self.validateAccountHistory(
            values, account: address, expectedTransactionHashes: Set(canonicalHashes)
        )
        return PIQualifiedRead(
            value: values,
            qualification: read.qualification
        )
    }

    func allHistory(
        address: String,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> [PIHistoryElement] {
        try await qualifiedAllHistory(
            address: address,
            pageSize: pageSize,
            maximumPages: maximumPages
        ).value
    }

    func qualifiedAllHistory(
        address: String,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> PIQualifiedRead<[PIHistoryElement]> {
        try await withHistoryCoverageFallback { coverage in
            try await self.retryingStaleCheckpoint {
                try await self.collectCheckpointedPages(
                    pageSize: pageSize,
                    maximumPages: maximumPages,
                    itemIdentity: {
                        PIHistoryCheckpointValidator
                            .canonicalHistoryIdentifier($0.id) ?? ""
                    }
                ) { after, previousCheckpoint in
                    try await self.historyRead(
                        address: address,
                        first: pageSize,
                        after: after,
                        coverage: coverage,
                        walkStep: WalkStep(
                            previousCheckpoint: previousCheckpoint
                        )
                    )
                }
            }
        }.value
    }

    func markets(
        first: Int = 50,
        after: String? = nil,
        status: PolkamarktMarketStatus? = nil
    ) async throws -> PIConnection<PIMarket> {
        try await marketsRead(
            first: first,
            after: after,
            status: status
        ).value
    }

    private func marketsRead(
        first: Int,
        after: String?,
        status: PolkamarktMarketStatus?
    ) async throws -> PIQualifiedRead<PIConnection<PIMarket>> {
        try validate(pageSize: first)
        try Self.validateCursor(after)
        struct Payload: Decodable { let markets: PIConnection<PIMarket> }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobilePolkamarktMarkets",
            query: """
            query MobilePolkamarktMarkets($first: Int!, $after: Cursor, $filter: MarketFilter) {
              markets(first: $first, after: $after, orderBy: [ID_ASC], filter: $filter) {
                edges {
                  cursor
                  node {
                    id marketId conditionId title category tags description metadataUri
                    rulesUri resolutionSource closeBlock status mechanism creator
                    collateralAsset creatorFees liquidityUSD volumeUSD probability
                    priceYes priceNo virtualDepth dpmCollateral realYesShares
                    realNoShares marginalYesPriceBps marginalNoPriceBps collateral
                    yesShares noShares resolutionOutcome resolutionEvidenceUri
                    cancellationEvidenceUri governanceUrl updatedAtBlock timestamp
                  }
                }
                pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                totalCount
              }
            }
            """,
            variables: compact([
                "first": first,
                "after": after,
                "filter": status.map {
                    ["status": ["equalTo": $0.rawValue]]
                }
            ]),
            cachePolicy: .offline(maximumAge: TimeInterval(6 * 60 * 60)),
            validateResponse: { payload, qualification in
                let values = try Self.validateConnectionPage(
                    payload.markets,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: { $0.id }
                )
                try Self.validateMarkets(values, expectedStatus: status)
                try Self.validateUniqueRuntimeMarketIds(values)
                try Self.validateResponseHeights(
                    values.map(\.updatedAtBlock),
                    qualification: qualification
                )
            }
        )
        return result.map(\.markets)
    }

    func allMarkets(
        status: PolkamarktMarketStatus? = nil,
        pageSize: Int = 50,
        maximumPages: Int = 20
    ) async throws -> [PIMarket] {
        try await qualifiedAllMarkets(
            status: status,
            pageSize: pageSize,
            maximumPages: maximumPages
        ).value
    }

    func qualifiedAllMarkets(
        status: PolkamarktMarketStatus? = nil,
        pageSize: Int = 50,
        maximumPages: Int = 20
    ) async throws -> PIQualifiedRead<[PIMarket]> {
        let result = try await collectQualifiedPagesRead(
            pageSize: pageSize,
            maximumPages: maximumPages,
            itemIdentity: { $0.id }
        ) { after in
            try await self.marketsRead(
                first: pageSize,
                after: after,
                status: status
            )
        }
        // GraphQL row IDs are not the transaction identity. Revalidate the
        // fully collected catalog so duplicates split across pages cannot map
        // two enrichment rows onto one runtime marketId.
        try Self.validateUniqueRuntimeMarketIds(result.value)
        return result
    }

    func marketSnapshots(
        marketId: Int,
        first: Int = 100,
        after: String? = nil
    ) async throws -> PIConnection<PIMarketSnapshot> {
        try await qualifiedMarketSnapshots(
            marketId: marketId,
            first: first,
            after: after
        ).value
    }

    func qualifiedMarketSnapshots(
        marketId: Int,
        first: Int = 100,
        after: String? = nil
    ) async throws -> PIQualifiedRead<PIConnection<PIMarketSnapshot>> {
        guard UInt32(exactly: marketId) != nil else {
            throw PIIndexerError.invalidResponse
        }
        try validate(pageSize: first)
        try Self.validateCursor(after)
        struct Payload: Decodable { let marketSnapshots: PIConnection<PIMarketSnapshot> }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobilePolkamarktSnapshots",
            query: """
            query MobilePolkamarktSnapshots(
              $first: Int!
              $after: Cursor
              $filter: MarketSnapshotFilter
            ) {
              marketSnapshots(first: $first, after: $after, orderBy: [TIMESTAMP_ASC, ID_ASC], filter: $filter) {
                edges {
                  cursor
                  node {
                    id marketId timestamp blockHeight type probability priceYes priceNo
                    virtualDepth dpmCollateral realYesShares realNoShares collateral
                    yesShares noShares liquidityUSD volumeUSD status
                  }
                }
                pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
                totalCount
              }
            }
            """,
            variables: compact([
                "first": first,
                "after": after,
                "filter": [
                    "marketId": ["equalTo": marketId],
                    "type": ["equalTo": "DEFAULT"]
                ]
            ]),
            cachePolicy: .offline(maximumAge: TimeInterval(6 * 60 * 60)),
            validateResponse: { payload, qualification in
                let values = try Self.validateConnectionPage(
                    payload.marketSnapshots,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: { $0.id }
                )
                try Self.validateMarketSnapshots(values, marketId: marketId)
                try Self.validateResponseHeights(
                    values.map(\.blockHeight),
                    qualification: qualification
                )
            }
        )
        return result.map(\.marketSnapshots)
    }

    func allMarketSnapshots(
        marketId: Int,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> [PIMarketSnapshot] {
        try await qualifiedAllMarketSnapshots(
            marketId: marketId,
            pageSize: pageSize,
            maximumPages: maximumPages
        ).value
    }

    func qualifiedAllMarketSnapshots(
        marketId: Int,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> PIQualifiedRead<[PIMarketSnapshot]> {
        let read = try await collectQualifiedPagesRead(
            pageSize: pageSize,
            maximumPages: maximumPages,
            itemIdentity: { $0.id }
        ) { after in
            try await self.qualifiedMarketSnapshots(
                marketId: marketId,
                first: pageSize,
                after: after
            )
        }
        try Self.validateMarketSnapshots(read.value, marketId: marketId)
        return read
    }

    func accountPositions(
        account: String,
        first: Int = 100,
        after: String? = nil
    ) async throws -> PIConnection<PIAccountPosition> {
        try await accountPositionsRead(
            account: account,
            first: first,
            after: after
        ).value
    }

    private func accountPositionsRead(
        account: String,
        first: Int,
        after: String?
    ) async throws -> PIQualifiedRead<PIConnection<PIAccountPosition>> {
        let account = try validatedIdentifier(account)
        try validate(pageSize: first)
        try Self.validateCursor(after)
        struct Payload: Decodable { let accountPositions: PIConnection<PIAccountPosition> }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobilePolkamarktPositions",
            query: Self.positionsQuery,
            variables: compact([
                "first": first,
                "after": after,
                "filter": ["account": ["equalTo": account]]
            ]),
            cachePolicy: .offline(maximumAge: TimeInterval(24 * 60 * 60)),
            validateResponse: { payload, qualification in
                let values = try Self.validateConnectionPage(
                    payload.accountPositions,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: { $0.id }
                )
                try Self.validateAccountPositions(values, account: account)
                try Self.validateResponseHeights(
                    values.map { $0.market?.updatedAtBlock },
                    qualification: qualification
                )
            }
        )
        return result.map(\.accountPositions)
    }

    func allAccountPositions(
        account: String,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> [PIAccountPosition] {
        try await qualifiedAllAccountPositions(
            account: account,
            pageSize: pageSize,
            maximumPages: maximumPages
        ).value
    }

    func qualifiedAllAccountPositions(
        account: String,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> PIQualifiedRead<[PIAccountPosition]> {
        try await collectQualifiedPagesRead(
            pageSize: pageSize,
            maximumPages: maximumPages,
            itemIdentity: { $0.id }
        ) { after in
            try await self.accountPositionsRead(
                account: account,
                first: pageSize,
                after: after
            )
        }
    }

    func accountTrades(
        account: String,
        first: Int = 100,
        after: String? = nil
    ) async throws -> PIConnection<PIAccountTrade> {
        try await accountTradesRead(
            account: account,
            first: first,
            after: after
        ).value
    }

    private func accountTradesRead(
        account: String,
        first: Int,
        after: String?
    ) async throws -> PIQualifiedRead<PIConnection<PIAccountTrade>> {
        let account = try validatedIdentifier(account)
        try validate(pageSize: first)
        try Self.validateCursor(after)
        struct Payload: Decodable { let accountTrades: PIConnection<PIAccountTrade> }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobilePolkamarktTrades",
            query: Self.tradesQuery,
            variables: compact([
                "first": first,
                "after": after,
                "filter": ["account": ["equalTo": account]]
            ]),
            cachePolicy: .offline(maximumAge: TimeInterval(24 * 60 * 60)),
            validateResponse: { payload, qualification in
                let values = try Self.validateConnectionPage(
                    payload.accountTrades,
                    requestedSize: first,
                    hasPriorPage: after != nil,
                    itemIdentity: { $0.id }
                )
                try Self.validateAccountTrades(values, account: account)
                try Self.validateResponseHeights(
                    values.flatMap {
                        [$0.blockNumber, $0.market?.updatedAtBlock]
                    },
                    qualification: qualification
                )
            }
        )
        return result.map(\.accountTrades)
    }

    func allAccountTrades(
        account: String,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> [PIAccountTrade] {
        try await qualifiedAllAccountTrades(
            account: account,
            pageSize: pageSize,
            maximumPages: maximumPages
        ).value
    }

    func qualifiedAllAccountTrades(
        account: String,
        pageSize: Int = 100,
        maximumPages: Int = 20
    ) async throws -> PIQualifiedRead<[PIAccountTrade]> {
        try await collectQualifiedPagesRead(
            pageSize: pageSize,
            maximumPages: maximumPages,
            itemIdentity: { $0.id }
        ) { after in
            try await self.accountTradesRead(
                account: account,
                first: pageSize,
                after: after
            )
        }
    }

    func polkamarktSignals() async throws -> PIPolkamarktSignals {
        try await qualifiedPolkamarktSignals().value
    }

    func qualifiedPolkamarktSignals()
        async throws -> PIQualifiedRead<PIPolkamarktSignals>
    {
        struct Payload: Decodable { let polkamarktSignals: PIPolkamarktSignals }
        let result: PIQualifiedRead<Payload> = try await executeQualified(
            operationName: "MobilePolkamarktSignals",
            query: """
            query MobilePolkamarktSignals {
              polkamarktSignals {
                totalVolumeUsd activeMarkets activeAccounts liquidityUsd
                liquiditySeries { label value }
                answerBreakdown { answer volumeUsd markets }
                accuracySummary { accuracyPercent }
              }
            }
            """,
            cachePolicy: .offline(maximumAge: TimeInterval(6 * 60 * 60)),
            validateResponse: { payload, _ in
                try Self.validatePolkamarktSignals(
                    payload.polkamarktSignals
                )
            }
        )
        return result.map(\.polkamarktSignals)
    }

    enum CachePolicy {
        case none
        case offline(maximumAge: TimeInterval)
    }

    private func execute<Payload: Decodable>(
        operationName: String,
        query: String,
        variables: [String: Any] = [:],
        cachePolicy: CachePolicy,
        validateAtResponseTime: ((Payload, Int) throws -> Void)? = nil,
        validateResponse: (Payload, PIReadQualification?) throws -> Void = { _, _ in }
    ) async throws -> Payload {
        try await executeQualified(
            operationName: operationName,
            query: query,
            variables: variables,
            cachePolicy: cachePolicy,
            validateAtResponseTime: validateAtResponseTime,
            validateResponse: validateResponse
        ).value
    }

    /// One page of a multi-page read. The walk as a whole is what
    /// `retryingStaleCheckpoint` runs again and what the catalog snapshot
    /// backs up, so its pages neither retry nor use the page cache on their
    /// own.
    struct WalkStep {
        /// The live checkpoint the previous page was attributed to, read
        /// immediately before this page. It serves as this page's preflight,
        /// so a walk costs two requests per page instead of three.
        let previousCheckpoint: PIHealth?
    }

    /// - Parameters:
    ///   - walkStep: Set for a page of a multi-page read.
    ///   - validateAtResponseTime: Checks that depend on the current time,
    ///     given the time this response's own clock reports.
    func executeQualified<Payload: Decodable>(
        operationName: String,
        query: String,
        variables: [String: Any] = [:],
        cachePolicy: CachePolicy,
        access: PIReadAccess = .everything,
        walkStep: WalkStep? = nil,
        validateAtResponseTime: ((Payload, Int) throws -> Void)? = nil,
        validateResponse: (Payload, PIReadQualification?) throws -> Void = { _, _ in }
    ) async throws -> PIQualifiedRead<Payload> {
        // Legacy operation adapters still pass their configured base URL into this client. The
        // consolidated PI service is nevertheless an exact production boundary: a stale or
        // compromised config value must not substitute another GraphQL origin.
        try Self.validateProductionEndpoint(endpoint)
        let body = try JSONSerialization.data(
            withJSONObject: [
                "operationName": operationName,
                "query": query,
                "variables": variables
            ],
            options: [.sortedKeys]
        )
        try Self.validateRequestBody(body)
        let cacheKey: String?
        if case .offline = cachePolicy {
            var identity = Data(endpoint.absoluteString.utf8)
            identity.append(0)
            identity.append(body)
            cacheKey = "\(operationName)-\(PICacheFiles.digest(identity))"
        } else {
            cacheKey = nil
        }

        // Exactly one level retries: a health read is retried by the
        // operation it qualifies, and a page by its walk.
        let maximumRetries =
            operationName == "MobileHealth" || walkStep != nil
                ? 0
                : Self.maximumStaleCheckpointRetries
        var staleCheckpointRetries = 0
        var transientRetries = TransientRetries()
        while true {
            do {
                return try await liveQualifiedRead(
                    operationName: operationName,
                    body: body,
                    cacheKey: cacheKey,
                    access: access,
                    knownPreflight: walkStep?.previousCheckpoint,
                    validateAtResponseTime: validateAtResponseTime,
                    validateResponse: validateResponse
                )
            } catch PIIndexerError.staleCheckpoint where
                staleCheckpointRetries < maximumRetries
            {
                // PI answered, but not with one consistent, fresh
                // checkpoint. That usually clears within a block or two, so
                // wait briefly and read again before giving up.
                staleCheckpointRetries += 1
                try await retryPause(
                    Self.staleCheckpointRetryDelay *
                        Double(staleCheckpointRetries)
                )
            } catch let error where
                maximumRetries > 0 && transientRetries.shouldRetry(
                    after: error,
                    afterProgress: false
                )
            {
                // The request, or one of its two health reads, was lost on
                // the way or failed on PI's side for a moment. The same
                // level that retries a stale checkpoint tries once more.
                try await retryPause(transientRetries.pause)
            } catch let liveError as PIIndexerError {
                guard
                    liveError.allowsOfflineFallback,
                    case let .offline(maximumAge) = cachePolicy,
                    let cacheKey,
                    let entry = await cache.load(
                        key: cacheKey,
                        maximumAge: maximumAge
                    )
                else {
                    throw liveError
                }
                do {
                    return try qualifiedCachedRead(
                        entry,
                        operationName: operationName,
                        access: access,
                        validateAtResponseTime: validateAtResponseTime,
                        validateResponse: validateResponse
                    )
                } catch {
                    await cache.remove(key: cacheKey)
                    throw liveError
                }
            } catch let liveError as URLError {
                guard
                    Self.allowsOfflineTransportFallback(liveError),
                    case let .offline(maximumAge) = cachePolicy,
                    let cacheKey,
                    let entry = await cache.load(
                        key: cacheKey,
                        maximumAge: maximumAge
                    )
                else {
                    throw liveError
                }
                do {
                    return try qualifiedCachedRead(
                        entry,
                        operationName: operationName,
                        access: access,
                        validateAtResponseTime: validateAtResponseTime,
                        validateResponse: validateResponse
                    )
                } catch {
                    await cache.remove(key: cacheKey)
                    throw liveError
                }
            } catch {
                // Schema/decoding/cancellation/programming failures are not
                // offline conditions and must never be hidden by cached data.
                throw error
            }
        }
    }

    private func liveQualifiedRead<Payload: Decodable>(
        operationName: String,
        body: Data,
        cacheKey: String?,
        access: PIReadAccess,
        knownPreflight: PIHealth?,
        validateAtResponseTime: ((Payload, Int) throws -> Void)?,
        validateResponse: (Payload, PIReadQualification?) throws -> Void
    ) async throws -> PIQualifiedRead<Payload> {
        let preflightHealth: PIHealth?
        if operationName != "MobileHealth" {
            // A cached health record is not sufficient to authorize fresh
            // indexed data because its finalized checkpoint may be stale.
            // If the live preflight is unreachable, the outer operation
            // may still use its own bounded offline cache.
            if let knownPreflight {
                preflightHealth = knownPreflight
            } else {
                preflightHealth = try await health(
                    requireLive: true,
                    access: access
                )
            }
        } else {
            preflightHealth = nil
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(
            "no-store, no-cache, max-age=0",
            forHTTPHeaderField: "Cache-Control"
        )
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")

        #if DEBUG
        // Debug builds only: lets the "PI cannot be reached" screens be
        // looked at on a simulator (`SIMCTL_CHILD_SORA_DEBUG_PI_UNREACHABLE=1
        // xcrun simctl launch ...`). Not compiled into Release builds.
        if Self.debugTreatsProductionAsUnreachable,
           session === Self.productionSession ||
            session === Self.catalogSession {
            throw URLError(.notConnectedToInternet)
        }
        #endif
        let (bytes, response) = try await session.bytes(for: request)
        var bodyRead = false
        defer { if !bodyRead { bytes.task.cancel() } }
        let http = try Self.validateHTTPResponse(
            response,
            endpoint: endpoint
        )
        let clock = Self.responseClock(
            dateHeader: http.value(forHTTPHeaderField: "Date")
        )
        let reader = try Self.validateExpectedResponseLength(http.expectedContentLength)
        let data = try await reader.read(bytes)
        bodyRead = true
        let document = try PIResponseDocument(data)
        let payload = try Self.decodeResponse(Payload.self, document: document)
        try validateAtResponseTime?(payload, clock.nowEpochSeconds)
        lastClockSkew.record(clock.deviceSkewSeconds)
        var qualification: PIReadQualification?
        var checkpointAdvanced = false
        if let preflightHealth {
            // Attribute the response to the checkpoint PI reports after it.
            // The indexer may have moved forward since the preflight; it may
            // not have gone backwards or become another indexer. This is
            // deliberately per request; a 30-second health cache cannot
            // prove which checkpoint produced an individual page.
            let postflightHealth = try await health(
                requireLive: true,
                access: access
            )
            qualification = PIReadQualification(
                health: try Self.settledResponseCheckpoint(
                    preflight: preflightHealth,
                    postflight: postflightHealth
                ),
                source: .live
            )
            checkpointAdvanced = preflightHealth != postflightHealth
        }
        // A decoded response is not cache-eligible until all operation-
        // specific identity and checkpoint bounds have passed.
        try validateResponse(payload, qualification)
        if let cacheKey {
            await cache.save(
                document,
                health: qualification?.health,
                key: cacheKey,
                clockSkewSeconds: clock.deviceSkewSeconds
            )
        }
        return PIQualifiedRead(
            value: payload,
            qualification: qualification,
            checkpointAdvanced: checkpointAdvanced
        )
    }

    static func validateHTTPResponse(
        _ response: URLResponse,
        endpoint: URL
    ) throws -> HTTPURLResponse {
        guard
            let http = response as? HTTPURLResponse,
            http.url == endpoint,
            http.url?.absoluteString == endpoint.absoluteString
        else {
            throw PIIndexerError.invalidResponse
        }
        guard http.statusCode == 200 else {
            throw PIIndexerError.httpStatus(http.statusCode)
        }
        guard http.mimeType?.lowercased() == "application/json" else {
            // PI's GraphQL service answers in JSON only. Anything else with
            // status 200 is the page of a Wi-Fi sign-in, proxy or firewall.
            throw PIIndexerError.foreignResponse
        }
        if let contentEncoding = http.value(
            forHTTPHeaderField: "Content-Encoding"
        ) {
            guard
                contentEncoding == contentEncoding.trimmingCharacters(
                    in: .whitespacesAndNewlines
                ),
                contentEncoding.lowercased() == "identity"
            else {
                throw PIIndexerError.invalidResponse
            }
        }
        return http
    }

    private func qualifiedCachedRead<Payload: Decodable>(
        _ entry: PIResponseCache.Entry,
        operationName: String,
        access: PIReadAccess,
        validateAtResponseTime: ((Payload, Int) throws -> Void)? = nil,
        validateResponse: (Payload, PIReadQualification?) throws -> Void
    ) throws -> PIQualifiedRead<Payload> {
        let payload = try Self.decodeResponse(Payload.self, document: entry.payload)
        guard operationName != "MobileHealth" else {
            try validateAtResponseTime?(
                payload,
                Int(Date().timeIntervalSince1970)
            )
            try validateResponse(payload, nil)
            return PIQualifiedRead(value: payload, qualification: nil)
        }
        let qualification = try Self.cachedQualification(
            of: entry,
            access: access
        )
        try validateResponse(payload, qualification)
        return PIQualifiedRead(
            value: payload,
            qualification: qualification
        )
    }

    /// The checkpoint a cached entry was qualified at, checked as it was
    /// when the entry was saved.
    private static func cachedQualification(
        of entry: PIResponseCache.Entry,
        access: PIReadAccess
    ) throws -> PIReadQualification {
        guard let health = entry.health else {
            // Payload-only entries from an older app cannot prove which PI
            // checkpoint produced them and are deliberately not reusable.
            throw PIIndexerError.missingChainIdentityCapability
        }
        // `health` holds server timestamps and `savedAt` is device time.
        let savedAt = entry.savedAt.timeIntervalSince1970 +
            Double(entry.clockSkewSeconds ?? 0)
        guard
            savedAt >= 0,
            let checkpointTime = Int(exactly: savedAt.rounded(.towardZero))
        else {
            throw PIIndexerError.invalidResponse
        }
        try validateHealth(
            health,
            nowEpochSeconds: checkpointTime,
            access: access
        )
        return PIReadQualification(health: health, source: .cache)
    }

    /// Transport failures: no answer from PI arrived at all. The last good
    /// validated value may be shown in its place, marked with its time.
    ///
    /// That includes a TLS failure. On a network that intercepts TLS (a
    /// Wi-Fi sign-in page, a filtering proxy) nothing is read from the
    /// other side, and showing what PI itself said earlier gives that
    /// network nothing it could not get by dropping the connection.
    /// A cancelled request and a request that could not be formed are not
    /// transport failures.
    static func allowsOfflineTransportFallback(_ error: URLError) -> Bool {
        switch error.code {
        case
            // No route, no connection, or the connection broke.
            .timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .networkConnectionLost,
            .dnsLookupFailed,
            .notConnectedToInternet,
            .resourceUnavailable,
            .internationalRoamingOff,
            .callIsActive,
            .dataNotAllowed,
            .cannotLoadFromNetwork,
            // TLS could not be established with PI.
            .secureConnectionFailed,
            .serverCertificateUntrusted,
            .serverCertificateHasBadDate,
            .serverCertificateNotYetValid,
            .serverCertificateHasUnknownRoot,
            .clientCertificateRejected,
            .clientCertificateRequired,
            // The network wants a sign-in before it lets anything through.
            .userAuthenticationRequired,
            // What arrived is not an HTTP response the system can read.
            .badServerResponse,
            .cannotParseResponse,
            .cannotDecodeContentData,
            .cannotDecodeRawData,
            .zeroByteResource,
            .httpTooManyRedirects,
            .redirectToNonExistentLocation:
            return true
        default:
            return false
        }
    }

    /// One request failed in a way that often does not repeat: the
    /// connection dropped or stalled, PI or a gateway failed for a moment.
    /// With no network at all there is nothing to try again; the catalog
    /// store and the screens have their own schedule for that.
    static func isWorthAnotherTry(_ error: Error) -> Bool {
        if let error = error as? PIIndexerError {
            return error.isWorthAnotherTry
        }
        guard let error = error as? URLError else {
            return false
        }
        switch error.code {
        case
            .timedOut,
            .networkConnectionLost,
            .secureConnectionFailed,
            .badServerResponse,
            .cannotParseResponse:
            return true
        default:
            return false
        }
    }

    /// How many more tries one logical read (a single request with its
    /// health reads, or a whole multi-page read) gets for failures that are
    /// worth another try.
    static let maximumTransientRetries = 2
    static let transientRetryDelay: TimeInterval = 0.5

    /// Counts the tries of one logical read and waits before the next one.
    /// Returns `false` when the error is not worth another try or the read
    /// has had its share.
    private struct TransientRetries {
        private var used = 0

        /// - Parameter afterProgress: PI answered earlier in this same
        ///   read. A timeout is tried again only then, and only once: it
        ///   has already cost the whole request timeout (20 to 30 s), and
        ///   with nothing read yet it usually means there is no connection,
        ///   where waiting twice would only delay the saved copy.
        mutating func shouldRetry(
            after error: Error,
            afterProgress: Bool
        ) -> Bool {
            guard
                used < PIIndexerClient.maximumTransientRetries,
                PIIndexerClient.isWorthAnotherTry(error)
            else {
                return false
            }
            if (error as? URLError)?.code == .timedOut {
                guard afterProgress else {
                    return false
                }
                used = PIIndexerClient.maximumTransientRetries
            } else {
                used += 1
            }
            return true
        }

        var pause: TimeInterval {
            PIIndexerClient.transientRetryDelay * Double(max(1, used))
        }
    }

    static func decodeResponse<Payload: Decodable>(
        _ type: Payload.Type,
        from data: Data
    ) throws -> Payload {
        try decodeResponse(type, document: PIResponseDocument(data))
    }

    /// Every live and cached PI response goes through the same decoder.
    private static func decodeResponse<Payload: Decodable>(
        _ type: Payload.Type,
        document: PIResponseDocument
    ) throws -> Payload {
        let decoder = JSONDecoder()
        decoder.userInfo[PINumberLexemes.userInfoKey] = document.numbers
        let envelope = try decoder.decode(
            PIGraphQLResponse<Payload>.self,
            from: document.data
        )
        if let errors = envelope.errors, !errors.isEmpty {
            // Do not retain the raw GraphQL text in the thrown error: debug
            // descriptions are frequently logged by generic infrastructure.
            // PI reports a failure of its own (a database error, a timeout)
            // the same way as a query it refuses: HTTP 200 with `errors`.
            // Only when every error says "service failure" is it one.
            if errors.allSatisfy(\.isBetweenCheckpoints) {
                throw PIIndexerError.staleCheckpoint
            }
            throw errors.allSatisfy(\.isServiceFailure)
                ? PIIndexerError.serviceFailure
                : PIIndexerError.graphQLErrors
        }
        guard let payload = envelope.data else {
            throw PIIndexerError.missingData
        }
        return payload
    }

    private func validate(pageSize: Int) throws {
        guard (1 ... maximumPageSize).contains(pageSize) else {
            throw PIIndexerError.invalidPageSize
        }
    }

    private func validatedIdentifier(_ value: String) throws -> String {
        guard Self.isBoundedIdentifier(value) else {
            throw PIIndexerError.invalidResponse
        }
        return value
    }

    func collectPages<Node: Decodable & Equatable>(
        pageSize: Int,
        maximumPages: Int,
        loader: @escaping (String?) async throws -> PIConnection<Node>
    ) async throws -> [Node] {
        try await collectPagesCore(
            pageSize: pageSize,
            maximumPages: maximumPages,
            requireQualification: false
        ) { cursor, _ in
            PIQualifiedRead(
                value: try await loader(cursor),
                qualification: nil
            )
        }.value
    }

    func collectQualifiedPages<Node: Decodable & Equatable>(
        pageSize: Int,
        maximumPages: Int,
        itemIdentity: ((Node) -> String)? = nil,
        loader: @escaping (String?) async throws ->
            PIQualifiedRead<PIConnection<Node>>
    ) async throws -> [Node] {
        try await collectQualifiedPagesRead(
            pageSize: pageSize,
            maximumPages: maximumPages,
            itemIdentity: itemIdentity,
            loader: loader
        ).value
    }

    func collectQualifiedPagesRead<Node: Decodable & Equatable>(
        pageSize: Int,
        maximumPages: Int,
        itemIdentity: ((Node) -> String)? = nil,
        loader: @escaping (String?) async throws ->
            PIQualifiedRead<PIConnection<Node>>
    ) async throws -> PIQualifiedRead<[Node]> {
        try await collectPagesCore(
            pageSize: pageSize,
            maximumPages: maximumPages,
            requireQualification: true,
            itemIdentity: itemIdentity
        ) { cursor, _ in
            try await loader(cursor)
        }
    }

    /// Like `collectQualifiedPagesRead`; the loader also receives the live
    /// checkpoint the previous page was attributed to, which it may pass on
    /// as that page's successor's preflight.
    private func collectCheckpointedPages<Node: Decodable & Equatable>(
        pageSize: Int,
        maximumPages: Int,
        itemIdentity: ((Node) -> String)? = nil,
        loader: @escaping (String?, PIHealth?) async throws ->
            PIQualifiedRead<PIConnection<Node>>
    ) async throws -> PIQualifiedRead<[Node]> {
        try await collectPagesCore(
            pageSize: pageSize,
            maximumPages: maximumPages,
            requireQualification: true,
            itemIdentity: itemIdentity,
            retriesLostPages: true,
            loader: loader
        )
    }

    /// Runs one logical read again from its start when PI could not serve it
    /// from one consistent run of checkpoints, a bounded number of times.
    private func retryingStaleCheckpoint<Value>(
        _ read: () async throws -> Value
    ) async throws -> Value {
        var retries = 0
        while true {
            do {
                return try await read()
            } catch PIIndexerError.staleCheckpoint where
                retries < Self.maximumStaleCheckpointRetries
            {
                retries += 1
                try await retryPause(
                    Self.staleCheckpointRetryDelay * Double(retries)
                )
            }
        }
    }

    private func collectPagesCore<Node: Decodable & Equatable>(
        pageSize: Int,
        maximumPages: Int,
        requireQualification: Bool,
        itemIdentity: ((Node) -> String)? = nil,
        retriesLostPages: Bool = false,
        loader: @escaping (String?, PIHealth?) async throws ->
            PIQualifiedRead<PIConnection<Node>>
    ) async throws -> PIQualifiedRead<[Node]> {
        guard (1 ... 100).contains(maximumPages) else {
            throw PIIndexerError.paginationLimit
        }
        try validate(pageSize: pageSize)
        // A walk is up to 201 requests in a row. One of them lost on the
        // way must not throw away every page already read: that page alone
        // is asked for again, a bounded number of times per walk. The
        // checkpoint rules apply to the page that then arrives like to any
        // other. Only for pages that do not retry on their own.
        var transientRetries = TransientRetries()

        var result: [Node] = []
        var cursor: String?
        var seenCursors = Set<String>()
        // The result already owns every row. Keep just the page boundaries
        // for exact replay checks, including walks without an identity key.
        var pageRanges: [Range<Int>] = []
        var seenItemIdentities = Set<String>()
        var expectedTotalCount: Int?
        var expectedQualification: PIReadQualification?
        var firstQualification: PIReadQualification?
        var checkpointMoved = false
        // While PI keeps indexing, a row can be added, removed or moved
        // between two pages, which shows up as a changed count or a repeated
        // row or page. With an unchanged checkpoint that is a broken
        // response; after the checkpoint moved it only means the read has to
        // start again.
        func inconsistent(_ error: PIIndexerError) -> PIIndexerError {
            checkpointMoved ? .staleCheckpoint : error
        }
        /// Reads the page at `cursor`, asking again for one lost on the way.
        func loadPage() async throws -> PIQualifiedRead<PIConnection<Node>> {
            // PI took the first page's query. When it then refuses the very
            // same query with a cursor, the cursor has ended: in PI's
            // statistics mode each belongs to one block. The walk starts
            // again, a bounded number of times.
            func ended(_ error: Error) -> Error {
                guard
                    cursor != nil,
                    expectedQualification?.health.ok == false,
                    case PIIndexerError.graphQLErrors = error
                else { return error }
                return PIIndexerError.staleCheckpoint
            }
            let previousLiveHealth =
                expectedQualification?.source == .live
                    ? expectedQualification?.health
                    : nil
            while true {
                try Task.checkCancellation()
                do {
                    return try await loader(cursor, previousLiveHealth)
                } catch let error where
                    !Task.isCancelled &&
                    retriesLostPages &&
                    transientRetries.shouldRetry(
                        after: error,
                        afterProgress: !result.isEmpty
                    )
                {
                    try await retryPause(transientRetries.pause)
                } catch {
                    try Task.checkCancellation()
                    throw ended(error)
                }
            }
        }
        /// Checks a page's checkpoint against the walk's first and previous
        /// pages and records it.
        func admitQualification(
            of read: PIQualifiedRead<PIConnection<Node>>
        ) throws {
            guard let qualification = read.qualification else {
                throw PIIndexerError.missingChainIdentityCapability
            }
            if let firstQualification {
                try Self.validateWalkAdvance(
                    first: firstQualification,
                    current: qualification
                )
            } else {
                firstQualification = qualification
            }
            if let previous = expectedQualification {
                // Never compose one logical result from cached and live
                // pages, from another indexer, or from a checkpoint that
                // went backwards. Forward progress is accepted.
                try Self.validatePageCheckpoint(
                    previous: previous,
                    current: qualification
                )
                if previous.health != qualification.health {
                    checkpointMoved = true
                }
            }
            expectedQualification = qualification
        }
        /// Checks a page's values against the pages before it and adds them
        /// to the result.
        func appendValues(of page: PIConnection<Node>) throws {
            let (nextCount, countOverflow) = result.count.addingReportingOverflow(page.valueCount)
            guard
                expectedTotalCount.map({ $0 == page.totalCount }) ?? true,
                !countOverflow,
                page.pageInfo.hasNextPage
                    ? nextCount < page.totalCount
                    : nextCount == page.totalCount
            else {
                throw inconsistent(.invalidResponse)
            }
            if expectedTotalCount == nil, itemIdentity != nil {
                // Never reserve more than the caller's bounded walk could return.
                seenItemIdentities.reserveCapacity(min(page.totalCount, pageSize * maximumPages))
            }
            expectedTotalCount = page.totalCount
            let values = page.values
            func repeatsPage() -> Bool {
                pageRanges.contains { range in
                    range.count == values.count && result[range].elementsEqual(values)
                }
            }
            if let itemIdentity {
                for value in values {
                    let id = itemIdentity(value)
                    guard Self.isBoundedIdentifier(id, maximumBytes: Self.maximumItemIdentityBytes) else {
                        throw PIIndexerError.invalidResponse
                    }
                    // A repeated page necessarily repeats an ID. Compare rows
                    // only on a collision to distinguish replay from overlap.
                    guard seenItemIdentities.insert(id).inserted else {
                        throw inconsistent(repeatsPage() ? .repeatedPage : .invalidResponse)
                    }
                }
            } else if repeatsPage() {
                throw inconsistent(.repeatedPage)
            }
            if page.pageInfo.hasNextPage {
                pageRanges.append(result.count ..< nextCount)
            }
            if result.isEmpty {
                result = values
            } else {
                result.append(contentsOf: values)
            }
        }
        for _ in 0 ..< maximumPages {
            let read = try await loadPage()
            try Task.checkCancellation()
            if read.checkpointAdvanced {
                // PI moved while this very page was being read, so the
                // page can already differ from the ones before it.
                checkpointMoved = true
            }
            if requireQualification {
                try admitQualification(of: read)
            }
            let page = read.value
            guard
                page.totalCount >= 0,
                page.valueCount <= pageSize,
                (page.nodes != nil) != (page.edges != nil),
                page.pageInfo.hasPreviousPage == (cursor != nil),
                !page.pageInfo.hasNextPage || page.valueCount > 0,
                Self.isBoundedCursor(page.pageInfo.startCursor),
                Self.isBoundedCursor(page.pageInfo.endCursor)
            else {
                throw PIIndexerError.invalidResponse
            }
            try appendValues(of: page)
            guard page.pageInfo.hasNextPage else {
                return PIQualifiedRead(
                    value: result,
                    qualification: expectedQualification
                )
            }
            guard let next = page.pageInfo.endCursor, !next.isEmpty else {
                throw PIIndexerError.invalidResponse
            }
            guard seenCursors.insert(next).inserted else {
                throw inconsistent(.repeatedCursor)
            }
            cursor = next
        }
        throw PIIndexerError.paginationLimit
    }

    // MARK: - Last good catalogs

    /// A whole catalog as it was last read live, stored as one PI-shaped
    /// document so it is admitted, decoded and validated like a response.
    private struct CatalogSnapshot<Node: Codable>: Codable {
        struct Catalog: Codable {
            let nodes: [Node]
            let totalCount: Int
        }

        let catalog: Catalog
    }

    private struct CatalogSnapshotDocument<Node: Codable>: Encodable {
        let data: CatalogSnapshot<Node>
    }

    static func allowsLastGoodValue(_ error: Error) -> Bool {
        if let error = error as? PIIndexerError {
            return error.allowsOfflineFallback
        }
        if let error = error as? URLError {
            return allowsOfflineTransportFallback(error)
        }
        return false
    }

    /// Reads a complete catalog live and remembers it. When the live read
    /// fails because PI is unreachable, overloaded or without a consistent
    /// fresh checkpoint, the last good catalog (at most
    /// `lastGoodCatalogMaximumAge` old) is returned with a `.cache`
    /// qualification instead of an error.
    private func lastGoodCatalog<Node: Codable & Equatable>(
        name: String,
        scope: String = "",
        access: PIReadAccess = .everything,
        itemIdentity: @escaping (Node) -> String,
        validate: @escaping ([Node], PIReadQualification) throws -> Void,
        live: () async throws -> PIQualifiedRead<[Node]>
    ) async throws -> PIQualifiedRead<[Node]> {
        let key = catalogKey(name: name, scope: scope)
        let liveError: Error
        do {
            let read = try await live()
            if
                let qualification = read.qualification,
                qualification.source == .live,
                let data = try? JSONEncoder().encode(
                    CatalogSnapshotDocument(
                        data: CatalogSnapshot(
                            catalog: .init(
                                nodes: read.value,
                                totalCount: read.value.count
                            )
                        )
                    )
                ),
                let document = try? PIResponseDocument(data)
            {
                await cache.save(
                    document,
                    health: qualification.health,
                    key: key,
                    clockSkewSeconds: lastClockSkew.seconds
                )
            }
            return read
        } catch {
            guard Self.allowsLastGoodValue(error) else {
                throw error
            }
            liveError = error
        }

        guard let saved = await savedCatalog(
            name: name,
            scope: scope,
            access: access,
            itemIdentity: itemIdentity,
            validate: validate
        ) else {
            throw liveError
        }
        return saved
    }

    private func catalogKey(name: String, scope: String) -> String {
        var identity = Data(endpoint.absoluteString.utf8)
        identity.append(0)
        identity.append(Data(scope.utf8))
        let digest = PICacheFiles.digest(identity)
        return "\(name)-\(digest)"
    }

    /// The last good catalog as an earlier live read saved it, without any
    /// request: `.cache` qualified, with the time it was saved. `nil` when
    /// there is none, when it is older than `lastGoodCatalogMaximumAge`, or
    /// when it no longer passes the checks a response has to pass (it is
    /// then removed).
    private func savedCatalog<Node: Codable & Equatable>(
        name: String,
        scope: String = "",
        access: PIReadAccess = .everything,
        itemIdentity: @escaping (Node) -> String,
        validate: @escaping ([Node], PIReadQualification) throws -> Void
    ) async -> PIQualifiedRead<[Node]>? {
        let key = catalogKey(name: name, scope: scope)
        guard let entry = await cache.load(
            key: key,
            maximumAge: Self.lastGoodCatalogMaximumAge
        ) else {
            return nil
        }
        do {
            let snapshot = try Self.decodeResponse(
                CatalogSnapshot<Node>.self,
                document: entry.payload
            ).catalog
            let qualification = try Self.cachedQualification(
                of: entry,
                access: access
            )
            guard snapshot.totalCount == snapshot.nodes.count,
                  snapshot.nodes.count <= maximumPageSize * Self.maximumCatalogPages else {
                throw PIIndexerError.invalidResponse
            }
            var seen = Set<String>(minimumCapacity: snapshot.nodes.count)
            for node in snapshot.nodes {
                let id = itemIdentity(node)
                guard Self.isBoundedIdentifier(id, maximumBytes: Self.maximumItemIdentityBytes),
                      seen.insert(id).inserted else {
                    throw PIIndexerError.invalidResponse
                }
            }
            try validate(snapshot.nodes, qualification)
            return PIQualifiedRead(
                value: snapshot.nodes,
                qualification: qualification,
                savedAt: entry.savedAt
            )
        } catch {
            await cache.remove(key: key)
            return nil
        }
    }

    /// The asset catalog the last successful `qualifiedAllAssets` saved, for
    /// showing prices marked with their time while this run's first read is
    /// on its way. No request is made.
    func savedAllAssets() async -> PIQualifiedRead<[PIAsset]>? {
        await savedCatalog(
            name: Self.assetsCatalogName,
            access: .core,
            itemIdentity: { $0.id },
            validate: { values, _ in try Self.validateAssets(values) }
        )
    }

    /// The pool catalog the last successful `qualifiedAllPoolXYKs` saved.
    /// No request is made.
    func savedAllPoolXYKs() async -> PIQualifiedRead<[PIPoolXYK]>? {
        await savedCatalog(
            name: Self.poolsCatalogName,
            access: .core,
            itemIdentity: { $0.id },
            validate: { values, _ in try Self.validatePools(values) }
        )
    }

    private static let assetsCatalogName = "MobileAssetsCatalog"
    private static let poolsCatalogName = "MobilePoolXYKsCatalog"

    private func compact(_ dictionary: [String: Any?]) -> [String: Any] {
        dictionary.compactMapValues { $0 }
    }

    private static let marketFragment = """
      id marketId conditionId title category status mechanism creator collateralAsset
      liquidityUSD volumeUSD probability priceYes priceNo resolutionOutcome updatedAtBlock
    """

    private static let positionsQuery = """
    query MobilePolkamarktPositions(
      $first: Int!
      $after: Cursor
      $filter: AccountPositionFilter
    ) {
      accountPositions(first: $first, after: $after, orderBy: [UPDATED_AT_DESC, ID_DESC], filter: $filter) {
        edges {
          cursor
          node {
            id account marketId outcome shares yesShares noShares netCollateralPaid
            costBasisUsd marketValueUsd realizedPnlUsd unrealizedPnlUsd
            claimablePayoutUsd isCreator status updatedAt
            market { \(marketFragment) }
          }
        }
        pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
        totalCount
      }
    }
    """

    private static let tradesQuery = """
    query MobilePolkamarktTrades(
      $first: Int!
      $after: Cursor
      $filter: AccountTradeFilter
    ) {
      accountTrades(first: $first, after: $after, orderBy: [TIMESTAMP_DESC, ID_DESC], filter: $filter) {
        edges {
          cursor
          node {
            id account marketId marketIds side outcome collateralUsd shares sharesIn sharesOut
            executionPrice feeUsd realizedPnlUsd timestamp blockNumber blockHash
            extrinsicHash market { \(marketFragment) }
          }
        }
        pageInfo { hasNextPage hasPreviousPage startCursor endCursor }
        totalCount
      }
    }
    """
}

/// A catalog as a screen may show it.
struct PICatalogSnapshot<Node> {
    let values: [Node]
    /// `nil` when the catalog is current. Otherwise the time it dates from:
    /// PI could not be read since, and the screen should say so.
    let asOf: Date?
}

/// One shared reader for a PI catalog that many screens ask for at once.
///
/// - A live catalog is reused for `freshFor` without any request.
/// - After that a refresh starts, once for all callers. A caller is never
///   kept waiting when there is anything to show: the catalog this run
///   holds, or the one an earlier run saved (`saved`, looked at once), is
///   returned at once and replaced when the refresh ends (`onChange` tells
///   the screens). It carries its time (`asOf`) unless it is live, younger
///   than `staleFor` and PI answered the last time it was asked. Only a
///   caller with nothing at all to show waits for the refresh.
/// - After a failed read the next one waits (`retryDelays`, growing with each
///   failure in a row). Until then callers get the last good catalog, marked
///   with its time, or the error when there is none, without any request.
/// - The last good catalog is used for at most `lastGoodFor` after it was
///   read from PI. It is shown while a read is on its way and after the
///   failures the client itself accepts as "PI cannot be read right now"
///   (`allowsLastGood`). Once PI has answered with a response that does not
///   decode or fails validation, older data is no longer shown in its
///   place, until a read succeeds or fails in the accepted way.
///
/// All ages are measured on a clock that keeps counting while the device
/// sleeps, so a catalog loaded before the phone was locked is old when the
/// phone is unlocked hours later.
actor PICatalogStore<Node> {
    typealias Loader = () async throws -> PIQualifiedRead<[Node]>
    /// The catalog an earlier run saved, read without any request.
    typealias SavedLoader = () async -> PIQualifiedRead<[Node]>?

    static var defaultRetryDelays: [TimeInterval] { [15, 30, 60, 120, 300] }

    /// Seconds on a clock that never goes backwards and, unlike
    /// `ProcessInfo.systemUptime`, also counts the time the device sleeps.
    static func continuousUptime() -> TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) /
            1_000_000_000
    }

    private struct Held {
        let values: [Node]
        /// On `uptime`. For a snapshot from disk this is the time it was
        /// read from PI, not the time it was loaded from disk.
        let loadedAt: TimeInterval
        /// The same moment on the wall clock, for display only.
        let date: Date
        let isLive: Bool
    }

    private struct Flight {
        let id: UUID
        let task: Task<PIQualifiedRead<[Node]>, Error>
    }

    private let freshFor: TimeInterval
    private let staleFor: TimeInterval
    private let lastGoodFor: TimeInterval
    private let retryDelays: [TimeInterval]
    private let uptime: () -> TimeInterval
    private let wallClock: () -> Date
    private let allowsLastGood: (Error) -> Bool
    private let onChange: (() -> Void)?
    private let saved: SavedLoader?
    private let load: Loader

    private var held: Held?
    private var failuresInARow = 0
    private var nextAttemptAt: TimeInterval = 0
    /// The most recent read that finished did not give a live catalog.
    private var lastReadFailed = false
    private var lastError: Error?
    private var flight: Flight?
    private var savedRead: Task<Void, Never>?
    private var savedWasRead = false

    /// - Parameters:
    ///   - staleFor: How old a live catalog may be and still be shown
    ///     without its time while its refresh is running. Never less than
    ///     `freshFor`.
    ///   - uptime: A clock that never goes backwards and counts sleep.
    ///     Wall-clock time is not used for ages, so changing the device
    ///     clock neither forces nor blocks a refresh.
    ///   - onChange: Called after every finished read, successful or not:
    ///     what `snapshot()` returns may have changed.
    ///   - saved: The catalog an earlier run saved, with the time it was
    ///     saved. Asked once, when the first caller finds nothing held.
    init(
        freshFor: TimeInterval,
        staleFor: TimeInterval? = nil,
        lastGoodFor: TimeInterval = PIIndexerClient.lastGoodCatalogMaximumAge,
        retryDelays: [TimeInterval] = PICatalogStore.defaultRetryDelays,
        uptime: @escaping () -> TimeInterval = {
            PICatalogStore.continuousUptime()
        },
        wallClock: @escaping () -> Date = { Date() },
        allowsLastGood: @escaping (Error) -> Bool = {
            PIIndexerClient.allowsLastGoodValue($0)
        },
        onChange: (() -> Void)? = nil,
        saved: SavedLoader? = nil,
        load: @escaping Loader
    ) {
        self.freshFor = freshFor
        self.staleFor = max(freshFor, staleFor ?? freshFor)
        self.lastGoodFor = lastGoodFor
        self.retryDelays = retryDelays.isEmpty ? [60] : retryDelays
        self.uptime = uptime
        self.wallClock = wallClock
        self.allowsLastGood = allowsLastGood
        self.onChange = onChange
        self.saved = saved
        self.load = load
    }

    /// The catalog: fresh when it can be read, otherwise the last good one.
    /// Throws only when there is nothing to show.
    func values() async throws -> [Node] {
        try await snapshot().values
    }

    func snapshot() async throws -> PICatalogSnapshot<Node> {
        if let fresh = fresh(at: uptime()) {
            return fresh
        }
        // Ask PI before looking at the disk, so that the request does not
        // wait for the file.
        if flight == nil, uptime() >= nextAttemptAt {
            startFlight()
        }
        await readSavedOnce()

        let now = uptime()
        if let fresh = fresh(at: now) {
            // The read ended while the saved catalog was looked at.
            return fresh
        }
        if let shown = presentable(at: now) {
            // Something can be shown: the caller does not wait. The read
            // that is running, or the next one after the backoff, replaces
            // it and announces itself.
            return shown
        }
        guard let current = flight else {
            // Nothing to show and the next read is not due yet: no request.
            throw lastError ?? PIIndexerError.staleCheckpoint
        }

        do {
            let read = try await current.task.value
            if read.qualification?.source != .cache {
                return PICatalogSnapshot(values: read.value, asOf: nil)
            }
            // PI could not be read and the client fell back to the
            // snapshot on disk. What this run holds is at least as new.
            if let shown = presentable(at: uptime()) {
                return shown
            }
            return PICatalogSnapshot(
                values: read.value,
                asOf: read.savedAt ?? wallClock()
            )
        } catch {
            if let shown = presentable(at: uptime()) {
                return shown
            }
            throw error
        }
    }

    /// The app is in front again: whatever made PI unreadable before (no
    /// network in the background, a locked device) may be over, so the next
    /// caller starts a read at once instead of sitting out a backoff that
    /// was earned hours ago. What the last read said about PI still stands
    /// until that read ends: the catalog held keeps its time, and callers
    /// still do not wait for the read.
    func clearBackoff() {
        failuresInARow = 0
        nextAttemptAt = 0
    }

    /// Returns when no read is running. For tests.
    func settled() async {
        while let flight {
            _ = try? await flight.task.value
        }
    }

    private func fresh(at now: TimeInterval) -> PICatalogSnapshot<Node>? {
        guard let held, held.isLive, now - held.loadedAt < freshFor else {
            return nil
        }
        return PICatalogSnapshot(values: held.values, asOf: nil)
    }

    /// Once per run: the catalog an earlier run saved becomes the one held
    /// when this run has none yet. Callers that arrive while the file is
    /// read wait for the same read.
    private func readSavedOnce() async {
        guard let saved, !savedWasRead else { return }
        if savedRead == nil {
            savedRead = Task { [weak self] in
                let read = await saved()
                await self?.adopt(saved: read)
            }
        }
        await savedRead?.value
    }

    private func adopt(saved read: PIQualifiedRead<[Node]>?) {
        savedWasRead = true
        savedRead = nil
        guard held == nil, let read else { return }
        let date = read.savedAt ?? wallClock()
        let age = max(0, wallClock().timeIntervalSince(date))
        held = Held(
            values: read.value,
            loadedAt: uptime() - age,
            date: date,
            isLive: false
        )
    }

    @discardableResult
    private func startFlight() -> Flight {
        let id = UUID()
        let load = self.load
        let task = Task { [weak self] () throws -> PIQualifiedRead<[Node]> in
            // The result is recorded here, not by whoever is waiting, so a
            // refresh nobody waits for still replaces the catalog.
            do {
                let read = try await load()
                await self?.finish(id, read: read)
                return read
            } catch {
                await self?.finish(id, error: error)
                throw error
            }
        }
        let started = Flight(id: id, task: task)
        flight = started
        return started
    }

    private func finish(_ id: UUID, read: PIQualifiedRead<[Node]>) {
        guard flight?.id == id else { return }
        flight = nil
        let now = uptime()
        if read.qualification?.source == .cache {
            // PI could not be read live and the client fell back to its
            // last good snapshot. Show it under its real age, and keep
            // trying on the failure schedule.
            if lastGood(at: now) == nil {
                let date = read.savedAt ?? wallClock()
                let age = max(0, wallClock().timeIntervalSince(date))
                held = Held(
                    values: read.value,
                    loadedAt: now - age,
                    date: date,
                    isLive: false
                )
            }
            lastError = nil
            lastReadFailed = true
            scheduleRetry(from: now)
        } else {
            held = Held(
                values: read.value,
                loadedAt: now,
                date: wallClock(),
                isLive: true
            )
            failuresInARow = 0
            nextAttemptAt = 0
            lastError = nil
            lastReadFailed = false
        }
        onChange?()
    }

    private func finish(_ id: UUID, error: Error) {
        guard flight?.id == id else { return }
        flight = nil
        lastError = error
        lastReadFailed = true
        scheduleRetry(from: uptime())
        onChange?()
    }

    private func scheduleRetry(from now: TimeInterval) {
        let delay = retryDelays[min(failuresInARow, retryDelays.count - 1)]
        failuresInARow += 1
        nextAttemptAt = now + delay
    }

    private func lastGood(at now: TimeInterval) -> Held? {
        guard let held, now - held.loadedAt < lastGoodFor else {
            return nil
        }
        return held
    }

    /// What may be shown without waiting for PI. Nothing when PI's latest
    /// answer could not be used (older data must not stand in for it) or
    /// when the catalog held is older than `lastGoodFor`. Otherwise the
    /// catalog held, marked with its time unless it is live, younger than
    /// `staleFor`, and PI answered the last time it was asked.
    private func presentable(
        at now: TimeInterval
    ) -> PICatalogSnapshot<Node>? {
        if let lastError, !allowsLastGood(lastError) {
            return nil
        }
        guard let held = lastGood(at: now) else {
            return nil
        }
        let isCurrent = held.isLive && !lastReadFailed &&
            now - held.loadedAt < staleFor
        return PICatalogSnapshot(
            values: held.values,
            asOf: isCurrent ? nil : held.date
        )
    }
}

/// The catalogs behind fiat prices, market data and pool APY.
enum PICatalogs {
    /// Posted (on no particular queue) when prices may have changed: a read
    /// of the asset catalog has finished, or the app has come back to the
    /// foreground. Screens that show prices ask for them again.
    static let pricesDidChange = Notification.Name(
        "jp.co.soramitsu.sora.PICatalogs.pricesDidChange"
    )

    /// Prices and market data change slowly on screen; ten minutes matches
    /// what the fiat and market-cap services cached before. While a refresh
    /// is running the catalog held is shown: as it is up to thirty minutes,
    /// with its time after that.
    static let assets: PICatalogStore<PIAsset> = {
        _ = foregroundObserver
        return PICatalogStore<PIAsset>(
            freshFor: 600,
            staleFor: 1_800,
            onChange: {
                NotificationCenter.default.post(
                    name: pricesDidChange,
                    object: nil
                )
            },
            saved: {
                await PIIndexerClient.shared.savedAllAssets()
            },
            load: {
                try await PIIndexerClient.shared.qualifiedAllAssets()
            }
        )
    }()

    static let pools: PICatalogStore<PIPoolXYK> = {
        _ = foregroundObserver
        return PICatalogStore<PIPoolXYK>(
            freshFor: 60,
            staleFor: 600,
            saved: {
                await PIIndexerClient.shared.savedAllPoolXYKs()
            },
            load: {
                try await PIIndexerClient.shared.qualifiedAllPoolXYKs()
            }
        )
    }()

    private static let foregroundObserver: NSObjectProtocol =
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: nil
        ) { _ in
            Task {
                await assets.clearBackoff()
                await pools.clearBackoff()
                NotificationCenter.default.post(
                    name: pricesDidChange,
                    object: nil
                )
            }
        }
}

/// Tells a screen that prices may have changed, for as long as the screen
/// keeps this object.
///
/// The catalog store answers at once with the catalog it holds, which can be
/// up to a day old, and reads PI behind the caller. A screen that asks for
/// prices once would keep those for as long as it is open; with this it asks
/// again when the read ends.
final class PIPricesObservation {
    private let token: NSObjectProtocol

    /// - Parameter handler: Called on the main queue.
    init(_ handler: @escaping () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: PICatalogs.pricesDidChange,
            object: nil,
            queue: .main
        ) { _ in
            handler()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}
