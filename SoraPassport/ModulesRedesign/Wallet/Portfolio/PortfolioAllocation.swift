// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// A chart colour. Colour follows the entity, never its rank.
enum PortfolioSlot: Hashable {
    case slot(Int)
    case other
    /// A network's own shade, on the inner ring and its chip.
    case network(Int)
}

/// One group of the allocation fan and its legend chip.
struct PortfolioFanSegment: Equatable {
    /// The group key, or `PortfolioAllocation.otherKey`.
    let key: String
    let slot: PortfolioSlot
    /// Rays out of `PortfolioAllocation.rayCount`; the segments always add up to it.
    let rays: Int
    let value: Decimal
    /// Share of the counted total, 0...1.
    let share: Decimal
    /// Keys folded into Other (empty for an ordinary segment).
    let members: [String]

    var isOther: Bool { slot == .other }
}

/// One piece of a ring of the hero's chart.
struct PortfolioRingPiece: Equatable {
    /// What a tap on it selects: the group (or Other) on the outer ring, the network on the inner one.
    let key: String
    /// The network it lies on.
    let network: PortfolioNetwork
    let slot: PortfolioSlot
    /// The coin laid on it (nil for Other and for networks, which wear their name).
    let icon: PortfolioIcon?
    let title: String
    /// Turns of the ring, clockwise from the top: 0...1.
    let start: Double
    let sweep: Double

    var end: Double { start + sweep }
    var middle: Double { start + sweep / 2 }
}

/// The hero's two rings. The inner one is the networks; the outer one is what lies on each of them, laid along that
/// network's own stretch, so a glance outwards says what is where. Together the pieces of a ring always close it.
struct PortfolioRings: Equatable {
    var groups: [PortfolioRingPiece] = []
    var networks: [PortfolioRingPiece] = []

    static let empty = PortfolioRings()

    var isEmpty: Bool { groups.isEmpty }

    func contains(_ key: String) -> Bool {
        groups.contains { $0.key == key } || networks.contains { $0.key == key }
    }

    /// Whether a piece keeps its colour while `key` is highlighted: the pieces of that group and the networks it is
    /// on, or that network and everything on it.
    func isLit(_ piece: PortfolioRingPiece, highlighting key: String?) -> Bool {
        guard let key else { return true }
        if piece.key == key { return true }
        if networks.contains(where: { $0.key == key }) { return piece.network.rawValue == key }
        let isNetwork = networks.contains { $0.key == piece.key }
        return isNetwork && groups.contains { $0.key == key && $0.network == piece.network }
    }

    /// What goes into one piece of the outer ring, before it has a place.
    struct Entry {
        let key: String
        let slot: PortfolioSlot
        let icon: PortfolioIcon?
        let title: String
        let value: Decimal
    }

    /// A network with what lies on it, in the order it is laid.
    struct Stretch {
        let network: PortfolioNetwork
        let slot: PortfolioSlot
        let title: String
        let entries: [Entry]
    }

    /// A piece narrower than this would be lost in the gap beside it and is left out.
    static let narrowest = 0.006
    /// The most pieces the chart draws on each ring (`PearlChartView`).
    static let groupLimit = 12
    static let networkLimit = 4

