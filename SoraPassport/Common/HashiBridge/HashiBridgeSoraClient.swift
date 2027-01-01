// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import BigInt
import Foundation
import IrohaCrypto
import RobinHood
import SSFModels
import SSFUtils

/// `ethBridge.transferToSidechain(asset_id, to, amount, network_id)`, call 31:3 on runtime 142.
/// Integers go to the SCALE encoder as strings (a JSON number is refused), as in the app's other calls.
struct EthBridgeTransferToSidechainCall: Codable {
    var assetId: AssetId
    var to: Data
    @StringCodable var amount: BigUInt
    @StringCodable var networkId: UInt32
}

extension RuntimeCall where T == EthBridgeTransferToSidechainCall {
    static func ethBridgeTransferToSidechain(assetId: String, to: EthereumAddress, amount: BigUInt) -> RuntimeCall<T> {
        RuntimeCall(
            moduleName: HashiBridgeContract.palletName,
            callName: HashiBridgeContract.transferCallName,
            args: EthBridgeTransferToSidechainCall(assetId: AssetId(wrappedValue: assetId), to: to.data,
                                                   amount: amount, networkId: HashiBridgeContract.networkId)
        )
    }
}

/// One event of a block, reduced to what the bridge reads.
struct HashiBridgeEventRecord {
    let extrinsicIndex: UInt32?
    let section: String
    let method: String
    let data: JSON
}

struct HashiBridgeInclusionOutcome: Equatable {
    let succeeded: Bool
    let requestHash: Data?
    let failure: String?
}

enum HashiBridgeEventParser {
    /// `ethBridge` errors by index (runtime 142 metadata).
    static let palletErrors: [Int: String] = [
        3: "RequestIsAlreadyRegistered", 10: "InvalidAmount", 14: "InvalidAddress", 29: "UnsupportedToken",
        56: "UnknownNetwork", 60: "Unavailable", 65: "UnknownAssetId", 76: "NonZeroDust",
        80: "RequestsQueueFull", 89: "FailedToApplyDenomination", 91: "DeprecatedLegacyXor", 96: "RecoveryHalted"
    ]
    static let palletIndex = 31

    static func outcome(of records: [HashiBridgeEventRecord], extrinsicIndex: UInt32) throws -> HashiBridgeInclusionOutcome? {
        let own = records.filter { $0.extrinsicIndex == extrinsicIndex }
        let success = own.filter { $0.section == "System" && $0.method == "ExtrinsicSuccess" }
        let failed = own.filter { $0.section == "System" && $0.method == "ExtrinsicFailed" }
        let registered = own.filter { $0.section == HashiBridgeContract.palletName && $0.method == HashiBridgeContract.requestRegisteredEvent }
        guard success.count + failed.count == 1, registered.count <= 1 else { return nil }
        if let failure = failed.first {
            return HashiBridgeInclusionOutcome(succeeded: false, requestHash: nil, failure: dispatchError(failure.data))
        }
        guard let event = registered.first else {
            throw HashiBridgeError.malformedResponse("RequestRegistered")
        }
        let payload = event.data.arrayValue?.first ?? event.data
        return HashiBridgeInclusionOutcome(succeeded: true, requestHash: try HashiBridgeParser.hash32(payload), failure: nil)
    }

    /// A short reason for a failed extrinsic: the ethBridge error's name when
    /// it is one (`RecoveryHalted`, `NonZeroDust`, …), else the module and index.
    static func dispatchError(_ json: JSON) -> String {
        guard let module = findModule(json) else { return "DispatchError" }
        let pallet = HashiBridgeParser.integer(module["index"])
        var errorIndex: Int?
        if let bytes = try? HashiBridgeParser.byteArray(module["error"]), let first = bytes.first {
            errorIndex = Int(first)
        } else if let text = module["error"]?.stringValue, let bytes = try? EthereumHex.data(text), let first = bytes.first {
            errorIndex = Int(first)
        } else {
            errorIndex = HashiBridgeParser.integer(module["error"])
        }
        if pallet == palletIndex, let errorIndex, let name = palletErrors[errorIndex] { return name }
        return "Module(\(pallet.map(String.init) ?? "?"), \(errorIndex.map(String.init) ?? "?"))"
    }

