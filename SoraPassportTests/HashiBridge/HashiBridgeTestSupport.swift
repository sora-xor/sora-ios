// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import SoraKeystore
import SSFCrypto
import SSFUtils
import XCTest
@testable import SoraPassport

// Fakes for the bridge service: a SORA chain, an Ethereum JSON-RPC endpoint and
// a SORA submitter that answer from what a test sets. Nothing touches a network;
// the Ethereum key is the public test phrase's (abandon … about).

enum HashiBridgeTestWorld {
    static let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
    static let soraAddress = "cnSBot6vTtpckdo7HQhjk2hiAAKfDJX34DZsyLVs7B5Y2Gv6T"
    static let ethereumAccount = EthereumAddress(pinned: "0x9858EfFD232B4033E47d90003D41EC34EcaEda94")
    static let outsider = EthereumAddress(pinned: "0x94b3c5Fc67b0c63beFCC74D7Afcd333baa697B2A")

    static let xor = HashiBridgeContract.xorAssetId
    static let val = HashiBridgeContract.valAssetId
    static let pswap = "0x0200050000000000000000000000000000000000000000000000000000000000"
    static let dai = "0x0200060000000000000000000000000000000000000000000000000000000000"
    static let eth = "0x0200070000000000000000000000000000000000000000000000000000000000"
    static let usdt = "0x0083a6b3fbc6edae06f115c8953ddd7cbfba0b74579d6ea190f96853073b76f4"
    static let unlisted = "0x00aa000000000000000000000000000000000000000000000000000000000000"

    static let xorToken = EthereumAddress(pinned: "0x1D03EbBd6bE00B805702dDe42313dcF44aC1a6Eb")
    static let pswapToken = EthereumAddress(pinned: "0x519C1001D550C0a1DaE7d1fC220f7d14c2A521BB")
    static let valToken = EthereumAddress(pinned: "0xe88f8313e61A97cEc1871EE37fBbe2a8bf3ed1E4")
    static let daiToken = EthereumAddress(pinned: "0x6B175474E89094C44Da98b954EedeAC495271d0F")
    static let usdtToken = EthereumAddress(pinned: "0xdAC17F958D2ee523a2206206994597C13D831ec7")

    static let assets: [HashiBridgeRegisteredAsset] = [
        .init(assetId: xor, kind: .thischain, soraPrecision: 18, registryToken: nil, registryDecimals: nil),
        .init(assetId: pswap, kind: .thischain, soraPrecision: 18, registryToken: nil, registryDecimals: nil),
        .init(assetId: val, kind: .sidechainOwned, soraPrecision: 18, registryToken: valToken, registryDecimals: 18),
        .init(assetId: dai, kind: .sidechain, soraPrecision: 18, registryToken: daiToken, registryDecimals: 18),
        .init(assetId: eth, kind: .sidechain, soraPrecision: 18, registryToken: .zero, registryDecimals: 18),
        .init(assetId: usdt, kind: .sidechain, soraPrecision: 18, registryToken: usdtToken, registryDecimals: 6)
    ]
    static let symbols = [xor: "XOR", pswap: "PSWAP", val: "VAL", dai: "DAI", eth: "ETH", usdt: "USDT"]

    static func option(_ assetId: String) -> HashiBridgeTokenOption {
        let asset = assets.first { $0.assetId == assetId }
            ?? HashiBridgeRegisteredAsset(assetId: assetId, kind: .thischain, soraPrecision: 18, registryToken: nil, registryDecimals: nil)
        return HashiBridgeTokenOption(asset: asset, symbol: symbols[assetId] ?? "?", name: symbols[assetId] ?? "?", icon: nil)
    }

    static func units(_ whole: Int, _ decimals: Int = 18) -> BigUInt { BigUInt(whole) * BigUInt(10).power(decimals) }
    static let gwei = BigUInt(1_000_000_000)

    static var account: AccountItem {
        AccountItem(address: soraAddress, cryptoType: .sr25519, networkType: 69, username: "bridge tests",
                    publicKeyData: Data(repeating: 1, count: 32),
                    settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0, isSelected: true)
    }

    static func hash(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }
}

