// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CommonCrypto
import Foundation
import secp256k1

/// Secret bytes in memory that this object alone allocated and owns. Nothing
/// else (no `NSData`, no Swift `String`, no IrohaCrypto object) ever holds
/// them, so a wipe zeroes the bytes themselves, not a copy: `wipe()` and
/// `deinit` overwrite them with `memset_s`, which the compiler may not drop.
final class HashiBridgeSecretBytes {
    let count: Int
    /// What the buffer holds (tests tell the wipes apart by it); never a secret.
    let label: String
    private let base: UnsafeMutableRawPointer

    init(count: Int, label: String = "") {
        self.count = count
        self.label = label
        base = UnsafeMutableRawPointer.allocate(byteCount: max(count, 1), alignment: 16)
        base.initializeMemory(as: UInt8.self, repeating: 0, count: max(count, 1))
    }

    deinit {
        wipe()
        base.deallocate()
    }

    #if DEBUG || WALLET_TESTING
    private static let observerLock = NSLock()
    private static var installedObserver: ((_ label: String, _ count: Int, _ erased: Bool) -> Void)?
    /// Tests only: told about each wipe (the buffer's label and size, and whether it erased a non-zero byte).
    static var observer: ((_ label: String, _ count: Int, _ erased: Bool) -> Void)? {
        get { observerLock.lock(); defer { observerLock.unlock() }; return installedObserver }
        set { observerLock.lock(); installedObserver = newValue; observerLock.unlock() }
    }
    #endif

    func wipe() {
        #if DEBUG || WALLET_TESTING
        let erased = (0 ..< count).contains { pointer[$0] != 0 }
        #endif
        _ = memset_s(base, count, 0, count)
        #if DEBUG || WALLET_TESTING
        Self.observer?(label, count, erased)
        #endif
    }

    var pointer: UnsafeMutablePointer<UInt8> { base.assumingMemoryBound(to: UInt8.self) }

    subscript(index: Int) -> UInt8 {
        get { precondition(index >= 0 && index < count); return pointer[index] }
        set { precondition(index >= 0 && index < count); pointer[index] = newValue }
    }

    /// `length` bytes from `source` at `offset`.
    func copy(from source: UnsafeRawPointer, length: Int, to offset: Int = 0) {
        precondition(offset >= 0 && offset + length <= count)
        (base + offset).copyMemory(from: source, byteCount: length)
    }

    /// A Swift `Data` of the bytes at `range`, with storage of its own (not shared with anything):
    /// its holder wipes it in place with `WalletSecretWipe`.
    func data(_ range: Range<Int>) -> Data {
        precondition(range.lowerBound >= 0 && range.upperBound <= count)
        return Data(bytes: base + range.lowerBound, count: range.count)
    }
}

/// The wallet's Ethereum key from the wallet's BIP39 entropy, in buffers of
/// its own: the phrase as bytes (never a `String`), the PBKDF2 seed, every
/// BIP32 node and HMAC result, all zeroed as soon as each step is done,
/// whether it succeeds or throws. The arithmetic is libsecp256k1's, the same
/// library IrohaCrypto uses; results are byte-identical to the
/// IrohaCrypto/BIP32KeypairFactory path (`HashiBridgeKeyWipeTests`).
enum HashiBridgeOwnedKeys {
    /// libsecp256k1 flags (secp256k1.h): SIGN | VERIFY context, compressed and uncompressed points.
    private static let contextSignVerify = UInt32(0x0301)
    private static let compressedPoint = UInt32(0x0102)
    private static let uncompressedPoint = UInt32(0x0002)

