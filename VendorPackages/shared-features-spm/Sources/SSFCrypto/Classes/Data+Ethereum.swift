import Foundation
import secp256k1

public extension Data {
    func ethereumAddressFromPublicKey() throws -> Data {
        var data = self
        if count != 64 {
            // decompress key
            data = try EthereumUtil.decompress(key: data).suffix(64)
        }

        return try data.keccak256().suffix(20)
    }
}

private enum EthereumUtil {
    enum Error: Swift.Error {
        case secp256k1ContextUnavailable
        case publicKeyCannotBeParsed
        case publicKeyCannotBeSerialized
    }

    static func decompress(key: Data) throws -> Data {
        let context = secp256k1_context_create(UInt32(SECP256K1_CONTEXT_NONE))
        guard let context = context else {
            throw Error.secp256k1ContextUnavailable
        }
        defer { secp256k1_context_destroy(context) }

        // Parse key

        var publicKey = secp256k1_pubkey()
        let parseResult = key.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Int32 in
            guard let input = bytes.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return secp256k1_ec_pubkey_parse(context, &publicKey, input, bytes.count)
        }

        guard parseResult != 0 else {
            throw Error.publicKeyCannotBeParsed
        }

        // Serialize

        var keyLength = 65
        var serializedPublicKey = Data(repeating: 0, count: keyLength)
        let flags = UInt32(SECP256K1_EC_UNCOMPRESSED)

        let serializeResult = serializedPublicKey.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Int32 in
            guard let output = bytes.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return secp256k1_ec_pubkey_serialize(context, output, &keyLength, &publicKey, flags)
        }

        guard serializeResult != 0, keyLength == serializedPublicKey.count else {
            throw Error.publicKeyCannotBeSerialized
        }

        return serializedPublicKey
    }
}
