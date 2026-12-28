// This file is part of the SORA network and Polkaswap app.

// Copyright (c) 2022, 2023, Polka Biome Ltd. All rights reserved.
// SPDX-License-Identifier: Apache-2.0

// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import Foundation
import UIKit

import SoraUIKit

struct AssetViewModel {

    let identifier: String
    /// The token's name.
    let title: String
    /// Under the name: the symbol, and any note about the row ("· Hidden by the Polkaswap blacklist").
    let subtitle: String
    /// The row's number: the token amount ("12 XOR"). Empty on a row with no amount to show.
    let amountText: String
    /// The dollar value of the amount, the small line under it.
    var fiatText: String
    let icon: UIImage?
    var mode: WalletViewMode
    var isFavorite: Bool
    var deltaPriceText: SoramitsuAttributedText?
    /// The price read for this row has finished. A row that then has no
    /// fiat value or 24-hour change shows nothing there instead of a
    /// loading placeholder that never ends.
    var priceLoadFinished = false
    /// The asset is known but its balance has not been read yet: the row
    /// shows the token and its symbol, and the amount when it arrives.
    var balanceIsLoading = false

    init(identifier: String,
         title: String,
         subtitle: String,
         amountText: String = "",
         fiatText: String,
         icon: UIImage? = nil,
         mode: WalletViewMode = .view,
         isFavorite: Bool = false,
         deltaPriceText: SoramitsuAttributedText? = nil) {
        self.identifier = identifier
        self.title = title
        self.subtitle = subtitle
        self.amountText = amountText
        self.fiatText = fiatText
        self.icon = icon
        self.mode = mode
        self.isFavorite = isFavorite
        self.deltaPriceText = deltaPriceText
    }
}

/// The width `text` takes in the name's type: what a row's name column keeps beside a long amount.
enum RowNameWidth {
    static func of(_ text: String, font: FontData = FontType.textM) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font.font]).width)
    }

    /// The widest piece a pair name wraps into ("XOR-" of "XOR-PSWAP" over "PSWAP"): what it keeps
    /// beside long amounts so it can wrap at its hyphen but is never cut inside a symbol.
    static func ofLongestPart(_ text: String, font: FontData = FontType.textM) -> CGFloat {
        text.components(separatedBy: CharacterSet(charactersIn: " -"))
            .map { of($0 + "-", font: font) }
            .max() ?? 0
    }
}

/// The small line under a holding's token amount on the SORA2 asset and pool rows: its dollar value in
/// the secondary colour, then the price change in its own colour. Nil when there is neither.
enum HoldingValueLine {
    static func make(fiat: String, change: SoramitsuAttributedText?, isRightToLeft: Bool) -> SoramitsuAttributedText? {
        var parts: [NSAttributedString] = []
        if !fiat.isEmpty {
            parts.append(SoramitsuTextItem(text: fiat,
                                           fontData: FontType.textBoldXS,
                                           textColor: .fgSecondary,
                                           alignment: isRightToLeft ? .left : .right).attributedString)
        }
        if let change = change?.attributedString, change.length > 0 {
            parts.append(change)
        }
        guard let first = parts.first else { return nil }
        let line = NSMutableAttributedString(attributedString: first)
        for part in parts.dropFirst() {
            line.append(NSAttributedString(string: " ", attributes: part.attributes(at: 0, effectiveRange: nil)))
            line.append(part)
        }
        return line
    }
}
