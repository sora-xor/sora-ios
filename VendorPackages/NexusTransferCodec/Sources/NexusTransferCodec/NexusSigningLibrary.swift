// SPDX-License-Identifier: Apache-2.0
import CNexusSigning
import Foundation

/// The algorithms iOS does not have. The library is built from the sources in
/// VendorPackages/NexusSigning; its README names their origin.
public enum NexusSigningLibrary {
    public struct Failure: Error, Equatable {
        public let code: Int32
    }

    /// `secret` is the account's derived 32-byte key. The library makes the key pair from
    /// it in the same way as Iroha.
    public static func publicKey(_ algorithm: NexusKeyAlgorithm, secret: Data) throws -> Data {
        let library = try registered()
        return try output(algorithm.publicKeySize) { buffer, written in
            use(secret) { library.public_key(algorithm.rawValue, $0, $1, buffer.baseAddress, buffer.count, written) }
        }
    }

    public static func sign(_ message: Data, _ algorithm: NexusKeyAlgorithm, secret: Data) throws -> Data {
        let library = try registered()
        return try output(algorithm.signatureSize) { buffer, written in
            use(secret) { key, keySize in
                use(message) {
                    library.sign(algorithm.rawValue, key, keySize, $0, $1, buffer.baseAddress, buffer.count, written)
                }
            }
        }
    }

    static func accepts(_ publicKey: Data, algorithm: NexusKeyAlgorithm) -> Bool {
        guard let library = try? registered() else { return false }
        return use(publicKey) { library.check_key(algorithm.rawValue, $0, $1) } == 0
    }

    static func verifies(_ signature: Data, for message: Data, publicKey: Data, algorithm: NexusKeyAlgorithm) -> Bool {
        guard let library = try? registered() else { return false }
        return use(publicKey) { key, keySize in
            use(message) { text, textSize in
                use(signature) { library.verify(algorithm.rawValue, key, keySize, text, textSize, $0, $1) }
            }
        } == 0
    }

    /// The functions of the library, which the app hands over before `main`.
    private static func registered() throws -> nexus_signing_functions {
        guard let functions = nexus_signing_registered() else { throw Failure(code: -1) }
        return functions.pointee
    }

    private static func use(_ data: Data, _ body: (UnsafePointer<UInt8>?, Int) -> Int32) -> Int32 {
        data.withUnsafeBytes { body($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
    }

    /// Accepts a result only when it has exactly the size of the algorithm.
    private static func output(
        _ size: Int, _ body: (UnsafeMutableBufferPointer<UInt8>, UnsafeMutablePointer<Int>) -> Int32
    ) throws -> Data {
        var code: Int32 = 0
        let bytes = [UInt8](unsafeUninitializedCapacity: size) { buffer, count in
            var written = 0
            code = body(buffer, &written)
            count = code == 0 ? written : 0
        }
        guard code == 0, bytes.count == size else { throw Failure(code: code) }
        return Data(bytes)
    }
}
