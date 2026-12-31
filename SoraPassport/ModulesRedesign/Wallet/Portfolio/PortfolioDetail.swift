// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// "Where it lives": one token across wallets and networks.
struct PortfolioDetailModel: Equatable {
    /// A network that holds the token.
    struct Place: Equatable {
        let network: PortfolioNetwork
        let slot: PortfolioSlot
        let amount: String
        /// The network's largest holding: picking the network selects it.
        let holdingId: String
    }

    struct Holding: Equatable {
        let id: String
        let network: PortfolioNetwork
        let walletName: String
        let walletSlot: PortfolioSlot?
        /// The row's number: the token amount.
        let amount: String
        /// The dollar value under it, empty without a price or on a testnet.
        let value: String
        let availability: String
        let tag: PortfolioTag?
        let isSelected: Bool
        let accessibilityLabel: String
    }

    struct Action: Equatable {
        let kind: PortfolioActionPlan.Action
        let title: String
        let isEnabled: Bool
        let reason: String?
    }

    struct Route: Equatable {
        enum Style: Equatable {
            case ready
            case notListed
            case noRoute
            case test
        }

        let network: PortfolioNetwork
        let style: Style
        let text: String
    }

    struct Panel: Equatable {
        let holdingId: String
        let transferable: String
        let locked: String
        let total: String
        /// Transferable part of the bar, 0...1.
        let transferableFraction: Double
        let route: Route
        let primary: Action
        let secondary: [Action]
        /// "This is in Savings. We switch to it first." for a wallet that is not selected.
        let switchNote: String?
    }

    struct Check: Equatable {
        let text: String
        let isMet: Bool
    }

    struct PolkaswapCard: Equatable {
        /// The SORA2 holding the card is about: the selected one when it is on SORA2, else the largest.
        let holdingId: String?
        let checks: [Check]
        let action: Action
    }

    let tokenId: String
    let symbol: String
    let name: String
    let icon: PortfolioIcon
    /// The token's price; nil without one and for a token held on testnets only.
    let priceUSD: Decimal?
    let amount: String
    let value: String
    let change: String?
    let direction: PortfolioChangeDirection
    let share: String
    let counts: String
    let places: [Place]
    let rings: PortfolioRings
    let holdings: [Holding]
    let panel: Panel?
    let polkaswap: PolkaswapCard
}

enum PortfolioDetailPresenter {
    static func model(tokenId: String, selectedHoldingId: String?, snapshot: PortfolioSnapshot,
                      scope: PortfolioScope, walletSlots: [String: PortfolioSlot],
                      scopeTotal: Decimal? = nil) -> PortfolioDetailModel? {
        let holdings = PortfolioAggregator.holdings(ofToken: tokenId, in: snapshot, scope: scope)
        guard let first = holdings.first,
              let group = PortfolioAggregator.tokenGroup(sortedHoldings: holdings,
                  scopeTotal: scopeTotal ?? PortfolioAggregator.walletValues(snapshot, scope: scope).reduce(Decimal(0)) { $0 + $1.value }),
              case let .token(token) = group.kind else { return nil }
        let selected = selectedHoldingId.flatMap { id in holdings.first { $0.id == id } } ?? first
        let selectedId = selected.id
        let held = places(for: holdings, directory: snapshot.directory)
        let rows = holdings.map { holding -> PortfolioDetailModel.Holding in
            let wallet = snapshot.wallet(holding.walletId)?.name ?? ""
            let amount = PortfolioFormat.amount(holding.amount, symbol: holding.token.symbol)
            let value = PortfolioPresenter.holdingValueText(holding)
            let numbers = PortfolioPresenter.rowNumbers(value: value, amount: amount)
            let network = PortfolioStrings.networkName(holding.network)
            let availability = PortfolioStrings.transferable + " " + PortfolioFormat.amount(holding.transferable)
                + (holding.locked > 0 ? " · " + PortfolioStrings.locked + " " + PortfolioFormat.amount(holding.locked) : "")
            return .init(id: holding.id, network: holding.network, walletName: wallet,
                         walletSlot: walletSlots[holding.walletId], amount: numbers.value, value: numbers.detail,
                         availability: availability, tag: PortfolioPresenter.tag(for: holding, snapshot: snapshot),
                         isSelected: holding.id == selectedId,
                         accessibilityLabel: "\(network), \(wallet), "
                             + PortfolioPresenter.spokenNumbers(value: value, amount: amount) + ", " + availability)
        }

        let panel = panel(for: selected, snapshot: snapshot)
        let value = PortfolioPresenter.valueText(of: holdings, countedValue: group.value)
        let share = group.value > 0 ? PortfolioStrings.shareOfScope(PortfolioFormat.share(group.share),
                                                                    allWallets: scope == .allWallets) : ""
        let counts = PortfolioStrings.upper(PortfolioStrings.holdingsCount(holdings.count)) + " · " +
            PortfolioStrings.upper(PortfolioStrings.networksCount(Set(holdings.map(\.network)).count))

        return PortfolioDetailModel(tokenId: tokenId, symbol: token.symbol, name: token.name,
                                    icon: .token(id: token.id, symbol: token.symbol, icon: token.icon),
                                    priceUSD: group.isTestnetOnly ? nil : token.priceUSD,
                                    amount: PortfolioFormat.amount(group.tokenAmount, symbol: token.symbol),
                                    value: value, change: PortfolioPresenter.changeText(token.change24h),
                                    direction: PortfolioPresenter.direction(of: token.change24h),
                                    share: share, counts: counts, places: held.places, rings: held.rings, holdings: rows,
                                    panel: panel,
                                    polkaswap: polkaswapCard(holdings: holdings, selectedId: selectedId, snapshot: snapshot))
    }

