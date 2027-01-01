// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// Why a holding is left out of the total. The caption names every exclusion.
enum PortfolioExclusion: Hashable {
    case hidden
    case testnet
    case unpriced
}

struct PortfolioSummary: Equatable {
    /// Counted value in USD.
    let total: Decimal
    /// Fiat change of the counted value over 24 h.
    let change24h: Decimal
    /// Percent change over 24 h; `nil` without an earlier value to compare with.
    let changePercent: Decimal?
    let hiddenCount: Int
    /// The hidden holdings that the Polkaswap token blacklist hides (included in `hiddenCount`).
    let blacklistedCount: Int
    let unpricedCount: Int
    let testnetCount: Int
    let freshness: PortfolioFreshness
    let hasHoldings: Bool
    let hasUnreadWallet: Bool

    var hasExclusions: Bool { hiddenCount + unpricedCount + testnetCount > 0 }
}

/// One row of a lens: a token, a network or a wallet.
struct PortfolioGroup: Equatable {
    enum Kind: Equatable {
        case token(PortfolioToken)
        case network(PortfolioNetwork)
        case wallet(PortfolioWallet)
    }

    /// Entity key for the slot map: the token id, the network raw value or the wallet id.
    let key: String
    let kind: Kind
    /// Counted value in USD.
    let value: Decimal
    /// Share of the scope total, 0...1.
    let share: Decimal
    /// The visible holdings of this group, largest counted value first.
    let holdings: [PortfolioHolding]

    /// The group's networks in the app's network order.
    var networks: [PortfolioNetwork] {
        PortfolioNetwork.ordered(Array(Set(holdings.map(\.network))))
    }

    var walletIds: [String] {
        var seen = Set<String>()
        return holdings.compactMap { seen.insert($0.walletId).inserted ? $0.walletId : nil }
    }

    /// Amount of a token group. Mainnet holdings add up; a group with only testnet
    /// holdings shows its testnet amount, which is never counted.
    var tokenAmount: Decimal {
        let mainnet = holdings.filter { !$0.network.isTestnet }
        let source = mainnet.isEmpty ? holdings : mainnet
        return source.reduce(Decimal(0)) { $0 + $1.amount }
    }

    var isTestnetOnly: Bool { !holdings.isEmpty && holdings.allSatisfy { $0.network.isTestnet } }
}

/// Per-wallet figures for one immutable snapshot. Build once when several rows or lenses need the same balances.
struct PortfolioValuation {
    private struct Counts {
        var hasHoldings = false
        var hasChange = false
        var hidden = 0
        var blacklisted = 0
        var unpriced = 0
        var testnet = 0

        mutating func merge(_ other: Self) {
            hasHoldings = hasHoldings || other.hasHoldings
            hasChange = hasChange || other.hasChange
            hidden += other.hidden
            blacklisted += other.blacklisted
            unpriced += other.unpriced
            testnet += other.testnet
        }
    }

    private struct WalletFigures {
        var total: Decimal = 0
        var change: Decimal = 0
        var counts = Counts()
        var freshness: [PortfolioFreshness] = []

        mutating func add(_ holding: PortfolioHolding) {
            counts.hasHoldings = true
            switch PortfolioAggregator.exclusion(for: holding) {
            case .hidden:
                counts.hidden += 1
                if holding.isBlacklisted { counts.blacklisted += 1 }
            case .unpriced: counts.unpriced += 1
            case .testnet: counts.testnet += 1
            case .none:
                guard let price = holding.token.priceUSD else { return }
                let current = holding.amount * price
                total += current
                if let percent = holding.token.change24h {
                    counts.hasChange = true
                    change += PortfolioAggregator.dailyContribution(current: current, percent: percent) ?? 0
                }
            }
        }

        func summary() -> PortfolioSummary {
            let previous = total - change
            return PortfolioSummary(total: total, change24h: change,
                                    changePercent: counts.hasChange && previous > 0 ? change / previous * 100 : nil,
                                    hiddenCount: counts.hidden, blacklistedCount: counts.blacklisted,
                                    unpricedCount: counts.unpriced, testnetCount: counts.testnet,
                                    freshness: PortfolioFreshnessPolicy.combined(freshness),
                                    hasHoldings: counts.hasHoldings, hasUnreadWallet: freshness.contains { $0.updatedAt == nil })
        }
    }

    private var byWallet: [String: WalletFigures] = [:]
    private let wallets: [PortfolioWallet]

