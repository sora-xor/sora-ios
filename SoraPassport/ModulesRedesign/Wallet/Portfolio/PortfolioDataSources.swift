// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation
import CryptoKit
import RobinHood
import SoraKeystore
import zlib

enum PortfolioFeature {
    /// Debug inputs (the sample portfolio, an injected tilt) exist only outside Release builds.
    static var allowsDebugInjection: Bool {
        #if F_RELEASE
        return false
        #else
        return true
        #endif
    }
}

// MARK: - Snapshot builder

/// What the portfolio knows about a wallet from account storage (read-only).
struct PortfolioWalletSource: Equatable {
    let id: String
    let name: String
    let order: Int
    let isSelected: Bool
    let visibleAssetIds: [String]?
    let orderedAssetIds: [String]?
    /// Network accounts the build shows, by network (SORA2 is `id`).
    let addresses: [PortfolioNetwork: String]
}

struct PortfolioAssetSource: Equatable {
    let id: String
    let symbol: String
    let name: String
    let icon: String?
    let precision: Int16
    /// On the Polkaswap token blacklist: a holding of it is hidden (`AssetBlacklist`).
    var isBlacklisted = false
}

/// The latest reads of one wallet.
struct PortfolioWalletReadState: Equatable {
    var sora2: [String: PortfolioRawBalance]?
    var nexus: [PortfolioNetwork: Decimal] = [:]
    /// Bind the balance and the current attempt to the actual network address.
    /// The network store remains the source of addresses on the next launch.
    var nexusOwners: [PortfolioNetwork: Data] = [:]

    static func owner(_ address: String) -> Data {
        Data(SHA256.hash(data: Data(address.utf8)))
    }
    var lastRead: Date?
    var lastAttempt: Date?
    var failed: [PortfolioNetwork] = []
    /// SORA2 reads that failed in a row in this run (not saved): they bring the next attempt forward.
    var failedReads = 0
    /// When the last of them failed: the retry is counted from here, not from the attempt's start.
    var lastFailure: Date?
    /// The tokens (id and precision) the last SORA2 read recorded for this wallet asked about, in
    /// this process (not saved). A token listed since then has not been read for it.
    var sora2Coverage: Set<String>?
    /// The tokens the wallet's latest attempt asks about, from the moment it begins: a newly listed
    /// token does not make the wallet due again while that attempt already asks about it (the
    /// ordinary freshness rule applies then, as on master).
    var attemptCoverage: Set<String>?

    /// The time the next retry interval is counted from.
    var retryCountedFrom: Date? { failedReads > 0 ? (lastFailure ?? lastAttempt) : lastAttempt }

    /// Readers return a row for every requested token. Keep coverage separately
    /// so each subsequent dashboard update only sorts actual holdings.
    static func heldBalances(_ balances: [String: PortfolioRawBalance]) throws -> [String: PortfolioRawBalance] {
        var count = 0
        for balance in balances.values {
            guard balance.free.isFinite, balance.reserved.isFinite, balance.frozen.isFinite,
                  balance.free.sign != .minus, balance.reserved.sign != .minus, balance.frozen.sign != .minus else {
                throw PortfolioReaderError.invalidStorageResponse
            }
            if balance.free.isZero && balance.reserved.isZero { continue }
            guard balance.total.isFinite else { throw PortfolioReaderError.unrepresentableBalance }
            count += 1
        }
        guard count < balances.count else { return balances }
        guard count > 0 else { return [:] }
        var held = [String: PortfolioRawBalance](minimumCapacity: count)
        for (id, balance) in balances where !balance.free.isZero || !balance.reserved.isZero {
            held[id] = balance
        }
        return held
    }
}

struct PortfolioPriceSource: Equatable {
    var usd: [String: Decimal] = [:]
    var change: [String: Decimal] = [:]
    /// Set while these are not fresh prices: the time of the app's "Prices as of" note.
    var asOf: Date?
    /// When prices were last read.
    var readAt: Date?

    /// Keep catalog order and ask once per held token, always including XOR
    /// when listed. Re-read only if the balance pass added a listed token.
    static func requestedIds(in catalog: some Sequence<String>, reads: [String: PortfolioWalletReadState],
                             after requested: Set<String> = []) -> [String] {
        var held: Set<String> = [PortfolioSnapshotBuilder.xorId]
        for read in reads.values {
            guard let balances = read.sora2 else { continue }
            for (id, balance) in balances where balance.total > 0 { held.insert(id) }
        }
        guard !held.isSubset(of: requested) else { return [] }
        var ids: [String] = []
        for id in catalog where held.remove(id) != nil {
            ids.append(id)
            if held.isEmpty { break }
        }
        // An unlisted balance cannot trigger another request for the same prices.
        return requested.isEmpty || ids.contains(where: { !requested.contains($0) }) ? ids : []
    }

    mutating func update(from info: PriceInfo?, now: Date) {
        guard let info, !info.fiatData.isEmpty else {
            // No answer. Keep the saved prices and their original age.
            asOf = asOf ?? readAt
            return
        }
        // Each answer replaces the catalog. A later unpriced row also
        // withdraws an earlier quote for the same asset in this answer.
        var quotes: [String: Decimal] = [:]
        for row in info.fiatData {
            quotes[row.id] = row.priceUsd?.decimalValue.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        var changes: [String: Decimal] = [:]
        for row in info.marketCapInfo where row.hourDelta.isFinite && quotes[row.assetId] != nil {
            changes[row.assetId] = row.hourDelta
        }
        usd = quotes
        change = changes
        asOf = info.pricesAsOf
        readAt = info.pricesAsOf ?? now
    }
}

enum PortfolioSnapshotBuilder {
    static let xorId = "0x0200000000000000000000000000000000000000000000000000000000000000"

    /// Prices are read about once a minute while the wallet is open. This long without an answer they
    /// are old, whatever the last answer said: the age the price catalog itself calls stale.
    static let pricesOldAfter: TimeInterval = 600

    /// The time of the "Prices as of" note, while the prices are old.
    static func pricesAsOf(_ prices: PortfolioPriceSource, now: Date) -> Date? {
        if let asOf = prices.asOf { return asOf }
        guard let readAt = prices.readAt, now.timeIntervalSince(readAt) > pricesOldAfter else { return nil }
        return readAt
    }

    /// Everything a wallet holds is listed. Only a token the app shows by default can be hidden, when
    /// the user turned it off in the asset list: `AssetManager` saves every other token as not visible
    /// until it is turned on, so for those "not visible" says nothing about the user's choice.
    static func isVisible(assetId: String, wallet: PortfolioWalletSource) -> Bool {
        guard assetId != xorId, let ordered = wallet.orderedAssetIds, !ordered.isEmpty,
              let visible = wallet.visibleAssetIds, WalletAssetId(rawValue: assetId) != nil else { return true }
        return visible.contains(assetId)
    }