    /// The networks that hold it, the largest amount first, and the ring they make. Test money is no part of what is held:
    /// it has its row in the list, and is on the ring only where there is nothing else.
    private static func places(for holdings: [PortfolioHolding],
                               directory: WalletNetworkDirectory) -> (places: [PortfolioDetailModel.Place], rings: PortfolioRings) {
        let real = holdings.filter { !$0.network.isTestnet }
        // Holdings are already largest first, so each network's first is its largest.
        let byNetwork = Dictionary(grouping: real.isEmpty ? holdings : real, by: \.network)
        let amounts = byNetwork.mapValues { $0.reduce(Decimal(0)) { $0 + $1.amount } }
        let networks = byNetwork.keys.sorted {
            let first = amounts[$0] ?? 0, second = amounts[$1] ?? 0
            return first == second ? $0.rank(in: directory) < $1.rank(in: directory) : first > second
        }
        let places = networks.compactMap { network -> PortfolioDetailModel.Place? in
            guard let amount = amounts[network], let largest = byNetwork[network]?.first else { return nil }
            return .init(network: network, slot: PortfolioAllocation.shade(of: network), amount: PortfolioFormat.amount(amount),
                         holdingId: largest.id)
        }
        let rings = PortfolioRings(places: places.map { place in
            let title = PortfolioStrings.networkName(place.network)
            return .init(network: place.network, slot: place.slot, title: title, entries: [
                .init(key: place.network.rawValue, slot: place.slot, icon: nil, title: title, value: amounts[place.network] ?? 0)
            ])
        })
        return (places, rings)
    }

    static func panel(for holding: PortfolioHolding, snapshot: PortfolioSnapshot) -> PortfolioDetailModel.Panel {
        let readiness = PortfolioReadiness.evaluate(holding, swapsAvailable: snapshot.swapsAvailable)
        let network = PortfolioStrings.networkName(holding.network)
        let otherWallets = snapshot.wallets.filter { $0.id != holding.walletId && $0.networks.contains(holding.network) }
        let plan = PortfolioActionPlan.plan(for: holding, readiness: readiness,
                                            otherWalletsOnNetwork: otherWallets.count,
                                            networkIsLive: snapshot.liveNetworks.contains(holding.network))
        let route: PortfolioDetailModel.Route
        switch readiness {
        case .ready where plan.primary.unavailableReason != nil:
            route = .init(network: holding.network, style: .notListed,
                          text: plan.primary.unavailableReason.map(reason(for:)) ?? PortfolioStrings.reasonNothingTransferable)
        case .ready:
            route = .init(network: holding.network, style: .ready, text: PortfolioStrings.readyOnSora2)
        case .notTradable:
            route = .init(network: holding.network, style: .notListed, text: PortfolioStrings.notListed)
        case let .noRoute(source):
            route = .init(network: source, style: .noRoute,
                          text: PortfolioStrings.polkaswapRunsOnSora2 + " " +
                              PortfolioStrings.noRoute(from: PortfolioStrings.networkName(source)))
        case .test:
            route = .init(network: holding.network, style: .test, text: PortfolioStrings.testnetNoValue)
        }
        let symbol = holding.token.symbol
        let total = holding.amount
        let fraction = total > 0 ? NSDecimalNumber(decimal: holding.transferable / total).doubleValue : 0
        let wallet = snapshot.wallet(holding.walletId)
        let switchNote = wallet?.isSelected == false ? PortfolioStrings.switchNote(wallet?.name ?? "") : nil
        return .init(holdingId: holding.id,
                     transferable: PortfolioFormat.amount(holding.transferable, symbol: symbol),
                     locked: PortfolioFormat.amount(holding.locked, symbol: symbol),
                     total: PortfolioFormat.amount(total, symbol: symbol),
                     transferableFraction: min(1, max(0, fraction)),
                     route: route,
                     primary: action(plan.primary, network: network, symbol: symbol),
                     secondary: plan.secondary.map { action($0, network: network, symbol: symbol) },
                     switchNote: switchNote)
    }