final class FakeHashiSora: HashiBridgeSoraReading, @unchecked Sendable {
    private let lock = NSLock()
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var contractsMatch = true
    var beforeVerifyContracts: (() async -> Void)?
    var readsFail = false
    /// The operators' report is present, fresh and says this many signers are up.
    var signersReported = true
    var activeSigners = 3
    var guardianHalt = false
    var finalized = 1000
    var denominatorValue = BigUInt(10).power(38)
    var lockedLiquidity: [String: BigUInt] = [:]
    var limits: [String: HashiBridgeTransferLimit] = [:]
    var assets = HashiBridgeTestWorld.assets
    var balances: [String: BigUInt] = [:]
    var states: [Data: HashiBridgeRequestState] = [:]
    var incomingHashes: [Data: Data] = [:]
    var approved: [Data: HashiBridgeApprovedRequest] = [:]
    var inclusions: [String: HashiBridgeInclusion] = [:]
    var events: [String: [HashiBridgeEventRecord]] = [:]
    var eventsFail = false
    var accountRequestHashes: [Data] = []
    var outgoing: [HashiBridgeOutgoingRequest] = []
    private(set) var calls: [String] = []

    private func note(_ call: String) throws {
        locked { calls.append(call) }
        if readsFail { throw HashiBridgeError.statusUnavailable }
    }

    func availabilityInputs(reports: HashiBridgeSignerReportFetching, now: Date) async throws -> HashiBridgeAvailabilityInputs {
        try note("availability")
        let report = signersReported ? HashiBridgeSignerReport(
            reportedAt: ISO8601DateFormatter().string(from: now.addingTimeInterval(-60)), activeSigners: activeSigners,
            registeredPeers: 3, requiredSignatures: 3) : nil
        return HashiBridgeAvailabilityInputs(specVersion: 142, recovery: [:], legacyHalt: nil, guardianHalt: guardianHalt ? Data([1]) : nil,
                                             bridgeStatus: Data([0]), finalizedBlock: finalized, queuedSubmissionHeights: [], peers: 3,
                                             pendingPeer: false, report: report, now: now)
    }

    func verifyContracts() async throws {
        await beforeVerifyContracts?()
        try note("verifyContracts")
        if !contractsMatch { throw HashiBridgeError.contractMismatch }
    }

    /// The node answers from another chain than SORA mainnet (its block 0 is not SORA's genesis).
    var onAnotherChain = false

    func verifyChain() async throws {
        if onAnotherChain { throw HashiBridgeError.contractMismatch }
    }

    func denominator() async throws -> BigUInt {
        try note("denominator")
        return denominatorValue
    }

    func lockedAssets(_ assetId: String) async throws -> BigUInt {
        try note("lockedAssets")
        return lockedLiquidity[assetId] ?? 0
    }

    func transferLimit(assetId: String) async throws -> HashiBridgeTransferLimit? {
        try note("transferLimit")
        return limits[assetId]
    }

    func registeredAssets() async throws -> [HashiBridgeRegisteredAsset] {
        try note("registeredAssets")
        return assets
    }

    func usableBalance(account: String, assetId: String) async throws -> BigUInt {
        try note("usableBalance")
        return balances[assetId] ?? 0
    }

    func requestState(_ requestHash: Data) async throws -> HashiBridgeRequestState? {
        try note("requestState")
        return locked { states[requestHash] }
    }

    func incomingRequestHash(ethereumTxHash: Data) async throws -> Data? {
        try note("incomingRequestHash")
        return locked { incomingHashes[ethereumTxHash] }
    }

    func approvedRequest(_ requestHash: Data) async throws -> HashiBridgeApprovedRequest? {
        try note("approvedRequest")
        return locked { approved[requestHash] }
    }

    func accountRequests(account: String) async throws -> [Data] {
        try note("accountRequests")
        return accountRequestHashes
    }

    func outgoingTransfers(_ hashes: [Data]) async throws -> [HashiBridgeOutgoingRequest] {
        try note("outgoingTransfers")
        return outgoing.filter { hashes.contains($0.hash) }
    }

    func finalizedBlockNumber() async throws -> Int {
        try note("finalizedBlockNumber")
        return finalized
    }

    func findInclusion(of extrinsicHash: String, from start: Int, until end: Int) async throws -> (inclusion: HashiBridgeInclusion?, next: Int) {
        try note("findInclusion")
        if let inclusion = inclusions[extrinsicHash], inclusion.blockNumber >= start, inclusion.blockNumber < end,
           inclusion.blockNumber <= finalized {
            return (inclusion, inclusion.blockNumber)
        }
        return (nil, max(start, min(end, finalized + 1)))
    }

    func events(atBlock blockHash: String) async throws -> [HashiBridgeEventRecord] {
        try note("events")
        if eventsFail { throw HashiBridgeError.statusUnavailable }
        return events[blockHash] ?? []
    }

