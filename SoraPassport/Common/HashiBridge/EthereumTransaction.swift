// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import SSFCrypto

enum EthereumSigningError: Error, Equatable {
    case invalidPrivateKey
    case invalidSignature
    case highS
    case signatureDoesNotRecoverSigner
    case invalidMnemonic
}

/// An EIP-1559 (type 2) transaction with an empty access list.
struct EthereumEIP1559Transaction: Equatable {
    let chainId: BigUInt
    let nonce: BigUInt
    let maxPriorityFeePerGas: BigUInt
    let maxFeePerGas: BigUInt
    let gasLimit: BigUInt
    let to: EthereumAddress
    let value: BigUInt
    let data: Data

    private var fields: [EthereumRLP.Item] {
        [.uint(chainId), .uint(nonce), .uint(maxPriorityFeePerGas), .uint(maxFeePerGas), .uint(gasLimit),
         .bytes(to.data), .uint(value), .bytes(data), .list([])]
    }

    /// `0x02 ‖ rlp([chainId, nonce, maxPriority, maxFee, gasLimit, to, value, data, accessList])`.
    var unsignedSerialized: Data { Data([0x02]) + EthereumRLP.encode(.list(fields)) }

    func signingHash() throws -> Data { try unsignedSerialized.keccak256() }

    func serialized(signature: EthereumSignature) -> Data {
        Data([0x02]) + EthereumRLP.encode(.list(fields + [
            .uint(BigUInt(signature.yParity)), .uint(BigUInt(signature.rValue)), .uint(BigUInt(signature.sValue))
        ]))
    }

    /// The highest fee the transaction can cost: gasLimit × maxFeePerGas.
    var maximumFee: BigUInt { gasLimit * maxFeePerGas }
}

struct EthereumSignature: Equatable {
    let rValue: Data
    let sValue: Data
    let yParity: UInt8
}

struct EthereumSignedTransaction: Equatable {
    let raw: Data
    let hash: Data
    let signature: EthereumSignature
}

enum Secp256k1 {
    static let order = BigUInt("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141", radix: 16)!
    static let halfOrder = order >> 1
    static let fieldPrime = BigUInt("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F", radix: 16)!

    /// The uncompressed (0x04 ‖ X ‖ Y) form of a compressed public key.
    /// Public data only: y² = x³ + 7 over the field, y chosen by the prefix parity.
    static func decompress(_ compressed: Data) throws -> Data {
        guard compressed.count == 33, let prefix = compressed.first, prefix == 2 || prefix == 3 else {
            throw EthereumSigningError.invalidSignature
        }
        let xValue = BigUInt(compressed.dropFirst())
        guard xValue < fieldPrime else { throw EthereumSigningError.invalidSignature }
        let rhs = (xValue.power(3, modulus: fieldPrime) + 7) % fieldPrime
        var yValue = rhs.power((fieldPrime + 1) / 4, modulus: fieldPrime)
        guard yValue.power(2, modulus: fieldPrime) == rhs else { throw EthereumSigningError.invalidSignature }
        if (yValue % 2 == 1) != (prefix == 3) { yValue = fieldPrime - yValue }
        func pad(_ value: BigUInt) -> Data {
            let bytes = value.serialize()
            return Data(repeating: 0, count: 32 - bytes.count) + bytes
        }
        return Data([0x04]) + pad(xValue) + pad(yValue)
    }

    static func address(uncompressedPublicKey key: Data) throws -> EthereumAddress {
        guard key.count == 65, key.first == 0x04 else { throw EthereumSigningError.invalidSignature }
        return try EthereumAddress(data: Data(try Data(key.dropFirst()).keccak256().suffix(20)))
    }
}

enum EthereumTransactionSigner {
    /// RFC 6979 secp256k1 signature of the transaction's signing hash. The
    /// signature must be low-s and must recover `expectedSigner`, or nothing
    /// is returned. libsecp256k1 reads the key where it is (no IrohaCrypto
    /// object takes a copy); the bytes are those IrohaCrypto's signer makes.
    static func sign(
        _ transaction: EthereumEIP1559Transaction,
        privateKey: Data,
        expectedSigner: EthereumAddress
    ) throws -> EthereumSignedTransaction {
        let hash = try transaction.signingHash()
        guard privateKey.count == 32 else { throw EthereumSigningError.invalidPrivateKey }
        let signature = try HashiBridgeOwnedKeys.sign(hash: hash, privateKey: privateKey)
        let raw = signature.rs
        guard raw.count == 64 else { throw EthereumSigningError.invalidSignature }
        let rValue = Data(raw[raw.startIndex ..< raw.startIndex + 32])
        let sValue = Data(raw[raw.startIndex + 32 ..< raw.startIndex + 64])
        let recovery = signature.recovery
        guard recovery <= 1 else { throw EthereumSigningError.invalidSignature }
        guard BigUInt(sValue) <= Secp256k1.halfOrder, !BigUInt(sValue).isZero, !BigUInt(rValue).isZero else {
            throw EthereumSigningError.highS
        }
        guard try Secp256k1.address(uncompressedPublicKey: signature.recovered) == expectedSigner else {
            throw EthereumSigningError.signatureDoesNotRecoverSigner
        }
        let ethereumSignature = EthereumSignature(rValue: rValue, sValue: sValue, yParity: recovery)
        let serialized = transaction.serialized(signature: ethereumSignature)
        return EthereumSignedTransaction(raw: serialized, hash: try serialized.keccak256(), signature: ethereumSignature)
    }
}