    /// What was read: the wallets, the app's assets, each wallet's last balances and the prices.
    struct Sources {
        let wallets: [PortfolioWalletSource]
        let asset: (String) -> PortfolioAssetSource?
        let reads: [String: PortfolioWalletReadState]
        let prices: PortfolioPriceSource
    }

    /// What the snapshot offers: the networks shown and live, and whether swaps can be used.
    struct Settings {
        let networks: [PortfolioNetwork]
        let liveNetworks: Set<PortfolioNetwork>
        let swapsAvailable: Bool
        let disclaimerAccepted: Bool
    }

    static func build(_ sources: Sources, settings: Settings, now: Date) -> PortfolioSnapshot {
        let wallets = sources.wallets, reads = sources.reads, prices = sources.prices
        let networks = settings.networks
        let oldPricesDate = pricesAsOf(prices, now: now)
        // Metadata and prices are shared within this snapshot. Visibility
        // and balances must still be resolved for each wallet separately.
        typealias Asset = (token: PortfolioToken, isBlacklisted: Bool)
        var resolved: [String: Asset] = [:]
        func resolve(_ id: String) -> Asset? {
            // Only XOR can occur on multiple networks in a single wallet.
            let canRepeat = wallets.count > 1 || id == xorId
            if canRepeat, let hit = resolved[id] { return hit }
            guard let asset = sources.asset(id), asset.id == id else { return nil }
            let token = PortfolioToken(id: asset.id, symbol: asset.symbol, name: asset.name, icon: asset.icon,
                                       priceUSD: prices.usd[id],
                                       change24h: oldPricesDate == nil ? prices.change[id] : nil, isSwappable: true)
            let result: Asset = (token, asset.isBlacklisted)
            if canRepeat { resolved[id] = result }
            return result
        }
        var holdings: [PortfolioHolding] = []
        var portfolioWallets: [PortfolioWallet] = []
        portfolioWallets.reserveCapacity(wallets.count)
        for wallet in wallets.sorted(by: { $0.order < $1.order }) {
            let read = reads[wallet.id] ?? PortfolioWalletReadState()
            for (assetId, balance) in (read.sora2 ?? [:]).sorted(by: { $0.key < $1.key }) {
                let total = balance.total
                guard total > 0, let asset = resolve(assetId) else { continue }
                // A blacklisted token is hidden like one the user turned off: out of the lists and
                // the total, counted in the note under it. The wallet's full asset list still
                // shows it, marked hidden.
                holdings.append(PortfolioHolding(walletId: wallet.id, network: .sora2, token: asset.token,
                                                 amount: total, transferable: balance.transferable,
                                                 isHidden: asset.isBlacklisted || !isVisible(assetId: assetId, wallet: wallet),
                                                 isBlacklisted: asset.isBlacklisted))
            }
            for network in networks where network != .sora2 && settings.liveNetworks.contains(network) {
                guard let address = wallet.addresses[network], let amount = read.nexus[network], amount > 0 else { continue }
                if let owner = read.nexusOwners[network], owner != PortfolioWalletReadState.owner(address) { continue }
                guard let xor = resolve(xorId) else { continue }
                holdings.append(PortfolioHolding(walletId: wallet.id, network: network, token: xor.token,
                                                 amount: amount, transferable: amount, isHidden: false))
            }
            let walletNetworks = networks.filter { $0 == .sora2 || wallet.addresses[$0] != nil }
            var addresses = wallet.addresses.filter { walletNetworks.contains($0.key) }
            addresses[.sora2] = wallet.id
            let failed = read.failed.filter { network in
                guard settings.liveNetworks.contains(network), let address = addresses[network] else { return false }
                return read.nexusOwners[network].map { $0 == PortfolioWalletReadState.owner(address) } ?? true
            }
            portfolioWallets.append(PortfolioWallet(
                id: wallet.id, name: wallet.name.isEmpty ? PortfolioFormat.shortAddress(wallet.id) : wallet.name,
                isSelected: wallet.isSelected, order: wallet.order, networks: walletNetworks, addresses: addresses,
                freshness: PortfolioFreshnessPolicy.freshness(lastRead: read.lastRead, failedNetworks: failed, now: now)
            ))
        }
        return PortfolioSnapshot(wallets: portfolioWallets, holdings: holdings, networks: networks,
                                 swapsAvailable: settings.swapsAvailable,
                                 swapDisclaimerAccepted: settings.disclaimerAccepted,
                                 liveNetworks: settings.liveNetworks, pricesAsOf: oldPricesDate)
    }
}

extension PortfolioSnapshotBuilder.Sources {
    init(wallets: [PortfolioWalletSource], assets: [PortfolioAssetSource],
         reads: [String: PortfolioWalletReadState], prices: PortfolioPriceSource) {
        let byId = Dictionary(assets.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.init(wallets: wallets, asset: { byId[$0] }, reads: reads, prices: prices)
    }
}

// MARK: - Live wallets

/// Small snapshots and legacy caches are plain JSON. Larger snapshots can use a version byte,
/// the four-byte big-endian JSON length, and a checksummed zlib stream.
private enum PortfolioReadEncoding {
    static let maximumBytes = 8 * 1024 * 1024
    private static let deflateVersion: UInt8 = 1
    private static let headerBytes = 5

    static func store(_ json: Data) -> Data? {
        guard json.count <= maximumBytes else { return nil }
        guard json.count >= 1024 else { return json }
        // Limit the destination so a successful compression always reduces the stored size.
        var stored = Data(count: json.count - 1)
        var length = uLongf(stored.count - headerBytes)
        let status = stored.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            json.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                compress2(output.bindMemory(to: Bytef.self).baseAddress?.advanced(by: headerBytes), &length,
                          input.bindMemory(to: Bytef.self).baseAddress, uLong(json.count), Z_BEST_SPEED)
            }
        }
        guard status == Z_OK else { return json }
        stored[0] = deflateVersion
        withUnsafeBytes(of: UInt32(json.count).bigEndian) { stored.replaceSubrange(1..<headerBytes, with: $0) }
        stored.count = headerBytes + Int(length)
        return stored
    }

    static func json(from stored: Data) -> Data? {
        guard !stored.isEmpty, stored.count <= maximumBytes else { return nil }
        guard stored.first == deflateVersion else { return stored }
        guard stored.count > headerBytes else { return nil }
        let expected = stored.dropFirst().prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maximumBytes).contains(expected) else { return nil }
        var json = Data(count: expected)
        var length = uLongf(expected)
        let payloadBytes = uLong(stored.count - headerBytes)
        var consumed = payloadBytes
        let status = json.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            stored.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                uncompress2(output.bindMemory(to: Bytef.self).baseAddress, &length,
                            input.bindMemory(to: Bytef.self).baseAddress?.advanced(by: headerBytes), &consumed)
            }
        }
        guard status == Z_OK, length == expected, consumed == payloadBytes else { return nil }
        return json
    }
}