    init(_ snapshot: PortfolioSnapshot, scope: PortfolioScope = .allWallets) {
        wallets = PortfolioAggregator.wallets(in: snapshot, scope: scope)
        for wallet in wallets {
            byWallet[wallet.id, default: WalletFigures()].freshness.append(wallet.freshness)
        }
        for holding in snapshot.holdings where holding.amount > 0 {
            byWallet[holding.walletId]?.add(holding)
        }
    }

    func total(for walletId: String) -> Decimal {
        byWallet[walletId]?.total ?? 0
    }

    func summary(for scope: PortfolioScope) -> PortfolioSummary {
        switch scope {
        case let .wallet(id):
            var figures = byWallet[id] ?? WalletFigures()
            // Match the roster sum even if the same address appears twice.
            if figures.freshness.count > 1 {
                let balance = figures.total, change = figures.change
                for _ in figures.freshness.dropFirst() {
                    figures.total += balance
                    figures.change += change
                }
            }
            return figures.summary()
        case .allWallets:
            var combined = WalletFigures()
            // Foundation Decimal has finite precision. Sum each wallet in roster order.
            for wallet in wallets {
                guard let figures = byWallet[wallet.id] else { continue }
                combined.total += figures.total
                combined.change += figures.change
                combined.freshness.append(wallet.freshness)
            }
            for figures in byWallet.values { combined.counts.merge(figures.counts) }
            return combined.summary()
        }
    }
}

enum PortfolioAggregator {
    /// The first rule that excludes a holding from the total, if any.
    static func exclusion(for holding: PortfolioHolding) -> PortfolioExclusion? {
        if holding.isHidden { return .hidden }
        if holding.network.isTestnet { return .testnet }
        if holding.token.priceUSD == nil { return .unpriced }
        return nil
    }

    /// The total counts visible, priced, mainnet holdings.
    static func isCounted(_ holding: PortfolioHolding) -> Bool {
        holding.amount > 0 && exclusion(for: holding) == nil
    }

    /// Amount times the asset's own price; zero when the holding is not counted.
    static func value(of holding: PortfolioHolding) -> Decimal {
        value(of: holding, amount: holding.amount)
    }

    /// `amount` of the holding's token at its price (a part of it, such as what is transferable);
    /// zero when the holding is not counted.
    static func value(of holding: PortfolioHolding, amount: Decimal) -> Decimal {
        guard isCounted(holding), let price = holding.token.priceUSD else { return 0 }
        return amount * price
    }

    /// Holdings with a balance in the scope, hidden ones included.
    private static func scopedHoldings(_ snapshot: PortfolioSnapshot, scope: PortfolioScope) -> LazyFilterSequence<[PortfolioHolding]> {
        let walletIds = Set(wallets(in: snapshot, scope: scope).map(\.id))
        return snapshot.holdings.lazy.filter { $0.amount > 0 && walletIds.contains($0.walletId) }
    }

    /// Holdings the lists show: in scope, with a balance, not hidden.
    static func visibleHoldings(_ snapshot: PortfolioSnapshot, scope: PortfolioScope) -> [PortfolioHolding] {
        sortedLargestFirst(Array(scopedHoldings(snapshot, scope: scope).filter { !$0.isHidden }))
    }

    /// Only price and sort the holdings that will appear in the swap picker.
    static func swappableHoldings(_ snapshot: PortfolioSnapshot, scope: PortfolioScope) -> [PortfolioHolding] {
        guard snapshot.swapsAvailable else { return [] }
        let eligible = scopedHoldings(snapshot, scope: scope).filter { PortfolioReadiness.canSwap($0, in: snapshot) }
        return sortedLargestFirst(Array(eligible))
    }

    /// Share one grouping between the chart and its per-token breakdown.
    static func countedByToken(_ snapshot: PortfolioSnapshot, scope: PortfolioScope) -> [String: [PortfolioHolding]] {
        var groups: [String: [PortfolioHolding]] = [:]
        for holding in scopedHoldings(snapshot, scope: scope) where exclusion(for: holding) == nil {
            // Foundation-backed IDs can otherwise transcode on every hash and tie comparison.
            var id = holding.token.id
            id.makeContiguousUTF8()
            groups[id, default: []].append(holding)
        }
        return groups
    }

    static func wallets(in snapshot: PortfolioSnapshot, scope: PortfolioScope) -> [PortfolioWallet] {
        if scope == .allWallets { return snapshot.wallets }
        return snapshot.wallets.filter { scope.contains(walletId: $0.id) }
    }

