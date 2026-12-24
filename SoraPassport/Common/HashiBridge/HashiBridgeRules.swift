// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SSFCrypto
import SSFUtils

// The pure rules of the bridge: what the RPCs return, when the bridge takes
// new transfers, which contract a claim calls with which arguments, exact
// amounts, approvals, fees, dry runs and receipt logs. No network, no keys.

enum HashiBridgeParser {
    static func okPayload(_ json: JSON, method: String) throws -> JSON {
        if json["Err"] != nil || json["err"] != nil { throw HashiBridgeError.rpcRejected }
        guard let payload = json["Ok"] ?? json["ok"] else { throw HashiBridgeError.malformedResponse(method) }
        return payload
    }

    static func integer(_ json: JSON?) -> Int? {
        if let value = json?.unsignedIntValue { return Int(exactly: value) }
        if let value = json?.signedIntValue { return Int(exactly: value) }
        if let text = json?.stringValue { return Int(text) }
        return nil
    }

    static func hash32(_ json: JSON?) throws -> Data {
        if let text = json?.stringValue { return try EthereumHex.data(text, length: 32) }
        if let bytes = try? byteArray(json), bytes.count == 32 { return bytes }
        throw HashiBridgeError.malformedResponse("hash")
    }

    /// A JSON array of byte values (numbers or numeric strings).
    static func byteArray(_ json: JSON?) throws -> Data {
        guard let items = json?.arrayValue else { throw HashiBridgeError.malformedResponse("bytes") }
        var result = Data(capacity: items.count)
        for item in items {
            guard let value = integer(item), (0 ... 255).contains(value) else {
                throw HashiBridgeError.malformedResponse("bytes")
            }
            result.append(UInt8(value))
        }
        return result
    }

    static func bytes32(_ json: JSON?) throws -> Data {
        if let text = json?.stringValue { return try EthereumHex.data(text, length: 32) }
        let bytes = try byteArray(json)
        guard bytes.count == 32 else { throw HashiBridgeError.malformedResponse("bytes32") }
        return bytes
    }

    static func unsigned(_ json: JSON?) throws -> BigUInt {
        if let value = json?.unsignedIntValue { return BigUInt(value) }
        guard let text = json?.stringValue else { throw HashiBridgeError.malformedResponse("integer") }
        if text.hasPrefix("0x") || text.hasPrefix("0X") { return try EthereumHex.parseQuantity(text) }
        guard !text.isEmpty, text.allSatisfy(\.isASCIIDigit), let value = BigUInt(text) else {
            throw HashiBridgeError.malformedResponse("integer")
        }
        return value
    }

    /// `ethBridge_getRegisteredAssets([0])`.
    static func registeredAssets(_ json: JSON) throws -> [HashiBridgeRegisteredAsset] {
        let rows = try okPayload(json, method: "getRegisteredAssets")
        guard let list = rows.arrayValue else { throw HashiBridgeError.malformedResponse("getRegisteredAssets") }
        return try list.map(registeredAsset)
    }

    private static func registeredAsset(_ row: JSON) throws -> HashiBridgeRegisteredAsset {
        guard let fields = row.arrayValue, fields.count == 3,
              let kindText = fields[0].stringValue,
              let kind = HashiBridgeAssetKind(rawValue: kindText.prefix(1).uppercased() + kindText.dropFirst()),
              let soraPart = fields[1].arrayValue, soraPart.count == 2,
              let assetText = soraPart[0].stringValue,
              let precision = integer(soraPart[1]), (0 ... 38).contains(precision) else {
            throw HashiBridgeError.malformedResponse("getRegisteredAssets")
        }
        let assetId = EthereumHex.string(try EthereumHex.data(assetText, length: 32))
        var token: EthereumAddress?
        var decimals: Int?
        if let external = fields[2].arrayValue {
            guard external.count == 2, let tokenText = external[0].stringValue,
                  let parsedDecimals = integer(external[1]), (0 ... 77).contains(parsedDecimals) else {
                throw HashiBridgeError.malformedResponse("getRegisteredAssets")
            }
            token = try EthereumAddress(string: tokenText)
            decimals = parsedDecimals
        } else if !fields[2].isNull {
            throw HashiBridgeError.malformedResponse("getRegisteredAssets")
        }
        if kind != .thischain, token == nil { throw HashiBridgeError.malformedResponse("getRegisteredAssets") }
        return HashiBridgeRegisteredAsset(assetId: assetId, kind: kind, soraPrecision: precision,
                                          registryToken: token, registryDecimals: decimals)
    }

    /// `ethBridge_getApprovedRequests([[hash], 0])`. r and s are JSON byte
    /// arrays; v is 0/1 (or 27/28); anything else is rejected.
    static func approvedRequests(_ json: JSON) throws -> [HashiBridgeApprovedRequest] {
        let rows = try okPayload(json, method: "getApprovedRequests")
        guard let list = rows.arrayValue else { throw HashiBridgeError.malformedResponse("getApprovedRequests") }
        return try list.map(approvedRequest)
    }