    func set(_ status: HashiBridgeRequestStatus?, errors: [String] = [], for requestHash: Data) {
        locked { states[requestHash] = status.map { HashiBridgeRequestState(status: $0, errors: errors) } }
    }

    func setIncoming(_ requestHash: Data?, for ethereumTxHash: Data) {
        locked { incomingHashes[ethereumTxHash] = requestHash }
    }
}

final class FakeHashiSubmitter: HashiBridgeSoraSubmitting, @unchecked Sendable {
    var fee = BigUInt(7) * BigUInt(10).power(17)
    var hash = "0x" + String(repeating: "5a", count: 32)
    var era: HashiBridgeEra? = HashiBridgeEra(start: 990, endExclusive: 1054)
    /// The dry run of the signed transfer refuses it (as the real submitter: after signing, with its hash and era).
    var dryRunRefusal: HashiBridgeError?
    /// The node gives no usable answer to the dry run of the signed transfer.
    var dryRunUnanswered = false
    /// The fee the signed transfer turns out to cost (nil: the estimate).
    var preparedFee: BigUInt?
    var submission: HashiBridgeSoraSubmission?
    private(set) var prepared = 0
    private(set) var submitted = 0
    /// Called as the node would receive the transfer.
    var onSubmit: (() -> Void)?
    /// Called when a node first sees the signed bytes (for their fee and dry run), before it answers.
    var onNodeSees: (() -> Void)?

    func estimateFee(assetId: String, to: EthereumAddress, amount: BigUInt) async throws -> BigUInt { fee }

    func prepareAndDryRun(assetId: String, to: EthereumAddress, amount: BigUInt,
                          signed: (_ hash: String, _ era: HashiBridgeEra?) throws -> Void) async throws -> HashiBridgePreparedTransfer {
        // As the real submitter: signed, the caller told, and only then anything shown to the node.
        try signed(hash, era)
        prepared += 1
        onNodeSees?()
        if let dryRunRefusal { throw HashiBridgeWithheldSubmission(hash: hash, era: era, reason: dryRunRefusal) }
        if dryRunUnanswered { throw HashiBridgeWithheldSubmission(hash: hash, era: era, reason: URLError(.timedOut)) }
        let fee = preparedFee ?? fee
        return HashiBridgePreparedTransfer(fee: fee, hash: hash, era: era, prepared: nil, rawFee: String(fee))
    }

    func submit(_ prepared: HashiBridgePreparedTransfer) async -> HashiBridgeSoraSubmission {
        submitted += 1
        onSubmit?()
        return submission ?? .sent(hash: prepared.hash)
    }

    func era(of extrinsicHash: String) -> HashiBridgeEra? { era }
}

/// An Ethereum JSON-RPC endpoint in memory.
final class FakeHashiEthereum: EthereumRPCTransport, @unchecked Sendable {
    struct Sent: Equatable {
        let raw: String
        let hash: String
    }

    private let lock = NSLock()
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    var chainId = "0x1"
    /// Nothing answers.
    var down = false
    /// `eth_sendRawTransaction` fails in transit (the node may or may not have taken it).
    var sendFailsInTransit = false
    var sendRejection: String?
    var balances: [EthereumAddress: BigUInt] = [:]
    var tokenBalances: [String: BigUInt] = [:]
    var allowances: [EthereumAddress: BigUInt] = [:]
    /// What the next reads of a token's allowance answer before `allowances` counts: a node a block behind.
    var staleAllowances: [EthereumAddress: [BigUInt]] = [:]
    var decimals: [EthereumAddress: Int] = [:]
    var contracts: Set<EthereumAddress> = []
    var accepted: Set<EthereumAddress> = [HashiBridgeTestWorld.daiToken, HashiBridgeTestWorld.usdtToken]
    var sidechainTokens: [String: EthereumAddress] = [
        HashiBridgeTestWorld.xor: HashiBridgeTestWorld.xorToken, HashiBridgeTestWorld.pswap: HashiBridgeTestWorld.pswapToken
    ]
    var usedHashes: Set<Data> = []
    /// Requests paid in a block Ethereum has not finalized yet: used at `latest`, not at `finalized`.
    var usedNotFinal: Set<Data> = []
    /// The last finalized block (nil: the head, so everything mined is final) and the nonce as of it.
    var finalizedHead: BigUInt?
    var finalizedNonce: BigUInt?
    var estimate = BigUInt(100_000)
    var estimateRevert: String?
    var baseFee = 10 * HashiBridgeTestWorld.gwei
    var priorityFee = HashiBridgeTestWorld.gwei
    var pendingNonce = BigUInt(7)
    /// Reads of the pending nonce fail (the latest one still answers).
    var pendingNonceFails = false
    var latestNonce = BigUInt(7)
    var head = BigUInt(24_000_011)
    private var receipts: [String: [String: Any]] = [:]
    private var accepted_: [Sent] = []
    private var methods_: [String] = []
    /// Called with the raw transaction as the node receives it, before it answers.
    var onSend: ((String) -> Void)?

