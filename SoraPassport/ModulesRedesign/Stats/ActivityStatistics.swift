// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import Foundation

/// What the account did lately, counted from the transactions the Activity list has already read. It covers only days
/// the list is sure to know in full, and says which those are.
struct ActivityStatistics: Equatable {
    enum Kind: CaseIterable {
        case sent, received, swapped, other
    }

    struct Day: Equatable {
        let start: Date
        /// Exclusive local boundary, including days that are shorter or longer than 24 hours.
        let end: Date
        var counts: [Kind: Int] = [:]
        var fees: Decimal? = 0
        var feesByKind: [Kind: Decimal] = [:]
        var unknownFees: Set<Kind> = []
        var total: Int { counts.values.reduce(0, +) }

        fileprivate mutating func addFee(_ fee: Decimal?, for kind: Kind) {
            fees = sum(fees, fee)
            guard !unknownFees.contains(kind) else { return }
            if let amount = sum(feesByKind[kind] ?? 0, fee) {
                feesByKind[kind] = amount
            } else {
                unknownFees.insert(kind)
            }
        }
    }

    /// A category alone covers exactly the dates on the card, including when history is partial.
    struct Filter: Equatable {
        var day: Date?
        var kind: Kind?

        var isActive: Bool { day != nil || kind != nil }

        func includes(_ transaction: Transaction, days: [Day]) -> Bool {
            guard let type = ActivityStatistics.kind(of: transaction), kind == nil || kind == type,
                  let date = transaction.base.activityDate,
                  let index = dayIndex(for: date, in: days) else { return false }
            return day == nil || day == days[index].start
        }
    }

    static let length = 30
    /// Fewer days say nothing about how things went.
    static let fewestDays = 3

    /// Oldest first; the last one is today.
    let days: [Day]
    /// Fees the account paid, in XOR. Nil when a transaction's fee is not known yet.
    let fees: Decimal?

    var count: Int { days.reduce(0) { $0 + $1.total } }
    /// All thirty days, or as far back as the list goes for now.
    var isWhole: Bool { days.count == Self.length }

    func count(_ kind: Kind) -> Int { days.reduce(0) { $0 + ($1.counts[kind] ?? 0) } }

    /// A transaction carries its fee as the chain does, in the smallest unit: 10^18 of them are one XOR.
    static func feeInXOR(_ base: TransactionBase) -> Decimal? {
        var units = base.fee.decimalValue
        var amount = Decimal.zero
        guard units.isFinite, NSDecimalMultiplyByPowerOf10(&amount, &units, -18, .plain) == .noError else { return nil }
        return amount
    }

    /// An invalid fee or a sum that cannot be represented exactly is unknown.
    private static func sum(_ subtotal: Decimal?, _ amount: Decimal?) -> Decimal? {
        guard var subtotal, var amount, amount.isFinite, amount >= 0 else { return nil }
        if amount.isZero { return subtotal }
        if subtotal.isZero { return amount }
        var result = Decimal.zero
        guard NSDecimalAdd(&result, &subtotal, &amount, .plain) == .noError, result.isFinite else { return nil }
        return result
    }

    func summary(day: Day?, kind: Kind?) -> (count: Int, fees: Decimal?) {
        guard let kind else { return day.map { ($0.total, $0.fees) } ?? (count, fees) }
        if let day {
            return (day.counts[kind] ?? 0, day.unknownFees.contains(kind) ? nil : day.feesByKind[kind] ?? 0)
        }
        var count = 0
        var cost: Decimal? = 0
        for item in days {
            count += item.counts[kind] ?? 0
            if item.unknownFees.contains(kind) { cost = nil }
            if let fee = item.feesByKind[kind] { cost = Self.sum(cost, fee) }
        }
        return (count, cost)
    }

    /// Both the chart and its filters use the same local days, even if the
    /// device time zone changes while the chart is on screen.
    private static func dayIndex(for date: Date, in days: [Day]) -> Int? {
        guard let first = days.first, let last = days.last, date >= first.start, date < last.end else { return nil }
        var lower = 0
        var upper = days.count - 1
        while lower < upper {
            let middle = (lower + upper) / 2
            if date < days[middle].end {
                upper = middle
            } else {
                lower = middle + 1
            }
        }
        return lower
    }

    /// - Parameter isComplete: The list has everything there is. Otherwise its oldest day may go on past the last row.
    init?(_ transactions: some Sequence<Transaction>, isComplete: Bool, now: Date, calendar: Calendar = .current) {
        guard now.timeIntervalSinceReferenceDate.isFinite,
              let today = calendar.dateInterval(of: .day, for: now),
              today.start <= now, now < today.end else { return nil }
        // Adding a day to a skipped midnight can carry 01:00 into every
        // subsequent day. Step back from the next boundary instead.
        var days: [Day] = []
        days.reserveCapacity(Self.length)
        var end = today.end
        for _ in 0 ..< Self.length {
            let start = calendar.startOfDay(for: end.addingTimeInterval(-1))
            guard start < end else { return nil }
            days.append(Day(start: start, end: end))
            end = start
        }
        days.reverse()

        // The source can span many pages. Keep just the reporting window and its coverage boundary.
        var oldest = Date.distantFuture
        for transaction in transactions {
            guard let date = transaction.base.activityDate else { continue }
            oldest = min(oldest, date)
            guard let place = Self.dayIndex(for: date, in: days),
                  let kind = Self.kind(of: transaction) else { continue }
            days[place].counts[kind, default: 0] += 1
            guard Self.paidByAccount(transaction) else { continue }
            // The journal of sent transactions does not know what one cost.
            let fee = transaction is SubmittedTransaction ? nil : Self.feeInXOR(transaction.base)
            days[place].addFee(fee, for: kind)
        }
        // Drop the partial day before totaling fees, including any unknown journal fee on that day.
        if !isComplete { days.removeAll { $0.start <= oldest } }
        guard days.count >= Self.fewestDays else { return nil }
        self.days = days
        fees = days.reduce(0) { Self.sum($0, $1.fees) }
        guard count > 0 else { return nil }
    }

    /// Nil for one that has not happened: still on its way, or never included.
    static func kind(of transaction: Transaction) -> Kind? {
        if let submitted = transaction as? SubmittedTransaction, submitted.outcome == .notIncluded { return nil }
        switch transaction.base.status {
        case .pending: return nil
        // It is in a block and cost its fee, but it sent and swapped nothing.
        case .failed: return .other
        case .success: break
        }
        switch transaction {
        case let transfer as TransferTransaction: return transfer.transferType == .incoming ? .received : .sent
        case is Swap: return .swapped
        default: return .other
        }
    }

    static func paidByAccount(_ transaction: Transaction) -> Bool {
        switch transaction {
        case let transfer as TransferTransaction: return transfer.transferType == .outcoming
        case let referrer as SetReferrerTransaction: return referrer.isMyReferrer
        default: return true
        }
    }
}