    private static func approvedRequest(_ row: JSON) throws -> HashiBridgeApprovedRequest {
        guard let pair = row.arrayValue, pair.count == 2,
              let request = pair[0].dictValue, request.count == 1,
              let transfer = request["Transfer"]?.dictValue,
              let approvals = pair[1].arrayValue, !approvals.isEmpty else {
            throw HashiBridgeError.malformedResponse("getApprovedRequests")
        }
        guard let currencyField = (transfer["currency_id"] ?? transfer["currencyId"])?.dictValue,
              currencyField.count == 1 else {
            throw HashiBridgeError.malformedResponse("currency_id")
        }
        let currency: HashiBridgeApprovedRequest.Currency
        if let assetId = currencyField["AssetId"] {
            currency = .assetId(try hash32(assetId))
        } else if let token = currencyField["TokenAddress"]?.stringValue {
            currency = .tokenAddress(try EthereumAddress(string: token))
        } else {
            throw HashiBridgeError.malformedResponse("currency_id")
        }
        guard let toText = transfer["to"]?.stringValue, let fromText = transfer["from"]?.stringValue else {
            throw HashiBridgeError.malformedResponse("transfer")
        }
        let signatures = try approvals.map { approval -> HashiBridgeApprovedRequest.PeerSignature in
            guard let vValue = integer(approval["v"]), [0, 1, 27, 28].contains(vValue) else {
                throw HashiBridgeError.malformedResponse("v")
            }
            return .init(rValue: try bytes32(approval["r"]), sValue: try bytes32(approval["s"]), vValue: UInt8(vValue))
        }
        // The network must be stated, not assumed.
        guard let networkField = transfer["network_id"] ?? transfer["networkId"] else {
            throw HashiBridgeError.malformedResponse("network_id")
        }
        let networkId: BigUInt
        if let number = integer(networkField) {
            guard number >= 0 else { throw HashiBridgeError.malformedResponse("network_id") }
            networkId = BigUInt(number)
        } else {
            networkId = BigUInt(try hash32(networkField))
        }
        return HashiBridgeApprovedRequest(
            currency: currency,
            amount: try unsigned(transfer["amount"]),
            to: try EthereumAddress(string: toText),
            from: try EthereumAddress(string: fromText),
            txHash: try hash32(transfer["tx_hash"] ?? transfer["txHash"]),
            networkId: networkId,
            signatures: signatures
        )
    }

    /// `ethBridge_getAccountRequests([account, null])`: `[[networkId, hash]]`; the hashes on network 0, oldest first.
    static func accountRequests(_ json: JSON) throws -> [Data] {
        let rows = try okPayload(json, method: "getAccountRequests")
        guard let list = rows.arrayValue else { throw HashiBridgeError.malformedResponse("getAccountRequests") }
        return try list.compactMap { row in
            guard let pair = row.arrayValue, pair.count == 2, let network = integer(pair[0]) else {
                throw HashiBridgeError.malformedResponse("getAccountRequests")
            }
            return network == Int(HashiBridgeContract.networkId) ? try hash32(pair[1]) : nil
        }
    }

    /// The outgoing transfers among `ethBridge_getRequests` rows:
    /// `[[{"Outgoing": [{"Transfer": {from, to, asset_id, amount, network_id, timepoint}}, hash]}, status]]`.
    /// Rows of any other kind are skipped.
    static func outgoingTransfers(_ json: JSON) throws -> [HashiBridgeOutgoingRequest] {
        let rows = try okPayload(json, method: "getRequests")
        guard let list = rows.arrayValue else { throw HashiBridgeError.malformedResponse("getRequests") }
        return try list.compactMap { row in
            guard let pair = row.arrayValue, pair.count == 2 else { throw HashiBridgeError.malformedResponse("getRequests") }
            guard let outgoing = pair[0]["Outgoing"]?.arrayValue, outgoing.count == 2,
                  let transfer = outgoing[0]["Transfer"]?.dictValue else { return nil }
            guard let from = transfer["from"]?.stringValue, let to = transfer["to"]?.stringValue,
                  let network = integer(transfer["network_id"] ?? transfer["networkId"]),
                  network == Int(HashiBridgeContract.networkId) else {
                throw HashiBridgeError.malformedResponse("getRequests")
            }
            let timepoint = transfer["timepoint"]
            return HashiBridgeOutgoingRequest(
                hash: try hash32(outgoing[1]), from: from, to: try EthereumAddress(string: to),
                assetId: EthereumHex.string(try hash32(transfer["asset_id"] ?? transfer["assetId"])),
                amount: try unsigned(transfer["amount"]),
                blockNumber: integer(timepoint?["height"]?["Thischain"] ?? timepoint?["height"]?["thischain"]),
                extrinsicIndex: integer(timepoint?["index"]), status: try HashiBridgeRequestStatus.parseRPC(pair[1]))
        }
    }

    /// `ethBridge_getRequests([[hash], 0, true])`: `[[request, status]]`.
    static func requests(_ json: JSON) throws -> [HashiBridgeRequestRow] {
        let rows = try okPayload(json, method: "getRequests")
        guard let list = rows.arrayValue else { throw HashiBridgeError.malformedResponse("getRequests") }
        return try list.map { row in
            guard let pair = row.arrayValue, pair.count == 2, let request = pair[0].dictValue, request.count == 1,
                  let direction = request.keys.first else {
                throw HashiBridgeError.malformedResponse("getRequests")
            }
            return HashiBridgeRequestRow(isIncoming: direction == "Incoming", status: try HashiBridgeRequestStatus.parseRPC(pair[1]))
        }
    }
}

/// SCALE pieces the availability reads need.
enum HashiBridgeScale {
    /// A compact-prefixed vector of fixed-size items; returns the item count.
    static func vectorCount(_ data: Data, itemSize: Int) throws -> Int {
        let (count, offset) = try compact(data)
        guard data.count == offset + count * itemSize else { throw HashiBridgeError.malformedResponse("vector") }
        return count
    }

    static func vectorItems(_ data: Data, itemSize: Int) throws -> [Data] {
        let count = try vectorCount(data, itemSize: itemSize)
        let (_, offset) = try compact(data)
        return (0 ..< count).map { index in
            let start = data.startIndex + offset + index * itemSize
            return Data(data[start ..< start + itemSize])
        }
    }