    /// Lays the stretches round the ring in the order given. What is too narrow to see is left out and the rest closes
    /// the ring; past the limit the smallest pieces go, whichever network they are on.
    init(stretches: [Stretch]) {
        let shown = stretches.prefix(Self.networkLimit)
        var values: [Double] = []
        values.reserveCapacity(shown.reduce(0) { $0 + $1.entries.count })
        var total = 0.0
        for stretch in shown {
            for entry in stretch.entries {
                guard entry.value.isFinite else { return }
                let value = max(NSDecimalNumber(decimal: entry.value).doubleValue, 0)
                values.append(value)
                total += value
            }
        }
        guard total > 0, total.isFinite else { return }
        let largestFirst = values.indices.sorted { values[$0] == values[$1] ? $0 < $1 : values[$0] > values[$1] }
        // Sum in rank order so identical portfolios have identical boundaries.
        var laid = [Bool](repeating: false, count: values.count)
        var whole = 0.0
        for index in largestFirst.prefix(Self.groupLimit) {
            guard whole == 0 || values[index] >= total * Self.narrowest else { break }
            laid[index] = true
            whole += values[index]
        }
        var index = 0
        var reached = 0.0
        for stretch in shown {
            let from = reached
            for entry in stretch.entries {
                defer { index += 1 }
                guard laid[index] else { continue }
                let sweep = values[index] / whole
                groups.append(PortfolioRingPiece(key: entry.key, network: stretch.network, slot: entry.slot,
                                                 icon: entry.icon, title: entry.title, start: reached, sweep: sweep))
                reached += sweep
            }
            guard reached > from else { continue }
            networks.append(PortfolioRingPiece(key: stretch.network.rawValue, network: stretch.network,
                                               slot: stretch.slot, icon: nil, title: stretch.title,
                                               start: from, sweep: reached - from))
        }
    }

    /// One token's ring: how it is split among the networks that hold it. It lies where the home's outer ring does, and
    /// its pieces wear the networks' names.
    init(places: [Stretch]) {
        self.init(stretches: places)
        networks = []
    }

    private init() {}
}

enum PortfolioAllocation {
    static let rayCount = 100
    static let slotCount = 5
    static let otherKey = "portfolio.other"

    /// Token lens seed, so a first launch looks the same on every device.
    static let tokenSeed: [String: Int] = [
        "0x0200000000000000000000000000000000000000000000000000000000000000": 0, // XOR
        "0x0200040000000000000000000000000000000000000000000000000000000000": 1, // VAL
        "0x0200050000000000000000000000000000000000000000000000000000000000": 2, // PSWAP
        "0x0200080000000000000000000000000000000000000000000000000000000000": 3, // XSTUSD
        "0x0200070000000000000000000000000000000000000000000000000000000000": 4  // ETH
    ]

    static let networkSeed: [String: Int] = [
        PortfolioNetwork.sora2.rawValue: 0,
        PortfolioNetwork.minamoto.rawValue: 1
    ]

    /// The network's shade wherever it is not one of the home's own groups; a test network is never one.
    static func shade(of network: PortfolioNetwork) -> PortfolioSlot { .network(networkSeed[network.rawValue] ?? 2) }

    static func seed(for lens: PortfolioLens) -> [String: Int] {
        switch lens {
        case .tokens: return tokenSeed
        case .networks: return networkSeed
        case .wallets: return [:]
        }
    }

    /// Largest-remainder apportionment of `total` units over non-negative values.
    /// Zero or unrepresentable totals have no allocation.
    static func apportion(_ values: [Decimal], total: Int = rayCount) -> [Int] {
        let clean = values.map { $0.isFinite ? max($0, 0) : .nan }
        return apportion(clean, sum: clean.reduce(0, +), total: total)
            ?? [Int](repeating: 0, count: values.count)
    }

    private static func apportion(_ clean: [Decimal], sum: Decimal, total: Int) -> [Int]? {
        guard sum.isFinite, sum > 0, total > 0 else { return nil }
        if clean.count == 1 { return [total] }
        let units = Decimal(total)
        var left = total
        var floors: [Int] = []
        var fractions: [(index: Int, fraction: Decimal)] = []
        floors.reserveCapacity(clean.count)
        fractions.reserveCapacity(clean.count)
        for (index, value) in clean.enumerated() {
            // Multiply first to preserve remainder ties. Divide first only on overflow.
            let scaled = value * units
            let quota = scaled.isFinite ? scaled / sum : (value / sum) * units
            guard quota.isFinite, quota >= 0, quota <= units else { return nil }
            let floor = rounded(quota, mode: .down)
            let count = NSDecimalNumber(decimal: floor).intValue
            guard count >= 0, count <= left else { return nil }
            left -= count
            floors.append(count)
            fractions.append((index, quota - floor))
        }

        guard left > 0 else { return floors }
        guard left <= fractions.count else { return nil }
        fractions.sort { lhs, rhs in
            if lhs.fraction != rhs.fraction { return lhs.fraction > rhs.fraction }
            if clean[lhs.index] != clean[rhs.index] { return clean[lhs.index] > clean[rhs.index] }
            return lhs.index < rhs.index
        }
        for item in fractions.prefix(left) {
            floors[item.index] += 1
        }
        return floors
    }

