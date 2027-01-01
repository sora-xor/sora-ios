// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SSFUtils

/// What the app pins about HASHI (the SORA ⇄ Ethereum `ethBridge` pallet).
/// Values read from the chain must equal these before anything is signed.
enum HashiBridgeContract {
    static let networkId: UInt32 = 0
    static let ethereumChainId = BigUInt(1)
    static let palletName = "EthBridge"
    static let transferCallName = "transfer_to_sidechain"
    static let requestRegisteredEvent = "RequestRegistered"

    /// The pinned contracts, written in EIP-55 form. `EthereumAddress(pinned:)`
    /// checks the checksum like typed input and never traps: a bad pin reads as
    /// the zero address, which every contract check refuses, so nothing is
    /// signed. `HashiBridgeVectorTests` proves each text is its exact EIP-55 form.
    static let bridgeText = "0x313416870A4da6F12505a550B67bB73c8E21D5d3"
    static let valMasterText = "0xd1eEB2f30016FFfd746233Ee12c486E7Ca8eFeF1"
    static let legacyXorMasterText = "0xc08Edf13Be9b9cC584C5DA8004ce7E6Be63c1316"

    static let bridge = EthereumAddress(pinned: bridgeText)
    static let valMaster = EthereumAddress(pinned: valMasterText)
    /// Decommissioned: never called. Kept so tests can prove no claim targets it.
    static let legacyXorMaster = EthereumAddress(pinned: legacyXorMasterText)

    /// Every pinned address with the text it was written as.
    static var pinnedAddresses: [(text: String, address: EthereumAddress)] {
        [(bridgeText, bridge), (valMasterText, valMaster), (legacyXorMasterText, legacyXorMaster)]
    }

    /// SORA mainnet's genesis block. The node the bridge reads must be on this chain, whatever genesis the
    /// app's connection settings name: the bridge moves real Ethereum funds on that node's word.
    static let soraGenesisHash = "0x7e4e32d0feafd4f9c9414b0be86373f9a1efa904809b683453a9af6856d38ad5"

    static let ethereumEndpoints: [URL] = [
        "https://ethereum-rpc.publicnode.com",
        "https://1rpc.io/eth",
        "https://eth.drpc.org"
    ].compactMap(URL.init(string:))

    /// The operators' signer report: key `hashi_bridge_status` of the app's
    /// remote config. Mainnet data, so the production file in every build.
    static let operatorReportURL = URL(string: "https://config.polkaswap2.io/prod/mobile.json")
    static let operatorReportKey = "hashi_bridge_status"
    static let operatorReportMaximumAge: TimeInterval = 3600
    /// Without a valid report, a signer counts as working when its own SORA account signed something in the last
    /// 72,000 blocks (≈ 5 days). Measured on mainnet over 30 days to 2026-12-24: no signer was quiet over 62 hours.
    static let signerActivityBlocks = 72_000
    /// A queued request older than this (≈ 30 min) means the signers are not working.
    static let stalledRequestBlocks = 300
    /// The peers read Ethereum up to head − 30 blocks, so a deposit needs this many confirmations.
    static let depositConfirmations = 30
    /// A used nonce with no receipt of ours must stay so this many blocks before the
    /// send counts as replaced (an endpoint can serve the nonce before the receipt).
    static let replacementEvidenceBlocks = BigUInt(12)
    /// A broadcast the nodes refused is let go (signable again) only after this long, and then only on every
    /// answering endpoint's word that none of them holds it (`EthereumRPCClient.isHeldNowhere`).
    static let refusedReleaseSeconds: TimeInterval = 1800
    /// The runtime whose recovery rule the app implements (4.8.15).
    static let reviewedRecoverySpecVersion: UInt32 = 142

    /// Before runtime 142: present (any value) ⇒ the pallet refuses transfers.
    static let legacyRecoveryHaltKey = "0x3a736f72612d6e657875733a7265636f766572793a6272696467652d68616c743a7631"
    /// Guardians' halt. Present ⇒ peers stop signing.
    static let guardianHaltKey = "0x3a736f72612d6e657875733a6272696467652d68616c743a6c61746573743a7631"

    static let xorAssetId = "0x0200000000000000000000000000000000000000000000000000000000000000"
    static let valAssetId = "0x0200040000000000000000000000000000000000000000000000000000000000"
    static let tbcdAssetId = "0x02000a0000000000000000000000000000000000000000000000000000000000"

