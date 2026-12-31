// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import NexusTransferCodec

/// The Taira network that the TONSWAP bridge locks XOR and KUSD on. Only Connect uses it, with the wallet's Taira
/// account, and the wallet signs bridge transfers there and nothing else. Uranai, balances and payments stay on the
/// other network.
enum IrohaConnectBridgeLedger {
    static let node = "https://taira.sora.org:9445"

    /// The id of that network, `hash:<64 hex>#<4 hex>`. Nil until it is founded; links for it are refused until then.
    static let networkId: String? = nil
}

extension ConnectBridgeTransfer {
    var destination: String {
        switch target {
        case .ton: return "TON Testnet"
        case .solana: return "Solana Testnet"
        case .ethereum: return "Ethereum Sepolia Testnet"
        }
    }

    /// The recipient as wallets of that network write it.
    var recipientText: String {
        switch target {
        case .ton: return Self.tonAddress(recipient)
        case .solana: return Self.base58(recipient)
        case .ethereum: return (try? EthereumAddress(data: recipient))?.checksummed ?? ""
        }
    }

    /// Every value was decoded from the bytes that the wallet signs.
    var review: String {
        var lines = [
            "\(WalletUX.text("Amount")): \(amount) \(symbol)",
            "\(WalletUX.text("To network")): \(destination)",
            "\(WalletUX.text("Recipient")): \(recipientText)",
            "\(WalletUX.text("Maximum fee")): \(maximumFee) XOR",
        ]
        if isAboveFirstLimit {
            let notice = WalletUX.format("This is more than 1,000 %@. The bridge starts with that limit for one transfer and refuses more until the SORA Parliament raises it.", symbol)
            lines.append("\n\(WalletUX.text("Transfer limit")): \(notice)")
        }
        return lines.joined(separator: "\n")
    }

    /// The form of a wallet on a test network: not bounceable, workchain 0.
    private static func tonAddress(_ account: Data) -> String {
        let body = Data([0xD1, 0]) + account
        var crc: UInt16 = 0
        for byte in body {
            crc ^= UInt16(byte) << 8
            for _ in 0 ..< 8 { crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
        }
        return (body + Data([UInt8(crc >> 8), UInt8(crc & 0xFF)])).base64URLString
    }

    private static func base58(_ bytes: Data) -> String {
        let alphabet = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")
        var digits = [Int]()
        for byte in bytes {
            var carry = Int(byte)
            for index in digits.indices {
                carry += digits[index] * 256
                digits[index] = carry % 58
                carry /= 58
            }
            while carry > 0 {
                digits.append(carry % 58)
                carry /= 58
            }
        }
        return String(repeating: "1", count: bytes.prefix { $0 == 0 }.count) + String(digits.reversed().map { alphabet[$0] })
    }
}