/// The MetaMask default account of a BIP39 phrase: PBKDF2 seed with an empty
/// passphrase (not the substrate mini-secret), BIP32 secp256k1 m/44'/60'/0'/0/0.
enum EthereumKeyDerivation {
    static let pathDescription = "m/44'/60'/0'/0/0"

    static var chaincodes: [Chaincode] {
        let hardened: UInt32 = 0x8000_0000
        return [(44 | hardened, ChaincodeType.hard), (60 | hardened, .hard), (0 | hardened, .hard), (0, .soft), (0, .soft)]
            .map { index, type in Chaincode(data: withUnsafeBytes(of: index.bigEndian) { Data($0) }, type: type) }
    }

    struct DerivedKey {
        var privateKey: Data
        let compressedPublicKey: Data
        let address: EthereumAddress

        mutating func wipe() {
            WalletSecretWipe.wipe(&privateKey)
        }
    }

    /// The path as BIP32 indices (bit 31 set: hardened).
    static var path: [UInt32] {
        chaincodes.map { chaincode in
            chaincode.data.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
    }

    /// Derives the key from the wallet's BIP39 entropy, hands it to `body` once and erases
    /// everything the derivation made, on success and on throw.
    ///
    /// The phrase, the seed and every BIP32 step live in buffers of their own
    /// (`HashiBridgeOwnedKeys`); no Swift `String`, `NSData` or IrohaCrypto object holds them.
    /// The key handed to `body` is a `Data` with storage of its own, zeroed in place
    /// (`WalletSecretWipe`) after `body` returns. `body` must not keep it.
    static func withKey<T>(entropy: Data, _ body: (DerivedKey) throws -> T) throws -> T {
        var key = try derive(entropy: entropy)
        defer { key.wipe() }
        return try body(key)
    }

    /// The same from a phrase: for the test seam and the Debug fixture only. The words are turned
    /// back into their entropy (checksum checked) and derived as above; the phrase `String`
    /// itself cannot be zeroed, which is why the wallet path starts from the entropy.
    static func withKey<T>(mnemonic: String, _ body: (DerivedKey) throws -> T) throws -> T {
        var entropy = try self.entropy(mnemonic: mnemonic)
        defer { WalletSecretWipe.wipe(&entropy) }
        return try withKey(entropy: entropy, body)
    }

    /// An owned copy of the phrase's entropy; IrohaCrypto's own object is left as it is (it is
    /// gone when the pool drains, and a wipe through it could reach bytes it still reads).
    private static func entropy(mnemonic: String) throws -> Data {
        guard !mnemonic.isEmpty else { throw EthereumSigningError.invalidMnemonic }
        return try autoreleasepool { () throws -> Data in
            let words = try IRMnemonicCreator(language: .english).mnemonic(fromList: mnemonic)
            return words.entropy().withUnsafeBytes { Data(bytes: $0.baseAddress!, count: $0.count) }
        }
    }

    /// The BIP39 seed of a phrase (vectors and tests).
    static func seed(mnemonic: String) throws -> Data {
        var entropy = try self.entropy(mnemonic: mnemonic)
        defer { WalletSecretWipe.wipe(&entropy) }
        let seed = try HashiBridgeOwnedKeys.seed(entropy: entropy)
        return seed.data(0 ..< seed.count)
    }

    /// The caller wipes the returned private key as soon as it is used (`withKey` does both).
    static func derive(mnemonic: String) throws -> DerivedKey {
        var entropy = try self.entropy(mnemonic: mnemonic)
        defer { WalletSecretWipe.wipe(&entropy) }
        return try derive(entropy: entropy)
    }

    /// The caller wipes the returned private key as soon as it is used (`withKey` does both).
    static func derive(entropy: Data) throws -> DerivedKey {
        let seed = try HashiBridgeOwnedKeys.seed(entropy: entropy)
        defer { seed.wipe() }
        let key = try HashiBridgeOwnedKeys.privateKey(seed: seed, path: path)
        defer { key.wipe() }
        let point = try HashiBridgeOwnedKeys.publicKey(of: key.pointer)
        let address = try Secp256k1.address(uncompressedPublicKey: point.uncompressed)
        return DerivedKey(privateKey: key.data(0 ..< 32), compressedPublicKey: point.compressed, address: address)
    }
}