/// The last reads on this device, so a launch shows every wallet's balances at once and refreshes
/// them after. Public chain data only (addresses, balances, prices), never anything from the keys.
final class PortfolioReadStore {
    static let key = "portfolio.reads.v1"
    /// A mark saved beside the reads once a data source watches for it. Forgetting the last wallet
    /// removes everything the app saved, the mark too: its absence then says the reads were removed.
    static let markKey = "portfolio.reads.kept"

    private struct Saved: Codable, Equatable {
        struct Wallet: Codable, Equatable {
            /// Non-zero balances by asset id: free, reserved, frozen.
            var sora2: [String: [String]]?
            var nexus: [String: String]
            var nexusOwners: [String: Data]?
            var lastRead: Date?
            /// The networks the latest attempt could not read (absent in what earlier builds saved). Kept
            /// with the figures: a relaunch shows them as they stood ("Partial"), and only a read that
            /// succeeds in the new run makes them "Live" again.
            var failed: [String]?
        }

        /// One wallet as the last account storage read listed it. Public data only: its SORA2
        /// address, the name the user gave it and, of its asset list, the app's default tokens
        /// (`defaultTokens`).
        struct Listed: Codable, Equatable {
            var id: String
            var name: String
            var visibleAssetIds: [String]?
            var orderedAssetIds: [String]?
        }

        var wallets: [String: Wallet]
        var usd: [String: String]
        var change: [String: String]
        var asOf: Date?
        var readAt: Date?
        /// The wallets in their order (absent in what earlier builds saved). A launch shows their
        /// saved balances before account storage answers (`LivePortfolioDataSource.firstFrameWallets`).
        var roster: [Listed]?
    }

    private let defaults: UserDefaults
    private var lastSaved: Saved?
    private var isWatching = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The cache writes Decimal's plain spelling. A prefix parse or a rounded
    /// value cannot reproduce that spelling. Allow 166 digits and a sign.
    private static func cachedDecimal(_ text: String) -> Decimal? {
        guard text.utf8.count <= 167, let value = Decimal(string: text),
              value.isFinite, value.description == text else { return nil }
        return value
    }

    private static func cachedAmount(_ text: String) -> Decimal? {
        guard let value = cachedDecimal(text), value >= 0 else { return nil }
        return value
    }

    func load() -> (reads: [String: PortfolioWalletReadState], prices: PortfolioPriceSource,
                    wallets: [PortfolioWalletSource])? {
        guard let data = defaults.data(forKey: Self.key),
              let json = PortfolioReadEncoding.json(from: data),
              let saved = try? JSONDecoder().decode(Saved.self, from: json) else {
            lastSaved = nil
            return nil
        }
        lastSaved = saved
        var reads: [String: PortfolioWalletReadState] = [:]
        for (id, wallet) in saved.wallets {
            var state = PortfolioWalletReadState()
            state.failed = (wallet.failed ?? []).compactMap { PortfolioNetwork(rawValue: $0) }
            state.sora2 = wallet.sora2?.compactMapValues { values in
                guard values.count == 3, let free = Self.cachedAmount(values[0]),
                      let reserved = Self.cachedAmount(values[1]), let frozen = Self.cachedAmount(values[2]),
                      (free + reserved).isFinite else {
                    if !state.failed.contains(.sora2) { state.failed.append(.sora2) }
                    return nil
                }
                guard !free.isZero || !reserved.isZero else { return nil }
                return PortfolioRawBalance(free: free, reserved: reserved, frozen: frozen)
            }
            for (network, amount) in wallet.nexus {
                guard let network = PortfolioNetwork(rawValue: network), network != .sora2 else { continue }
                guard let value = Self.cachedAmount(amount) else {
                    if !state.failed.contains(network) { state.failed.append(network) }
                    continue
                }
                state.nexus[network] = value
            }
            for (key, owner) in wallet.nexusOwners ?? [:] {
                if let network = PortfolioNetwork(rawValue: key) { state.nexusOwners[network] = owner }
            }
            state.lastRead = wallet.lastRead
            reads[id] = state
        }
        var prices = PortfolioPriceSource()
        prices.usd = saved.usd.compactMapValues(Self.cachedAmount)
        prices.change = saved.change.compactMapValues(Self.cachedDecimal)
        prices.asOf = saved.asOf
        prices.readAt = saved.readAt
        // No addresses on other networks and no selection: the data source takes both from the
        // wallet network store and the selected account of this launch.
        let wallets = (saved.roster ?? []).enumerated().map { index, listed in
            PortfolioWalletSource(id: listed.id, name: listed.name, order: index, isSelected: false,
                                  visibleAssetIds: listed.visibleAssetIds, orderedAssetIds: listed.orderedAssetIds,
                                  addresses: [:])
        }
        return (reads, prices, wallets)
    }

    /// Nil keeps the saved roster. On failure the caller must supply the roster again.
    @discardableResult
    func save(reads: [String: PortfolioWalletReadState], prices: PortfolioPriceSource,
              wallets listed: [PortfolioWalletSource]? = nil) -> Bool {
        guard !wasRemoved else { return false }
        let wallets = reads.mapValues { state in
            Saved.Wallet(
                sora2: state.sora2?.filter { $0.value.total > 0 }.mapValues { balance in
                    ["\(balance.free)", "\(balance.reserved)", "\(balance.frozen)"]
                },
                nexus: Dictionary(uniqueKeysWithValues: state.nexus.map { ($0.key.rawValue, "\($0.value)") }),
                nexusOwners: state.nexusOwners.isEmpty ? nil :
                    Dictionary(uniqueKeysWithValues: state.nexusOwners.map { ($0.key.rawValue, $0.value) }),
                lastRead: state.lastRead,
                failed: state.failed.isEmpty ? nil : state.failed.map(\.rawValue)
            )
        }
        let roster = listed.map { list in
            list.sorted { $0.order < $1.order }.map {
                Saved.Listed(id: $0.id, name: $0.name, visibleAssetIds: Self.defaultTokens($0.visibleAssetIds),
                             orderedAssetIds: Self.defaultTokens($0.orderedAssetIds))
            }
        } ?? lastSaved?.roster
        let saved = Saved(wallets: wallets, usd: prices.usd.mapValues { "\($0)" },
                          change: prices.change.mapValues { "\($0)" }, asOf: prices.asOf, readAt: prices.readAt,
                          roster: roster)
        guard saved != lastSaved else { return true }
        guard let json = try? JSONEncoder().encode(saved), let data = PortfolioReadEncoding.store(json) else {
            // A previous, smaller snapshot may still contain a wallet the user has removed.
            defaults.removeObject(forKey: Self.key)
            lastSaved = nil
            return false
        }
        defaults.set(data, forKey: Self.key)
        // The last wallet is forgotten off the main thread. Forgotten while this was written: the
        // mark is gone, and what was just written goes too.
        guard !wasRemoved else {
            defaults.removeObject(forKey: Self.key)
            return false
        }
        lastSaved = saved
        return true
    }

