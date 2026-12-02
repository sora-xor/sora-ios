// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraFoundation
import UIKit

/// How far a confirmed send has come, for whichever network sends it. A step
/// only ever goes forward, and a network without one of them leaves it out.
enum SendStatusStep: Equatable {
    /// Confirmed; the last checks run.
    case preparing
    case signing
    /// The bytes are on their way. From here on the screen may be closed.
    case sending
    /// The network has the transaction, not yet its result.
    case received
    /// The call that sent it failed. Whether it arrived is being read.
    case checking(String?)
    case succeeded
    /// The network answered that it will not happen.
    case rejected(String?)
    case expired(String?)
    /// Nobody could say what became of it.
    case unknown(String?)

    /// Orders the steps: the screen takes only one that is further on.
    var rank: Int {
        switch self {
        case .preparing: return 0
        case .signing: return 1
        case .sending: return 2
        case .received: return 3
        case .checking: return 4
        case .unknown: return 5
        case .succeeded, .rejected, .expired: return 6
        }
    }

    /// The send is over, or nobody can say: the screen offers its buttons.
    var isEnd: Bool { rank >= 5 }
    /// Nothing follows it. A late answer still resolves `unknown`.
    var isFinal: Bool { rank == 6 }
    /// Whether the transaction has left the phone.
    var hasLeft: Bool { rank >= 2 }

    var word: String {
        switch self {
        case .preparing: return WalletUX.text("send.status.preparing")
        case .signing: return WalletUX.text("send.status.signing")
        case .sending: return WalletUX.text("Sending")
        case .received: return WalletUX.text("send.status.confirming")
        case .checking: return WalletUX.text("send.status.checking")
        case .succeeded: return R.string.localizable.commonSent(preferredLanguages: .currentLocale)
        case .rejected: return WalletUX.text("Not sent")
        case .expired: return WalletUX.text("Expired")
        case .unknown: return WalletUX.text("Checking send status")
        }
    }

    /// The one line of explanation a step may have.
    var note: String? {
        switch self {
        case let .checking(note), let .rejected(note), let .expired(note), let .unknown(note): return note
        default: return nil
        }
    }
}

/// What a send status screen shows besides its steps.
struct SendStatusContent: Equatable {
    /// As it is written everywhere: "12.5 XOR".
    let amount: String
    let tokenImage: UIImage?
    /// The whole recipient; the screen shortens it in the middle.
    let recipient: String
}

enum SendStatusFormat {
    /// How long it took, to a tenth of a second ("1.4 s"), or nil for a time
    /// nobody is proud of.
    static func elapsed(_ seconds: TimeInterval, locale: Locale = LocalizationManager.shared.selectedLocale) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < 60 else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        guard let number = formatter.string(from: NSNumber(value: max(0.1, seconds))) else { return nil }
        return WalletUX.format("%@ s", number)
    }
}