    /// The BIP39 seed (PBKDF2-HMAC-SHA512 of the English phrase, salt "mnemonic", 2048 rounds), for the
    /// entropy lengths IrohaCrypto accepts (128 to 320 bits in steps of 32).
    static func seed(entropy: Data) throws -> HashiBridgeSecretBytes {
        let bits = entropy.count * 8
        guard bits >= 128, bits <= 320, bits % 32 == 0 else { throw EthereumSigningError.invalidMnemonic }
        let wordCount = (bits + bits / 32) / 11
        // entropy ‖ SHA-256(entropy): the checksum bits follow the entropy bits.
        let joined = HashiBridgeSecretBytes(count: entropy.count + Int(CC_SHA256_DIGEST_LENGTH), label: "entropy+checksum")
        defer { joined.wipe() }
        entropy.withUnsafeBytes { joined.copy(from: $0.baseAddress!, length: entropy.count) }
        _ = CC_SHA256(joined.pointer, CC_LONG(entropy.count), joined.pointer + entropy.count)
        // The phrase as UTF-8 bytes, words joined by single spaces (ASCII: NFKD leaves it as it is).
        let sentence = HashiBridgeSecretBytes(count: wordCount * (HashiBridgeBIP39Words.longest + 1), label: "phrase")
        defer { sentence.wipe() }
        var length = 0
        for word in 0 ..< wordCount {
            var index = 0
            for bit in word * 11 ..< (word + 1) * 11 {
                index = (index << 1) | Int((joined[bit / 8] >> (7 - UInt8(bit % 8))) & 1)
            }
            if word > 0 {
                sentence[length] = 0x20
                length += 1
            }
            HashiBridgeBIP39Words.english[index].withUTF8Buffer { letters in
                sentence.copy(from: letters.baseAddress!, length: letters.count, to: length)
                length += letters.count
            }
            index = 0
        }
        let seed = HashiBridgeSecretBytes(count: 64, label: "seed")
        let salt = Array("mnemonic".utf8)
        let status = sentence.pointer.withMemoryRebound(to: Int8.self, capacity: length) { password in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, length, salt, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512), 2048, seed.pointer, 64)
        }
        guard Int(status) == Int(kCCSuccess) else { throw EthereumSigningError.invalidMnemonic }
        return seed
    }

    /// BIP32 secp256k1 private key at `path` (indices with bit 31 set are hardened). 32 bytes.
    static func privateKey(seed: HashiBridgeSecretBytes, path: [UInt32]) throws -> HashiBridgeSecretBytes {
        guard seed.count == 64 else { throw EthereumSigningError.invalidMnemonic }
        guard let context = secp256k1_context_create(contextSignVerify) else { throw EthereumSigningError.invalidPrivateKey }
        defer { secp256k1_context_destroy(context) }
        // node = key (32) ‖ chain code (32).
        let node = HashiBridgeSecretBytes(count: 64, label: "node")
        defer { node.wipe() }
        let master = Array("Bitcoin seed".utf8)
        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), master, master.count, seed.pointer, 64, node.pointer)
        guard secp256k1_ec_seckey_verify(context, node.pointer) == 1 else { throw EthereumSigningError.invalidPrivateKey }
        let input = HashiBridgeSecretBytes(count: 37, label: "bip32-input")
        defer { input.wipe() }
        let mac = HashiBridgeSecretBytes(count: 64, label: "hmac")
        defer { mac.wipe() }
        for index in path {
            if index & 0x8000_0000 != 0 {
                // Hardened: 0x00 ‖ parent key ‖ index.
                input[0] = 0
                input.copy(from: node.pointer, length: 32, to: 1)
            } else {
                // Normal: compressed parent public key ‖ index (public data).
                var point = secp256k1_pubkey()
                guard secp256k1_ec_pubkey_create(context, &point, node.pointer) == 1 else {
                    throw EthereumSigningError.invalidPrivateKey
                }
                var written = 33
                guard secp256k1_ec_pubkey_serialize(context, input.pointer, &written, &point, compressedPoint) == 1, written == 33 else {
                    throw EthereumSigningError.invalidPrivateKey
                }
            }
            for byte in 0 ..< 4 { input[33 + byte] = UInt8(truncatingIfNeeded: index >> (24 - 8 * UInt32(byte))) }
            CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA512), node.pointer + 32, 32, input.pointer, 37, mac.pointer)
            // Child key = IL + parent key (mod n), in place; IL >= n or a zero key is invalid (BIP32).
            guard secp256k1_ec_privkey_tweak_add(context, node.pointer, mac.pointer) == 1 else {
                throw EthereumSigningError.invalidPrivateKey
            }
            node.copy(from: mac.pointer + 32, length: 32, to: 32)
            input.wipe()
            mac.wipe()
        }
        let key = HashiBridgeSecretBytes(count: 32, label: "key")
        key.copy(from: node.pointer, length: 32)
        return key
    }

    /// The compressed (33 bytes) and uncompressed (65 bytes) public key of a 32-byte private key.
    static func publicKey(of privateKey: UnsafePointer<UInt8>) throws -> (compressed: Data, uncompressed: Data) {
        guard let context = secp256k1_context_create(contextSignVerify) else { throw EthereumSigningError.invalidPrivateKey }
        defer { secp256k1_context_destroy(context) }
        var point = secp256k1_pubkey()
        guard secp256k1_ec_pubkey_create(context, &point, privateKey) == 1 else { throw EthereumSigningError.invalidPrivateKey }
        return (try serialize(point, context: context, compressed: true), try serialize(point, context: context, compressed: false))
    }

    private static func serialize(_ point: secp256k1_pubkey, context: OpaquePointer, compressed: Bool) throws -> Data {
        var point = point
        var bytes = [UInt8](repeating: 0, count: compressed ? 33 : 65)
        var written = bytes.count
        guard secp256k1_ec_pubkey_serialize(context, &bytes, &written, &point, compressed ? compressedPoint : uncompressedPoint) == 1,
              written == bytes.count else {
            throw EthereumSigningError.invalidPrivateKey
        }
        return Data(bytes)
    }

    /// RFC 6979 recoverable ECDSA signature of a 32-byte hash (libsecp256k1's default nonce, as
    /// IrohaCrypto's `SECSigner`): r ‖ s and the recovery id, plus the public key it recovers to
    /// (uncompressed). The key is read where it is; nothing copies it.
    static func sign(hash: Data, privateKey: Data) throws -> (rs: Data, recovery: UInt8, recovered: Data) {
        guard hash.count == 32, privateKey.count == 32 else { throw EthereumSigningError.invalidPrivateKey }
        guard let context = secp256k1_context_create(contextSignVerify) else { throw EthereumSigningError.invalidPrivateKey }
        defer { secp256k1_context_destroy(context) }
        var signature = secp256k1_ecdsa_recoverable_signature()
        let signed: Int32 = hash.withUnsafeBytes { message in
            privateKey.withUnsafeBytes { key in
                secp256k1_ecdsa_sign_recoverable(context, &signature, message.bindMemory(to: UInt8.self).baseAddress!,
                                                 key.bindMemory(to: UInt8.self).baseAddress!, nil, nil)
            }
        }
        guard signed == 1 else { throw EthereumSigningError.invalidSignature }
        var compact = [UInt8](repeating: 0, count: 64)
        var recovery: Int32 = 0
        guard secp256k1_ecdsa_recoverable_signature_serialize_compact(context, &compact, &recovery, &signature) == 1,
              recovery >= 0, recovery <= 3 else {
            throw EthereumSigningError.invalidSignature
        }
        var point = secp256k1_pubkey()
        let recovered: Int32 = hash.withUnsafeBytes { message in
            secp256k1_ecdsa_recover(context, &point, &signature, message.bindMemory(to: UInt8.self).baseAddress!)
        }
        guard recovered == 1 else { throw EthereumSigningError.signatureDoesNotRecoverSigner }
        return (Data(compact), UInt8(recovery), try serialize(point, context: context, compressed: false))
    }
    /// The public key (uncompressed) whose key made the compact signature `rs` with recovery id `recovery` over
    /// `hash`. Public data only: it tells which account signed a saved transaction.
    static func recover(hash: Data, rs: Data, recovery: UInt8) throws -> Data {
        guard hash.count == 32, rs.count == 64, recovery <= 1 else { throw EthereumSigningError.invalidSignature }
        guard let context = secp256k1_context_create(contextSignVerify) else { throw EthereumSigningError.invalidSignature }
        defer { secp256k1_context_destroy(context) }
        var signature = secp256k1_ecdsa_recoverable_signature()
        let parsed: Int32 = [UInt8](rs).withUnsafeBufferPointer { compact in
            secp256k1_ecdsa_recoverable_signature_parse_compact(context, &signature, compact.baseAddress!, Int32(recovery))
        }
        guard parsed == 1 else { throw EthereumSigningError.invalidSignature }
        var point = secp256k1_pubkey()
        let recovered: Int32 = [UInt8](hash).withUnsafeBufferPointer { message in
            secp256k1_ecdsa_recover(context, &point, &signature, message.baseAddress!)
        }
        guard recovered == 1 else { throw EthereumSigningError.signatureDoesNotRecoverSigner }
        return try serialize(point, context: context, compressed: false)
    }
}