    /// From here on, everything the app saved being removed is noticed (`wasRemoved`).
    func watchForRemoval() {
        if defaults.object(forKey: Self.markKey) == nil { defaults.set(true, forKey: Self.markKey) }
        isWatching = true
    }

    /// Everything the app saved was removed since `watchForRemoval`: the last wallet was forgotten.
    var wasRemoved: Bool { isWatching && defaults.object(forKey: Self.markKey) == nil }

    /// After the saved reads were removed: nothing saved before is carried into the next save.
    func forget() {
        lastSaved = nil
        isWatching = false
    }

    /// Of an asset list, what `PortfolioSnapshotBuilder.isVisible` reads: the app's default tokens,
    /// in order. An account's lists name every token of the catalog (about 20 KB a wallet), and the
    /// reads are saved after every pass. A list naming none of them is kept as it is, so a list
    /// that was not empty never becomes empty.
    static func defaultTokens(_ ids: [String]?) -> [String]? {
        guard let ids else { return nil }
        let kept = ids.filter { WalletAssetId(rawValue: $0) != nil }
        return kept.isEmpty ? ids : kept
    }
}

/// Reads that outlive one Wallet tab: an account switch rebuilds the tab, and the other wallets'
/// numbers should not blink back to OFFLINE. The shared cache also keeps them across launches.
final class PortfolioReadCache {
    static let shared = PortfolioReadCache(store: PortfolioReadStore(), preferences: PortfolioPreferences())
    fileprivate let visibleSources = NSHashTable<LivePortfolioDataSource>.weakObjects()
    fileprivate var priceRequest: UInt64 = 0
    // The inventory, balances and prices arrive separately. A pass can save
    // several times without changing any of them. Skip the decimal formatting
    // and catalog filtering in that case, before constructing the disk model.
    private var contentChanged = true
    private var rosterChanged = false
    /// The wallets account storage listed in this process. Empty until it has answered once.
    var wallets: [PortfolioWalletSource] = [] {
        didSet {
            if !walletsAreRead || wallets != oldValue { rosterChanged = true }
            walletsAreRead = true
        }
    }
    /// `wallets` came from account storage in this process (not only from the store).
    private(set) var walletsAreRead = false
    /// The wallets as the last run listed them, from the store: they stand in for the first frame of
    /// a launch only, until account storage answers.
    private(set) var savedWallets: [PortfolioWalletSource] = []
    var reads: [String: PortfolioWalletReadState] = [:] {
        didSet { contentChanged = true }
    }
    var prices = PortfolioPriceSource() {
        didSet { if prices != oldValue { contentChanged = true } }
    }
    /// How many times everything saved was found removed from the device (the last wallet was
    /// forgotten). A data source built before the latest of them reads wallets that are gone
    /// (`LivePortfolioDataSource.isCurrent`).
    private(set) var forgotten = 0
    private let store: PortfolioReadStore?
    private let preferences: PortfolioPreferences?
    private var lastPreferenceInventory: Set<String>?

    init(store: PortfolioReadStore? = nil, preferences: PortfolioPreferences? = nil) {
        self.store = store
        self.preferences = preferences
        if let saved = store?.load() {
            reads = saved.reads
            prices = saved.prices
            savedWallets = saved.wallets
        }
    }

    /// Preserve the saved inventory until a read replaces it. Older network
    /// balances without an address cannot be attributed to the current account.
    var displayReads: [String: PortfolioWalletReadState] {
        reads.mapValues { saved in
            guard !saved.nexus.isEmpty else { return saved }
            var read = saved
            read.nexus = saved.nexus.filter { saved.nexusOwners[$0.key] != nil }
            return read
        }
    }

    /// Account switches can leave two dashboard instances awaiting the shared repository.
    private(set) var inventoryRequest: UInt64 = 0

    func beginInventoryRead() -> UInt64 {
        inventoryRequest &+= 1
        return inventoryRequest
    }

    /// Called after the account repository returns a complete inventory.
    func updateWallets(_ wallets: [PortfolioWalletSource]) {
        self.wallets = wallets
        let ids = Set(wallets.map(\.id))
        if let preferences, ids != lastPreferenceInventory {
            preferences.retainWallets(ids)
            lastPreferenceInventory = ids
        }
        if reads.keys.contains(where: { !ids.contains($0) }) {
            reads = reads.filter { ids.contains($0.key) }
        }
        save()
    }

    func save() {
        // What is held of forgotten wallets is dropped, never written back.
        guard !dropIfForgotten(), let store, contentChanged || rosterChanged else { return }
        let listed = rosterChanged && walletsAreRead ? wallets : nil
        // Clear before writing so a change from a defaults observer isn't lost.
        contentChanged = false
        rosterChanged = false
        if !store.save(reads: reads, prices: prices, wallets: listed) {
            contentChanged = true
            rosterChanged = walletsAreRead
        }
    }

    /// A data source is built on this cache: what is held of forgotten wallets is dropped first, and
    /// their being forgotten is noticed from here on. Returns the count the data source keeps.
    func adopt() -> Int {
        dropIfForgotten()
        store?.watchForRemoval()
        return forgotten
    }

    /// Forgetting the last wallet removes everything the app saved, but not what this process
    /// holds: the forgotten wallets, their names and balances. They are dropped here, so none of
    /// them is shown beside, or saved again for, the wallet set up next. True when they were.
    @discardableResult
    func dropIfForgotten() -> Bool {
        guard let store, store.wasRemoved else { return false }
        store.forget()
        lastPreferenceInventory = nil
        forgotten += 1
        wallets = []
        walletsAreRead = false
        rosterChanged = false
        savedWallets = []
        reads = [:]
        prices = PortfolioPriceSource()
        contentChanged = false
        return true
    }
}