    /// Gas limits the web uses when an estimate is not available (shown estimates only).
    enum FallbackGas {
        static let mintTokensByPeers = BigUInt(211_000)
        static let receiveBySidechainAssetId = BigUInt(184_000)
        static let receiveByEthereumAssetAddressEth = BigUInt(155_000)
        static let receiveByEthereumAssetAddressToken = BigUInt(181_000)
        static let approve = BigUInt(45_000)
        static let sendERC20ToSidechain = BigUInt(53_000)
        static let sendEthToSidechain = BigUInt(26_093)
    }

    static func storagePrefix(_ item: String) -> Data {
        Data(palletName.utf8).twox128() + Data(item.utf8).twox128()
    }

    static func networkKey() -> Data {
        withUnsafeBytes(of: networkId.littleEndian) { Data($0) }.twox64Concat()
    }

    /// `ethBridge.requestStatuses(networkId, hash)`: Twox64Concat(u32) ‖ Identity(H256).
    static func requestStatusKey(requestHash: Data) -> Data {
        storagePrefix("RequestStatuses") + networkKey() + requestHash
    }

    static func requestSubmissionHeightKey(requestHash: Data) -> Data {
        storagePrefix("RequestSubmissionHeight") + networkKey() + requestHash
    }

    static func loadToIncomingRequestHashKey(ethereumTxHash: Data) -> Data {
        storagePrefix("LoadToIncomingRequestHash") + networkKey() + ethereumTxHash
    }

    static var bridgeStatusKey: Data { storagePrefix("BridgeStatuses") + networkKey() }
    static var bridgeContractAddressKey: Data { storagePrefix("BridgeContractAddress") + networkKey() }
    static var valMasterContractAddressKey: Data { storagePrefix("ValMasterContractAddress") }
    static var requestsQueueKey: Data { storagePrefix("RequestsQueue") + networkKey() }
    static var peersKey: Data { storagePrefix("Peers") + networkKey() }

    /// `System.Account(accountId)`; its value starts with the account's nonce (u32).
    static func systemAccountKey(accountId: Data) throws -> Data {
        Data("System".utf8).twox128() + Data("Account".utf8).twox128() + (try accountId.blake2b16()) + accountId
    }
    static var pendingPeerKey: Data { storagePrefix("PendingPeer") + networkKey() }
    static var denominatorKey: Data {
        Data("Denomination".utf8).twox128() + Data("Denominator".utf8).twox128()
    }

    /// `bridgeProxy.lockedAssets(GenericNetworkId::EVMLegacy(0), assetId)`:
    /// Blake2_128Concat of both keys.
    static func lockedAssetsKey(assetId: Data) throws -> Data {
        let network = Data([0x02]) + withUnsafeBytes(of: networkId.littleEndian) { Data($0) }
        return Data("BridgeProxy".utf8).twox128() + Data("LockedAssets".utf8).twox128()
            + (try network.blake2b16()) + network + (try assetId.blake2b16()) + assetId
    }

    /// `bridgeProxy.limitedAssets(assetId)`: Blake2_128Concat. Present and true ⇒ the asset is capped.
    static func limitedAssetKey(assetId: Data) throws -> Data {
        Data("BridgeProxy".utf8).twox128() + Data("LimitedAssets".utf8).twox128() + (try assetId.blake2b16()) + assetId
    }

    /// `bridgeProxy.transferLimit`: (max_amount u128, period_blocks u32); absent ⇒ the pallet's default.
    static var transferLimitKey: Data { Data("BridgeProxy".utf8).twox128() + Data("TransferLimit".utf8).twox128() }
    static var consumedTransferLimitKey: Data {
        Data("BridgeProxy".utf8).twox128() + Data("ConsumedTransferLimit".utf8).twox128()
    }
    /// The pallet's default cap: 50,000 reference units (18 decimals) per 600 blocks.
    static let defaultTransferLimit = BigUInt(50_000) * BigUInt(10).power(18)

    static func recoveryKey(_ name: String) -> String {
        "0x" + Data(":sora-nexus:recovery:\(name):v1".utf8).map { String(format: "%02x", $0) }.joined()
    }
}

enum HashiBridgeAssetKind: String, Codable, Equatable {
    case thischain = "Thischain"
    case sidechain = "Sidechain"
    case sidechainOwned = "SidechainOwned"