    /// Keeps each top entity's slot while it stays in the top five. A newcomer takes a free slot,
    /// preferring one nobody has held; entities outside the top keep their slot reserved until a
    /// newcomer needs it, so colours stay put as long as possible. Returns the updated map.
    static func assignSlots(topKeys: [String], previous: [String: Int]) -> [String: Int] {
        let top = topKeys.prefix(slotCount)
        let topSet = Set(top)
        var assigned: [String: Int] = [:]
        var used = Set<Int>()
        for key in top {
            if let slot = previous[key], (0..<slotCount).contains(slot), !used.contains(slot) {
                assigned[key] = slot
                used.insert(slot)
            }
        }

        var reserved: [Int: String] = [:]
        for (key, slot) in previous
        where !topSet.contains(key) && (0..<slotCount).contains(slot) && !used.contains(slot) {
            if let owner = reserved[slot], owner < key { continue }
            reserved[slot] = key
        }

        for key in top where assigned[key] == nil {
            let free = (0..<slotCount).filter { !used.contains($0) }
            guard let slot = free.first(where: { reserved[$0] == nil }) ?? free.first else { continue }
            reserved[slot] = nil
            assigned[key] = slot
            used.insert(slot)
        }

        for (slot, key) in reserved { assigned[key] = slot }
        return assigned
    }

    /// The fan for groups sorted largest first. At most five groups keep a slot; the rest fold
    /// into Other, which is always the last segment.
    static func fan(values: [(key: String, value: Decimal)], previousSlots: [String: Int])
        -> (segments: [PortfolioFanSegment], slots: [String: Int]) {
        var keys: [String] = []
        var amounts: [Decimal] = []
        var members: [String] = []
        var other = Decimal.zero
        keys.reserveCapacity(min(slotCount, values.count))
        amounts.reserveCapacity(min(slotCount + 1, values.count))
        for (key, value) in values {
            guard value.isFinite else { return ([], previousSlots) }
            guard value > 0 else { continue }
            if keys.count < slotCount {
                keys.append(key)
                amounts.append(value)
            } else {
                members.append(key)
                other += value
            }
        }
        if !members.isEmpty { amounts.append(other) }
        let total = amounts.reduce(0, +)
        guard let rays = apportion(amounts, sum: total, total: rayCount) else { return ([], previousSlots) }
        let slots = assignSlots(topKeys: keys, previous: previousSlots)
        var segments: [PortfolioFanSegment] = []
        segments.reserveCapacity(amounts.count)
        for (index, value) in amounts.enumerated() {
            let isOther = index == keys.count
            let key = isOther ? otherKey : keys[index]
            let slot: PortfolioSlot = isOther ? .other : slots[key].map(PortfolioSlot.slot) ?? .other
            let share = value / total
            guard share.isFinite else { return ([], previousSlots) }
            segments.append(PortfolioFanSegment(key: key, slot: slot, rays: rays[index], value: value,
                                                share: share, members: isOther ? members : []))
        }
        return (segments, slots)
    }

    /// Legend text for a share: whole percent, "<1" for a sliver.
    static func percentText(rays: Int, share: Decimal) -> String {
        if rays == 0 && share > 0 { return "<1%" }
        return "\(rays)%"
    }

    static func rounded(_ value: Decimal, scale: Int = 0, mode: NSDecimalNumber.RoundingMode) -> Decimal {
        var input = value
        var output = Decimal()
        NSDecimalRound(&output, &input, scale, mode)
        return output
    }
}
