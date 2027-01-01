import BigInt
import Foundation

private enum EncodingThreshold {
    static let minUInt16: UInt = (1 << 6)
    static let minUInt32: UInt = (1 << 14)
    static let minUIntBig: UInt = (1 << 30)
}

public enum ScaleCompactIntError: Error {
    case valueTooLarge
    case unexpectedZeroBytes
}

extension BigUInt: ScaleEncodable {
    public func encode(scaleEncoder: ScaleEncoding) throws {
        let data: Data

        if self < EncodingThreshold.minUInt16 {
            let serialized = Data((self << 2).serialize().reversed())

            if serialized.count == 1 {
                data = serialized
            } else {
                data = Data([0])
            }

        } else if self < EncodingThreshold.minUInt32 {
            data = Data((((self << 2) | 0b01).serialize()).reversed())
        } else if self < EncodingThreshold.minUIntBig {
            var serialized = Data((((self << 2) | 0b10).serialize()).reversed())

            if serialized.count < 4 {
                serialized.append(0)
            }

            data = serialized

        } else {
            let serialized = serialize()
            let headerValue = ((serialized.count - 4) << 2) | 0b11

            guard headerValue < 256 else {
                throw ScaleCompactIntError.valueTooLarge
            }

            data = Data(repeating: UInt8(headerValue), count: 1) + Data(serialized.reversed())
        }

        scaleEncoder.appendRaw(data: data)
    }
}

extension BigUInt: ScaleDecodable {
    public init(scaleDecoder: ScaleDecoding) throws {
        // read(count:) peeks without advancing. Commit only after the entire fixed-width value is available.
        guard let header = try scaleDecoder.read(count: 1).first else {
            throw ScaleDecoderError.outOfBounds
        }
        switch header & 0b11 {
        case 0:
            self = BigUInt(header >> 2)
            try scaleDecoder.confirm(count: 1)
        case 1:
            let data = try scaleDecoder.read(count: 2)
            guard data.count == 2 else { throw ScaleDecoderError.outOfBounds }
            let value = data.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) }
            self = BigUInt(UInt16(littleEndian: value) >> 2)
            try scaleDecoder.confirm(count: 2)
        case 2:
            let data = try scaleDecoder.read(count: 4)
            guard data.count == 4 else { throw ScaleDecoderError.outOfBounds }
            let value = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            self = BigUInt(UInt32(littleEndian: value) >> 2)
            try scaleDecoder.confirm(count: 4)
        default:
            let count = Int(header >> 2) + 4
            try scaleDecoder.confirm(count: 1)
            let data = try scaleDecoder.read(count: count)
            self = BigUInt(Data(data.reversed()))
            try scaleDecoder.confirm(count: count)
        }
    }
}