    /// Thischain and SidechainOwned: tokens SORA locks/unlocks; no dust rule.
    var isOwned: Bool { self != .sidechain }
}

enum HashiBridgeError: Error, Equatable {
    case paused
    case statusUnavailable
    case contractMismatch
    case rpcRejected
    case malformedResponse(String)
    case notRegistered
    case notBridgeable
    case noEthereumAccount
    case recipientMismatch
    case approvedRequestMismatch(String)
    case amountMismatch(expected: String, approved: String)
    case claimSelectionMismatch
    case claimWouldRevert(String?)
    case wrongEthereumChain
    case ethereumUnavailable
    case insufficientBalance
    /// The XOR balance does not cover the SORA network fee.
    case insufficientXorForFee
    case insufficientEthForGas
    /// The token allowance for the bridge is lower than it was when the deposit was prepared.
    case allowanceChanged
    /// The bridge's cap for limited assets (XOR, VAL, DAI, ETH) is used up for now.
    case transferLimitReached
    case amountHasExcessDigits
    case amountNotRepresentable
    case invalidAmount
    case invalidRecipient
    case recipientIsContract
    case notEnoughLockedLiquidity
    case bridgeLacksTokens
    case tokenNotAccepted
    case dryRunFailed(String)
    case soraExtrinsicFailed(String)
    case notIncluded
    case nonceInUse
    /// The node may already hold a transfer with this hash: it is never sent twice.
    case duplicateTransfer
    /// The Ethereum step now needs more gas than the owner saw: it must be confirmed again.
    case costChanged
    /// A transfer the app signed but did not send may still enter a block: no other starts until it cannot.
    case withheldTransferPending
    /// The wallet's SORA key is behind a password in its derivation path; the Ethereum key would not be.
    case passwordWallet
    /// The payout is on Ethereum in a block that is not final yet: nothing is signed, and it is not "received" yet.
    case payoutNotFinal
    /// The bridge froze the request, or marked it broken: it cannot be received until that is lifted.
    case requestOnHold(broken: Bool)
    /// The amount has a separator that can be read two ways ("1,234"): it is not guessed.
    case ambiguousAmount
    case cancelled
}

struct HashiBridgeRegisteredAsset: Codable, Equatable {
    let assetId: String
    let kind: HashiBridgeAssetKind
    let soraPrecision: Int
    /// From the registry for Sidechain and SidechainOwned rows; Thischain
    /// tokens come from `Bridge._sidechainTokens(assetId)`.
    let registryToken: EthereumAddress?
    let registryDecimals: Int?

    var isNativeEther: Bool { kind == .sidechain && registryToken?.isZero == true }
    var isVal: Bool { assetId.lowercased() == HashiBridgeContract.valAssetId }
}

/// A registered asset with its ERC-20 resolved.
struct HashiBridgeToken: Codable, Equatable {
    let asset: HashiBridgeRegisteredAsset
    let token: EthereumAddress
    let ethDecimals: Int

    var assetId: String { asset.assetId }
    var kind: HashiBridgeAssetKind { asset.kind }
    var isNativeEther: Bool { asset.isNativeEther }
}

enum HashiBridgeRequestStatus: String, Codable, Equatable {
    case pending = "Pending"
    case frozen = "Frozen"
    case approvalsReady = "ApprovalsReady"
    case failed = "Failed"
    case done = "Done"
    case broken = "Broken"

    /// `ethBridge.requestStatuses` value: the enum discriminant first. Nil for no entry.
    static func decodeStorage(_ hex: String?) throws -> HashiBridgeRequestStatus? {
        try decodeState(hex)?.status
    }

    /// The status with the errors `Failed(e)` and `Broken(e1, e2)` carry, named.
    static func decodeState(_ hex: String?, moduleName: HashiBridgeDispatchError.ModuleName = { _ in nil },
                            moduleError: HashiBridgeDispatchError.ModuleError = { _, _ in nil }) throws -> HashiBridgeRequestState? {
        guard let hex else { return nil }
        let bytes = [UInt8](try EthereumHex.data(hex))
        guard let index = bytes.first else { throw HashiBridgeError.malformedResponse("requestStatuses") }
        let all: [HashiBridgeRequestStatus] = [.pending, .frozen, .approvalsReady, .failed, .done, .broken]
        guard Int(index) < all.count else { throw HashiBridgeError.malformedResponse("requestStatuses") }
        let status = all[Int(index)]
        var errors: [String] = []
        var offset = 1
        let expected = status == .failed ? 1 : status == .broken ? 2 : 0
        for _ in 0 ..< expected {
            // An error this build cannot read does not hide the status itself.
            guard let error = try? HashiBridgeDispatchError.decode(Array(bytes.dropFirst(offset)), moduleName: moduleName,
                                                                   moduleError: moduleError) else { break }
            errors.append(error.name)
            offset += error.length
        }
        // Payload-free variants are exactly one byte.
        if expected == 0, bytes.count != 1 { throw HashiBridgeError.malformedResponse("requestStatuses") }
        return HashiBridgeRequestState(status: status, errors: errors)
    }