/// Every wallet the user has, read by address and read-only. Saved balances show at once. Wallets
/// are read side by side, each under a deadline, so a slow one never holds back the others.
/// Non-selected wallets refresh at most once a minute while the dashboard is visible; the selected
/// one also on the app's balance events.
@MainActor
final class LivePortfolioDataSource: PortfolioDataSource {
    /// Wallets read at the same time.
    private static let parallelReads = 4
    /// The account list is read on a queue of its own. Until 2026-11-22 it took its turn on the
    /// app's shared operation queue, behind the selected wallet's balance requests: a 7 ms fetch
    /// that answered after 1 to 10 s on a busy phone, and nothing shows before it.
    private static let listQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "portfolio.accounts"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    var onChange: ((PortfolioSnapshot) -> Void)?
    private(set) var snapshot: PortfolioSnapshot = .empty
    let isSample = false

    private let assetManager: AssetManagerProtocol
    private let sora2Reader: PortfolioSora2BalanceReading
    private let nexusReader: PortfolioNexusBalanceReading
    private let accountRepository: AnyDataProviderRepository<AccountItem>
    private let cache: PortfolioReadCache
    /// The cache's count of forgotten wallet sets when this data source was built.
    private let builtAfter: Int
    private let priceService: PriceInfoServiceProtocol
    private let readDeadline: TimeInterval
    /// Every wallet's accounts on the other networks, as stored.
    private let storedNetworkAccounts: () throws -> [NetworkAccount]
    private var wallets: [PortfolioWalletSource] = []
    /// Each wallet's accounts on networks other than SORA2 (public addresses only), for the reads.
    private var networkAccounts: [String: [PortfolioNetwork: NetworkAccount]] = [:]
    private var refreshTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    /// Prices are read on their own, so a slow price service never holds back the next balance read.
    private var priceTask: Task<Void, Never>?
    /// The newest request from this tab, whether running or waiting for the previous one.
    private var requestedPrices: (ids: [String], request: UInt64)?
    private var pendingForce = false
    private var pendingRefresh = false
    private var selectedBalanceRevision: UInt64 = 0
    private var timer: Timer?
    private var started = false
    private var selectedDirty = false
    /// Until every wallet has been tried once, the snapshot says it is loading, so the hero shows
    /// neither the empty state nor OFFLINE for a wallet not read yet. Saved balances show meanwhile.
    private var firstPassDone = false
    /// Passes that have run to their end (tests wait for this instead of for time).
    private(set) var finishedPasses = 0
    /// The Polkaswap token blacklist: a blacklisted holding is hidden like one the user turned
    /// off. A new list is applied at once, without reading any balance.
    var assetBlacklist: AssetBlacklistStoring = AssetBlacklistStore.shared
    private var blacklistObserver: NSObjectProtocol?