    var sent: [Sent] { locked { accepted_ } }
    var methods: [String] { locked { methods_ } }
    func count(of method: String) -> Int { methods.filter { $0 == method }.count }

    static func tokenKey(_ token: EthereumAddress, _ owner: EthereumAddress) -> String { token.lowercased + ":" + owner.lowercased }

    func setReceipt(_ hash: String, succeeded: Bool, block: BigUInt = 24_000_000, logs: [[String: Any]] = []) {
        locked {
            receipts[hash.lowercased()] = ["status": succeeded ? "0x1" : "0x0", "blockNumber": EthereumHex.quantity(block),
                                           "blockHash": Self.blockHash(block), "transactionHash": hash, "logs": logs]
        }
    }

    /// The receipt of `hash` names a block that a reorganization replaced (another block holds its height now).
    func orphan(_ hash: String) {
        locked { receipts[hash.lowercased()]?["blockHash"] = "0x" + String(repeating: "dd", count: 32) }
    }

    /// The canonical block's hash at a height (this chain is made of them).
    static func blockHash(_ number: BigUInt) -> String {
        let hex = String(number, radix: 16)
        return "0x" + String(repeating: "c", count: max(0, 64 - hex.count)) + hex
    }

    func dropReceipt(_ hash: String) { locked { receipts[hash.lowercased()] = nil } }

    static func log(_ address: EthereumAddress, topics: [Data], data: Data) -> [String: Any] {
        ["address": address.lowercased, "topics": topics.map { EthereumHex.string($0) }, "data": EthereumHex.string(data)]
    }

    private struct Revert: Error { let reason: String }
    private struct Rejection: Error { let message: String }

