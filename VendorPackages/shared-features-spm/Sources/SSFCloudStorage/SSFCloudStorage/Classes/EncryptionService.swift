import Foundation
import IrohaCrypto
import SSFUtils
import TweetNacl

// sourcery: AutoMockable
public protocol EncryptionServiceProtocol {
    func getDecrypted(from message: String?, password: String) throws -> String?
    func createEncryptedData(with password: String, message: String?) throws -> Data?
}

public class EncryptionService: NSObject, EncryptionServiceProtocol {
    // As in the app's Google Drive recovery path
    // (`WalletCloudBackupRecoveryService.maximumBackupBytes`), a backup file
    // has the same 1 MiB limit as each encrypted field.
    static let maximumBackupBytes = ScryptParameters.maximumEncryptedLength

    public func getDecrypted(from message: String?, password: String) throws -> String? {
        guard let message = message else {
            return nil
        }
        guard var passwordData = password.data(using: .utf8) else {
            throw CloudStorageServiceError.incorectPassword
        }
        // The password's bytes, the derived key and the decrypted field are
        // this function's own buffers: zeroed before it returns.
        defer { passwordData.resetBytes(in: passwordData.startIndex ..< passwordData.endIndex) }

        // Two hex characters per byte, plus an optional "0x" prefix. The
        // payload is checked before the key derivation and before slicing.
        guard message.utf8.count <= 2 * ScryptParameters.maximumEncryptedLength + 2,
              let data = try? Data(hexStringSSF: message),
              let scryptParameters = ScryptParameters(boundedEncryptedData: data) else
        {
            throw CloudStorageServiceError.incorectJson
        }

        var encryptionKey = try IRScryptKeyDeriviation()
            .deriveKey(
                from: passwordData,
                salt: scryptParameters.salt,
                scryptN: UInt(scryptParameters.scryptN),
                scryptP: UInt(scryptParameters.scryptP),
                scryptR: UInt(scryptParameters.scryptR),
                length: UInt(KeystoreConstants.encryptionKeyLength)
            )
        defer { encryptionKey.resetBytes(in: encryptionKey.startIndex ..< encryptionKey.endIndex) }

        let nonceStart = ScryptParameters.encodedLength
        let nonceEnd = ScryptParameters.encodedLength + KeystoreConstants.nonceLength
        let encnonce = Data(data[nonceStart ..< nonceEnd])
        let encryptedData = Data(data[nonceEnd...])

        var dencodedData = try autoreleasepool {
            try NaclSecretBox.open(
                box: encryptedData,
                nonce: encnonce,
                key: encryptionKey
            )
        }
        defer { dencodedData.resetBytes(in: dencodedData.startIndex ..< dencodedData.endIndex) }
        return String(decoding: dencodedData, as: UTF8.self)
    }

    public func createEncryptedData(with password: String, message: String?) throws -> Data? {
        guard let message = message else {
            return nil
        }
        guard var passwordData = password.data(using: .utf8) else {
            throw CloudStorageServiceError.incorectPassword
        }
        // The password's bytes, the derived key and the plain field are
        // this function's own buffers: zeroed before it returns.
        defer { passwordData.resetBytes(in: passwordData.startIndex ..< passwordData.endIndex) }

        let scryptParameters = try ScryptParameters()

        var encryptionKey = try IRScryptKeyDeriviation()
            .deriveKey(
                from: passwordData,
                salt: scryptParameters.salt,
                scryptN: UInt(scryptParameters.scryptN),
                scryptP: UInt(scryptParameters.scryptP),
                scryptR: UInt(scryptParameters.scryptR),
                length: UInt(KeystoreConstants.encryptionKeyLength)
            )

        defer { encryptionKey.resetBytes(in: encryptionKey.startIndex ..< encryptionKey.endIndex) }

        var messageUtf8 = Data(message.utf8)
        defer { messageUtf8.resetBytes(in: messageUtf8.startIndex ..< messageUtf8.endIndex) }
        let nonce = try Data.generateRandomBytes(of: KeystoreConstants.nonceLength)
        let encrypted = try autoreleasepool {
            try NaclSecretBox.secretBox(
                message: messageUtf8,
                nonce: nonce,
                key: encryptionKey
            )
        }
        return scryptParameters.encode() + nonce + encrypted
    }
}
