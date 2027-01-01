// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

#if DEBUG
import BigInt
import Foundation
import IrohaCrypto
import SoraKeystore
import SSFUtils

/// Debug builds only, started with `-HashiBridgeFixture 1`: a SORA chain and an
/// Ethereum chain that live in a file in the app's container, with the app's
/// real bridge service, store, signer and recovery code running against them.
///
/// Nothing touches a network and no wallet key is read: the Ethereum key is the
/// public test phrase's (abandon … about). Because the chain and the transfers
/// are files, an app that is killed and started again continues exactly where a
/// real one would: the transfer is on disk, and the chain still holds what it was sent.
///
/// The chain moves when it is looked at (an extrinsic enters a block on its
/// second look, a transaction is mined on its second look, and so on), so a UI
/// test sees every state in order whatever the machine's speed.
///
/// Launch arguments:
/// - `-HashiBridgeFixtureFile <path>`: a control file read on every access, words of `key=value`:
///   `bridge=open|noReport|staleReport|signersDown|guardian|stalled|recovering|inactive|unavailable`,
///   `eth=ok|wrongChain|down`, `wallet=phrase|noPhrase`, `limit=reached`, `liquidity=short`,
///   `lowEth=1`, `refuse=1` (the node refuses a broadcast), `used=1` (every payout was already made),
///   `hold=registry,inclusion,signers,mining,confirmations,import,done` (the chain stops before that step).
///   What the chain was sent is mirrored to `<path>.state.json` for the test to read.
/// - `-HashiBridgeFixtureReset 1`: start from an empty chain and an empty history.
/// - `-HashiBridgeFixtureSamples 1`: on an empty history, one sample transfer in every state.
final class HashiBridgeFixtureChain: HashiBridgeSoraReading, HashiBridgeSoraSubmitting, HashiBridgeSignerReportFetching,
    EthereumRPCTransport, @unchecked Sendable {
    static let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
    static let ethereumAccount = EthereumAddress(pinned: "0x9858EfFD232B4033E47d90003D41EC34EcaEda94")
    /// The app's fixture chain: in Application Support, steered by the launch arguments.
    static let shared: HashiBridgeFixtureChain = {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil,
                                                    create: true)) ?? FileManager.default.temporaryDirectory
        let defaults = UserDefaults.standard
        return HashiBridgeFixtureChain(directory: support.appendingPathComponent("HashiBridgeFixture", isDirectory: true),
                                       controlFile: defaults.string(forKey: "HashiBridgeFixtureFile").map { URL(fileURLWithPath: $0) },
                                       reset: defaults.bool(forKey: "HashiBridgeFixtureReset"))
    }()

    // MARK: The world

    static let xor = HashiBridgeContract.xorAssetId
    static let val = HashiBridgeContract.valAssetId
    static let pswap = "0x0200050000000000000000000000000000000000000000000000000000000000"
    static let dai = "0x0200060000000000000000000000000000000000000000000000000000000000"
    static let eth = "0x0200070000000000000000000000000000000000000000000000000000000000"
    static let usdt = "0x0083a6b3fbc6edae06f115c8953ddd7cbfba0b74579d6ea190f96853073b76f4"

    static let xorToken = EthereumAddress(pinned: "0x1d03ebbd6be00b805702dde42313dcf44ac1a6eb")
    static let pswapToken = EthereumAddress(pinned: "0x519c1001d550c0a1dae7d1fc220f7d14c2a521bb")
    static let valToken = EthereumAddress(pinned: "0xe88f8313e61a97cec1871ee37fbbe2a8bf3ed1e4")
    static let daiToken = EthereumAddress(pinned: "0x6b175474e89094c44da98b954eedeac495271d0f")
    static let usdtToken = EthereumAddress(pinned: "0xdac17f958d2ee523a2206206994597c13d831ec7")
    static let peer = EthereumAddress(pinned: "0x1ee82c15820c4a6b8ad9751b32d3b0c950d02d00")

    private static func asset(_ id: String, _ kind: HashiBridgeAssetKind, token: EthereumAddress? = nil, decimals: Int? = nil) -> HashiBridgeRegisteredAsset {
        HashiBridgeRegisteredAsset(assetId: id, kind: kind, soraPrecision: 18, registryToken: token, registryDecimals: decimals)
    }

    static let assets: [HashiBridgeRegisteredAsset] = [
        asset(xor, .thischain), asset(pswap, .thischain),
        asset(val, .sidechainOwned, token: valToken, decimals: 18),
        asset(dai, .sidechain, token: daiToken, decimals: 18),
        asset(eth, .sidechain, token: .zero, decimals: 18),
        asset(usdt, .sidechain, token: usdtToken, decimals: 6)
    ]

    static let names: [String: (symbol: String, name: String)] = [
        xor: ("XOR", "SORA"), pswap: ("PSWAP", "Polkaswap"), val: ("VAL", "SORA Validator Token"),
        dai: ("DAI", "Dai"), eth: ("ETH", "Ether"), usdt: ("USDT", "Tether USD")
    ]

    /// The token logos in the app's bundle, so the fixture's screens show the ones the live screens do.
    private static let artwork = R.file.whitelistJson().flatMap { try? Data(contentsOf: $0) }
        .flatMap { AssetWhitelist.decode($0, source: .bundled) } ?? .empty

    /// The ERC-20 of each asset on the fixture's Ethereum (zero for ETH).
    static let tokens: [String: EthereumAddress] = [
        xor: xorToken, pswap: pswapToken, val: valToken, dai: daiToken, eth: .zero, usdt: usdtToken
    ]
    private static let limited: Set<String> = [xor, val, dai, eth]

    static func units(_ whole: Int, _ decimals: Int = 18, thousandths: Int = 0) -> BigUInt {
        (BigUInt(whole) * 1000 + BigUInt(thousandths)) * BigUInt(10).power(decimals - 3)
    }

    private static let soraFee = BigUInt(7) * BigUInt(10).power(14)
    private static let baseFee = BigUInt(8_500_000_000)
    private static let priorityFee = BigUInt(1_000_000_000)

    // MARK: What is kept in the file

    struct Extrinsic: Codable {
        var hash: String
        var from: String
        var assetId: String
        var amount: String
        var ethAmount: String
        var recipient: String
        var eraStart: Int
        var eraEnd: Int
        var requestHash: String
        var looks = 0
        var block: Int?
    }

    struct Request: Codable {
        var hash: String
        var incoming: Bool
        var status: String
        var errors: [String] = []
        var looks = 0
        /// A sample's request: it stays as it is.
        var fixed = false
        var assetId: String = ""
        var ethAmount: String = "0"
        /// Outgoing: the Ethereum recipient.
        var recipient: String = ""
        /// Incoming: what SORA credits when the request is done.
        var soraAmount: String = "0"
    }

    struct Transaction: Codable {
        var hash: String
        var raw: String
        var nonce: Int
        var looks = 0
        /// A sample's transaction: it is never mined.
        var fixed = false
        /// Replaced by a later transaction at the same nonce.
        var dropped = false
        var minedBlock: Int?
        var succeeded: Bool?
    }

    struct Counters: Codable {
        /// SORA transfers handed to the node.
        var soraSubmissions = 0
        /// Every `eth_sendRawTransaction` the node received, repeats of the same bytes included.
        var ethereumBroadcasts = 0
        /// Broadcasts the node refused.
        var ethereumRefusals = 0
    }

    struct State: Codable {
        var soraBlock = 24_000_100
        var ethBlock = 24_000_000
        var nonce = 4
        var extrinsicCounter = 0
        var soraBalances: [String: String] = [:]
        var ethBalance = "0"
        var tokenBalances: [String: String] = [:]
        var allowances: [String: String] = [:]
        var extrinsics: [Extrinsic] = []
        var requests: [Request] = []
        var transactions: [Transaction] = []
        var usedHashes: [String] = []
        var counters = Counters()
        var seeded = false
    }

    /// What the test set from outside (the control file).
    struct Control {
        var bridge = "open"
        var ethereum = "ok"
        var noPhrase = false
        var limitReached = false
        var liquidityShort = false
        var lowEth = false
        var refuse = false
        var used = false
        var holds: Set<String> = []

        init(text: String?) {
            for word in (text ?? "").split(whereSeparator: { $0.isWhitespace }).map(String.init) {
                let parts = word.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else {
                    // One bare word: the state by its name.
                    switch word {
                    case "wrongChain": ethereum = "wrongChain"
                    case "ethDown": ethereum = "down"
                    case "noPhrase": noPhrase = true
                    case "lowEth": lowEth = true
                    default: bridge = word
                    }
                    continue
                }
                switch parts[0] {
                case "bridge": bridge = parts[1]
                case "eth": ethereum = parts[1]
                case "wallet": noPhrase = parts[1] == "noPhrase"
                case "limit": limitReached = parts[1] == "reached"
                case "liquidity": liquidityShort = parts[1] == "short"
                case "lowEth": lowEth = parts[1] == "1"
                case "refuse": refuse = parts[1] == "1"
                case "used": used = parts[1] == "1"
                case "hold": holds = Set(parts[1].split(separator: ",").map(String.init))
                default: break
                }
            }
        }
    }

    private let lock = NSLock()
    private var state = State()
    /// Signed and dry-run, not yet handed to the node (by extrinsic hash).
    private var prepared: [String: Extrinsic] = [:]
    let directory: URL
    private let controlFile: URL?
    private var stateURL: URL { directory.appendingPathComponent("chain.json") }
    var storeDirectory: URL { directory.appendingPathComponent("store", isDirectory: true) }

    /// A chain kept in `directory` (made if missing; emptied first with `reset`), steered by `controlFile`.
    /// Opening a directory again continues the chain it holds: that is the restarted app.
    init(directory: URL, controlFile: URL? = nil, reset: Bool = false) {
        self.directory = directory
        self.controlFile = controlFile
        if reset { try? FileManager.default.removeItem(at: directory) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: stateURL), let saved = try? JSONDecoder().decode(State.self, from: data) {
            state = saved
        } else {
            state = Self.genesis()
        }
        save()
    }

    private static func genesis() -> State {
        var state = State()
        state.soraBalances = [
            xor: String(units(1250, thousandths: 500)), pswap: String(units(125_000)), val: String(units(840)),
            dai: String(units(60_000)), eth: String(units(2)), usdt: String(units(5000))
        ]
        state.ethBalance = String(units(0, thousandths: 420))
        state.tokenBalances = [
            xorToken.lowercased: String(units(42)), pswapToken.lowercased: String(units(9000)), valToken.lowercased: String(units(310)),
            daiToken.lowercased: String(units(1500)), usdtToken.lowercased: String(units(2500, 6))
        ]
        // USDT carries an old allowance that is too small: it must be set to zero before a new one.
        state.allowances = [usdtToken.lowercased: "1000000"]
        return state
    }

    // MARK: The service over this chain

    /// The app's real bridge service for `account`, on this chain and on a transfer store of its
    /// own (never the folder real transfers are kept in).
    static func makeService(account: AccountItem) -> HashiBridgeServicing? {
        shared.makeService(account: account, samples: UserDefaults.standard.bool(forKey: "HashiBridgeFixtureSamples"))
    }

    /// `activity`: what is in flight in the process the service runs in (a test passes a new one for a restarted app).
    func makeService(account: AccountItem, samples: Bool = false, pollInterval: TimeInterval = 1, refusedRelease: TimeInterval = 12,
                     activity: HashiBridgeActivity = .shared) -> HashiBridgeService? {
        guard let store = try? HashiBridgeStore(directory: storeDirectory),
              let endpoint = URL(string: "https://ethereum.fixture.invalid") else { return nil }
        if samples { seedSamples(account: account, store: store) }
        return HashiBridgeService(
            account: account, sora: self, submitter: self,
            ethereum: EthereumRPCClient(endpoints: [endpoint], transport: self),
            keys: HashiBridgeEthereumKeys(settings: InMemorySettingsManager(),
                                          phraseOverride: { [weak self] _ in self?.control.noPhrase == true ? nil : Self.phrase }),
            store: store, reports: self, pollInterval: pollInterval, activity: activity, refusedRelease: refusedRelease,
            assetInfo: { id in
                Self.names[id.lowercased()].map { (symbol: $0.symbol, name: $0.name, icon: Self.artwork.entry(for: id)?.icon) }
            })
    }

    static func transfers(account: String) -> [HashiBridgeTransfer] {
        (try? HashiBridgeStore(directory: shared.storeDirectory).transfers(account: account)) ?? []
    }

    var control: Control {
        Control(text: controlFile.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
    }

    /// What the chain was sent so far.
    var counters: Counters { read { $0.counters } }
    /// The Ethereum transactions the chain holds (samples aside), in the order they arrived.
    var transactions: [Transaction] { read { $0.transactions.filter { !$0.fixed } } }

    /// Writes the chain to its file, and mirrors what it was sent for the test to read.
    private func save() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateURL, options: .atomic)
        guard let path = controlFile?.path else { return }
        let sent = state.transactions.filter { !$0.fixed }
        let mirror: [String: Any] = [
            "soraSubmissions": state.counters.soraSubmissions,
            "ethereumBroadcasts": state.counters.ethereumBroadcasts,
            "ethereumRefusals": state.counters.ethereumRefusals,
            "soraExtrinsics": state.extrinsics.count,
            "ethereumTransactions": sent.count,
            "minedTransactions": sent.filter { $0.minedBlock != nil }.count,
            "nonces": sent.map(\.nonce),
            "usedHashes": state.usedHashes.count
        ]
        if let json = try? JSONSerialization.data(withJSONObject: mirror, options: [.sortedKeys]) {
            try? json.write(to: URL(fileURLWithPath: path + ".state.json"), options: .atomic)
        }
    }

    private func mutate<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        defer { save() }
        return try body(&state)
    }

    private func read<T>(_ body: (State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(state)
    }

    private static func keccak(_ text: String) -> Data { (try? Data(text.utf8).keccak256()) ?? Data(repeating: 0xEE, count: 32) }

    private static func amount(_ text: String?) -> BigUInt { text.flatMap { BigUInt($0) } ?? 0 }

    // MARK: SORA reads

    func fetchReport() async throws -> HashiBridgeSignerReport? {
        let bridge = control.bridge
        if bridge == "noReport" || bridge == "paused" || bridge == "seenOnChain" { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let reportedAt = Date().addingTimeInterval(bridge == "staleReport" ? -3 * 3600 : -60)
        return HashiBridgeSignerReport(reportedAt: formatter.string(from: reportedAt), activeSigners: bridge == "signersDown" ? 1 : 3,
                                       registeredPeers: 3, requiredSignatures: 3)
    }

    private func requireReachable() throws {
        if control.bridge == "unavailable" { throw HashiBridgeError.statusUnavailable }
    }

    func availabilityInputs(reports: HashiBridgeSignerReportFetching, now: Date) async throws -> HashiBridgeAvailabilityInputs {
        try requireReachable()
        let bridge = control.bridge
        let finalized = read { $0.soraBlock }
        return HashiBridgeAvailabilityInputs(
            specVersion: 142, recovery: bridge == "recovering" ? ["status": Data([1])] : [:], legacyHalt: nil,
            guardianHalt: bridge == "guardian" ? Data([1]) : nil,
            bridgeStatus: bridge == "inactive" ? Data([1]) : Data([0]), finalizedBlock: finalized,
            queuedSubmissionHeights: bridge == "stalled" ? [finalized - 2 * HashiBridgeContract.stalledRequestBlocks] : [],
            peers: 3, pendingPeer: false, report: try await reports.fetchReport(), now: now,
            // Mainnet as it is: no report published, the three signers at work.
            signerActivity: bridge == "seenOnChain"
                ? Array(repeating: HashiBridgeSignerActivity(nonceBefore: 1, nonceNow: 2), count: 3) : [])
    }

    func verifyContracts() async throws { try requireReachable() }

    func denominator() async throws -> BigUInt { BigUInt(10).power(38) }

    func lockedAssets(_ assetId: String) async throws -> BigUInt {
        try requireReachable()
        return control.liquidityShort ? 1 : Self.units(1_000_000_000)
    }

    func transferLimit(assetId: String) async throws -> HashiBridgeTransferLimit? {
        try requireReachable()
        guard Self.limited.contains(assetId.lowercased()) else { return nil }
        let maximum = HashiBridgeContract.defaultTransferLimit
        return HashiBridgeTransferLimit(maximum: maximum, periodBlocks: 600, consumed: control.limitReached ? maximum : 0)
    }

    func registeredAssets() async throws -> [HashiBridgeRegisteredAsset] {
        while control.holds.contains("registry") {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try requireReachable()
        return Self.assets
    }

    func usableBalance(account: String, assetId: String) async throws -> BigUInt {
        try requireReachable()
        return read { Self.amount($0.soraBalances[assetId.lowercased()]) }
    }

    func requestState(_ requestHash: Data) async throws -> HashiBridgeRequestState? {
        try requireReachable()
        let hash = EthereumHex.string(requestHash)
        let holds = control.holds
        return mutate { state -> HashiBridgeRequestState? in
            guard let index = state.requests.firstIndex(where: { $0.hash == hash }) else { return nil }
            var request = state.requests[index]
            if !request.fixed, request.status == HashiBridgeRequestStatus.pending.rawValue {
                request.looks += 1
                if request.incoming {
                    // The peers have imported the deposit; SORA credits it.
                    if request.looks >= 2, !holds.contains("done") {
                        request.status = HashiBridgeRequestStatus.done.rawValue
                        let credited = Self.amount(state.soraBalances[request.assetId]) + Self.amount(request.soraAmount)
                        state.soraBalances[request.assetId] = String(credited)
                    }
                } else if request.looks >= 2, !holds.contains("signers") {
                    request.status = HashiBridgeRequestStatus.approvalsReady.rawValue
                }
                state.requests[index] = request
            }
            return HashiBridgeRequestStatus(rawValue: request.status).map { HashiBridgeRequestState(status: $0, errors: request.errors) }
        }
    }

    func incomingRequestHash(ethereumTxHash: Data) async throws -> Data? {
        try requireReachable()
        let hash = EthereumHex.string(ethereumTxHash)
        let holds = control.holds
        return mutate { state -> Data? in
            let request = Self.keccak("incoming:" + hash)
            let requestHex = EthereumHex.string(request)
            if state.requests.contains(where: { $0.hash == requestHex }) { return request }
            guard let transaction = state.transactions.first(where: { $0.hash == hash }), let mined = transaction.minedBlock,
                  transaction.succeeded == true, state.ethBlock - mined + 1 >= HashiBridgeContract.depositConfirmations,
                  !holds.contains("import"), let deposit = Self.deposit(in: transaction) else { return nil }
            state.requests.append(Request(hash: requestHex, incoming: true, status: HashiBridgeRequestStatus.pending.rawValue,
                                          assetId: deposit.assetId, ethAmount: String(deposit.amount),
                                          soraAmount: String(deposit.soraAmount)))
            return request
        }
    }

    func approvedRequest(_ requestHash: Data) async throws -> HashiBridgeApprovedRequest? {
        try requireReachable()
        let hash = EthereumHex.string(requestHash)
        return read { state -> HashiBridgeApprovedRequest? in
            guard let request = state.requests.first(where: { $0.hash == hash && !$0.incoming }),
                  request.status == HashiBridgeRequestStatus.approvalsReady.rawValue else { return nil }
            return Self.approved(request)
        }
    }

    /// The approved request as `ethBridge_getApprovedRequests` gives it (the fixture's signatures are placeholders).
    private static func approved(_ request: Request) -> HashiBridgeApprovedRequest? {
        guard let hash = try? EthereumHex.data(request.hash, length: 32), let assetId = try? EthereumHex.data(request.assetId, length: 32),
              let recipient = try? EthereumAddress(string: request.recipient) else { return nil }
        let registered = assets.first { $0.assetId == request.assetId }
        let currency: HashiBridgeApprovedRequest.Currency = registered?.registryToken.map { .tokenAddress($0) } ?? .assetId(assetId)
        return HashiBridgeApprovedRequest(
            currency: currency, amount: amount(request.ethAmount), to: recipient, from: peer, txHash: hash, networkId: 0,
            signatures: [0, 1, 0].map {
                .init(rValue: Data(repeating: 0x11, count: 32), sValue: Data(repeating: 0x22, count: 32), vValue: $0)
            })
    }

    func accountRequests(account: String) async throws -> [Data] {
        try requireReachable()
        return read { state in
            state.extrinsics.filter { $0.block != nil }.compactMap { try? EthereumHex.data($0.requestHash, length: 32) }
        }
    }

    func outgoingTransfers(_ hashes: [Data]) async throws -> [HashiBridgeOutgoingRequest] {
        try requireReachable()
        let wanted = Set(hashes.map { EthereumHex.string($0) })
        return read { state in
            state.extrinsics.filter { wanted.contains($0.requestHash) && $0.block != nil }.compactMap { extrinsic in
                guard let hash = try? EthereumHex.data(extrinsic.requestHash, length: 32),
                      let recipient = try? EthereumAddress(string: extrinsic.recipient) else { return nil }
                let status = state.requests.first { $0.hash == extrinsic.requestHash }.flatMap { HashiBridgeRequestStatus(rawValue: $0.status) }
                return HashiBridgeOutgoingRequest(hash: hash, from: extrinsic.from, to: recipient, assetId: extrinsic.assetId,
                                                  amount: Self.amount(extrinsic.amount), blockNumber: extrinsic.block, extrinsicIndex: 1,
                                                  status: status ?? .pending)
            }
        }
    }

    func finalizedBlockNumber() async throws -> Int {
        try requireReachable()
        return read { $0.soraBlock }
    }

    private static func blockHash(_ number: Int) -> String { EthereumHex.string(keccak("sora-block:\(number)"), prefix: false) }

    func findInclusion(of extrinsicHash: String, from start: Int, until end: Int) async throws -> (inclusion: HashiBridgeInclusion?, next: Int) {
        try requireReachable()
        let holds = control.holds
        return mutate { state in
            guard let index = state.extrinsics.firstIndex(where: { $0.hash == extrinsicHash.lowercased() }) else {
                return (nil, max(start, min(end, state.soraBlock + 1)))
            }
            var extrinsic = state.extrinsics[index]
            if extrinsic.block == nil {
                extrinsic.looks += 1
                if extrinsic.looks >= 2, !holds.contains("inclusion") {
                    // Finalized in the next block: the tokens leave, the fee is paid, the bridge registers the request.
                    state.soraBlock += 1
                    extrinsic.block = state.soraBlock
                    let amount = Self.amount(extrinsic.amount)
                    let balance = Self.amount(state.soraBalances[extrinsic.assetId])
                    state.soraBalances[extrinsic.assetId] = String(balance > amount ? balance - amount : 0)
                    let xor = Self.amount(state.soraBalances[Self.xor])
                    state.soraBalances[Self.xor] = String(xor > Self.soraFee ? xor - Self.soraFee : 0)
                    state.requests.append(Request(hash: extrinsic.requestHash, incoming: false,
                                                  status: HashiBridgeRequestStatus.pending.rawValue, assetId: extrinsic.assetId,
                                                  ethAmount: extrinsic.ethAmount, recipient: extrinsic.recipient))
                }
                state.extrinsics[index] = extrinsic
            }
            guard let block = extrinsic.block, block >= start, block < end else {
                return (nil, max(start, min(end, state.soraBlock + 1)))
            }
            return (HashiBridgeInclusion(blockNumber: block, blockHash: Self.blockHash(block), extrinsicIndex: 1), block)
        }
    }

    func events(atBlock blockHash: String) async throws -> [HashiBridgeEventRecord] {
        try requireReachable()
        return read { state in
            state.extrinsics.filter { $0.block.map(Self.blockHash) == blockHash }.flatMap { extrinsic in
                [HashiBridgeEventRecord(extrinsicIndex: 1, section: HashiBridgeContract.palletName,
                                        method: HashiBridgeContract.requestRegisteredEvent,
                                        data: .arrayValue([.stringValue(extrinsic.requestHash)])),
                 HashiBridgeEventRecord(extrinsicIndex: 1, section: "System", method: "ExtrinsicSuccess", data: .arrayValue([]))]
            }
        }
    }

    // MARK: SORA submissions

    func estimateFee(assetId: String, to: EthereumAddress, amount: BigUInt) async throws -> BigUInt {
        try requireReachable()
        return Self.soraFee
    }

    func prepareAndDryRun(assetId: String, to: EthereumAddress, amount: BigUInt,
                          signed: (_ hash: String, _ era: HashiBridgeEra?) throws -> Void) async throws -> HashiBridgePreparedTransfer {
        try requireReachable()
        if control.limitReached, Self.limited.contains(assetId.lowercased()) { throw HashiBridgeError.transferLimitReached }
        // The fixture has one wallet: the sender is not kept.
        let account = ""
        let extrinsic: Extrinsic = mutate { state in
            state.extrinsicCounter += 1
            let hash = EthereumHex.string(Self.keccak("extrinsic:\(state.extrinsicCounter):\(assetId):\(amount):\(to.lowercased)"))
            let registered = Self.assets.first { $0.assetId == assetId.lowercased() }
            let ethAmount = HashiBridgeAmountRule.ethereumAmount(
                soraAmount: amount, kind: registered?.kind ?? .thischain, soraPrecision: 18,
                ethDecimals: registered?.registryDecimals ?? 18, factor: 1)
            return Extrinsic(hash: hash, from: account, assetId: assetId.lowercased(), amount: String(amount), ethAmount: String(ethAmount),
                             recipient: to.checksummed, eraStart: state.soraBlock, eraEnd: state.soraBlock + 64,
                             requestHash: EthereumHex.string(Self.keccak("request:" + hash)))
        }
        try signed(extrinsic.hash, HashiBridgeEra(start: extrinsic.eraStart, endExclusive: extrinsic.eraEnd))
        lock.withLock { prepared[extrinsic.hash] = extrinsic }
        return HashiBridgePreparedTransfer(fee: Self.soraFee, hash: extrinsic.hash,
                                           era: HashiBridgeEra(start: extrinsic.eraStart, endExclusive: extrinsic.eraEnd),
                                           prepared: nil, rawFee: String(Self.soraFee))
    }

    func submit(_ prepared: HashiBridgePreparedTransfer) async -> HashiBridgeSoraSubmission {
        guard let extrinsic = lock.withLock({ self.prepared.removeValue(forKey: prepared.hash) }) else {
            return .notSent(reason: "unknown transfer")
        }
        mutate { state in
            state.counters.soraSubmissions += 1
            if !state.extrinsics.contains(where: { $0.hash == extrinsic.hash }) { state.extrinsics.append(extrinsic) }
        }
        return .sent(hash: prepared.hash)
    }

    func era(of extrinsicHash: String) -> HashiBridgeEra? {
        read { state in
            state.extrinsics.first { $0.hash == extrinsicHash.lowercased() }.map { HashiBridgeEra(start: $0.eraStart, endExclusive: $0.eraEnd) }
        }
    }

    // MARK: Ethereum JSON-RPC

    private struct Revert: Error { let reason: String }
    private struct Rejection: Error { let message: String }

    func post(_ url: URL, body: Data) async throws -> Data {
        let control = self.control
        guard control.ethereum != "down", let request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let method = request["method"] as? String else { throw URLError(.notConnectedToInternet) }
        let params = request["params"] as? [Any] ?? []
        var reply: [String: Any] = ["jsonrpc": "2.0", "id": request["id"] ?? 1]
        do {
            reply["result"] = try answer(method, params, control: control)
        } catch let revert as Revert {
            reply["error"] = ["code": 3, "message": "execution reverted: " + revert.reason]
        } catch let rejection as Rejection {
            reply["error"] = ["code": -32000, "message": rejection.message]
        }
        return try JSONSerialization.data(withJSONObject: reply)
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func answer(_ method: String, _ params: [Any], control: Control) throws -> Any {
        func address(_ index: Int) -> EthereumAddress { EthereumAddress(pinned: params.count > index ? params[index] as? String ?? "" : "") }
        func callObject() -> (to: EthereumAddress, data: Data) {
            let call = params.first as? [String: Any] ?? [:]
            return (EthereumAddress(pinned: call["to"] as? String ?? ""), (try? EthereumHex.data(call["data"] as? String ?? "0x")) ?? Data())
        }
        switch method {
        case "eth_chainId":
            return control.ethereum == "wrongChain" ? "0x5" : "0x1"
        case "eth_blockNumber":
            // Ethereum moves on between two looks at a deposit's confirmations.
            let head: Int = mutate { state in
                if !control.holds.contains("confirmations") { state.ethBlock += 10 }
                return state.ethBlock
            }
            return EthereumHex.quantity(BigUInt(head))
        case "eth_getBalance":
            var balance = BigUInt(0)
            if address(0) == Self.ethereumAccount {
                balance = control.lowEth ? Self.units(0, thousandths: 1) / 10 : read { Self.amount($0.ethBalance) }
            } else if address(0) == HashiBridgeContract.bridge {
                balance = Self.units(1_000_000)
            }
            return EthereumHex.quantity(balance)
        case "eth_getCode":
            let contracts = Set(Self.tokens.values.filter { !$0.isZero } + [HashiBridgeContract.bridge, HashiBridgeContract.valMaster])
            return contracts.contains(address(0)) ? "0x6080" : "0x"
        case "eth_getTransactionCount":
            let pending = params.count > 1 && (params[1] as? String) == "pending"
            let count: Int = read { state in
                guard pending else { return state.nonce }
                let waiting = state.transactions.filter { !$0.fixed && !$0.dropped && $0.minedBlock == nil }.map { $0.nonce + 1 }
                return max(state.nonce, waiting.max() ?? 0)
            }
            return EthereumHex.quantity(BigUInt(count))
        case "eth_maxPriorityFeePerGas":
            return EthereumHex.quantity(Self.priorityFee)
        case "eth_getBlockByNumber":
            // The fixture's Ethereum finalizes every block at once: "finalized" is its head. A block asked for by
            // its number is that block; its hash is made from the number (`blockHash`).
            let head = BigUInt(read { $0.ethBlock })
            let tag = params.first as? String ?? "latest"
            let number = ["latest", "finalized", "safe", "pending"].contains(tag) ? head : ((try? EthereumHex.parseQuantity(tag)) ?? head)
            return ["baseFeePerGas": EthereumHex.quantity(Self.baseFee), "number": EthereumHex.quantity(number),
                    "hash": Self.blockHash(number)]
        case "eth_getTransactionByHash":
            let hash = (params.first as? String ?? "").lowercased()
            let known = read { state in state.transactions.contains { $0.hash == hash && !$0.dropped } }
            if known { return ["hash": hash] }
            return NSNull()
        case "eth_estimateGas":
            let call = callObject()
            return EthereumHex.quantity(try estimate(to: call.to, data: call.data, control: control))
        case "eth_getTransactionReceipt":
            return receipt(of: (params.first as? String ?? "").lowercased(), control: control) ?? NSNull()
        case "eth_sendRawTransaction":
            return try accept(raw: params.first as? String ?? "", control: control)
        case "eth_call":
            let call = callObject()
            return try self.call(to: call.to, data: call.data, control: control)
        default:
            throw Rejection(message: "method not found: " + method)
        }
    }

    private static func selector(_ signature: String) -> Data { (try? EthereumABI.selector(signature)) ?? Data() }

    private static func word(_ data: Data, _ index: Int) -> Data { Data(data.dropFirst(4 + index * 32).prefix(32)) }

    private static func addressWord(_ data: Data, _ index: Int) -> EthereumAddress {
        (try? EthereumAddress(data: Data(word(data, index).suffix(20)))) ?? .zero
    }

    private func call(to: EthereumAddress, data: Data, control: Control) throws -> String {
        func uint(_ value: BigUInt) -> String { EthereumHex.string((try? EthereumABI.word(value)) ?? Data()) }
        func addressResult(_ value: EthereumAddress) -> String { EthereumHex.string(Data(repeating: 0, count: 12) + value.data) }
        switch Data(data.prefix(4)) {
        case Self.selector(HashiBridgeABI.used):
            let hash = EthereumHex.string(Self.word(data, 0))
            let used = control.used || read { $0.usedHashes.contains(hash) }
            return uint(used ? 1 : 0)
        case Self.selector(HashiBridgeABI.decimals):
            return uint(to == Self.usdtToken ? 6 : 18)
        case Self.selector(HashiBridgeABI.balanceOf):
            let owner = Self.addressWord(data, 0)
            if owner == HashiBridgeContract.bridge { return uint(Self.units(1_000_000_000)) }
            let balance = owner == Self.ethereumAccount ? read { Self.amount($0.tokenBalances[to.lowercased]) } : BigUInt(0)
            return uint(balance)
        case Self.selector(HashiBridgeABI.allowance):
            return uint(read { Self.amount($0.allowances[to.lowercased]) })
        case Self.selector(HashiBridgeABI.acceptedEthTokens):
            return uint([Self.daiToken, Self.usdtToken].contains(Self.addressWord(data, 0)) ? 1 : 0)
        case Self.selector(HashiBridgeABI.sidechainTokens):
            let assetId = EthereumHex.string(Self.word(data, 0))
            return addressResult([Self.xor: Self.xorToken, Self.pswap: Self.pswapToken][assetId] ?? .zero)
        case Self.selector(HashiBridgeABI.sidechainTokensByAddress):
            let token = Self.addressWord(data, 0)
            return [Self.xorToken: Self.xor, Self.pswapToken: Self.pswap][token] ?? EthereumHex.string(Data(repeating: 0, count: 32))
        default:
            throw Revert(reason: "unknown call")
        }
    }

    /// What a transaction to `to` with `data` does, as far as the fixture's contracts go.
    private enum Effect {
        case approve(token: EthereumAddress, amount: BigUInt)
        case deposit(token: EthereumAddress, amount: BigUInt, destination: Data)
        case claim(requestHash: Data, recipient: EthereumAddress, amount: BigUInt, token: EthereumAddress?)
        case other
    }

    private static func effect(to: EthereumAddress, value: BigUInt, data: Data) -> Effect {
        switch Data(data.prefix(4)) {
        case selector(HashiBridgeABI.approve):
            // An allowance for anyone but the bridge does nothing for a deposit.
            guard addressWord(data, 0) == HashiBridgeContract.bridge else { return .other }
            return .approve(token: to, amount: BigUInt(word(data, 1)))
        case selector(HashiBridgeABI.sendERC20ToSidechain):
            return .deposit(token: addressWord(data, 2), amount: BigUInt(word(data, 1)), destination: word(data, 0))
        case selector(HashiBridgeABI.sendEthToSidechain):
            return .deposit(token: .zero, amount: value, destination: word(data, 0))
        case selector(HashiBridgeABI.receiveByEthereumAssetAddress):
            return .claim(requestHash: word(data, 4), recipient: addressWord(data, 2), amount: BigUInt(word(data, 1)), token: addressWord(data, 0))
        case selector(HashiBridgeABI.receiveBySidechainAssetId):
            return .claim(requestHash: word(data, 4), recipient: addressWord(data, 2), amount: BigUInt(word(data, 1)),
                          token: tokens[EthereumHex.string(word(data, 0))])
        case selector(HashiBridgeABI.mintTokensByPeers):
            return .claim(requestHash: word(data, 3), recipient: addressWord(data, 2), amount: BigUInt(word(data, 1)), token: addressWord(data, 0))
        default:
            return .other
        }
    }

    private func estimate(to: EthereumAddress, data: Data, control: Control) throws -> BigUInt {
        switch Self.effect(to: to, value: 0, data: data) {
        case .approve:
            return 46_000
        case let .deposit(token, amount, _):
            let allowance = read { Self.amount($0.allowances[token.lowercased]) }
            if !token.isZero, allowance < amount { throw Revert(reason: "ERC20: transfer amount exceeds allowance") }
            return token.isZero ? 24_000 : 52_000
        case let .claim(requestHash, _, _, _):
            let hash = EthereumHex.string(requestHash)
            let used = control.used || read { $0.usedHashes.contains(hash) }
            if used { throw Revert(reason: "TX hash already used") }
            return 150_000
        case .other:
            return 21_000
        }
    }

    private func accept(raw: String, control: Control) throws -> String {
        let bytes = try EthereumHex.data(raw)
        let fields = try HashiBridgeRawTransaction.decode(bytes)
        let hash = EthereumHex.string((try? bytes.keccak256()) ?? Data())
        let nonce = Int(fields.nonce)
        return try mutate { state -> String in
            state.counters.ethereumBroadcasts += 1
            // The identical bytes again (a rebroadcast): known already.
            if state.transactions.contains(where: { $0.hash == hash }) { return hash }
            if control.refuse {
                state.counters.ethereumRefusals += 1
                throw Rejection(message: "max fee per gas less than block base fee")
            }
            if nonce < state.nonce || state.transactions.contains(where: { $0.nonce == nonce && $0.minedBlock != nil }) {
                throw Rejection(message: "nonce too low")
            }
            // A later transaction at the same nonce replaces the one before it.
            for index in state.transactions.indices where state.transactions[index].nonce == nonce && !state.transactions[index].fixed {
                state.transactions[index].dropped = true
            }
            state.transactions.append(Transaction(hash: hash, raw: raw, nonce: nonce))
            return hash
        }
    }

    private static func deposit(in transaction: Transaction) -> (assetId: String, amount: BigUInt, soraAmount: BigUInt)? {
        guard let bytes = try? EthereumHex.data(transaction.raw), let fields = try? HashiBridgeRawTransaction.decode(bytes),
              case let .deposit(token, amount, _) = effect(to: fields.to, value: fields.value, data: fields.data),
              let assetId = tokens.first(where: { $0.value == token })?.key else { return nil }
        let decimals = assets.first { $0.assetId == assetId }?.registryDecimals ?? 18
        return (assetId, amount, amount * BigUInt(10).power(18 - decimals))
    }

    /// Mines `transaction`: the contracts do what the call says.
    private static func mine(_ transaction: inout Transaction, fields: HashiBridgeRawTransaction.Fields, in state: inout State) {
        state.ethBlock += 1
        transaction.minedBlock = state.ethBlock
        transaction.succeeded = true
        state.nonce = max(state.nonce, transaction.nonce + 1)
        let spent = fields.gasLimit * baseFee + fields.value
        var ether = amount(state.ethBalance)
        ether = ether > spent ? ether - spent : 0
        switch effect(to: fields.to, value: fields.value, data: fields.data) {
        case let .approve(token, value):
            state.allowances[token.lowercased] = String(value)
        case let .deposit(token, value, _) where !token.isZero:
            let allowance = amount(state.allowances[token.lowercased])
            let balance = amount(state.tokenBalances[token.lowercased])
            if allowance < value || balance < value {
                transaction.succeeded = false
            } else {
                state.allowances[token.lowercased] = String(allowance - value)
                state.tokenBalances[token.lowercased] = String(balance - value)
            }
        case let .claim(requestHash, recipient, value, token):
            let request = EthereumHex.string(requestHash)
            if state.usedHashes.contains(request) {
                transaction.succeeded = false
            } else {
                state.usedHashes.append(request)
                if recipient == ethereumAccount, let token {
                    if token.isZero {
                        ether += value
                    } else {
                        state.tokenBalances[token.lowercased] = String(amount(state.tokenBalances[token.lowercased]) + value)
                    }
                }
            }
        default:
            break
        }
        state.ethBalance = String(ether)
    }

    private static func logs(of transaction: Transaction, fields: HashiBridgeRawTransaction.Fields) -> [[String: Any]] {
        guard transaction.succeeded == true else { return [] }
        switch effect(to: fields.to, value: fields.value, data: fields.data) {
        case let .deposit(token, value, destination):
            let assetId = tokens.first { $0.value == token }?.key ?? eth
            let data = destination + ((try? EthereumABI.word(value)) ?? Data()) + Data(repeating: 0, count: 12) + token.data
                + ((try? EthereumHex.data(assetId)) ?? Data(repeating: 0, count: 32))
            return [["address": HashiBridgeContract.bridge.lowercased, "topics": [EthereumHex.string(HashiBridgeReceiptRule.depositTopic)],
                     "data": EthereumHex.string(data)]]
        case let .claim(requestHash, recipient, value, token):
            if fields.to == HashiBridgeContract.valMaster, let token {
                let topics = [HashiBridgeReceiptRule.transferTopic, Data(repeating: 0, count: 32), Data(repeating: 0, count: 12) + recipient.data]
                return [["address": token.lowercased, "topics": topics.map { EthereumHex.string($0) },
                         "data": EthereumHex.string((try? EthereumABI.word(value)) ?? Data())]]
            }
            return [["address": HashiBridgeContract.bridge.lowercased, "topics": [EthereumHex.string(HashiBridgeReceiptRule.withdrawalTopic)],
                     "data": EthereumHex.string(requestHash)]]
        default:
            return []
        }
    }

    private func receipt(of hash: String, control: Control) -> [String: Any]? {
        mutate { state -> [String: Any]? in
            guard let index = state.transactions.firstIndex(where: { $0.hash == hash }) else { return nil }
            var transaction = state.transactions[index]
            guard let bytes = try? EthereumHex.data(transaction.raw), let fields = try? HashiBridgeRawTransaction.decode(bytes) else { return nil }
            if transaction.minedBlock == nil {
                guard !transaction.fixed, !transaction.dropped else { return nil }
                transaction.looks += 1
                if transaction.looks >= 2, !control.holds.contains("mining") { Self.mine(&transaction, fields: fields, in: &state) }
                state.transactions[index] = transaction
            }
            guard let block = transaction.minedBlock else { return nil }
            return ["status": transaction.succeeded == true ? "0x1" : "0x0", "blockNumber": EthereumHex.quantity(BigUInt(block)),
                    "blockHash": Self.blockHash(BigUInt(block)),
                    "transactionHash": transaction.hash, "logs": Self.logs(of: transaction, fields: fields)]
        }
    }

    /// The fixture's block hash at a height (its chain never reorganizes).
    static func blockHash(_ number: BigUInt) -> String {
        let hex = String(number, radix: 16)
        return "0x" + String(repeating: "b", count: max(0, 64 - hex.count)) + hex
    }

    // MARK: Samples: one transfer in every state

    static func sampleId(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)) ?? UUID()
    }

    private static func hash(_ byte: UInt8) -> String { "0x" + String(repeating: String(format: "%02x", byte), count: 32) }

    /// Fills an empty history with one transfer in every state, each with what the chain must hold for it to stay
    /// there under the real service: a request with a fixed status, a signed transaction that is never mined.
    // swiftlint:disable:next function_body_length
    private func seedSamples(account: AccountItem, store: HashiBridgeStore) {
        guard !read({ $0.seeded }), ((try? store.transfers(account: account.address)) ?? []).isEmpty else { return }
        let recipient = Self.ethereumAccount
        var requests: [Request] = []
        var transactions: [Transaction] = []
        var used: [String] = []
        var nonce = 900
        let fee = 2 * Self.baseFee + Self.priorityFee

        /// A real signed transaction of the fixture account; `mined` is the block of a settled one.
        func send(_ intent: HashiBridgeEthereumSend.Intent, to: EthereumAddress, data: Data, outcome: HashiBridgeEthereumSend.Outcome? = nil,
                  block: Int? = nil) -> HashiBridgeEthereumSend? {
            nonce += 1
            let transaction = EthereumEIP1559Transaction(chainId: HashiBridgeContract.ethereumChainId, nonce: BigUInt(nonce),
                                                         maxPriorityFeePerGas: Self.priorityFee, maxFeePerGas: fee, gasLimit: 180_000,
                                                         to: to, value: 0, data: data)
            guard let signed = try? EthereumKeyDerivation.withKey(mnemonic: Self.phrase, {
                try EthereumTransactionSigner.sign(transaction, privateKey: $0.privateKey, expectedSigner: recipient)
            }) else { return nil }
            let hash = EthereumHex.string(signed.hash)
            if outcome != .replaced {
                transactions.append(Transaction(hash: hash, raw: EthereumHex.string(signed.raw), nonce: nonce, fixed: true,
                                                minedBlock: outcome == nil ? nil : block ?? 99_000_000,
                                                succeeded: outcome.map { $0 == .succeeded }))
            }
            var result = HashiBridgeEthereumSend(intent: intent, nonce: String(nonce), attempts: [
                .init(hash: hash, raw: EthereumHex.string(signed.raw), maxFeePerGas: String(fee), maxPriorityFeePerGas: String(Self.priorityFee),
                      gasLimit: "180000")
            ])
            result.outcome = outcome
            if outcome != nil, outcome != .replaced {
                result.minedHash = hash
                result.minedBlock = String(block ?? 99_000_000)
            }
            return result
        }

        func request(_ byte: UInt8, _ status: HashiBridgeRequestStatus, asset: String, amount: BigUInt, incoming: Bool = false,
                     errors: [String] = []) -> String {
            let hash = Self.hash(byte)
            requests.append(Request(hash: hash, incoming: incoming, status: status.rawValue, errors: errors, fixed: true, assetId: asset,
                                    ethAmount: String(amount), recipient: recipient.checksummed))
            return hash
        }

        func claim(_ requestHash: String, asset: String, amount: BigUInt, outcome: HashiBridgeEthereumSend.Outcome? = nil) -> [HashiBridgeEthereumSend] {
            guard let chainRequest = requests.first(where: { $0.hash == requestHash }) else { return [] }
            var ready = chainRequest
            ready.status = HashiBridgeRequestStatus.approvalsReady.rawValue
            guard let approved = Self.approved(ready), let assetId = try? EthereumHex.data(asset, length: 32),
                  let plan = try? HashiBridgeClaimRule.plan(for: approved, expecting: .init(
                      requestHash: approved.txHash, assetId: assetId, registeredToken: Self.assets.first { $0.assetId == asset }?.registryToken,
                      ethereumAmount: amount, recipient: recipient)) else { return [] }
            return [send(.claim, to: plan.contract, data: plan.calldata, outcome: outcome)].compactMap { $0 }
        }

        func approval(_ token: EthereumAddress, _ amount: BigUInt, outcome: HashiBridgeEthereumSend.Outcome? = .succeeded) -> HashiBridgeEthereumSend? {
            (try? HashiBridgeABI.approveCall(spender: HashiBridgeContract.bridge, amount: amount)).flatMap {
                send(.approve, to: token, data: $0, outcome: outcome, block: 23_999_000)
            }
        }

        func deposit(_ token: EthereumAddress, _ amount: BigUInt, outcome: HashiBridgeEthereumSend.Outcome? = .succeeded) -> HashiBridgeEthereumSend? {
            guard let accountId = try? SS58AddressFactory().accountId(fromAddress: account.address, type: account.networkType) else { return nil }
            return (try? HashiBridgeABI.sendERC20Call(soraAccountId: accountId, amount: amount, token: token)).flatMap {
                send(.deposit, to: HashiBridgeContract.bridge, data: $0, outcome: outcome)
            }
        }

        let base = Date()
        func make(_ index: Int, _ direction: HashiBridgeDirection, _ state: HashiBridgeState, asset: String = Self.pswap,
                  amount: BigUInt = Self.units(125), decimals: Int = 18, configure: (inout HashiBridgeTransfer) -> Void = { _ in }) -> HashiBridgeTransfer {
            let registered = Self.assets.first { $0.assetId == asset }
            var item = HashiBridgeTransfer(
                id: Self.sampleId(index), direction: direction, soraAccount: account.address, assetId: asset,
                symbol: Self.names[asset]?.symbol ?? "?", assetKind: registered?.kind ?? .thischain,
                amount: String(direction == .incoming && decimals != 18 ? amount * BigUInt(10).power(18 - decimals) : amount),
                ethAmount: String(amount), ethToken: (Self.tokens[asset] ?? .zero).checksummed,
                recipient: direction == .outgoing ? recipient.checksummed : account.address, ethereumAccount: recipient.checksummed,
                soraTxHash: direction == .outgoing ? Self.hash(UInt8(0x50 + index)) : nil, state: state, soraPrecision: 18,
                ethDecimals: decimals, createdAt: base.addingTimeInterval(TimeInterval(-index * 60)), updatedAt: base)
            configure(&item)
            return item
        }

        let pending = request(0xB3, .pending, asset: Self.pswap, amount: Self.units(125))
        let frozen = request(0xB4, .frozen, asset: Self.pswap, amount: Self.units(125))
        let broken = request(0xB5, .broken, asset: Self.pswap, amount: Self.units(125),
                             errors: ["FailedToSendSignedTransaction", "PublicApprovalsRequireSettlement"])
        let readyXor = request(0xB6, .approvalsReady, asset: Self.xor, amount: Self.units(310))
        let claiming = request(0xB7, .approvalsReady, asset: Self.pswap, amount: Self.units(125))
        let claimingVal = request(0xB8, .approvalsReady, asset: Self.val, amount: Self.units(40))
        let reverted = request(0xBE, .approvalsReady, asset: Self.pswap, amount: Self.units(125))
        let paidElsewhere = request(0xBF, .approvalsReady, asset: Self.val, amount: Self.units(12))
        used.append(paidElsewhere)
        let usdtAmount = Self.units(250, 6)
        let samples: [HashiBridgeTransfer] = [
            make(1, .outgoing, .soraSubmitted),
            make(2, .outgoing, .soraSubmitted) { $0.soraAccepted = true },
            make(3, .outgoing, .waitingApprovals) { $0.requestHash = pending },
            make(4, .outgoing, .waitingApprovals) { $0.requestHash = frozen; $0.bridgeStatus = "Frozen" },
            make(5, .outgoing, .waitingApprovals) {
                $0.requestHash = broken; $0.bridgeStatus = "Broken"
                $0.bridgeErrors = "FailedToSendSignedTransaction, PublicApprovalsRequireSettlement"
            },
            make(6, .outgoing, .readyToClaim, asset: Self.xor, amount: Self.units(310)) { $0.requestHash = readyXor },
            make(7, .outgoing, .claimSubmitted) {
                $0.requestHash = claiming; $0.ethereumSends = claim(claiming, asset: Self.pswap, amount: Self.units(125))
            },
            make(8, .outgoing, .claimSubmitted, asset: Self.val, amount: Self.units(40)) {
                // Sent long ago and still not mined: the owner may speed it up.
                $0.requestHash = claimingVal; $0.ethereumSends = claim(claimingVal, asset: Self.val, amount: Self.units(40))
                $0.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)
            },
            make(9, .outgoing, .done) { $0.requestHash = Self.hash(0xC9) },
            make(10, .outgoing, .done) { $0.requestHash = Self.hash(0xCA); $0.alreadyReceived = true },
            make(11, .outgoing, .failed) { $0.error = "RecoveryHalted" },
            make(12, .outgoing, .failed) { $0.error = "notIncluded" },
            make(13, .outgoing, .failed, asset: Self.dai, amount: Self.units(900)) {
                $0.requestHash = Self.hash(0xCD); $0.error = "bridgeFailed"; $0.bridgeErrors = "NotEnoughLockedLiquidity"
            },
            make(14, .outgoing, .readyToClaim) {
                $0.requestHash = reverted; $0.ethereumSends = claim(reverted, asset: Self.pswap, amount: Self.units(125), outcome: .reverted)
                $0.error = "claimReverted"
            },
            make(15, .outgoing, .readyToClaim, asset: Self.val, amount: Self.units(12)) { $0.requestHash = paidElsewhere },
            make(16, .incoming, .approveSubmitted, asset: Self.usdt, amount: usdtAmount, decimals: 6) {
                $0.pendingApprovals = [String(usdtAmount)]; $0.ethereumSends = [approval(Self.usdtToken, usdtAmount, outcome: nil)].compactMap { $0 }
            },
            make(17, .incoming, .approveSubmitted, asset: Self.dai, amount: Self.units(75)) {
                // The approval is mined and the app was closed before the deposit: it waits for its owner.
                $0.ethereumSends = [approval(Self.daiToken, Self.units(75))].compactMap { $0 }
            },
            make(18, .incoming, .depositSubmitted, asset: Self.xor, amount: Self.units(11)) {
                $0.ethereumSends = [approval(Self.xorToken, Self.units(11)), deposit(Self.xorToken, Self.units(11), outcome: nil)].compactMap { $0 }
            },
            make(19, .incoming, .depositConfirmed, asset: Self.xor, amount: Self.units(11)) {
                $0.ethereumSends = [approval(Self.xorToken, Self.units(11)), deposit(Self.xorToken, Self.units(11))].compactMap { $0 }
                $0.ethereumConfirmations = 12
            },
            make(20, .incoming, .waitingSora, asset: Self.xor, amount: Self.units(11)) {
                $0.ethereumSends = [approval(Self.xorToken, Self.units(11)), deposit(Self.xorToken, Self.units(11))].compactMap { $0 }
                if let tx = $0.ethTxHash {
                    let hash = EthereumHex.string(Self.keccak("incoming:" + tx))
                    requests.append(Request(hash: hash, incoming: true, status: HashiBridgeRequestStatus.pending.rawValue,
                                            fixed: true, assetId: Self.xor, ethAmount: String(Self.units(11))))
                    $0.requestHash = hash
                }
            },
            make(21, .incoming, .done, asset: Self.eth, amount: Self.units(0, thousandths: 250)) { $0.requestHash = Self.hash(0xD5) },
            make(22, .incoming, .failed, asset: Self.dai, amount: Self.units(40)) {
                $0.ethereumSends = [approval(Self.daiToken, Self.units(40)), deposit(Self.daiToken, Self.units(40), outcome: .reverted)].compactMap { $0 }
                $0.error = "depositReverted"
            },
            make(23, .incoming, .failed, asset: Self.dai, amount: Self.units(40)) {
                $0.ethereumSends = [approval(Self.daiToken, Self.units(40), outcome: .reverted)].compactMap { $0 }; $0.error = "approveReverted"
            },
            make(24, .incoming, .approveSubmitted, asset: Self.pswap, amount: Self.units(15)) {
                $0.pendingApprovals = [String(Self.units(15))]; $0.error = "code:insufficientEthForGas"
            },
            make(25, .outgoing, .soraSubmitted) {
                // Signed, but the cost rose after the sheet, so the app did not send it: watched until it cannot go through.
                $0.error = "code:costChanged"
            }
        ]
        for sample in samples { _ = try? store.put(sample) }
        mutate { state in
            state.requests.append(contentsOf: requests)
            state.transactions.append(contentsOf: transactions)
            state.usedHashes.append(contentsOf: used)
            // DAI was approved for the deposit that waits for its owner.
            state.allowances[Self.daiToken.lowercased] = String(Self.units(75))
            state.seeded = true
        }
    }
}
#endif