    private static func findModule(_ json: JSON) -> JSON? {
        if let module = json["Module"] { return module }
        if let array = json.arrayValue {
            for item in array { if let found = findModule(item) { return found } }
        }
        if let dict = json.dictValue {
            for value in dict.values { if let found = findModule(value) { return found } }
        }
        return nil
    }
}

/// Fetches the operators' signer report (the remote config file).
protocol HashiBridgeSignerReportFetching: AnyObject {
    /// Nil when the config has no report; throws when the config cannot be read.
    func fetchReport() async throws -> HashiBridgeSignerReport?
}

final class HashiBridgeRemoteConfigReportFetcher: HashiBridgeSignerReportFetching {
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            return
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        self.session = URLSession(configuration: configuration)
    }

    func fetchReport() async throws -> HashiBridgeSignerReport? {
        guard let url = HashiBridgeContract.operatorReportURL else { throw HashiBridgeError.statusUnavailable }
        let data = try await BoundedHTTPBody.load(
            URLRequest(url: url), using: session, maximumBytes: 1_048_576, failure: HashiBridgeError.statusUnavailable
        )
        return try HashiBridgeSignerReportRule.parse(configJSON: data)
    }
}

/// Where an extrinsic sits in a finalized block.
struct HashiBridgeInclusion: Equatable {
    let blockNumber: Int
    let blockHash: String
    let extrinsicIndex: UInt32
}

/// The SORA reads the bridge service needs. Nothing here signs or submits.
protocol HashiBridgeSoraReading: AnyObject {
    /// Inputs of the five availability checks; any failed read throws (blocked).
    func availabilityInputs(reports: HashiBridgeSignerReportFetching, now: Date) async throws -> HashiBridgeAvailabilityInputs
    func verifyContracts() async throws
    /// The node is on SORA mainnet (its block 0 is SORA's genesis); throws `contractMismatch` otherwise.
    func verifyChain() async throws
    func denominator() async throws -> BigUInt
    func lockedAssets(_ assetId: String) async throws -> BigUInt
    /// The cap that applies to `assetId`, or nil when the asset is not limited.
    func transferLimit(assetId: String) async throws -> HashiBridgeTransferLimit?
    func registeredAssets() async throws -> [HashiBridgeRegisteredAsset]
    func usableBalance(account: String, assetId: String) async throws -> BigUInt
    func requestState(_ requestHash: Data) async throws -> HashiBridgeRequestState?
    func incomingRequestHash(ethereumTxHash: Data) async throws -> Data?
    func incomingRequest(ethereumTxHash: Data) async throws -> (Data, HashiBridgeRequestState?)?
    func approvedRequest(_ requestHash: Data) async throws -> HashiBridgeApprovedRequest?
    /// The account's bridge request hashes on network 0, oldest first.
    func accountRequests(account: String) async throws -> [Data]
    /// The outgoing transfers among these request hashes, as the bridge registered them.
    func outgoingTransfers(_ hashes: [Data]) async throws -> [HashiBridgeOutgoingRequest]
    func finalizedBlockNumber() async throws -> Int
    func findInclusion(of extrinsicHash: String, from start: Int, until end: Int) async throws -> (inclusion: HashiBridgeInclusion?, next: Int)
    func events(atBlock blockHash: String) async throws -> [HashiBridgeEventRecord]
}

extension HashiBridgeSoraReading {
    /// Readers that are not a node (test doubles, the debug fixture) are on no other chain.
    func verifyChain() async throws {}

    // Fixtures have a single state. The live reader pins both reads to one finalized block.
    func incomingRequest(ethereumTxHash: Data) async throws -> (Data, HashiBridgeRequestState?)? {
        guard let hash = try await incomingRequestHash(ethereumTxHash: ethereumTxHash),
              hash.count == 32, hash.contains(where: { $0 != 0 }) else { return nil }
        return (hash, try await requestState(hash))
    }
}

/// SORA reads for the bridge over the app's bounded HTTPS transport.
final class HashiBridgeSoraRPC: HashiBridgeSoraReading {
    typealias Inclusion = HashiBridgeInclusion