    static func compact(_ data: Data) throws -> (value: Int, length: Int) {
        guard let first = data.first else { throw HashiBridgeError.malformedResponse("compact") }
        let bytes = [UInt8](data.prefix(5))
        switch first & 0b11 {
        case 0: return (Int(first >> 2), 1)
        case 1:
            guard bytes.count >= 2 else { throw HashiBridgeError.malformedResponse("compact") }
            return ((Int(bytes[0]) | Int(bytes[1]) << 8) >> 2, 2)
        case 2:
            guard bytes.count >= 4 else { throw HashiBridgeError.malformedResponse("compact") }
            let value = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
            return (value >> 2, 4)
        default:
            throw HashiBridgeError.malformedResponse("compact")
        }
    }

    static func u32(_ data: Data) throws -> UInt32 {
        guard data.count == 4 else { throw HashiBridgeError.malformedResponse("u32") }
        return data.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) }
    }

    static func u128(_ data: Data) throws -> BigUInt {
        guard data.count == 16 else { throw HashiBridgeError.malformedResponse("u128") }
        return BigUInt(Data(data.reversed()))
    }
}

/// `completion_with` of sora2-network 4.8.15
/// (vendor/sora2-common/pallets/types/src/recovery/lifecycle.rs): no recovery
/// keys, or a consistent completed recovery. Transient keys count as present
/// even when empty.
enum HashiBridgeRecoveryRule {
    static let durableKeys = ["policy", "status", "active-policy", "branch-anchor", "terminal-audit", "incoming-audit-pending"]
    static let transientKeys = ["bridge-inbound-context", "incoming-active", "incoming-failed", "hashi-resolution"]
    static var allKeys: [String] { durableKeys + transientKeys }

    enum Outcome: Equatable {
        case noRecovery
        case complete(chunks: UInt32)
        case incomplete
    }

    static func evaluate(_ read: (String) -> Data?) -> Outcome {
        let policy = read("policy")
        let status = read("status")
        if policy == nil {
            let others = ["active-policy", "branch-anchor", "terminal-audit", "incoming-audit-pending"] + transientKeys
            return status != nil || others.contains { read($0) != nil } ? .incomplete : .noRecovery
        }
        guard let policy, isHash(policy), let status, status.count == 50 else { return .incomplete }
        let bytes = [UInt8](status)
        let version = UInt32(bytes[0]) | UInt32(bytes[1]) << 8 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 24
        let statusPolicy = Data(bytes[4 ..< 36])
        let phase = bytes[36]
        let chunks = UInt32(bytes[37]) | UInt32(bytes[38]) << 8 | UInt32(bytes[39]) << 16 | UInt32(bytes[40]) << 24
        let failureTag = bytes[49]
        guard version == 1, isHash(statusPolicy), failureTag == 0, phase == 4, statusPolicy == policy else { return .incomplete }
        guard let activePolicy = read("active-policy"), isHash(activePolicy),
              let anchor = read("branch-anchor"), isHash(anchor) else { return .incomplete }
        guard read("incoming-audit-pending") == Data([0, 0, 0, 0]), !transientKeys.contains(where: { read($0) != nil }) else {
            return .incomplete
        }
        guard let terminal = read("terminal-audit"), terminal.count == 68 else { return .incomplete }
        let terminalBytes = [UInt8](terminal)
        let active = Data(terminalBytes[0 ..< 32])
        let audit = Data(terminalBytes[32 ..< 64])
        let terminalChunks = UInt32(terminalBytes[64]) | UInt32(terminalBytes[65]) << 8
            | UInt32(terminalBytes[66]) << 16 | UInt32(terminalBytes[67]) << 24
        guard active == activePolicy, !audit.allSatisfy({ $0 == 0 }), terminalChunks == chunks else { return .incomplete }
        return .complete(chunks: chunks)
    }

    private static func isHash(_ value: Data) -> Bool {
        value.count == 32 && !value.allSatisfy { $0 == 0 }
    }
}

enum HashiBridgeSignerReportRule {
    static func requiredSignatures(peers: Int, pendingPeer: Bool) -> Int {
        peers - (peers - 1) / 3 + (pendingPeer ? 1 : 0)
    }

    /// Nil when the report proves the signers can approve; otherwise why not.
    static func verdict(report: HashiBridgeSignerReport?, peers: Int, pendingPeer: Bool, now: Date) -> HashiBridgeAvailability.Reason? {
        guard let report, peers > 0 else { return .signersUnverified }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard report.reportedAt.hasSuffix("Z"),
              let reportedAt = formatter.date(from: report.reportedAt) ?? fractional.date(from: report.reportedAt) else {
            return .signersUnverified
        }
        let age = now.timeIntervalSince(reportedAt)
        guard age >= 0, age <= HashiBridgeContract.operatorReportMaximumAge,
              report.registeredPeers == peers,
              report.requiredSignatures == requiredSignatures(peers: peers, pendingPeer: pendingPeer) else {
            return .signersUnverified
        }
        return report.activeSigners >= report.requiredSignatures ? nil : .signersDown
    }

    /// Whether the signers can approve: a valid report decides, either way. Without one, the chain itself does:
    /// as many signers as an approval needs must have signed on SORA lately. Unread activity proves nothing.
    static func verdict(report: HashiBridgeSignerReport?, activity: [HashiBridgeSignerActivity], peers: Int,
                        pendingPeer: Bool, now: Date) -> HashiBridgeAvailability.Reason? {
        let reported = verdict(report: report, peers: peers, pendingPeer: pendingPeer, now: now)
        guard reported == .signersUnverified, peers > 0, activity.count == peers,
              activity.filter(\.hasSigned).count >= requiredSignatures(peers: peers, pendingPeer: pendingPeer) else {
            return reported
        }
        return nil
    }

