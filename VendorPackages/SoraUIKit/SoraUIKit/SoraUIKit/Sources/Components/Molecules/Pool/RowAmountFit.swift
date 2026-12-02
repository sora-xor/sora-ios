import UIKit

/// Where a row's amounts stand: beside its name while both fit whole, under the name when they do not.
public enum RowAmountPlacement: Equatable {
    case beside
    case under
}

/// How a row shows its amounts so that none is ever cut: where they stand, how large they are drawn
/// and the lines they are written on.
///
/// The name is never cut or wrapped to make room. Beside it the amounts may get smaller, down to
/// `smallestScale` (13 points, still larger than the 12-point value line under them); past that they
/// move under the name, where they have the row's whole text column. There they get smaller only when
/// even that is too narrow, never below the same 13 points; then each amount puts its symbol on a line
/// of its own, and a number too long even for that (dozens of digits) runs on to the next line rather
/// than being cut or drawn smaller than its dollar value.
public struct RowAmountFit: Equatable {
    public let placement: RowAmountPlacement
    /// The amounts' type size as a share of the style's own.
    public let scale: CGFloat
    /// The amounts as drawn, one per line.
    public let text: String
    /// A number is wider than the row at the smallest size: its line breaks inside it.
    public let breaksInsideNumbers: Bool

    public init(placement: RowAmountPlacement, scale: CGFloat, text: String, breaksInsideNumbers: Bool = false) {
        self.placement = placement
        self.scale = scale
        self.text = text
        self.breaksInsideNumbers = breaksInsideNumbers
    }

    /// The smallest the amounts get anywhere: 16 points drawn at 13, above the 12-point value line, so
    /// the token amount stays the larger line wherever it stands.
    public static let smallestScale: CGFloat = 13.0 / 16.0
    /// The smallest the amounts get beside the name: the same floor.
    public static let besideScale: CGFloat = smallestScale
    private static let step: CGFloat = 0.05

    /// The width of the widest line of `text` in `font` drawn at `scale`.
    public static func width(of text: String, font: FontData, scale: CGFloat = 1) -> CGFloat {
        let drawn = font.scaled(by: scale)
        let attributes: [NSAttributedString.Key: Any] = [.font: drawn.font, .kern: drawn.letterSpacing]
        return text.components(separatedBy: "\n")
            .map { ceil(($0 as NSString).size(withAttributes: attributes).width) }
            .max() ?? 0
    }

    /// The largest scale, from 1 down to `smallest` (in steps of 0.05, then `smallest` itself), at which
    /// every line of `text` fits `width`. Nil when even the smallest does not.
    public static func scale(fitting text: String, font: FontData, in width: CGFloat, smallest: CGFloat) -> CGFloat? {
        var candidates: [CGFloat] = []
        var scale: CGFloat = 1
        while scale > smallest + 0.001 {
            candidates.append(scale)
            scale -= step
        }
        candidates.append(smallest)
        return candidates.first { Self.width(of: text, font: font, scale: $0) <= width + 0.5 }
    }

    /// "123 XOR\n45 VAL" as "123\nXOR\n45\nVAL": each amount with its symbol on a line of its own.
    /// The symbol is the part without digits, at either end ("XOR 1 234" in a right-to-left row gives
    /// "XOR" over "1 234"), so a number grouped with spaces is never split.
    public static func symbolsOnTheirOwnLines(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line -> String in
            let hasDigits: (Substring) -> Bool = { $0.contains { $0.isNumber } }
            if let space = line.firstIndex(of: " "), !hasDigits(line[..<space]), hasDigits(line[space...]) {
                return String(line[..<space]) + "\n" + String(line[line.index(after: space)...])
            }
            if let space = line.lastIndex(of: " "), !hasDigits(line[line.index(after: space)...]),
               hasDigits(line[..<space]) {
                return String(line[..<space]) + "\n" + String(line[line.index(after: space)...])
            }
            return line
        }.joined(separator: "\n")
    }

    /// - Parameters:
    ///   - amounts: the amounts, one per line.
    ///   - font: their style at full size.
    ///   - value: the width of the value line under them (it is never made smaller here).
    ///   - name: the width the name takes on one line.
    ///   - row: the width the name and the amounts share (the row without its icons).
    ///   - spacing: the gap kept between the name and the amounts beside it.
    public static func fit(amounts: String, font: FontData, value: CGFloat, name: CGFloat, row: CGFloat,
                           spacing: CGFloat) -> RowAmountFit {
        guard !amounts.isEmpty else {
            let fitsBeside = name + spacing + value <= row + 0.5
            return RowAmountFit(placement: fitsBeside ? .beside : .under, scale: 1, text: amounts)
        }
        let beside = row - name - spacing
        if value <= beside + 0.5,
           let scale = scale(fitting: amounts, font: font, in: beside, smallest: besideScale) {
            return RowAmountFit(placement: .beside, scale: scale, text: amounts)
        }
        if let scale = scale(fitting: amounts, font: font, in: row, smallest: smallestScale) {
            return RowAmountFit(placement: .under, scale: scale, text: amounts)
        }
        let split = symbolsOnTheirOwnLines(amounts)
        if let scale = scale(fitting: split, font: font, in: row, smallest: smallestScale) {
            return RowAmountFit(placement: .under, scale: scale, text: split)
        }
        return RowAmountFit(placement: .under, scale: smallestScale, text: split, breaksInsideNumbers: true)
    }
}