    func post(_ url: URL, body: Data) async throws -> Data {
        guard !down, let request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = request["method"] as? String else { throw URLError(.notConnectedToInternet) }
        let params = request["params"] as? [Any] ?? []
        locked { methods_.append(method) }
        var reply: [String: Any] = ["jsonrpc": "2.0", "id": request["id"] ?? 1]
        do {
            reply["result"] = try answer(method, params)
        } catch let revert as Revert {
            reply["error"] = ["code": 3, "message": "execution reverted: " + revert.reason]
        } catch let rejection as Rejection {
            reply["error"] = ["code": -32000, "message": rejection.message]
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func answer(_ method: String, _ params: [Any]) throws -> Any {
        func address(_ index: Int) -> EthereumAddress { EthereumAddress(pinned: params[index] as? String ?? "") }
        switch method {
        case "eth_chainId": return chainId
        case "eth_blockNumber": return EthereumHex.quantity(head)
        case "eth_getBalance": return EthereumHex.quantity(balances[address(0)] ?? 0)
        case "eth_getCode": return contracts.contains(address(0)) ? "0x6080" : "0x"
        case "eth_getTransactionCount":
            let pending = (params[1] as? String) == "pending"
            if pending, pendingNonceFails { throw Rejection(message: "header not found") }
            if (params[1] as? String) == "finalized" { return EthereumHex.quantity(locked { finalizedNonce ?? latestNonce }) }
            return EthereumHex.quantity(locked { pending ? pendingNonce : latestNonce })
        case "eth_maxPriorityFeePerGas": return EthereumHex.quantity(priorityFee)
        case "eth_getBlockByNumber":
            let tag = params.first as? String ?? "latest"
            let number = tag == "finalized" ? finalizedHead ?? head
                : tag == "latest" ? head : ((try? EthereumHex.parseQuantity(tag)) ?? head)
            return ["baseFeePerGas": EthereumHex.quantity(baseFee), "number": EthereumHex.quantity(number),
                    "hash": Self.blockHash(number)]
        case "eth_getTransactionByHash":
            let hash = (params.first as? String ?? "").lowercased()
            let known = locked { accepted_.contains { $0.hash.lowercased() == hash } || receipts[hash] != nil }
            if known { return ["hash": hash] }
            return NSNull()
        case "eth_estimateGas":
            if let estimateRevert { throw Revert(reason: estimateRevert) }
            return EthereumHex.quantity(estimate)
        case "eth_getTransactionReceipt":
            return locked { receipts[(params[0] as? String ?? "").lowercased()] } ?? NSNull()
        case "eth_sendRawTransaction":
            let raw = params[0] as? String ?? ""
            onSend?(raw)
            if sendFailsInTransit { throw URLError(.timedOut) }
            if let sendRejection { throw Rejection(message: sendRejection) }
            let hash = EthereumHex.string(try EthereumHex.data(raw).keccak256())
            let fields = try HashiBridgeRawTransaction.decode(try EthereumHex.data(raw))
            locked {
                accepted_.append(Sent(raw: raw, hash: hash))
                pendingNonce = max(pendingNonce, fields.nonce + 1)
            }
            return hash
        case "eth_call":
            let call = params[0] as? [String: Any] ?? [:]
            return try self.call(to: EthereumAddress(pinned: call["to"] as? String ?? ""),
                                 data: try EthereumHex.data(call["data"] as? String ?? ""),
                                 finalized: params.count > 1 && (params[1] as? String) == "finalized")
        default:
            throw Rejection(message: "method not found: " + method)
        }
    }

    private func call(to: EthereumAddress, data: Data, finalized: Bool) throws -> String {
        func selector(_ signature: String) -> Data { (try? EthereumABI.selector(signature)) ?? Data() }
        func word(_ index: Int) -> Data { Data(data.dropFirst(4 + index * 32).prefix(32)) }
        func addressWord(_ index: Int) -> EthereumAddress { (try? EthereumAddress(data: Data(word(index).suffix(20)))) ?? .zero }
        func uint(_ value: BigUInt) -> String { EthereumHex.string((try? EthereumABI.word(value)) ?? Data()) }
        func addressResult(_ value: EthereumAddress) -> String { EthereumHex.string(Data(repeating: 0, count: 12) + value.data) }
        switch Data(data.prefix(4)) {
        case selector(HashiBridgeABI.used):
            return uint(usedHashes.contains(word(0)) && !(finalized && usedNotFinal.contains(word(0))) ? 1 : 0)
        case selector(HashiBridgeABI.decimals): return uint(BigUInt(decimals[to] ?? 18))
        case selector(HashiBridgeABI.balanceOf): return uint(tokenBalances[Self.tokenKey(to, addressWord(0))] ?? 0)
        case selector(HashiBridgeABI.allowance):
            return uint(locked { () -> BigUInt? in
                guard let stale = staleAllowances[to]?.first else { return allowances[to] }
                staleAllowances[to]?.removeFirst()
                return stale
            } ?? 0)
        case selector(HashiBridgeABI.acceptedEthTokens): return uint(accepted.contains(addressWord(0)) ? 1 : 0)
        case selector(HashiBridgeABI.sidechainTokens): return addressResult(sidechainTokens[EthereumHex.string(word(0))] ?? .zero)
        case selector(HashiBridgeABI.sidechainTokensByAddress):
            let assetId = sidechainTokens.first { $0.value == addressWord(0) }?.key
            return assetId ?? EthereumHex.string(Data(repeating: 0, count: 32))
        default: throw Revert(reason: "unknown call")
        }
    }

    func setAllowance(_ value: BigUInt, for token: EthereumAddress, after stale: [BigUInt] = []) {
        locked { allowances[token] = value; staleAllowances[token] = stale }
    }
    func confirmLatestNonce(_ value: BigUInt) { locked { latestNonce = value } }
}

/// The bridge service over the fakes, with a store on disk that outlives each
/// service: `makeService()` again is what a killed and relaunched app has.
final class HashiBridgeTestHarness {
    let sora = FakeHashiSora()
    let ethereum = FakeHashiEthereum()
    let submitter = FakeHashiSubmitter()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hashi-" + UUID().uuidString)
    let account = HashiBridgeTestWorld.account
    var hasPhrase = true
    /// The wallet's derivation path (nil: none). `///password` makes it a password wallet.
    var derivationPath: String?
    /// The settings the services keep the Ethereum address in.
    let settings = InMemorySettingsManager()
    /// The wallet cannot be read now (busy, locked, another wallet selected): every derivation throws.
    var walletUnavailable = false
    /// What is in flight in the "process" the services run in. `restart()` makes a new one: after
    /// a kill nothing is running, whatever the dead session's tasks still do in the test's process.
    private(set) var activity = HashiBridgeActivity()

    init() {
        typealias World = HashiBridgeTestWorld
        sora.balances = [World.xor: World.units(100), World.pswap: World.units(1000), World.dai: World.units(500),
                         World.usdt: World.units(500), World.eth: World.units(5), World.val: World.units(50)]
        sora.lockedLiquidity = [World.dai: World.units(400), World.usdt: World.units(1000), World.eth: World.units(3),
                                World.xor: World.units(10_000), World.pswap: World.units(10_000), World.val: World.units(10_000)]
        ethereum.balances = [World.ethereumAccount: World.units(1), HashiBridgeContract.bridge: World.units(3)]
        ethereum.tokenBalances = [
            FakeHashiEthereum.tokenKey(World.daiToken, HashiBridgeContract.bridge): World.units(400),
            FakeHashiEthereum.tokenKey(World.usdtToken, HashiBridgeContract.bridge): World.units(1000, 6),
            FakeHashiEthereum.tokenKey(World.daiToken, World.ethereumAccount): World.units(80),
            FakeHashiEthereum.tokenKey(World.usdtToken, World.ethereumAccount): World.units(60, 6),
            FakeHashiEthereum.tokenKey(World.xorToken, World.ethereumAccount): World.units(20)
        ]
        ethereum.decimals = [World.usdtToken: 6]
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    func store() throws -> HashiBridgeStore { try HashiBridgeStore(directory: directory) }

    /// A service object of its own, as every bridge screen has: the same chain, store folder and
    /// process, nothing else shared. `account`: another SORA account of the same phrase.
    func makeService(pollInterval: TimeInterval = 0.05, account other: AccountItem? = nil) throws -> HashiBridgeService {
        let phrase: String? = hasPhrase ? HashiBridgeTestWorld.phrase : nil
        return HashiBridgeService(
            account: other ?? account, sora: sora, submitter: submitter,
            ethereum: EthereumRPCClient(endpoints: [URL(string: "https://ethereum.test")!], transport: ethereum),
            keys: HashiBridgeEthereumKeys(settings: settings, phraseOverride: { [weak self] _ in
                if self?.walletUnavailable == true { throw HashiBridgeEthereumKeys.Failure.walletUnavailable }
                return phrase
            }, derivationPathOverride: { [weak self] _ in self?.derivationPath }),
            store: try store(), reports: NoHashiReport(), pollInterval: pollInterval, activity: activity,
            assetInfo: { id in HashiBridgeTestWorld.symbols[id].map { (symbol: $0, name: $0, icon: nil) } })
    }

    /// The app was killed and started again: what is on disk and on the chains stays, nothing is in flight.
    func restart() { activity = HashiBridgeActivity() }

    func stored(_ id: UUID) throws -> HashiBridgeTransfer {
        try XCTUnwrap(try store().transfer(id: id, account: account.address))
    }

    /// Waits for something another task does (an authorized sequence running in the service).
    func waitUntil(_ what: String, timeout: TimeInterval = 20, file: StaticString = #filePath, line: UInt = #line,
                   _ condition: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if try condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("Timed out waiting for " + what, file: file, line: line)
    }
}

extension HashiBridgeServicing {
    /// The owner looks at the step's cost and confirms it at once: the preview, then exactly that quote.
    func confirmed(_ action: HashiBridgeProgressAction, _ id: UUID) async throws -> HashiBridgeTransfer {
        switch try await preview(action, of: id) {
        case let .alreadyReceived(transfer): return transfer
        case let .quote(quote): return try await authorized(quote)
        }
    }

    func authorizedClaim(_ id: UUID) async throws -> HashiBridgeTransfer { try await confirmed(.claim, id) }
    func authorizedContinueIncoming(_ id: UUID) async throws -> HashiBridgeTransfer { try await confirmed(.continueIncoming, id) }
    func authorizedSpeedUp(_ id: UUID) async throws -> HashiBridgeTransfer { try await confirmed(.speedUp, id) }
}

final class NoHashiReport: HashiBridgeSignerReportFetching {
    func fetchReport() async throws -> HashiBridgeSignerReport? { nil }
}

/// Runs `body` and expects it to throw the bridge error `expected`.
func assertHashiThrows<T>(_ expected: HashiBridgeError, file: StaticString = #filePath, line: UInt = #line,
                          _ body: () async throws -> T) async {
    do {
        _ = try await body()
        XCTFail("Expected \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(HashiBridgeError.from(error), expected, "\(error)", file: file, line: line)
    }
}