    /// The report inside the remote config, or nil when the key is absent.
    static func parse(configJSON data: Data) throws -> HashiBridgeSignerReport? {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw HashiBridgeError.malformedResponse("config")
        }
        // Only an object can be a report; anything else (null, a string) is "no report".
        guard let value = object[HashiBridgeContract.operatorReportKey] as? [String: Any],
              JSONSerialization.isValidJSONObject(value) else { return nil }
        let encoded = try JSONSerialization.data(withJSONObject: value)
        return try? JSONDecoder().decode(HashiBridgeSignerReport.self, from: encoded)
    }
}

struct HashiBridgeAvailabilityInputs {
    let specVersion: UInt32
    /// The ten `:sora-nexus:recovery:<k>:v1` values by `<k>` (absent keys missing).
    let recovery: [String: Data]
    let legacyHalt: Data?
    let guardianHalt: Data?
    let bridgeStatus: Data?
    let finalizedBlock: Int
    /// Submission height per queued request; nil where it could not be found.
    let queuedSubmissionHeights: [Int?]
    let peers: Int
    let pendingPeer: Bool
    let report: HashiBridgeSignerReport?
    let now: Date
    /// One entry per registered signer, or empty when the node could not say.
    var signerActivity: [HashiBridgeSignerActivity] = []
}

enum HashiBridgeAvailabilityRule {
    /// New transfers need all five: consensus admission, no guardian halt,
    /// bridge Initialized, no stalled request, working signers (the operators'
    /// report, else their own activity on SORA). A failed
    /// read never reaches here: the caller treats it as "cannot continue".
    static func evaluate(_ inputs: HashiBridgeAvailabilityInputs) -> HashiBridgeAvailability {
        var reasons: [HashiBridgeAvailability.Reason] = []
        if inputs.specVersion < HashiBridgeContract.reviewedRecoverySpecVersion {
            if inputs.legacyHalt != nil { reasons.append(.legacyHalt) }
        } else if HashiBridgeRecoveryRule.evaluate({ inputs.recovery[$0] }) == .incomplete {
            reasons.append(.recoveryIncomplete)
        }
        if inputs.guardianHalt != nil { reasons.append(.guardianHalt) }
        if inputs.bridgeStatus != Data([0]) { reasons.append(.bridgeNotInitialized) }
        if inputs.queuedSubmissionHeights.contains(where: { height in
            guard let height else { return true }
            return inputs.finalizedBlock - height > HashiBridgeContract.stalledRequestBlocks
        }) {
            reasons.append(.stalledRequest)
        }
        if let verdict = HashiBridgeSignerReportRule.verdict(report: inputs.report, activity: inputs.signerActivity,
                                                            peers: inputs.peers, pendingPeer: inputs.pendingPeer, now: inputs.now) {
            reasons.append(verdict)
        }
        return HashiBridgeAvailability(reasons: reasons)
    }

    /// The connected chain's genesis hash must be SORA mainnet's.
    static func verifyGenesis(_ hash: String?, expected: String = HashiBridgeContract.soraGenesisHash) throws {
        func bare(_ text: String) -> String {
            let lower = text.lowercased()
            return lower.hasPrefix("0x") ? String(lower.dropFirst(2)) : lower
        }
        guard let hash, bare(hash).count == 64, bare(hash) == bare(expected) else { throw HashiBridgeError.contractMismatch }
    }

    /// The contract addresses on SORA must be the pinned ones.
    static func verifyContractPins(bridgeContract: String?, valMasterContract: String?) throws {
        guard let bridgeContract, let valMasterContract,
              let bridge = try? EthereumAddress(data: EthereumHex.data(bridgeContract, length: 20)),
              let valMaster = try? EthereumAddress(data: EthereumHex.data(valMasterContract, length: 20)),
              !bridge.isZero, !valMaster.isZero,
              bridge == HashiBridgeContract.bridge, valMaster == HashiBridgeContract.valMaster else {
            throw HashiBridgeError.contractMismatch
        }
    }
}

enum HashiBridgeClaimRule {
    enum Method: String, Equatable {
        case receiveByEthereumAssetAddress
        case receiveBySidechainAssetId
        case mintTokensByPeers
    }

    struct Plan: Equatable {
        let contract: EthereumAddress
        let method: Method
        let calldata: Data
        let fallbackGas: BigUInt
    }

    /// What a saved outgoing transfer expects of its approved request.
    struct Expectation: Equatable {
        let requestHash: Data
        let assetId: Data
        let registeredToken: EthereumAddress?
        let ethereumAmount: BigUInt
        let recipient: EthereumAddress
    }

