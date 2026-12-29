// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// Someone to send to: one of the wallet's own other accounts, or an address used before.
struct SendRecipientChoice {
    let address: String
    /// The account's name, when the address is one of the user's own.
    let name: String?
    /// Shown instead of the address's identicon, for addresses of networks that have none.
    var image: UIImage?
    let select: () -> Void
}

/// A line under the recipient field: why an address cannot be used, or what can be done about it.
struct SendRecipientNote {
    let text: String
    var isError = false
    var actionTitle: String?
    var action: (() -> Void)?
}

enum SendRecipientRow {
    case choice(SendRecipientChoice)
    case note(SendRecipientNote)

    var choice: SendRecipientChoice? {
        if case let .choice(choice) = self { return choice }
        return nil
    }

    var note: SendRecipientNote? {
        if case let .note(note) = self { return note }
        return nil
    }
}

/// A tap can finish after a list has been replaced. Bind both row and note
/// actions to the presentation that created them, even for a repeated query.
final class SendRecipientActions {
    private var presentation = UUID()
    private var scanID: UUID?

    func bind(_ rows: [SendRecipientRow], isCurrent: @escaping () -> Bool = { true }) -> [SendRecipientRow] {
        let id = UUID()
        presentation = id
        func current(_ action: @escaping () -> Void) -> () -> Void {
            { [weak self] in
                guard self?.presentation == id, isCurrent() else { return }
                action()
            }
        }
        return rows.map { row in
            switch row {
            case let .choice(choice):
                return .choice(SendRecipientChoice(address: choice.address, name: choice.name,
                                                   image: choice.image, select: current(choice.select)))
            case .note(var note):
                note.action = note.action.map(current)
                return .note(note)
            }
        }
    }

    // A background refresh of recents is independent of an open scanner.
    func scan<Result>(_ receive: @escaping (Result) -> Void) -> (Result) -> Void {
        let id = UUID()
        scanID = id
        return { [weak self] result in
            guard let self, scanID == id else { return }
            scanID = nil
            receive(result)
        }
    }

    func cancelScan() { scanID = nil }
}

/// Where the Send form takes its recipient from. Both SORA2 and the other networks answer to it, so
/// the form's recipient card is the same one for every network.
protocol ContactsViewModelProtocol: AnyObject {
    var setupItems: (([SendRecipientRow]) -> Void)? { get set }
    var view: ContactsViewProtocol? { get set }
    func viewDidLoad()
    /// What was typed or pasted. A whole valid address is accepted at once.
    func search(_ pattern: String)
    @MainActor
    func openQR()
    /// The name of the user's own account with this address.
    func name(for address: String) -> String?
}

extension ContactsViewModelProtocol {
    func name(for address: String) -> String? { nil }
}

protocol ContactsViewProtocol: ControllerBackedProtocol {
    func show(error: String)
}

enum SendAddress {
    /// "cnTon6cV…wdUoRf4m": enough of both ends to compare.
    static func short(_ address: String) -> String {
        guard address.count > 20 else { return address }
        return "\(address.prefix(8))…\(address.suffix(8))"
    }

    /// The whole address in groups of four characters. The first and the last group stand out: they are
    /// what people compare, and what an address made to look alike has to fake.
    static func grouped(_ address: String, font: UIFont, color: UIColor, endColor: UIColor, boldFont: UIFont) -> NSAttributedString {
        let groups = groups(address)
        let text = NSMutableAttributedString()
        for (index, group) in groups.enumerated() {
            let isEnd = index == 0 || index == groups.count - 1
            text.append(NSAttributedString(string: group, attributes: [
                .font: isEnd ? boldFont : font, .foregroundColor: isEnd ? endColor : color
            ]))
            if index < groups.count - 1 {
                text.append(NSAttributedString(string: " ", attributes: [.font: font]))
            }
        }
        return text
    }

    static func groups(_ address: String, size: Int = 4) -> [String] {
        var groups: [String] = []
        var current = ""
        for character in address {
            current.append(character)
            if current.count == size {
                groups.append(current)
                current = ""
            }
        }
        // A short rest joins the group before it: one letter alone is no end to compare.
        if !current.isEmpty, groups.isEmpty || current.count > size / 2 {
            groups.append(current)
        } else if !current.isEmpty {
            groups[groups.count - 1] += current
        }
        return groups
    }
}

enum SendAmountText {
    /// An exact decimal as people read it: its whole part grouped, every digit kept, nothing rounded.
    static func grouped(_ exact: String, locale: Locale = .current) -> String {
        let parts = exact.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, let whole = parts.first, !whole.isEmpty,
              exact.allSatisfy({ $0 == "." || ("0"..."9").contains($0) }) else { return exact }
        let digits = Array(whole)
        let separator = locale.groupingSeparator ?? ","
        var grouped = ""
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index).isMultiple(of: 3) { grouped += separator }
            grouped.append(digit)
        }
        return parts.count == 2 ? grouped + (locale.decimalSeparator ?? ".") + parts[1] : grouped
    }
}