    /// The status as the bridge RPCs write it: `"Done"`, or `{"Failed": …}`.
    static func parseRPC(_ json: JSON) throws -> HashiBridgeRequestStatus {
        let name: String?
        if let text = json.stringValue {
            name = text
        } else if let dict = json.dictValue, dict.count == 1 {
            name = dict.keys.first
        } else {
            name = nil
        }
        guard let name else { throw HashiBridgeError.malformedResponse("status") }
        let capitalized = name.prefix(1).uppercased() + name.dropFirst()
        guard let status = HashiBridgeRequestStatus(rawValue: capitalized) else {
            throw HashiBridgeError.malformedResponse("status")
        }
        return status
    }
}

/// A request's status and, for Failed and Broken, the chain's errors by name.
struct HashiBridgeRequestState: Equatable {
    let status: HashiBridgeRequestStatus
    var errors: [String] = []
}

/// One `ethBridge_getApprovedRequests` row of an outgoing transfer: the
/// claim's arguments, verbatim, and the peers' signatures.
struct HashiBridgeApprovedRequest: Equatable {
    enum Currency: Equatable {
        case assetId(Data)
        case tokenAddress(EthereumAddress)
    }

    struct PeerSignature: Equatable {
        let rValue: Data
        let sValue: Data
        /// As the RPC gives it: 0/1 (recovery id) or 27/28.
        let vValue: UInt8

        /// The contract's ecrecover takes 27/28: 0/1 ⇒ +27, 27/28 kept.
        var contractV: UInt8 { vValue < 27 ? vValue + 27 : vValue }
    }

    let currency: Currency
    let amount: BigUInt
    let to: EthereumAddress
    let from: EthereumAddress
    let txHash: Data
    let networkId: BigUInt
    let signatures: [PeerSignature]
}

/// One `ethBridge_getRequests` row.
struct HashiBridgeRequestRow: Equatable {
    let isIncoming: Bool
    let status: HashiBridgeRequestStatus
}

/// An outgoing transfer as the bridge registered it (`ethBridge_getRequests`).
struct HashiBridgeOutgoingRequest: Equatable {
    let hash: Data
    /// The SORA account (SS58).
    let from: String
    let to: EthereumAddress
    let assetId: String
    /// SORA base units.
    let amount: BigUInt
    /// The SORA block and extrinsic index that registered it.
    let blockNumber: Int?
    let extrinsicIndex: Int?
    let status: HashiBridgeRequestStatus
}

/// The operators' signer report (same shape as their bridge-status.json).
struct HashiBridgeSignerReport: Codable, Equatable {
    let reportedAt: String
    let activeSigners: Int
    let registeredPeers: Int
    let requiredSignatures: Int
}

/// How many transactions a bridge signer's own SORA account had made some days ago, and has made now. Only the
/// signer's node holds that key, and it signs with it for every deposit and withdrawal it handles.
struct HashiBridgeSignerActivity: Equatable {
    let nonceBefore: UInt32
    let nonceNow: UInt32

    var hasSigned: Bool { nonceNow > nonceBefore }
}

struct HashiBridgeAvailability: Equatable {
    enum Reason: String, Equatable, CaseIterable {
        /// spec ≥ 142: recovery storage is not a consistent completed recovery.
        case recoveryIncomplete
        /// spec < 142: the legacy latch is present.
        case legacyHalt
        case guardianHalt
        case bridgeNotInitialized
        case stalledRequest
        /// The operators' report is missing, stale, from the future or does not match the chain, and too few
        /// signers were seen signing on SORA lately.
        case signersUnverified
        case signersDown
    }

    let reasons: [Reason]
    var allowsNewTransfers: Bool { reasons.isEmpty }

    static let open = HashiBridgeAvailability(reasons: [])
}