    /// Binds the approved request to the saved transfer, then picks the call:
    /// VAL (by asset id) ⇒ VAL master `mintTokensByPeers` (from last); another
    /// TokenAddress ⇒ Bridge `receiveByEthereumAssetAddress`; AssetId ⇒ Bridge
    /// `receiveBySidechainAssetId`. Amount, to, from, txHash, r, s verbatim; v as `contractV`.
    static func plan(for request: HashiBridgeApprovedRequest, expecting expected: Expectation) throws -> Plan {
        guard request.txHash == expected.requestHash else { throw HashiBridgeError.approvedRequestMismatch("txHash") }
        guard request.networkId == BigUInt(HashiBridgeContract.networkId) else {
            throw HashiBridgeError.approvedRequestMismatch("network")
        }
        guard !expected.recipient.isZero, !request.to.isZero else { throw HashiBridgeError.invalidRecipient }
        guard request.to == expected.recipient else { throw HashiBridgeError.recipientMismatch }
        guard request.amount == expected.ethereumAmount else {
            throw HashiBridgeError.amountMismatch(expected: String(expected.ethereumAmount), approved: String(request.amount))
        }
        let vValues = request.signatures.map(\.contractV)
        let rValues = request.signatures.map(\.rValue)
        let sValues = request.signatures.map(\.sValue)
        let isVal = EthereumHex.string(expected.assetId) == HashiBridgeContract.valAssetId
        switch request.currency {
        case let .tokenAddress(token):
            guard token == expected.registeredToken else { throw HashiBridgeError.approvedRequestMismatch("token") }
            if isVal {
                let data = try EthereumABI.encodeCall(HashiBridgeABI.mintTokensByPeers, [
                    .address(token), .uint(request.amount), .address(request.to), .bytes32(request.txHash),
                    .uint8Array(vValues), .bytes32Array(rValues), .bytes32Array(sValues), .address(request.from)
                ])
                return Plan(contract: HashiBridgeContract.valMaster, method: .mintTokensByPeers, calldata: data,
                            fallbackGas: HashiBridgeContract.FallbackGas.mintTokensByPeers)
            }
            let data = try EthereumABI.encodeCall(HashiBridgeABI.receiveByEthereumAssetAddress, [
                .address(token), .uint(request.amount), .address(request.to), .address(request.from),
                .bytes32(request.txHash), .uint8Array(vValues), .bytes32Array(rValues), .bytes32Array(sValues)
            ])
            let gas = token.isZero ? HashiBridgeContract.FallbackGas.receiveByEthereumAssetAddressEth
                : HashiBridgeContract.FallbackGas.receiveByEthereumAssetAddressToken
            return Plan(contract: HashiBridgeContract.bridge, method: .receiveByEthereumAssetAddress, calldata: data, fallbackGas: gas)
        case let .assetId(assetId):
            guard assetId == expected.assetId, !isVal else { throw HashiBridgeError.approvedRequestMismatch("asset") }
            let data = try EthereumABI.encodeCall(HashiBridgeABI.receiveBySidechainAssetId, [
                .bytes32(assetId), .uint(request.amount), .address(request.to), .address(request.from),
                .bytes32(request.txHash), .uint8Array(vValues), .bytes32Array(rValues), .bytes32Array(sValues)
            ])
            return Plan(contract: HashiBridgeContract.bridge, method: .receiveBySidechainAssetId, calldata: data,
                        fallbackGas: HashiBridgeContract.FallbackGas.receiveBySidechainAssetId)
        }
    }

    static func fallbackGas(asset: HashiBridgeRegisteredAsset) -> BigUInt {
        if asset.isVal { return HashiBridgeContract.FallbackGas.mintTokensByPeers }
        switch asset.kind {
        case .thischain: return HashiBridgeContract.FallbackGas.receiveBySidechainAssetId
        case .sidechain, .sidechainOwned:
            return asset.isNativeEther ? HashiBridgeContract.FallbackGas.receiveByEthereumAssetAddressEth
                : HashiBridgeContract.FallbackGas.receiveByEthereumAssetAddressToken
        }
    }

    static func claimContract(asset: HashiBridgeRegisteredAsset) -> EthereumAddress {
        asset.isVal ? HashiBridgeContract.valMaster : HashiBridgeContract.bridge
    }
}

enum HashiBridgeApprovalRule {
    /// Exact-amount approvals: none when the allowance covers the amount;
    /// `approve(amount)` from zero; `approve(0)` first when a non-zero
    /// allowance is too small (USDT reverts on non-zero to non-zero).
    static func approvals(currentAllowance: BigUInt, amount: BigUInt) -> [BigUInt] {
        if currentAllowance >= amount { return [] }
        if currentAllowance.isZero { return [amount] }
        return [BigUInt(0), amount]
    }
}

enum HashiBridgeAmountRule {
    static func pow10(_ exponent: Int) -> BigUInt { BigUInt(10).power(max(0, exponent)) }

    /// The pallet's balances are u128.
    static let u128Max = (BigUInt(1) << 128) - 1
    static let u256Max = (BigUInt(1) << 256) - 1

    /// The pallet's bridge denomination factor: TBCD carries the Denomination
    /// pallet's denominator (10^38 on mainnet); XOR's Thischain registration
    /// carries 1 (the legacy Ethereum XOR is decommissioned); others 1.
    static func denominationFactor(assetId: String, denominator: BigUInt) -> BigUInt {
        assetId.lowercased() == HashiBridgeContract.tbcdAssetId ? max(denominator, 1) : 1
    }

    /// Fraction digits the amount field takes for an outgoing transfer:
    /// assets with a registered Ethereum token (Sidechain, SidechainOwned)
    /// stop at the Ethereum decimals. The pallet converts their precision:
    /// Sidechain fails with `NonZeroDust`; SidechainOwned drops the digits
    /// below, which SORA still debits (see `ethereumAmount`).
    static func outgoingDecimals(kind: HashiBridgeAssetKind, soraPrecision: Int, ethDecimals: Int) -> Int {
        kind == .thischain ? soraPrecision : min(soraPrecision, ethDecimals)
    }