    private let engine: JSONRPCEngine
    private let blocks: PolkamarktRPCClient
    private let runtime: RuntimeCodingServiceProtocol?
    private let lock = NSLock()
    private var moduleNames: [Int: String] = [:]
    private var moduleErrors: [Int: [String]] = [:]

    init(engine: JSONRPCEngine, runtime: RuntimeCodingServiceProtocol?) {
        let bounded = Sora2BoundedHTTPJSONRPCEngine.wrapping(engine)
        self.engine = bounded
        blocks = PolkamarktRPCClient(engine: bounded)
        self.runtime = runtime
    }

    func call<Parameters: Codable, Value: Decodable>(_ method: String, _ parameters: Parameters?) async throws -> Value {
        let operation = JSONRPCOperation<Parameters, Value>(engine: engine, method: method,
                                                            parameters: parameters, timeout: 30)
        return try await withCheckedThrowingContinuation { continuation in
            operation.completionBlock = { [weak operation] in
                guard let operation else {
                    continuation.resume(throwing: HashiBridgeError.statusUnavailable)
                    return
                }
                do {
                    continuation.resume(returning: try operation.extractNoCancellableResultData())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            OperationManagerFacade.sharedDefaultQueue.addOperation(operation)
        }
    }

    func storage(_ key: Data) async throws -> String? {
        let value: String? = try await call(RPCMethod.getStorage, [key.toHex(includePrefix: true)])
        return value
    }

    func storage(_ key: String) async throws -> String? {
        let value: String? = try await call(RPCMethod.getStorage, [key])
        return value
    }

    func storageData(_ key: Data) async throws -> Data? {
        try await storage(key).map { try EthereumHex.data($0) }
    }

    func storageData(_ key: String) async throws -> Data? {
        try await storage(key).map { try EthereumHex.data($0) }
    }

    func moduleName(_ index: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return moduleNames[index]
    }

    /// A pallet error's name from the live metadata (errors are listed in index order).
    func moduleError(_ pallet: Int, _ error: Int) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let names = moduleErrors[pallet], names.indices.contains(error) else { return nil }
        return names[error]
    }

    /// What the chain would answer to these signed bytes now; nothing is sent.
    func dryRun(_ extrinsic: String) async throws -> HashiBridgeDryRun.Outcome {
        let result: String = try await call(HashiBridgeRPC.stateCall, [HashiBridgeRPC.applyExtrinsic, extrinsic])
        _ = try? await coderFactory()
        return try HashiBridgeDryRun.decode(result, moduleName: { self.moduleName($0) },
                                            moduleError: { self.moduleError($0, $1) })
    }

    func usableBalance(account: String, assetId: String) async throws -> BigUInt {
        let info: BalanceInfo? = try await call(RPCMethod.usableBalance, [account, assetId])
        return info?.balance ?? 0
    }

    func transferLimit(assetId: String) async throws -> HashiBridgeTransferLimit? {
        let key = try HashiBridgeContract.limitedAssetKey(assetId: try EthereumHex.data(assetId, length: 32))
        guard let flag = try await storageData(key), flag == Data([1]) else { return nil }
        return try HashiBridgeTransferLimit.decode(limit: try await storageData(HashiBridgeContract.transferLimitKey),
                                                   consumed: try await storageData(HashiBridgeContract.consumedTransferLimitKey))
    }

    func availabilityInputs(reports: HashiBridgeSignerReportFetching) async throws -> HashiBridgeAvailabilityInputs {
        try await availabilityInputs(reports: reports, now: Date())
    }

    func availabilityInputs(reports: HashiBridgeSignerReportFetching, now: Date) async throws -> HashiBridgeAvailabilityInputs {
        let version = try await blocks.runtimeVersion(at: try await blocks.finalizedHead())
        // Read side by side: one after another they kept the screen waiting for ten answers.
        let recovery = try await withThrowingTaskGroup(of: (String, Data?).self) { group in
            for name in HashiBridgeRecoveryRule.allKeys {
                group.addTask { (name, try await self.storageData(HashiBridgeContract.recoveryKey(name))) }
            }
            var values: [String: Data] = [:]
            for try await (name, value) in group { values[name] = value }
            return values
        }
        let legacy = try await storageData(HashiBridgeContract.legacyRecoveryHaltKey)
        let guardian = try await storageData(HashiBridgeContract.guardianHaltKey)
        let status = try await storageData(HashiBridgeContract.bridgeStatusKey)
        let finalized = try await finalizedBlockNumber()
        let queue = try await storageData(HashiBridgeContract.requestsQueueKey).map {
            try HashiBridgeScale.vectorItems($0, itemSize: 32)
        } ?? []
        var heights: [Int?] = []
        for hash in queue {
            let height = try await storageData(HashiBridgeContract.requestSubmissionHeightKey(requestHash: hash))
            heights.append(try height.map { Int(try HashiBridgeScale.u32($0)) })
        }
        let peers = try await storageData(HashiBridgeContract.peersKey).map { try HashiBridgeScale.vectorItems($0, itemSize: 32) } ?? []
        let pendingPeer = try await storageData(HashiBridgeContract.pendingPeerKey) != nil
        let report = try await reports.fetchReport()
        let activity = await signerActivity(peers, finalizedBlock: finalized)
        return HashiBridgeAvailabilityInputs(specVersion: version.specVersion, recovery: recovery, legacyHalt: legacy,
                                             guardianHalt: guardian, bridgeStatus: status, finalizedBlock: finalized,
                                             queuedSubmissionHeights: heights, peers: peers.count, pendingPeer: pendingPeer,
                                             report: report, now: now, signerActivity: activity)
    }

    /// What each signer's account had signed `signerActivityBlocks` ago and has signed now. Empty when the node
    /// does not say (one that keeps no old state, say): that proves nothing, and the report alone decides.
    private func signerActivity(_ peers: [Data], finalizedBlock: Int) async -> [HashiBridgeSignerActivity] {
        let start = finalizedBlock - HashiBridgeContract.signerActivityBlocks
        guard start > 0, !peers.isEmpty else { return [] }
        do {
            let block: String? = try await call(RPCMethod.getBlockHash, [String(format: "0x%08x", start)])
            guard let block, try EthereumHex.data(block, length: 32).contains(where: { $0 != 0 }) else { return [] }
            return try await withThrowingTaskGroup(of: HashiBridgeSignerActivity.self) { group in
                for peer in peers {
                    group.addTask {
                        async let before = self.nonce(of: peer, at: block)
                        async let now = self.nonce(of: peer, at: nil)
                        return try await HashiBridgeSignerActivity(nonceBefore: before, nonceNow: now)
                    }
                }
                var activity: [HashiBridgeSignerActivity] = []
                for try await signer in group { activity.append(signer) }
                return activity
            }
        } catch {
            return []
        }
    }

    private func nonce(of account: Data, at block: String?) async throws -> UInt32 {
        let key = try HashiBridgeContract.systemAccountKey(accountId: account).toHex(includePrefix: true)
        let value: String? = try await call(RPCMethod.getStorage, [key] + (block.map { [$0] } ?? []))
        guard let value else { return 0 }
        return try HashiBridgeScale.u32(Data(try EthereumHex.data(value).prefix(4)))
    }

    func verifyChain() async throws {
        let genesis: String? = try await call(RPCMethod.getBlockHash, ["0x00000000"])
        try HashiBridgeAvailabilityRule.verifyGenesis(genesis)
    }

    func verifyContracts() async throws {
        // The node must be on SORA mainnet itself (its block 0), whatever chain the app's connection settings
        // name: every admission, claim and status the bridge reads from it decides about real Ethereum funds.
        try await verifyChain()
        async let bridge = storage(HashiBridgeContract.bridgeContractAddressKey)
        async let valMaster = storage(HashiBridgeContract.valMasterContractAddressKey)
        try await HashiBridgeAvailabilityRule.verifyContractPins(bridgeContract: bridge, valMasterContract: valMaster)
    }

    func denominator() async throws -> BigUInt {
        guard let data = try await storageData(HashiBridgeContract.denominatorKey) else { return 1 }
        return try HashiBridgeScale.u128(data)
    }

    func lockedAssets(_ assetId: String) async throws -> BigUInt {
        let key = try HashiBridgeContract.lockedAssetsKey(assetId: try EthereumHex.data(assetId, length: 32))
        guard let data = try await storageData(key) else { return 0 }
        return try HashiBridgeScale.u128(data)
    }

    func registeredAssets() async throws -> [HashiBridgeRegisteredAsset] {
        let json: JSON = try await call(HashiBridgeRPC.getRegisteredAssets, [HashiBridgeContract.networkId])
        return try HashiBridgeParser.registeredAssets(json)
    }

    func requestStatus(_ requestHash: Data) async throws -> HashiBridgeRequestStatus? {
        try await requestState(requestHash)?.status
    }

    func requestState(_ requestHash: Data) async throws -> HashiBridgeRequestState? {
        try await requestState(requestHash, at: finalizedBlock())
    }

    private func finalizedBlock() async throws -> String {
        let hash = try await blocks.finalizedHead()
        _ = try EthereumHex.data(hash, length: 32)
        return hash
    }

    private func requestState(_ requestHash: Data, at finalized: String) async throws -> HashiBridgeRequestState? {
        let value: String? = try await call(RPCMethod.getStorage, [HashiBridgeContract.requestStatusKey(requestHash: requestHash)
            .toHex(includePrefix: true), finalized])
        // Failed and Broken carry errors: name them from the live metadata when it is at hand.
        if let value, value.count > 4 { _ = try? await coderFactory() }
        return try HashiBridgeRequestStatus.decodeState(value, moduleName: { self.moduleName($0) },
                                                        moduleError: { self.moduleError($0, $1) })
    }

    func incomingRequestHash(ethereumTxHash: Data) async throws -> Data? {
        try await incomingRequestHash(ethereumTxHash: ethereumTxHash, at: finalizedBlock())
    }

    private func incomingRequestHash(ethereumTxHash: Data, at finalized: String) async throws -> Data? {
        let key = HashiBridgeContract.loadToIncomingRequestHashKey(ethereumTxHash: ethereumTxHash)
        let value: String? = try await call(RPCMethod.getStorage, [key.toHex(includePrefix: true), finalized])
        guard let value else { return nil }
        let data = try EthereumHex.data(value, length: 32)
        return data.contains(where: { $0 != 0 }) ? data : nil
    }

    func incomingRequest(ethereumTxHash: Data) async throws -> (Data, HashiBridgeRequestState?)? {
        let block = try await finalizedBlock()
        guard let hash = try await incomingRequestHash(ethereumTxHash: ethereumTxHash, at: block) else { return nil }
        return (hash, try await requestState(hash, at: block))
    }

    func approvedRequest(_ requestHash: Data) async throws -> HashiBridgeApprovedRequest? {
        let json: JSON = try await call(HashiBridgeRPC.getApprovedRequests, [
            JSONAny([EthereumHex.string(requestHash)]), JSONAny(HashiBridgeContract.networkId)
        ])
        let rows = try HashiBridgeParser.approvedRequests(json)
        guard rows.count <= 1 else { throw HashiBridgeError.malformedResponse("getApprovedRequests") }
        return rows.first
    }

    func accountRequests(account: String) async throws -> [Data] {
        // The optional status filter is left out: every status is wanted.
        let json: JSON = try await call(HashiBridgeRPC.getAccountRequests, [account])
        return try HashiBridgeParser.accountRequests(json)
    }

    func outgoingTransfers(_ hashes: [Data]) async throws -> [HashiBridgeOutgoingRequest] {
        guard !hashes.isEmpty else { return [] }
        let json: JSON = try await call(HashiBridgeRPC.getRequests, [
            JSONAny(hashes.map { EthereumHex.string($0) }), JSONAny(HashiBridgeContract.networkId), JSONAny(true)
        ])
        return try HashiBridgeParser.outgoingTransfers(json)
    }

    func requests(_ hash: Data) async throws -> [HashiBridgeRequestRow] {
        let json: JSON = try await call(HashiBridgeRPC.getRequests, [
            JSONAny([EthereumHex.string(hash)]), JSONAny(HashiBridgeContract.networkId), JSONAny(true)
        ])
        return try HashiBridgeParser.requests(json)
    }

    func finalizedBlockNumber() async throws -> Int {
        let number = try await blocks.finalizedBlockNumber()
        guard let value = Int(exactly: number) else { throw HashiBridgeError.statusUnavailable }
        return value
    }

    func findInclusion(of extrinsicHash: String, from start: Int, until end: Int) async throws -> (inclusion: Inclusion?, next: Int) {
        try await findInclusion(of: extrinsicHash, from: start, until: end, maximumBlocks: 24)
    }

    /// Looks for `extrinsicHash` in the finalized blocks `from ..< until`.
    /// Returns the inclusion, or where to continue next time.
    func findInclusion(of extrinsicHash: String, from start: Int, until end: Int,
                       maximumBlocks: Int) async throws -> (inclusion: Inclusion?, next: Int) {
        guard let wanted = Sora2PendingSubmissionStore.normalizedHash(extrinsicHash) else {
            throw HashiBridgeError.malformedResponse("extrinsic hash")
        }
        let finalized = try await blocks.finalizedBlockNumber()
        var block = start
        var scanned = 0
        while block < end, BigUInt(block) <= finalized, scanned < maximumBlocks {
            // A finalized block the node cannot serve right now is looked at again next
            // time, never skipped: skipping it could call an included transfer "not included".
            guard let canonical = try await blocks.canonicalExtrinsicHashes(at: block, notAfter: finalized) else { break }
            if let index = canonical.extrinsicIndices[wanted] {
                return (Inclusion(blockNumber: block, blockHash: canonical.blockHash, extrinsicIndex: index), block)
            }
            block += 1
            scanned += 1
        }
        return (nil, block)
    }

    /// The app's current runtime coder; also remembers the pallet names for error texts.
    func coderFactory() async throws -> RuntimeCoderFactoryProtocol {
        guard let runtime else { throw HashiBridgeError.statusUnavailable }
        let factoryOperation = runtime.fetchCoderFactoryOperation()
        let factory: RuntimeCoderFactoryProtocol = try await withCheckedThrowingContinuation { continuation in
            factoryOperation.completionBlock = {
                do { continuation.resume(returning: try factoryOperation.extractNoCancellableResultData()) }
                catch { continuation.resume(throwing: error) }
            }
            OperationManagerFacade.sharedDefaultQueue.addOperation(factoryOperation)
        }
        let tables = Self.moduleTables(factory.metadata)
        lock.withLock {
            moduleNames = tables.names
            moduleErrors = tables.errors
        }
        return factory
    }

    /// The pallets' names and their errors' names by index, from a runtime's metadata.
    static func moduleTables(_ metadata: RuntimeMetadata) -> (names: [Int: String], errors: [Int: [String]]) {
        var names: [Int: String] = [:]
        var errors: [Int: [String]] = [:]
        for module in metadata.modules {
            names[Int(module.index)] = module.name
            if let list = try? module.errors(using: metadata.schemaResolver) { errors[Int(module.index)] = list.map(\.name) }
        }
        return (names, errors)
    }

    func events(atBlock blockHash: String) async throws -> [HashiBridgeEventRecord] {
        let factory = try await coderFactory()
        let version = try await blocks.runtimeVersion(at: "0x" + blockHash)
        guard version.specVersion == factory.specVersion else { throw HashiBridgeError.statusUnavailable }
        let blockHashData = try Data(hexStringSSF: "0x" + blockHash)
        let storageKey = try StorageKeyFactory().key(from: .events)
        let storage = StorageRequestFactory(remoteFactory: StorageKeyFactory(),
                                            operationManager: OperationManagerFacade.sharedManager)
        let wrapper: CompoundOperationWrapper<[StorageResponse<[EventRecord]>]> = storage.queryItems(
            engine: engine, keys: { [storageKey] }, factory: { factory }, storagePath: .events, at: blockHashData
        )
        let records: [EventRecord] = try await withCheckedThrowingContinuation { continuation in
            wrapper.targetOperation.completionBlock = {
                do {
                    guard let value = try wrapper.targetOperation.extractNoCancellableResultData().first?.value else {
                        throw HashiBridgeError.statusUnavailable
                    }
                    continuation.resume(returning: value)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            OperationManagerFacade.sharedDefaultQueue.addOperations(wrapper.allOperations, waitUntilFinished: false)
        }
        return records.map {
            HashiBridgeEventRecord(extrinsicIndex: $0.extrinsicIndex, section: $0.event.section,
                                   method: $0.event.method, data: $0.event.data)
        }
    }
}
