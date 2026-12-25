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
        var counts: [Kind: Int] = [:]
        var fees: Decimal? = 0
        var total: Int { counts.values.reduce(0, +) }
    }

    static let length = 30
    /// Fewer days say nothing about how things went.
    static let fewestDays = 3

    /// Oldest first; the last one is today.
    let days: [Day]
    /// Fees the account paid. Nil when a transaction's fee is not known yet.
    let fees: Decimal?

    var count: Int { days.reduce(0) { $0 + $1.total } }
    /// All thirty days, or as far back as the list goes for now.
    var isWhole: Bool { days.count == Self.length }

    func count(_ kind: Kind) -> Int { days.reduce(0) { $0 + ($1.counts[kind] ?? 0) } }

    /// - Parameter isComplete: The list has everything there is. Otherwise its oldest day may go on past the last row.
    init?(_ transactions: [Transaction], isComplete: Bool, now: Date, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: now)
        guard var first = calendar.date(byAdding: .day, value: 1 - Self.length, to: today) else { return nil }
        let dated = transactions.compactMap { transaction -> (Transaction, Date)? in
            guard let seconds = TimeInterval(transaction.base.timestamp), seconds > 0 else { return nil }
            return (transaction, Date(timeIntervalSince1970: seconds))
        }
        if !isComplete {
            guard let oldest = dated.map(\.1).min(),
                  let whole = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: oldest)) else { return nil }
            first = max(first, whole)
        }
        var days: [Day] = []
        var day = first
        while day <= today, days.count < Self.length {
            days.append(Day(start: day))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        guard days.count >= Self.fewestDays else { return nil }
        let places = Dictionary(days.enumerated().map { ($1.start, $0) }, uniquingKeysWith: { first, _ in first })

        var fees: Decimal? = 0
        for (transaction, date) in dated {
            guard let place = places[calendar.startOfDay(for: date)], let kind = Self.kind(of: transaction) else { continue }
            days[place].counts[kind, default: 0] += 1
            guard Self.paidByAccount(transaction) else { continue }
            // The journal of sent transactions does not know what one cost.
            if transaction is SubmittedTransaction {
                days[place].fees = nil
                fees = nil
            } else {
                let fee = transaction.base.fee.decimalValue
                days[place].fees = days[place].fees.map { $0 + fee }
                fees = fees.map { $0 + fee }
            }
        }
        self.days = days
        self.fees = fees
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