    /// Rejects (never truncates) a SORA amount with digits below the Ethereum decimals.
    static func validateOutgoing(_ amount: BigUInt, kind: HashiBridgeAssetKind, soraPrecision: Int, ethDecimals: Int) throws {
        guard !amount.isZero else { throw HashiBridgeError.invalidAmount }
        guard amount <= u128Max else { throw HashiBridgeError.amountNotRepresentable }
        guard kind != .thischain, soraPrecision > ethDecimals else { return }
        guard (amount % pow10(soraPrecision - ethDecimals)).isZero else { throw HashiBridgeError.amountHasExcessDigits }
    }

    /// What the approved request will carry, in the token's base units: the
    /// pallet converts precision for assets with a registered token (Sidechain,
    /// SidechainOwned), then multiplies by the denomination factor.
    static func ethereumAmount(soraAmount: BigUInt, kind: HashiBridgeAssetKind, soraPrecision: Int,
                               ethDecimals: Int, factor: BigUInt) -> BigUInt {
        var amount = soraAmount
        if kind != .thischain {
            if soraPrecision > ethDecimals { amount /= pow10(soraPrecision - ethDecimals) }
            if soraPrecision < ethDecimals { amount *= pow10(ethDecimals - soraPrecision) }
        }
        return amount * factor
    }

    /// Max spends only whole steps after fees. Each step must fit on both chains.
    static func maximumOutgoing(balance: BigUInt, kind: HashiBridgeAssetKind, soraPrecision: Int,
                                ethDecimals: Int, factor: BigUInt) -> BigUInt {
        let step: BigUInt = kind == .thischain ? 1 : pow10(soraPrecision - ethDecimals)
        let payout = ethereumAmount(soraAmount: step, kind: kind, soraPrecision: soraPrecision,
                                    ethDecimals: ethDecimals, factor: max(factor, 1))
        let steps = min(min(balance, u128Max) / step, u256Max / payout)
        return steps * step
    }

    /// The pallet bounds both the amount after denomination and the final credit.
    static func maximumIncoming(balance: BigUInt, kind: HashiBridgeAssetKind, soraPrecision: Int,
                                ethDecimals: Int, factor: BigUInt) -> BigUInt {
        let denominated: BigUInt = kind == .sidechain ? pow10(ethDecimals - soraPrecision) : 1
        let credit: BigUInt = kind == .sidechain ? pow10(soraPrecision - ethDecimals) : 1
        let step = max(factor, 1) * denominated
        let steps = min(min(balance, u256Max) / step, u128Max / denominated, u128Max / credit)
        return steps * step
    }

    /// What SORA credits for an Ethereum deposit, in SORA base units, or a
    /// throw when the deposit is not exactly representable: ÷ factor with zero
    /// remainder, then (Sidechain only) precision conversion with zero
    /// remainder; the result must be non-zero.
    static func expectedSoraAmount(ethAmount: BigUInt, kind: HashiBridgeAssetKind, soraPrecision: Int,
                                   ethDecimals: Int, factor: BigUInt) throws -> BigUInt {
        let divisor = max(factor, 1)
        guard ethAmount <= u256Max, (ethAmount % divisor).isZero else { throw HashiBridgeError.amountNotRepresentable }
        var amount = ethAmount / divisor
        guard amount <= u128Max else { throw HashiBridgeError.amountNotRepresentable }
        if kind == .sidechain {
            if ethDecimals < soraPrecision { amount *= pow10(soraPrecision - ethDecimals) }
            if ethDecimals > soraPrecision {
                let unit = pow10(ethDecimals - soraPrecision)
                guard (amount % unit).isZero else { throw HashiBridgeError.amountNotRepresentable }
                amount /= unit
            }
        }
        guard !amount.isZero, amount <= u128Max else { throw HashiBridgeError.amountNotRepresentable }
        return amount
    }

    /// Typed input to base units; nil when malformed or when it has more
    /// fraction digits than `decimals` (excess digits are rejected, not cut).
    ///
    /// "." and "," are both taken as the decimal point, but never guessed: the one that is not this phone's
    /// decimal separator, followed by exactly three digits after a whole part ("1,234" where "." is the
    /// decimal point, "1.234" where "," is), is how thousands are grouped, and could be meant either way. It is
    /// refused (`isAmbiguous`), not read as 1.234.
    static func parse(_ text: String, decimals: Int, decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> BigUInt? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !isAmbiguous(trimmed, decimalSeparator: decimalSeparator) else { return nil }
        let normalized = trimmed.replacingOccurrences(of: ",", with: ".")
        guard !normalized.isEmpty, normalized.filter({ $0 == "." }).count <= 1 else { return nil }
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        let whole = parts.first.map(String.init) ?? ""
        let fraction = parts.count > 1 ? String(parts[1]) : ""
        guard (whole + fraction).allSatisfy(\.isASCIIDigit), !(whole + fraction).isEmpty, fraction.count <= decimals else {
            return nil
        }
        let padded = fraction + String(repeating: "0", count: decimals - fraction.count)
        return BigUInt((whole.isEmpty ? "0" : whole) + padded)
    }