    init(assetManager: AssetManagerProtocol,
         sora2Reader: PortfolioSora2BalanceReading = PortfolioSora2BalanceReader(),
         nexusReader: PortfolioNexusBalanceReading = PortfolioNexusBalanceReader(),
         accountRepository: AnyDataProviderRepository<AccountItem> = AnyDataProviderRepository(
             UserDataStorageFacade.shared.createRepository(filter: nil, sortDescriptors: [],
                                                           mapper: AnyCoreDataMapper(AccountItemMapper()))),
         cache: PortfolioReadCache = .shared,
         priceService: PriceInfoServiceProtocol = PriceInfoService.shared,
         readDeadline: TimeInterval = 15,
         networkAccounts: @escaping () throws -> [NetworkAccount] = { try WalletNetworkStore().load()?.accounts ?? [] }) {
        self.assetManager = assetManager
        self.storedNetworkAccounts = networkAccounts
        self.sora2Reader = sora2Reader
        self.nexusReader = nexusReader
        self.accountRepository = accountRepository
        self.cache = cache
        // The last wallet was forgotten in this process: what the cache held was that wallet's.
        builtAfter = cache.adopt()
        self.priceService = priceService
        self.readDeadline = readDeadline
        // A shared cache can outlive Forget all / import, or an account switch. Only reuse its
        // first frame when it belongs to the selected account, and update the selection immediately.
        let selected = SelectedWalletSettings.shared.currentAccount?.address
        if let selected, cache.wallets.contains(where: { $0.id == selected }) {
            // A rebuilt tab may already have a different address on another network.
            let listed = cache.wallets.map { ($0.id, $0.name, $0.visibleAssetIds, $0.orderedAssetIds) }
            (wallets, self.networkAccounts) = Self.walletSources(listed, selected: selected,
                stored: (try? networkAccounts()) ?? [], shown: shownNetworks)
            firstPassDone = !wallets.isEmpty && !cache.reads.isEmpty
        } else if !cache.walletsAreRead {
            // A launch: the wallets the last run listed show their saved balances now, instead of
            // after account storage answers (1 to 10 s after the PIN on a busy phone). Still loading.
            wallets = Self.firstFrameWallets(saved: cache.savedWallets, selected: selected,
                                             stored: { try networkAccounts() }, shown: shownNetworks)
            firstPassDone = false
        }
        EventCenter.shared.add(observer: self, dispatchIn: .main)
        blacklistObserver = NotificationCenter.default.addObserver(
            forName: AssetBlacklistStore.didChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.publish() }
        }
        publish()
    }

    deinit {
        timer?.invalidate()
        refreshTask?.cancel()
        retryTask?.cancel()
        priceTask?.cancel()
        if let blacklistObserver {
            NotificationCenter.default.removeObserver(blacklistObserver)
        }
    }

    func start() {
        guard !started else { return }
        started = true
        cache.visibleSources.add(self)
        refresh(force: false)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh(force: false) }
        }
    }

    func stop() {
        started = false
        cache.visibleSources.remove(self)
        timer?.invalidate()
        timer = nil
        retryTask?.cancel()
        retryTask = nil
    }

    func refreshAll() {
        refresh(force: true)
    }

    // MARK: Reading

    /// The networks the Wallet tab shows (the gates of `WalletNetworkAccounts`), in the app's order.
    private var shownNetworks: [PortfolioNetwork] {
        let settings = SettingsManager.shared
        var networks: [PortfolioNetwork] = [.sora2]
        if settings.nexusEnabled { networks.append(.minamoto) }
        if settings.nexusEnabled && settings.isTairaEnabled && NexusNetworkAdmissionPolicy.current.isTairaAdmitted {
            networks.append(.taira)
        }
        return PortfolioNetwork.ordered(networks)
    }

    /// Networks with live balances in this build; the others only have an address to copy.
    private var liveNetworks: Set<PortfolioNetwork> {
        Set(shownNetworks.filter { WalletNetworkDirectory.current.info($0.networkId).isLive })
    }

    private func refresh(force: Bool) {
        guard refreshTask == nil else {
            pendingForce = pendingForce || force
            pendingRefresh = true
            return
        }
        refreshTask = Task { [weak self] in
            await self?.performRefresh(force: force)
            guard let self else { return }
            self.refreshTask = nil
            if self.pendingRefresh {
                let force = self.pendingForce
                self.pendingForce = false
                self.pendingRefresh = false
                // A tab that was left reads again when it appears; only an explicit refresh
                // runs meanwhile.
                if force || self.started { self.refresh(force: force) }
            }
        }
    }

    /// A pass is under way (tests wait for this instead of for time).
    var isReading: Bool { refreshTask != nil }
    var isReadingPrices: Bool { priceTask != nil }

    /// False once the last wallet was forgotten after this data source was built. Its wallets are
    /// gone: a read of them that was still under way puts nothing into the shared cache, saves
    /// nothing on the device and shows nothing more.
    private var isCurrent: Bool {
        cache.dropIfForgotten()
        return cache.forgotten == builtAfter
    }

    /// Saves the reads for the next launch, unless they are those of forgotten wallets.
    private func save() {
        guard isCurrent else { return }
        cache.save()
    }

    private func performRefresh(force: Bool) async {
        defer { finishedPasses += 1 }
        guard isCurrent else { return }
        let request = cache.beginInventoryRead()
        let accounts = try? await fetchAccounts()
        guard isCurrent, request == cache.inventoryRequest else { return }
        guard let accounts else {
            // A failed repository read says nothing about whether stored wallets were deleted.
            // Keep the last snapshot until an authoritative account list is available. A launch
            // that knows no wallet yet stays loading: it has not found the wallet empty.
            publish()
            return
        }
        loadWallets(accounts)
        // Every wallet's saved balances, before anything is read.
        publishShared(inventoryChanged: true)
        let assets = assetManager.getAssetList() ?? []
        guard !assets.isEmpty else {
            save()
            publish()
            return
        }
        let readable = assets.map { (id: $0.assetId, precision: Int16(clamping: $0.precision)) }
        let asked = Set(assets.lazy.map(Self.coverageKey))
        let now = Date()
        let live = liveNetworks
        let due = wallets.filter { wallet in
            let state = cache.reads[wallet.id]
            let unreadNetwork = wallet.addresses.contains { network, address in
                live.contains(network) && state?.nexusOwners[network] != PortfolioWalletReadState.owner(address)
            }
            // A token listed since this wallet's last read (or one whose precision changed) has not
            // been read for it: the wallet is due at once, without waiting out its minute, unless
            // its latest attempt already asks about every token. After a failed read its retry
            // intervals apply as to any other.
            let unreadTokens = (state?.failedReads ?? 0) == 0 &&
                (state?.sora2Coverage.map { !asked.isSubset(of: $0) } ?? false) &&
                !asked.isSubset(of: state?.attemptCoverage ?? [])
            return force || unreadTokens || unreadNetwork || (wallet.isSelected && selectedDirty) ||
                PortfolioFreshnessPolicy.isDue(lastAttempt: state?.retryCountedFrom,
                                               failedReads: state?.failedReads ?? 0, now: now)
        }
        // Prices are read beside the balances, for the tokens held when this pass began: a slow
        // price service never holds back a balance, nor the end of loading.
        let catalogIds = assets.lazy.map(\.assetId)
        let pricedIds = PortfolioPriceSource.requestedIds(in: catalogIds, reads: cache.reads)
        let priceRequest = readPrices(ids: pricedIds, force: force)
        // The selected wallet first, then the others, a few at a time.
        var waiting = (due.filter(\.isSelected) + due.filter { !$0.isSelected }).makeIterator()
        await withTaskGroup(of: Void.self) { group in
            func addNext() {
                guard !Task.isCancelled, let wallet = waiting.next() else { return }
                group.addTask { @MainActor [weak self] in
                    await self?.read(wallet, assets: readable, coverage: asked)
                }
            }
            (0..<Self.parallelReads).forEach { _ in addNext() }
            while await group.next() != nil { addNext() }
        }
        guard isCurrent else { return }
        if (assetManager.getAssetList() ?? []).allSatisfy({ asked.contains(Self.coverageKey($0)) }) {
            firstPassDone = true
        } else if started {
            // The token list grew while this pass was reading: the new tokens are unread, so the
            // first pass is not over, and the next one starts at once (or at the next appearance).
            pendingRefresh = true
        }
        save()
        publishShared(passCompleted: firstPassDone)
        scheduleRetryAfterFailures()
        // A replacement tab may have priced a newer inventory while these
        // balances were in flight. Don't refresh its quotes from this tab.
        guard priceRequest == cache.priceRequest else { return }
        let newIds = PortfolioPriceSource.requestedIds(in: catalogIds, reads: cache.reads, after: Set(pricedIds))
        if !newIds.isEmpty { readPrices(ids: newIds, force: false) }
    }

    /// What a pass asks every wallet about: each token with its precision.
    private static func coverageKey(_ asset: AssetInfo) -> String {
        "\(asset.assetId):\(Int16(clamping: asset.precision))"
    }

    /// Reserve the order when work is requested. A queued read from an old
    /// tab must never become the newest request just because it started late.
    @discardableResult
    private func readPrices(ids: [String], force: Bool) -> UInt64 {
        guard !ids.isEmpty, isCurrent else { return cache.priceRequest }
        if !force, let current = requestedPrices, current.request == cache.priceRequest, current.ids == ids {
            return current.request
        }
        cache.priceRequest &+= 1
        let request = cache.priceRequest
        requestedPrices = (ids, request)
        startPriceReadIfNeeded()
        return request
    }

    private func startPriceReadIfNeeded() {
        guard priceTask == nil, let next = requestedPrices else { return }
        guard isCurrent, next.request == cache.priceRequest else {
            requestedPrices = nil
            return
        }
        priceTask = Task { @MainActor [weak self] in
            await self?.loadPrices(ids: next.ids, request: next.request)
            guard let self, !Task.isCancelled else { return }
            self.priceTask = nil
            if self.requestedPrices?.request == next.request {
                self.requestedPrices = nil
            } else {
                self.startPriceReadIfNeeded()
            }
        }
    }

    /// Reads one wallet on every network at once. Each network's answer shows as soon as it
    /// arrives: SORA2 never waits for SORA Nexus or Taira, nor they for each other.
    private func read(_ wallet: PortfolioWalletSource, assets: [(id: String, precision: Int16)],
                      coverage: Set<String>) async {
        // A wallet removed while this read waited for its turn (here or in a newer tab, which
        // keeps the shared list) is not read, nor put back.
        guard isCurrent, cache.wallets.contains(where: { $0.id == wallet.id }) else { return }
        let readRevision = selectedBalanceRevision
        let sora2Reader = self.sora2Reader, nexusReader = self.nexusReader, deadline = readDeadline
        let networks = liveNetworks.subtracting([.sora2]).sorted(by: { $0.rank() < $1.rank() })
            .compactMap { network in networkAccounts[wallet.id]?[network].map { (network, $0) } }
        var attempt = cache.reads[wallet.id] ?? PortfolioWalletReadState()
        let attemptStart = Date()
        attempt.lastAttempt = attemptStart
        attempt.attemptCoverage = coverage
        for (network, account) in networks {
            let owner = PortfolioWalletReadState.owner(account.address)
            if attempt.nexusOwners[network] != owner {
                attempt.nexus[network] = nil
                attempt.failed.removeAll { $0 == network }
                attempt.nexusOwners[network] = owner
            }
        }
        // A network this attempt does not read (turned off since) is no longer reported as failing.
        attempt.failed = attempt.failed.filter { failed in
            failed == .sora2 || networks.contains { $0.0 == failed }
        }
        cache.reads[wallet.id] = attempt
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor [weak self] in
                let balances = try? await PortfolioReadDeadline.run(seconds: deadline) {
                    let rows = try await sora2Reader.balances(address: wallet.id, assets: assets)
                    return try PortfolioWalletReadState.heldBalances(rows)
                }
                self?.record(wallet: wallet.id, attempt: attemptStart, network: .sora2,
                             succeeded: balances != nil) { state in
                    guard let balances else {
                        state.failedReads += 1
                        state.lastFailure = Date()
                        return
                    }
                    state.sora2 = balances
                    state.sora2Coverage = coverage
                    state.lastRead = Date()
                    state.failedReads = 0
                }
            }
            for (network, account) in networks {
                group.addTask { @MainActor [weak self] in
                    var amount: Decimal?
                    if !Task.isCancelled {
                        amount = try? await PortfolioReadDeadline.run(seconds: deadline) {
                            try await nexusReader.xorBalance(account: account)
                        }
                    }
                    self?.record(wallet: wallet.id, attempt: attemptStart, network: network,
                                 succeeded: amount != nil) { state in
                        if let amount { state.nexus[network] = amount }
                    }
                }
            }
        }
        if wallet.isSelected { selectedDirty = selectedBalanceRevision != readRevision }
    }

    /// A wallet whose SORA2 read failed is read again after its retry interval, sooner than the
    /// 15-second tick would get to it.
    private func scheduleRetryAfterFailures() {
        let now = Date()
        let waits = wallets.compactMap { wallet -> TimeInterval? in
            guard let state = cache.reads[wallet.id], state.failedReads > 0, let since = state.retryCountedFrom else {
                return nil
            }
            return PortfolioFreshnessPolicy.retryInterval(failedReads: state.failedReads) - now.timeIntervalSince(since)
        }
        guard let wait = waits.min(), wait < 15 else { return }
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.5, wait) * 1_000_000_000))
            guard !Task.isCancelled, let self, self.started else { return }
            self.refresh(force: false)
        }
    }

    /// One network's answer for one wallet. A failed network stays listed until it answers again.
    /// The answer is dropped when its attempt is no longer the wallet's latest in the shared cache:
    /// the wallet was removed meanwhile (by this tab or a newer one), or a newer attempt began, so an
    /// older answer never replaces a newer one.
    private func record(wallet id: String, attempt: Date, network: PortfolioNetwork, succeeded: Bool,
                        _ update: (inout PortfolioWalletReadState) -> Void) {
        guard isCurrent, wallets.contains(where: { $0.id == id }),
              var state = cache.reads[id], state.lastAttempt == attempt else { return }
        update(&state)
        var failed = state.failed.filter { $0 != network }
        if !succeeded { failed.append(network) }
        state.failed = failed.sorted { $0.rank() < $1.rank() }
        cache.reads[id] = state
        publishShared()
    }

    /// The first frame's wallets at a launch: those the last run listed (`PortfolioReadStore`) that the
    /// wallet network store still holds, with their addresses from that store. Nothing when the selected
    /// wallet is not among them (another wallet was imported since, or nothing was saved yet), when the
    /// store holds a wallet the list lacks (a total without it would be too low), or when the store
    /// cannot be read: the frame then waits for account storage, as before. Account storage replaces
    /// this list as soon as it answers.
    static func firstFrameWallets(saved: [PortfolioWalletSource], selected: String?,
                                  stored: () throws -> [NetworkAccount],
                                  shown: [PortfolioNetwork]) -> [PortfolioWalletSource] {
        guard let selected, saved.contains(where: { $0.id == selected }),
              let accounts = try? stored() else { return [] }
        let held = Set(accounts.lazy.map(\.walletId))
        guard held.contains(selected) else { return [] }
        let listed = saved.lazy.filter { held.contains($0.id) }
        let wallets = walletSources(listed.map { ($0.id, $0.name, $0.visibleAssetIds, $0.orderedAssetIds) },
                                    selected: selected, stored: accounts, shown: shown).wallets
        // Only distinct, still-held wallets remain. Every stored wallet must be represented.
        return wallets.count == held.count ? wallets : []
    }

    /// The wallets in order, each with its accounts on the networks shown other than SORA2.
    private static func walletSources(
        _ listed: [(id: String, name: String, visibleAssetIds: [String]?, orderedAssetIds: [String]?)],
        selected: String?, stored: [NetworkAccount], shown: [PortfolioNetwork]
    ) -> (wallets: [PortfolioWalletSource], byWallet: [String: [PortfolioNetwork: NetworkAccount]]) {
        // A repeated address in a saved or live inventory must not schedule
        // two reads or count the same holdings twice. Keep the first position.
        var ids = Set<String>()
        let unique = listed.filter { ids.insert($0.id).inserted }
        var byWallet: [String: [PortfolioNetwork: NetworkAccount]] = [:]
        for account in stored where account.networkId != .sora2 && ids.contains(account.walletId) {
            let network = PortfolioNetwork(account.networkId)
            guard shown.contains(network) else { continue }
            byWallet[account.walletId, default: [:]][network] = account
        }
        let wallets = unique.enumerated().map { index, wallet in
            let addresses = byWallet[wallet.id]?.mapValues(\.address) ?? [:]
            return PortfolioWalletSource(id: wallet.id, name: wallet.name, order: index,
                                         isSelected: wallet.id == selected,
                                         visibleAssetIds: wallet.visibleAssetIds,
                                         orderedAssetIds: wallet.orderedAssetIds,
                                         addresses: addresses)
        }
        return (wallets, byWallet)
    }

    private func fetchAccounts() async throws -> [AccountItem] {
        try await withCheckedThrowingContinuation { continuation in
            let operation = accountRepository.fetchAllOperation(with: RepositoryFetchOptions())
            operation.completionBlock = {
                do {
                    continuation.resume(returning: try operation.extractNoCancellableResultData())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            Self.listQueue.addOperation(operation)
        }
    }

    private func loadWallets(_ accounts: [AccountItem]) {
        let selected = SelectedWalletSettings.shared.currentAccount?.address
        let stored = (try? storedNetworkAccounts()) ?? []
        let listed = accounts.sorted { $0.order < $1.order }.map {
            (id: $0.address, name: $0.username, visibleAssetIds: $0.settings.visibleAssetIds,
             orderedAssetIds: $0.settings.orderedAssetIds)
        }
        let byWallet: [String: [PortfolioNetwork: NetworkAccount]]
        (wallets, byWallet) = Self.walletSources(listed, selected: selected, stored: stored, shown: shownNetworks)
        networkAccounts = byWallet
        cache.updateWallets(wallets)
    }

    private func loadPrices(ids: [String], request: UInt64) async {
        guard isCurrent, request == cache.priceRequest else { return }
        let priceService = self.priceService
        let info = try? await PortfolioReadDeadline.run(seconds: readDeadline) {
            await priceService.getPriceInfo(for: ids)
        }
        guard !Task.isCancelled, isCurrent, request == cache.priceRequest else { return }
        cache.prices.update(from: info, now: Date())
        save()
        publishShared()
    }

    /// A replacement tab can reuse a read already in flight. Its owner may
    /// have left the screen by the time the result reaches the shared cache.
    private func publishShared(inventoryChanged: Bool = false, passCompleted: Bool = false) {
        publish()
        for source in cache.visibleSources.allObjects where source !== self && source.isCurrent {
            if inventoryChanged { source.wallets = cache.wallets }
            if passCompleted {
                source.firstPassDone = true
                source.scheduleRetryAfterFailures()
            }
            source.publish()
        }
    }

    private func publish() {
        guard isCurrent else { return }
        let assets = assetManager.assetsById()
        let blacklist = assetBlacklist.current()
        let sources = PortfolioSnapshotBuilder.Sources(wallets: wallets, asset: { id in
            guard let asset = assets[id] else { return nil }
            return PortfolioAssetSource(id: asset.assetId, symbol: asset.symbol, name: asset.name, icon: asset.icon,
                                        precision: Int16(clamping: asset.precision),
                                        isBlacklisted: blacklist.hides(assetId: asset.assetId))
        }, reads: cache.displayReads, prices: cache.prices)
        var next = PortfolioSnapshotBuilder.build(
            sources,
            settings: PortfolioSnapshotBuilder.Settings(networks: shownNetworks, liveNetworks: liveNetworks,
                                                        swapsAvailable: true,
                                                        disclaimerAccepted: ApplicationConfig.shared.isDisclamerShown),
            now: Date())
        next.isLoading = !firstPassDone || (assets.isEmpty && !wallets.isEmpty) || wallets.contains { wallet in
            guard let state = cache.reads[wallet.id] else { return true }
            return state.sora2 == nil && state.failedReads == 0 && !state.failed.contains(.sora2)
        }
        guard next != snapshot else { return }
        snapshot = next
        onChange?(next)
    }

    /// Symbol and icon of an asset in the app's asset list.
    func asset(_ id: String) -> (symbol: String, icon: String?)? {
        assetManager.assetInfo(for: id).map { ($0.symbol, $0.icon) }
    }
}

extension LivePortfolioDataSource: EventVisitorProtocol {
    nonisolated func processBalanceChanged(event: WalletBalanceChanged) {
        Task { @MainActor in self.selectedBalanceChanged() }
    }

    nonisolated func processNewTransaction(event: WalletNewTransactionInserted) {
        Task { @MainActor in self.selectedBalanceChanged() }
    }

    private func selectedBalanceChanged() {
        selectedBalanceRevision &+= 1
        selectedDirty = true
        if started { refresh(force: false) }
    }
}

// MARK: - Debug sample

#if !F_RELEASE
/// Debug-only inputs: `-PortfolioSample full|empty|partial|offline` and `-PortfolioTilt 0.8,-0.4`
/// as launch arguments (or `SORA_PORTFOLIO_SAMPLE` / `SORA_PORTFOLIO_TILT` in the environment).
enum PortfolioDebugOptions {
    static var sampleOverride: PortfolioSampleData.Variant?
    static var tiltOverride: (x: Double, y: Double)?

    static var sampleVariant: PortfolioSampleData.Variant? {
        if let sampleOverride { return sampleOverride }
        let value = UserDefaults.standard.string(forKey: "PortfolioSample") ??
            ProcessInfo.processInfo.environment["SORA_PORTFOLIO_SAMPLE"]
        return value.flatMap(PortfolioSampleData.Variant.init(rawValue:))
    }

    static var injectedTilt: (x: Double, y: Double)? {
        if let tiltOverride { return tiltOverride }
        guard let value = UserDefaults.standard.string(forKey: "PortfolioTilt") ??
            ProcessInfo.processInfo.environment["SORA_PORTFOLIO_TILT"] else { return nil }
        let parts = value.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }
}

/// The debug sample as a data source. Not compiled into App Store builds.
@MainActor
final class PortfolioSampleDataSource: PortfolioDataSource {
    var onChange: ((PortfolioSnapshot) -> Void)?
    private(set) var snapshot: PortfolioSnapshot
    let isSample = true
    private let variant: PortfolioSampleData.Variant

    init(variant: PortfolioSampleData.Variant) {
        self.variant = variant
        snapshot = PortfolioSampleData.snapshot(variant, now: Date(), icon: Self.icon)
    }

    func start() {
        snapshot = PortfolioSampleData.snapshot(variant, now: Date(), icon: Self.icon)
        onChange?(snapshot)
    }

    func stop() {}

    func refreshAll() {
        start()
    }

    func asset(_ id: String) -> (symbol: String, icon: String?)? {
        snapshot.holdings.first { $0.token.id == id }.map { ($0.token.symbol, $0.token.icon) } ??
            Self.whitelist[id].map { ($0.symbol, $0.icon) }
    }

    /// Icons of the bundled asset whitelist (the same data URLs the asset list shows).
    nonisolated private static let whitelist: [String: (symbol: String, icon: String?)] = {
        guard let url = Bundle.main.url(forResource: "whitelist", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var result: [String: (symbol: String, icon: String?)] = [:]
        for entry in list {
            guard let id = entry["address"] as? String, let symbol = entry["symbol"] as? String else { continue }
            result[id] = (symbol, entry["icon"] as? String)
        }
        return result
    }()

    nonisolated static func icon(_ id: String) -> String? {
        whitelist[id]?.icon
    }
}
#endif
