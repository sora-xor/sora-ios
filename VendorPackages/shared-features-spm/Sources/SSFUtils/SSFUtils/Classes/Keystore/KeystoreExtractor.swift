import Foundation
import IrohaCrypto
import TweetNacl

public class KeystoreExtractor: KeystoreExtracting {
    public init() {}

    public func extractFromDefinition(
        _ info: KeystoreDefinition,
        password: String?
    ) throws -> KeystoreData {
        guard var data = Data(base64Encoded: info.encoded) else {
            throw KeystoreExtractorError.invalidBase64
        }
        // Unencrypted, this is the plain PKCS#8 itself: zeroed once decoded.
        defer { data.resetBytes(in: data.startIndex ..< data.endIndex) }

        let keyDerivationName: String? = info.encoding.type.count > 0 ? info.encoding.type[0] : nil
        let cipherType: String? = info.encoding.type.count > 1 ? info.encoding.type[1] : nil

        var encodedData: Data

        if keyDerivationName == nil, cipherType == nil {
            encodedData = data
        } else if keyDerivationName == KeystoreEncodingType.scrypt.rawValue,
                  cipherType == KeystoreEncodingType.xsalsa.rawValue
        {
            // A truncated, oversized or unbounded payload is rejected before
            // the key derivation and before the nonce is sliced.
            guard let scryptParameters = ScryptParameters(boundedEncryptedData: data) else {
                throw KeystoreExtractorError.unsupportedEncoding
            }

            var scryptData: Data

            if let password = password {
                guard let passwordData = password.data(using: .utf8) else {
                    throw KeystoreExtractorError.invalidPasswordFormat
                }

                scryptData = passwordData
            } else {
                scryptData = Data()
            }
            // The password's bytes and the derived key are zeroed once used.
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

            let nonceStart = ScryptParameters.encodedLength
            let nonceEnd = ScryptParameters.encodedLength + KeystoreConstants.nonceLength
            let nonce = Data(data[nonceStart ..< nonceEnd])
            let encryptedData = Data(data[nonceEnd...])

            encodedData = try autoreleasepool {
                try NaclSecretBox.open(
                    box: encryptedData,
                    nonce: nonce,
                    key: encryptionKey
                )
            }
        } else {
            throw KeystoreExtractorError.unsupportedEncoding
        }
        // The plain PKCS#8: zeroed once the key is copied out of it.
        defer { encodedData.resetBytes(in: encodedData.startIndex ..< encodedData.endIndex) }

        return try decodePkcs8(data: encodedData, definition: info)
    }

    private func decodePkcs8(data: Data, definition: KeystoreDefinition) throws -> KeystoreData {
        let info = try KeystoreInfoFactory().createInfo(from: definition)

        let contentType = definition.encoding.content.count > 0 ? definition.encoding
            .content[0] : nil

        guard contentType == KeystoreEncodingContent.pkcs8.rawValue else {
            throw KeystoreExtractorError.unsupportedContent
        }

        guard data.starts(with: KeystoreConstants.pkcs8Header) else {
            throw KeystoreExtractorError.missingPkcs8Header
        }

        let secretStart = data.startIndex + KeystoreConstants.pkcs8Header.count
        let divider = KeystoreConstants.pkcs8Divider
        // The marker can occur in either key. Infer the field width from
        // the complete frame before using any offset to slice the data.
        let publicLength = info.cryptoType == .ecdsa ? 33 : 32
        let secretLength = data.count - KeystoreConstants.pkcs8Header.count - divider.count - publicLength
        switch (info.cryptoType, secretLength) {
        case (.sr25519, 64), (.ed25519, 32), (.ed25519, 64), (.ecdsa, 32):
            break
        default:
            throw KeystoreExtractorError.missingPkcs8Divider
        }

        let secretEnd = secretStart + secretLength
        let publicStart = secretEnd + divider.count
        guard data[secretEnd ..< publicStart].elementsEqual(divider) else {
            throw KeystoreExtractorError.missingPkcs8Divider
        }

        // Some released Ed25519 exports have a stale redundant half.
        // Preserve those bytes for local recovery. The wallet verifies
        // the signing seed against the account. Cloud checks the suffix too.
        var importedSecretData = Data(data[secretStart ..< secretEnd])
        // The sr25519 key is converted from it; for the others the returned
        // key keeps its own reference and this zeroes a copy.
        defer { importedSecretData.resetBytes(in: importedSecretData.startIndex ..< importedSecretData.endIndex) }

        let secretKeyData: Data
        switch info.cryptoType {
        case .sr25519:
            secretKeyData = try SNPrivateKey(fromEd25519: importedSecretData).rawData()
        case .ed25519:
            secretKeyData = importedSecretData
        case .ecdsa:
            secretKeyData = importedSecretData
        }

        let publicKeyData = Data(data[publicStart...])

        return KeystoreData(
            address: definition.address,
            secretKeyData: secretKeyData,
            publicKeyData: publicKeyData,
            cryptoType: info.cryptoType
        )
    }
}
