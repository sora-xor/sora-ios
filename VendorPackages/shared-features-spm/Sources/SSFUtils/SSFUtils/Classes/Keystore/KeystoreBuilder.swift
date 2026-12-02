import Foundation
import IrohaCrypto
import TweetNacl

public class KeystoreBuilder {
    private var name: String?
    private var creationDate = Date()
    private var genesisHash: String?

    public init() {}
}

extension KeystoreBuilder: KeystoreBuilding {
    enum Constants {
        static let ethereum = "ethereum"
    }

    public func with(name: String) -> Self {
        self.name = name
        return self
    }

    public func with(creationDate: Date) -> Self {
        self.creationDate = creationDate
        return self
    }

    public func with(genesisHash: String) -> Self {
        self.genesisHash = genesisHash
        return self
    }

    public func build(
        from data: KeystoreData,
        password: String?,
        isEthereum: Bool
    ) throws -> KeystoreDefinition {
        let scryptParameters = try ScryptParameters()

        var scryptData: Data

        if let password = password {
            guard let passwordData = password.data(using: .utf8) else {
                throw KeystoreExtractorError.invalidPasswordFormat
            }

            scryptData = passwordData
        } else {
            scryptData = Data()
        }
        // The password's bytes are zeroed once the key is derived.
        defer { scryptData.resetBytes(in: scryptData.startIndex ..< scryptData.endIndex) }

        var encryptionKey = try IRScryptKeyDeriviation()
            .deriveKey(
                from: scryptData,
                salt: scryptParameters.salt,
                scryptN: UInt(scryptParameters.scryptN),
                scryptP: UInt(scryptParameters.scryptP),
                scryptR: UInt(scryptParameters.scryptR),
                length: UInt(KeystoreConstants.encryptionKeyLength)
            )

        defer { encryptionKey.resetBytes(in: encryptionKey.startIndex ..< encryptionKey.endIndex) }
        let nonce = try Data.generateRandomBytes(of: KeystoreConstants.nonceLength)

        var secretKeyData: Data
        switch data.cryptoType {
        case .sr25519:
            secretKeyData = try SNPrivateKey(rawData: data.secretKeyData).toEd25519Data()
        case .ed25519:
            secretKeyData = data.secretKeyData
        case .ecdsa:
            secretKeyData = data.secretKeyData
        }
        // The sr25519 conversion is this function's own; for the others this
        // zeroes a copy and leaves the caller's key as it is.
        defer { secretKeyData.resetBytes(in: secretKeyData.startIndex ..< secretKeyData.endIndex) }

        // The plain PKCS#8 (the secret key) is built in one buffer of this
        // function's own, so no intermediate copy is left behind, and zeroed
        // once sealed, after the box's own objects are released.
        let header = KeystoreConstants.pkcs8Header, divider = KeystoreConstants.pkcs8Divider
        var pcksData = Data(capacity: header.count + secretKeyData.count + divider.count + data.publicKeyData.count)
        defer { pcksData.resetBytes(in: pcksData.startIndex ..< pcksData.endIndex) }
        pcksData.append(header)
        pcksData.append(secretKeyData)
        pcksData.append(divider)
        pcksData.append(data.publicKeyData)
        let encrypted = try autoreleasepool {
            try NaclSecretBox.secretBox(
                message: pcksData,
                nonce: nonce,
                key: encryptionKey
            )
        }

        let encoded = scryptParameters.encode() + nonce + encrypted

        let cryptoType = isEthereum ? Constants.ethereum : data.cryptoType.stringValue
        let encodingType = [
            KeystoreEncodingType.scrypt.rawValue,
            KeystoreEncodingType.xsalsa.rawValue,
        ]
        let encodingContent = [KeystoreEncodingContent.pkcs8.rawValue, cryptoType]
        let keystoreEncoding = KeystoreEncoding(
            content: encodingContent,
            type: encodingType,
            version: String(KeystoreConstants.version)
        )

        let isHardware: Bool? = isEthereum ? false : nil
        let tags: [String]? = isEthereum ? [] : nil
        let meta = KeystoreMeta(
            name: name,
            createdAt: Int64(creationDate.timeIntervalSince1970),
            genesisHash: genesisHash,
            isHardware: isHardware,
            tags: tags
        )

        return KeystoreDefinition(
            address: data.address,
            encoded: encoded.base64EncodedString(),
            encoding: keystoreEncoding,
            meta: meta
        )
    }
}