    /// Price-only totals for the token detail and wallet colours. Sum each wallet in input order.
    static func walletValues(_ snapshot: PortfolioSnapshot, scope: PortfolioScope = .allWallets) -> [(wallet: PortfolioWallet, value: Decimal)] {
        let wallets = wallets(in: snapshot, scope: scope)
        var totals: [String: Decimal] = [:]
        for wallet in wallets { totals[wallet.id] = 0 }
        for holding in snapshot.holdings {
            totals[holding.walletId]? += value(of: holding)
        }
        return wallets.map { ($0, totals[$0.id] ?? 0) }
    }

    /// The inner ring needs only positive network totals, not the rows or their shares.
    static func networkValues(_ snapshot: PortfolioSnapshot, scope: PortfolioScope) -> [(key: String, value: Decimal)] {
        var amounts: [PortfolioNetwork: [Decimal]] = [:]
        for holding in scopedHoldings(snapshot, scope: scope) {
            let current = value(of: holding)
            guard current.isFinite else { return [] }
            if current != 0 { amounts[holding.network, default: []].append(current) }
        }
        var totals: [(network: PortfolioNetwork, value: Decimal)] = []
        for network in snapshot.networks {
            guard let values = amounts[network] else { continue }
            // Decimal addition is order-sensitive. Match the network rows' largest-first sum.
            let total = values.sorted(by: >).reduce(0, +)
            guard total.isFinite else { return [] }
            if total > 0 { totals.append((network, total)) }
        }
        totals.sort { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value > rhs.value }
            return lhs.network.rank(in: snapshot.directory) < rhs.network.rank(in: snapshot.directory)
        }
        return totals.map { ($0.network.rawValue, $0.value) }
    }

    /// A day's change uses the same largest-first Decimal reduction as the rows.
    /// Reuse each holding's current value for the order and its contribution.
    static func dailyBreakdown(_ holdings: [PortfolioHolding]) -> (token: PortfolioToken, change: Decimal?)? {
        guard let first = holdings.first else { return nil }
        if holdings.count == 1 {
            let change = first.token.change24h.flatMap { dailyContribution(current: value(of: first), percent: $0) }
            return (first.token, change)
        }
        let values = holdings.map(value)
        let indices = largestFirst(holdings, values: values)
        var change: Decimal?
        for index in indices {
            guard let percent = holdings[index].token.change24h,
                  let daily = dailyContribution(current: values[index], percent: percent) else { continue }
            change = (change ?? 0) + daily
        }
        return (holdings[indices[0]].token, change)
    }

    fileprivate static func dailyContribution(current: Decimal, percent: Decimal) -> Decimal? {
        let factor = 1 + percent / 100
        guard factor > 0, current > 0 else { return nil }
        return current - current / factor
    }

    /// Total, 24 h change, exclusions and freshness of a scope.
    /// All wallets is the sum of each wallet's own total.
    static func summary(_ snapshot: PortfolioSnapshot, scope: PortfolioScope) -> PortfolioSummary {
        PortfolioValuation(snapshot, scope: scope).summary(for: scope)
    }

    /// Rows of a lens, largest counted value first. Rows add up to the summary total.
    static func groups(_ snapshot: PortfolioSnapshot, scope: PortfolioScope, lens: PortfolioLens) -> [PortfolioGroup] {
        let valuation = PortfolioValuation(snapshot, scope: scope)
        return groups(snapshot, scope: scope, lens: lens, valuation: valuation, total: valuation.summary(for: scope).total)
    }

    static func groups(_ snapshot: PortfolioSnapshot, scope: PortfolioScope, lens: PortfolioLens,
                       valuation: PortfolioValuation, total: Decimal) -> [PortfolioGroup] {
        let holdings = scopedHoldings(snapshot, scope: scope).filter { !$0.isHidden }

        func share(_ value: Decimal) -> Decimal { total > 0 ? value / total : 0 }

        switch lens {
        case .tokens:
            let byToken = Dictionary(grouping: holdings, by: \.token.id)
            let groups = byToken.values.compactMap { tokenGroup(sortedHoldings: sortedLargestFirst($0), scopeTotal: total) }
            return groups.sorted(by: groupOrder)

        case .networks:
            let byNetwork = Dictionary(grouping: holdings, by: \.network)
            let walletNetworks = Set(wallets(in: snapshot, scope: scope).flatMap(\.networks))
            let groups = snapshot.networks
                .filter { network in
                    walletNetworks.contains(network) || byNetwork[network] != nil
                }
                .map { network -> PortfolioGroup in
                    let members = sortedLargestFirst(byNetwork[network] ?? [])
                    let value = members.reduce(Decimal(0)) { $0 + Self.value(of: $1) }
                    return PortfolioGroup(key: network.rawValue, kind: .network(network), value: value,
                                          share: share(value), holdings: members)
                }
            return groups.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                guard case let .network(left) = lhs.kind, case let .network(right) = rhs.kind else { return false }
                return left.rank(in: snapshot.directory) < right.rank(in: snapshot.directory)
            }

        case .wallets:
            let byWallet = Dictionary(grouping: holdings, by: \.walletId)
            let groups = wallets(in: snapshot, scope: scope).map { wallet -> PortfolioGroup in
                let members = sortedLargestFirst(byWallet[wallet.id] ?? [])
                let value = valuation.total(for: wallet.id)
                return PortfolioGroup(key: wallet.id, kind: .wallet(wallet), value: value,
                                      share: share(value), holdings: members)
            }
            return groups.sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                guard case let .wallet(left) = lhs.kind, case let .wallet(right) = rhs.kind else { return false }
                return left.order < right.order
            }
        }
    }

    /// Dashboard and detail share the same metadata and Decimal reduction order.
    static func tokenGroup(sortedHoldings: [PortfolioHolding], scopeTotal: @autoclosure () -> Decimal) -> PortfolioGroup? {
        guard let first = sortedHoldings.first else { return nil }
        // A SORA2 member carries the asset's own metadata. Nexus members reuse its identity.
        let token = sortedHoldings.first { $0.network == .sora2 }?.token ?? first.token
        let value = sortedHoldings.reduce(Decimal(0)) { $0 + Self.value(of: $1) }
        let total = value == 0 ? 0 : scopeTotal()
        return PortfolioGroup(key: token.id, kind: .token(token), value: value,
                              share: total > 0 ? value / total : 0, holdings: sortedHoldings)
    }

    /// Holdings of one token in a scope, largest first, hidden ones left out.
    static func holdings(ofToken tokenId: String, in snapshot: PortfolioSnapshot,
                         scope: PortfolioScope) -> [PortfolioHolding] {
        sortedLargestFirst(Array(scopedHoldings(snapshot, scope: scope).filter { !$0.isHidden && $0.token.id == tokenId }))
    }

    static func sortedLargestFirst(_ holdings: [PortfolioHolding]) -> [PortfolioHolding] {
        guard holdings.count > 1 else { return holdings }
        return largestFirst(holdings, values: holdings.map(value)).map { holdings[$0] }
    }

    /// Select the same metadata as the first sorted row without sorting the group.
    static func leadingToken(_ holdings: [PortfolioHolding]) -> PortfolioToken? {
        guard var leader = holdings.first else { return nil }
        guard holdings.count > 1 else { return leader.token }
        var best = value(of: leader)
        for holding in holdings.dropFirst() {
            let current = value(of: holding)
            if current > best || (current == best && precedesOnTie(holding, leader)) {
                leader = holding
                best = current
            }
        }
        return leader.token
    }

    private static func largestFirst(_ holdings: [PortfolioHolding], values: [Decimal]) -> [Int] {
        holdings.indices.sorted { left, right in
            if values[left] != values[right] { return values[left] > values[right] }
            return precedesOnTie(holdings[left], holdings[right])
        }
    }

    private static func precedesOnTie(_ lhs: PortfolioHolding, _ rhs: PortfolioHolding) -> Bool {
        if lhs.network.isTestnet != rhs.network.isTestnet { return !lhs.network.isTestnet }
        if lhs.amount != rhs.amount { return lhs.amount > rhs.amount }
        if lhs.network != rhs.network { return lhs.network.rank() < rhs.network.rank() }
        return lhs.walletId < rhs.walletId
    }

    private static func groupOrder(_ lhs: PortfolioGroup, _ rhs: PortfolioGroup) -> Bool {
        if lhs.value != rhs.value { return lhs.value > rhs.value }
        if lhs.isTestnetOnly != rhs.isTestnetOnly { return !lhs.isTestnetOnly }
        guard case let .token(left) = lhs.kind, case let .token(right) = rhs.kind else { return lhs.key < rhs.key }
        // Without prices every value ties: XOR and the app's other default tokens come first, in its order.
        let leftRank = WalletAssetId(rawValue: left.id)?.defaultSort ?? Int.max
        let rightRank = WalletAssetId(rawValue: right.id)?.defaultSort ?? Int.max
        if leftRank != rightRank { return leftRank < rightRank }
        if left.symbol != right.symbol { return left.symbol < right.symbol }
        return left.id < right.id
    }
}
