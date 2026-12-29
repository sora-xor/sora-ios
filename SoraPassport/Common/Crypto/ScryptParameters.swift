import Foundation

enum ScryptParametersError: Error {
    case invalidDataLength
    case invalidSalt
}

struct ScryptParameters {
    static let saltLength = 32
    static let encodedLength = 44
    static let saltRange = 0..<Self.saltLength
    static let scryptNRange = Self.saltLength..<(Self.saltLength+4)
    static let scryptPRange = (Self.saltLength+4)..<(Self.saltLength+8)
    static let scryptRRange = (Self.saltLength+8)..<(Self.saltLength+12)

    let salt: Data
    let scryptN: UInt32
    let scryptP: UInt32
    let scryptR: UInt32

    init(salt: Data, scryptN: UInt32, scryptP: UInt32, scryptR: UInt32) throws {
        guard salt.count == Self.saltLength else {
            throw ScryptParametersError.invalidSalt
        }

        self.salt = salt
        self.scryptN = scryptN
        self.scryptP = scryptP
        self.scryptR = scryptR
    }

    init(scryptN: UInt32 = 32768, scryptP: UInt32 = 1, scryptR: UInt32 = 8) throws {
        let data = try Data.generateRandomBytes(of: Self.saltLength)
        try self.init(salt: data, scryptN: scryptN, scryptP: scryptP, scryptR: scryptR)
    }

    init(data: Data) throws {
        guard data.count >= Self.encodedLength  else {
            throw ScryptParametersError.invalidDataLength
        }

        // Data slices can have a nonzero startIndex and unaligned storage.
        self.salt = Data(data.prefix(Self.saltLength))
        func field(_ range: Range<Int>) -> UInt32 {
            data.withUnsafeBytes { bytes in
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: range.lowerBound, as: UInt32.self))
            }
        }
        self.scryptN = field(Self.scryptNRange)
        self.scryptP = field(Self.scryptPRange)
        self.scryptR = field(Self.scryptRRange)
    }

    func encode() -> Data {
        var data = Data(repeating: 0, count: Self.encodedLength)
        data.replaceSubrange(Self.saltRange, with: salt)

        var scryptN = self.scryptN.littleEndian
        data.replaceSubrange(Self.scryptNRange, with: Data(bytes: &scryptN, count: MemoryLayout<UInt32>.size))

        var scryptP = self.scryptP.littleEndian
        data.replaceSubrange(Self.scryptPRange, with: Data(bytes: &scryptP, count: MemoryLayout<UInt32>.size))

        var scryptR = self.scryptR.littleEndian
        data.replaceSubrange(Self.scryptRRange, with: Data(bytes: &scryptR, count: MemoryLayout<UInt32>.size))

        return data
    }
}
