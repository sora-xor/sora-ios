// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// Colours, type and geometry of the portfolio surfaces. Everything that is not a chart slot or the
/// sky comes from the app's Neon tokens, so both themes and the effect tiers follow the app.
enum PortfolioTheme {
    // MARK: Tokens

    static var tokens: NeonTokens { NeonTokens.current }
    static var isDark: Bool { SoramitsuUI.shared.theme == .dark }

    // MARK: Chart slots

    /// The dyes of the outer ring's shell. Any two are told apart by colour-blind eyes as well (checked pair by pair:
    /// 10 or more apart under protanopia and deuteranopia, 19 or more without). Colour follows the entity.
    static let slotColors: [UIColor] = [
        UIColor(portfolioHex: 0xDA2530),
        UIColor(portfolioHex: 0x109A90),
        UIColor(portfolioHex: 0xDF9A14),
        UIColor(portfolioHex: 0x2C52B4),
        UIColor(portfolioHex: 0xA070D4)
    ]
    static let otherColor = UIColor(portfolioHex: 0x8A847A)
    /// The inner ring's shades: shell in its own colours, grey-blue and bronze, so no network passes for a token.
    static let networkColors: [UIColor] = [
        UIColor(portfolioHex: 0x6C8B9B),
        UIColor(portfolioHex: 0xC08A4E),
        UIColor(portfolioHex: 0x7F8A63)
    ]

    static func color(for slot: PortfolioSlot) -> UIColor {
        switch slot {
        case let .slot(index): return slotColors.indices.contains(index) ? slotColors[index] : otherColor
        case let .network(index): return networkColors.indices.contains(index) ? networkColors[index] : otherColor
        case .other: return otherColor
        }
    }

    // MARK: Brand

    /// The Polkaswap flower's fill wherever the app draws the mark itself: the app's red, as every control is.
    static let flowerPink = Lit.lacquerText

    /// SORA's red (the logo and the XOR icon).
    static let soraRed = UIColor(portfolioHex: 0xE3232C)

    /// The floor of a well that means something: mostly white, a breath of the colour.
    static func tintedFloor(_ color: UIColor) -> UIColor {
        Lit.wellFloor.blended(with: .white, 0.42).blended(with: color, 0.09)
    }

    // MARK: Text and status

    static var textPrimary: UIColor { tokens.textPrimary }
    static var textSecondary: UIColor { tokens.textSecondary }
    static var textTertiary: UIColor { tokens.textTertiary }
    static var up: UIColor { tokens.success }
    static var down: UIColor { tokens.error }
    static var warning: UIColor { tokens.warning }
    static var hairline: UIColor { tokens.hairline }
    static var accentText: UIColor { tokens.polkaswapText }

    // MARK: Type (scaled for Dynamic Type)

    static func font(_ data: FontData, _ style: UIFont.TextStyle, maximum: CGFloat? = nil) -> UIFont {
        let metrics = UIFontMetrics(forTextStyle: style)
        if let maximum {
            return metrics.scaledFont(for: data.font, maximumPointSize: maximum)
        }
        return metrics.scaledFont(for: data.font)
    }

    static func font(_ data: FontData, size: CGFloat, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: data.font.withSize(size))
    }

    // MARK: Geometry

    /// The hero: the stack of shell discs with the mark on it, centred under the scope chip. The discs' own sizes are
    /// `PearlChartGeometry`.
    enum Sky {
        /// Height below the safe area.
        static let height: CGFloat = 258
        /// The mark's centre below the safe area: the outer ring stands clear of the scope chip above it.
        static let centerY: CGFloat = 144
        /// How far beyond the outer ring's pieces a tap still picks one.
        static let tapSlop: CGFloat = 10
        /// The coin laid on a piece of the outer ring, and the least length of ring it needs.
        static let coin: CGFloat = 18
        static let coinRoom: CGFloat = 27
        static let dimmedCoin: CGFloat = 0.34
        /// Seconds: a lap of the sheen, the discs spreading, the chart being laid.
        static let sheenLap: CFTimeInterval = 9
        static let rise: CFTimeInterval = 0.9
        static let laying: CFTimeInterval = 1.1
        static let cardOverlap: CGFloat = 10
        /// On a token's page, under its bar: the coin's centre, and what stands for `height`. No card lies over the rings
        /// there, so the token's name begins where they have sunk into the page, `skirt` below.
        static let tokenCenterY: CGFloat = 98
        static let tokenHeight: CGFloat = 196
        /// The rings fill everything above the card. They go on this far below `height`, behind the card and beside
        /// it, and sink into the page on the way, from the card's top edge down.
        static let skirt: CGFloat = 36
        /// How far they go on above the screen's top, where a page pulled down shows them, and over how much of that
        /// they end.
        static let overscan: CGFloat = 160
        static let overscanFade: CGFloat = 40
        /// How much of `overscan` is always drawn, for the first moment of a pull.
        static let overscanReady: CGFloat = 24
    }

    enum Depth {
        // Points at full deflection (x; y is about 0.65 x).
        /// The stack moves as one; its own leaning does the rest.
        static let stack: CGFloat = 4
        static let yFactor: CGFloat = 0.65
    }
}

extension UIColor {
    convenience init(portfolioHex rgb: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255,
                  green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255,
                  alpha: alpha)
    }

    /// This colour mixed with `other`: 0 keeps it, 1 gives `other`.
    func blended(with other: UIColor, _ fraction: CGFloat) -> UIColor {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return UIColor(red: r1 + (r2 - r1) * fraction, green: g1 + (g2 - g1) * fraction,
                       blue: b1 + (b2 - b1) * fraction, alpha: a1 + (a2 - a1) * fraction)
    }
}