    /// Text whose one separator could be a thousands separator as well as a decimal point (see `parse`).
    static func isAmbiguous(_ text: String, decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> Bool {
        // Only where the phone's decimal separator is "." or ",": elsewhere ("٫") the field reads "." as the decimal
        // point, as it always did, and that is what Max writes there.
        guard decimalSeparator == "." || decimalSeparator == "," else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let separators = trimmed.filter { $0 == "." || $0 == "," }
        guard separators.count == 1, let separator = separators.first, String(separator) != decimalSeparator,
              let index = trimmed.firstIndex(of: separator) else { return false }
        let whole = trimmed[..<index], fraction = trimmed[trimmed.index(after: index)...]
        return (1 ... 3).contains(whole.count) && whole != "0" && fraction.count == 3
            && (whole + fraction).allSatisfy(\.isASCIIDigit)
    }

    /// An amount as the amount field shows it: `format`, with this phone's decimal separator.
    static func fieldText(_ value: BigUInt, decimals: Int, maximumFractionDigits: Int,
                          decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> String {
        format(value, decimals: decimals, maximumFractionDigits: maximumFractionDigits)
            .replacingOccurrences(of: ".", with: decimalSeparator == "," ? "," : ".")
    }

    static func format(_ value: BigUInt, decimals: Int, maximumFractionDigits: Int = 8) -> String {
        let digits = String(value)
        guard decimals > 0 else { return digits }
        let padded = String(repeating: "0", count: max(0, decimals + 1 - digits.count)) + digits
        let split = padded.index(padded.endIndex, offsetBy: -decimals)
        var fraction = String(padded[split...].prefix(maximumFractionDigits))
        while fraction.last == "0" { fraction.removeLast() }
        let whole = String(padded[..<split])
        return fraction.isEmpty ? whole : whole + "." + fraction
    }
}

enum HashiBridgeGasRule {
    static let gwei = BigUInt(1_000_000_000)
    static let priorityCap = 3 * gwei

    struct Fees: Codable, Equatable {
        let maxPriorityFeePerGas: BigUInt
        let maxFeePerGas: BigUInt
    }

    /// maxPriority = min(node suggestion, 3 gwei); maxFee = 2 × baseFee + priority.
    static func fees(baseFee: BigUInt, suggestedPriority: BigUInt) -> Fees {
        let priority = min(suggestedPriority, priorityCap)
        return Fees(maxPriorityFeePerGas: priority, maxFeePerGas: baseFee * 2 + priority)
    }

    /// `fees` with the max fee per gas no higher than `ceiling` (what the owner saw), and the
    /// priority fee within it. Nil ceiling: unchanged.
    static func capped(_ fees: Fees, at ceiling: BigUInt?) -> Fees {
        guard let ceiling, fees.maxFeePerGas > ceiling else { return fees }
        return Fees(maxPriorityFeePerGas: min(fees.maxPriorityFeePerGas, ceiling), maxFeePerGas: ceiling)
    }

    /// estimate × 1.2, rounded up.
    static func gasLimit(estimate: BigUInt) -> BigUInt { (estimate * 12 + 9) / 10 }

    /// A replacement at the same nonce: both fees at least +12.5 % (rounded up),
    /// and never below what the network asks now.
    static func speedUp(_ previous: Fees, current: Fees) -> Fees {
        func bump(_ value: BigUInt) -> BigUInt { (value * 1125 + 999) / 1000 }
        let priority = max(bump(previous.maxPriorityFeePerGas), current.maxPriorityFeePerGas)
        let maxFee = max(bump(previous.maxFeePerGas), current.maxFeePerGas, priority)
        return Fees(maxPriorityFeePerGas: priority, maxFeePerGas: maxFee)
    }
}

/// One SCALE `DispatchError`, named: an ethBridge error by the table of
/// runtime 142, another pallet's error by the live metadata when it is known.
enum HashiBridgeDispatchError {
    typealias ModuleName = (Int) -> String?
    typealias ModuleError = (Int, Int) -> String?

    static let variants = ["Other", "CannotLookup", "BadOrigin", "Module", "ConsumerRemaining", "NoProviders",
                           "TooManyConsumers", "Token", "Arithmetic", "Transactional", "Exhausted", "Corruption",
                           "Unavailable", "RootNotAllowed", "Trie"]
    /// Variants that carry one more byte (their own error enum).
    private static let oneBytePayload: Set<Int> = [7, 8, 9, 14]

    /// The error at the start of `bytes` and how many bytes it takes.
    static func decode(_ bytes: [UInt8], moduleName: ModuleName = { _ in nil },
                       moduleError: ModuleError = { _, _ in nil }) throws -> (name: String, length: Int) {
        guard let variant = bytes.first, Int(variant) < variants.count else {
            throw HashiBridgeError.malformedResponse("DispatchError")
        }
        if variant != 3 {
            let length = oneBytePayload.contains(Int(variant)) ? 2 : 1
            guard bytes.count >= length else { throw HashiBridgeError.malformedResponse("DispatchError") }
            return (variants[Int(variant)], length)
        }
        // Module { index: u8, error: [u8; 4] }.
        guard bytes.count >= 6 else { throw HashiBridgeError.malformedResponse("DispatchError") }
        let pallet = Int(bytes[1])
        let error = Int(bytes[2])
        if pallet == HashiBridgeEventParser.palletIndex, let name = HashiBridgeEventParser.palletErrors[error] {
            return (name, 6)
        }
        if let name = moduleError(pallet, error) { return (name, 6) }
        return ("\(moduleName(pallet) ?? "Module \(pallet)") error \(error)", 6)
    }
}

/// A dry run's answer: ApplyExtrinsicResult = Result<Result<(), DispatchError>, TransactionValidityError>.
enum HashiBridgeDryRun {
    enum Outcome: Equatable {
        case ok
        case dispatchError(String)
        case invalid(String)
    }

    static let invalidTransactions = ["Call", "Payment", "Future", "Stale", "BadProof", "AncientBirthBlock",
                                      "ExhaustsResources", "Custom", "BadMandatory", "MandatoryValidation", "BadSigner"]
    static let unknownTransactions = ["CannotLookup", "NoUnsignedValidator", "Custom"]

    /// `moduleName` names a pallet by index and `moduleError` one of its errors (from the live metadata), when known.
    static func decode(_ hex: String, moduleName: HashiBridgeDispatchError.ModuleName = { _ in nil },
                       moduleError: HashiBridgeDispatchError.ModuleError = { _, _ in nil }) throws -> Outcome {
        let bytes = [UInt8](try EthereumHex.data(hex))
        guard bytes.count >= 2 else { throw HashiBridgeError.malformedResponse("dryRun") }
        switch (bytes[0], bytes[1]) {
        case (0, 0):
            guard bytes.count == 2 else { throw HashiBridgeError.malformedResponse("dryRun") }
            return .ok
        case (0, 1):
            return .dispatchError(try HashiBridgeDispatchError.decode(Array(bytes.dropFirst(2)), moduleName: moduleName,
                                                                      moduleError: moduleError).name)
        case (1, 0):
            let index = bytes.count > 2 ? Int(bytes[2]) : -1
            let name = invalidTransactions.indices.contains(index) ? invalidTransactions[index] : "Invalid"
            return .invalid("InvalidTransaction." + name)
        case (1, 1):
            let index = bytes.count > 2 ? Int(bytes[2]) : -1
            let name = unknownTransactions.indices.contains(index) ? unknownTransactions[index] : "Unknown"
            return .invalid("UnknownTransaction." + name)
        default:
            throw HashiBridgeError.malformedResponse("dryRun")
        }
    }

    /// The owner's reason for a refused dry run: the cases the app can explain get their own error.
    static func error(for outcome: Outcome) -> HashiBridgeError? {
        switch outcome {
        case .ok: return nil
        case .invalid("InvalidTransaction.Payment"): return .insufficientXorForFee
        case .dispatchError("TransferLimitReached"): return .transferLimitReached
        case .dispatchError("NotEnoughLockedLiquidity"): return .notEnoughLockedLiquidity
        case .dispatchError("NonZeroDust"): return .amountHasExcessDigits
        case .dispatchError("RecoveryHalted"): return .paused
        case let .dispatchError(reason), let .invalid(reason): return .dryRunFailed(reason)
        }
    }
}

/// `bridgeProxy`'s cap on limited assets (XOR, VAL, DAI, ETH today): the
/// reference value moved in the current period may not reach `maximum`.
struct HashiBridgeTransferLimit: Equatable {
    let maximum: BigUInt
    let periodBlocks: UInt32
    let consumed: BigUInt

    /// Nothing more can leave before the period moves on. A transfer under
    /// an open cap is judged exactly by the dry run (the chain prices it).
    var isExhausted: Bool { consumed >= maximum }

    /// `transferLimit` (u128 LE ‖ u32 LE; absent ⇒ the pallet default) and `consumedTransferLimit` (u128 LE; absent ⇒ 0).
    static func decode(limit: Data?, consumed: Data?) throws -> HashiBridgeTransferLimit {
        var maximum = HashiBridgeContract.defaultTransferLimit
        var period: UInt32 = 600
        if let limit {
            guard limit.count == 20 else { throw HashiBridgeError.malformedResponse("transferLimit") }
            maximum = try HashiBridgeScale.u128(Data(limit.prefix(16)))
            period = try HashiBridgeScale.u32(Data(limit.suffix(4)))
        }
        return HashiBridgeTransferLimit(maximum: maximum, periodBlocks: period,
                                        consumed: try consumed.map { try HashiBridgeScale.u128($0) } ?? 0)
    }
}

/// What a canonical receipt must show beyond status 1.
enum HashiBridgeReceiptRule {
    static var depositTopic: Data { (try? Data("Deposit(bytes32,uint256,address,bytes32)".utf8).keccak256()) ?? Data() }
    static var withdrawalTopic: Data { (try? Data("Withdrawal(bytes32)".utf8).keccak256()) ?? Data() }
    static var transferTopic: Data { (try? Data("Transfer(address,address,uint256)".utf8).keccak256()) ?? Data() }

    /// A Bridge `Deposit(destination, amount, token, sidechainAsset)` log for exactly this deposit.
    static func hasDeposit(_ receipt: EthereumReceipt, destination: Data, amount: BigUInt, token: EthereumAddress) -> Bool {
        receipt.succeeded && receipt.logs.contains { log in
            guard log.address == HashiBridgeContract.bridge, log.topics.first == depositTopic, log.data.count == 128,
                  let logged = try? EthereumABI.decodeAddress(Data(log.data[log.data.startIndex + 64 ..< log.data.startIndex + 96])),
                  let loggedAmount = try? EthereumABI.decodeUInt(log.data, word: 1) else { return false }
            return Data(log.data.prefix(32)) == destination && loggedAmount == amount && logged == token
        }
    }

    /// Bridge `Withdrawal(txHash)`, or for VAL the VAL token's mint to the recipient.
    static func hasClaim(_ receipt: EthereumReceipt, txHash: Data, valToken: EthereumAddress?,
                         recipient: EthereumAddress, amount: BigUInt) -> Bool {
        guard receipt.succeeded else { return false }
        return receipt.logs.contains { log in
            if log.address == HashiBridgeContract.bridge, log.topics.first == withdrawalTopic {
                return log.data == txHash
            }
            if let valToken, log.address == valToken, log.topics.count == 3, log.topics[0] == transferTopic {
                return log.topics[1] == Data(repeating: 0, count: 32)
                    && log.topics[2] == Data(repeating: 0, count: 12) + recipient.data
                    && (try? EthereumABI.decodeUInt(log.data)) == amount
            }
            return false
        }
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
