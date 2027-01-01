import Foundation
import IrohaCrypto

public extension Data {
    private static let soraHexPairs: [(UInt8, UInt8)] = {
        let digits = Array("0123456789abcdef".utf8)
        return (0...255).map { (digits[$0 >> 4], digits[$0 & 0x0f]) }
    }()

    func toHex(includePrefix: Bool = false) -> String {
        let pairs = Self.soraHexPairs
        // Each byte writes exactly two ASCII digits directly into the string's UTF-8 storage.
        return String(unsafeUninitializedCapacity: count * 2 + (includePrefix ? 2 : 0)) { output in
            var offset = 0
            if includePrefix {
                output[0] = UInt8(ascii: "0")
                output[1] = UInt8(ascii: "x")
                offset = 2
            }
            withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for byte in bytes {
                    let pair = pairs[Int(byte)]
                    output[offset] = pair.0
                    output[offset + 1] = pair.1
                    offset += 2
                }
            }
            return offset
        }
    }

    init(hexStringSSF: String) throws {
        var hex = hexStringSSF
        if let decoded = hex.withUTF8(Self.decodeASCIIHex) {
            self = decoded
            return
        }

        // Preserve Iroha's UTF-16 length checks, Unicode digit handling and NSError details.
        let digits = hexStringSSF.hasPrefix("0x") ? String(hexStringSSF.dropFirst(2)) : hexStringSSF
        self = try NSData(hexString: digits) as Data
    }

    private static let hexNibbles: [UInt8] = {
        var table = [UInt8](repeating: .max, count: 256)
        for alphabet in ["0123456789abcdef", "0123456789ABCDEF"] {
            for (value, digit) in alphabet.utf8.enumerated() {
                table[Int(digit)] = UInt8(value)
            }
        }
        return table
    }()

    private static func decodeASCIIHex(_ bytes: UnsafeBufferPointer<UInt8>) -> Data? {
        guard bytes.count.isMultiple(of: 2) else { return nil }
        let start = bytes.starts(with: "0x".utf8) ? 2 : 0
        let nibbles = hexNibbles
        var result = Data(count: (bytes.count - start) / 2)
        let valid = result.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) -> Bool in
            for index in output.indices {
                let offset = start + index * 2
                let high = nibbles[Int(bytes[offset])]
                let low = nibbles[Int(bytes[offset + 1])]
                guard high != .max, low != .max else { return false }
                output[index] = (high << 4) | low
            }
            return true
        }
        return valid ? result : nil
    }
}