    static func action(_ entry: PortfolioActionPlan.Entry, network: String, symbol: String) -> PortfolioDetailModel.Action {
        let title: String
        switch entry.action {
        case .swap: title = PortfolioStrings.swapOnPolkaswap
        case .send: title = PortfolioStrings.send
        case .move: title = PortfolioStrings.move
        case .receiveOnSora2: title = PortfolioStrings.receiveOnSora2
        }
        return .init(kind: entry.action, title: title, isEnabled: entry.unavailableReason == nil,
                     reason: entry.unavailableReason.map { reason(for: $0) })
    }

    static func reason(for reason: PortfolioActionPlan.UnavailableReason) -> String {
        switch reason {
        case .swapsRunOnSora2: return PortfolioStrings.reasonSwapsOnSora2
        case .notTradable: return PortfolioStrings.reasonNotTradable
        case .noOtherWallet: return PortfolioStrings.reasonNoOtherWallet
        case let .networkNotLive(network): return PortfolioStrings.reasonNotLive(PortfolioStrings.networkName(network))
        case .nothingTransferable: return PortfolioStrings.reasonNothingTransferable
        }
    }

    static func polkaswapCard(holdings: [PortfolioHolding], selectedId: String?,
                              snapshot: PortfolioSnapshot) -> PortfolioDetailModel.PolkaswapCard {
        let sora2 = holdings.first { $0.id == selectedId && PortfolioReadiness.canSwap($0, in: snapshot) }
            ?? holdings.first { PortfolioReadiness.canSwap($0, in: snapshot) }
            ?? holdings.first { $0.id == selectedId && $0.network == .sora2 }
            ?? holdings.first { $0.network == .sora2 }
        let walletName = sora2.flatMap { snapshot.wallet($0.walletId)?.name } ??
            snapshot.selectedWallet?.name ?? ""
        let checks: [PortfolioDetailModel.Check] = [
            .init(text: PortfolioStrings.format("SORA2 account in %@", walletName), isMet: true),
            .init(text: PortfolioStrings.text("Polkaswap is available in this version"), isMet: snapshot.swapsAvailable),
            .init(text: snapshot.swapDisclaimerAccepted
                    ? PortfolioStrings.text("Polkaswap disclaimer accepted")
                    : PortfolioStrings.text("You see the Polkaswap disclaimer before your first swap"),
                  isMet: snapshot.swapDisclaimerAccepted)
        ]
        let ready = sora2.map { PortfolioReadiness.canSwap($0, in: snapshot) } ?? false
        let reason: String
        if let sora2 {
            if !snapshot.liveNetworks.contains(.sora2) {
                reason = PortfolioStrings.reasonNotLive(PortfolioStrings.networkName(.sora2))
            } else {
                reason = sora2.transferable <= 0 ? PortfolioStrings.reasonNothingTransferable : PortfolioStrings.notListed
            }
        } else { reason = PortfolioStrings.polkaswapRunsOnSora2 }
        let action = PortfolioDetailModel.Action(
            kind: ready ? .swap : .receiveOnSora2,
            title: ready ? PortfolioStrings.openPolkaswap : PortfolioStrings.receiveOnSora2,
            isEnabled: true,
            reason: ready ? nil : reason
        )
        return .init(holdingId: sora2?.id, checks: checks, action: action)
    }
}
