import CoreGraphics
import simd

/// The same numbers every time: a cloud has the same grains on every launch, and tests can count on them.
struct CloudDice {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed }

    /// 0 ..< 1.
    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(state >> 40) / Float(1 << 24)
    }
}

/// The sheet of grains that lies over the plain rings round the Wallet's chart.
enum CloudSheet {
    /// A piece of the outer ring, in radians from the right, clockwise.
    struct Piece: Equatable {
        var start: Float
        var sweep: Float
        var ink: SIMD4<Float>
    }

    /// The first row, clear of the chart, and how far the grains lie apart.
    static let inner: Float = 106
    static let pitch: Float = 7.6
    /// How high the sheet swells and how long its waves are.
    static let height: Float = 36
    static let length: Float = 30
    static let eye: Float = 520
    /// The waves' clock comes round without a jump.
    static let clock: Float = 2 * .pi / 0.15

    /// Rows round the mark, as far as they can be seen in `area` (in points from the mark). A grain wears the dye of the
    /// piece it lies behind; the farther out, the fewer do, until the sheet is plain pearl.
    static func grains(in area: CGRect, pieces: [Piece]) -> [CloudGrain] {
        // What stands high is drawn farther out than it lies: the sheet begins a little beyond the edges.
        let left = Float(area.minX) - 12, right = Float(area.maxX) + 12
        let top = Float(area.minY) - 12, bottom = Float(area.maxY) + 12
        let corner = [SIMD2(left, top), SIMD2(right, top), SIMD2(left, bottom), SIMD2(right, bottom)].map { simd_length($0) }.max() ?? 0
        guard corner > inner, area.width > 0, area.height > 0 else { return [] }
        var dice = CloudDice(0x9E37_79B9_7F4A_7C15)
        var grains: [CloudGrain] = []
        var row = 0
        var radius = inner
        while radius < corner {
            let count = Int(2 * Float.pi * radius / pitch)
            let dyed = 1.05 * exp((inner - 2 - radius) / 74)
            for index in 0 ..< count {
                let seed = dice.next(), shift = dice.next(), draw = dice.next(), rise = dice.next(), size = dice.next()
                let place = Float(index) + (row % 2 == 0 ? 0 : 0.5)
                let angle = place / Float(count) * 2 * .pi + (shift - 0.5) * 0.25 * pitch / radius
                let x = radius * cos(angle), y = radius * sin(angle)
                guard x > left, x < right, y > top, y < bottom else { continue }
                var grain = CloudGrain()
                if draw < dyed, let piece = pieces.firstIndex(where: { turn(from: $0.start, to: angle) < $0.sweep }) {
                    grain.ink = SIMD4(pieces[piece].ink.x, pieces[piece].ink.y, pieces[piece].ink.z, 1)
                    grain.trait.w = Float(piece)
                }
                grain.place = SIMD4(x, y, 5 + 3 * rise, (grain.trait.w < 0 ? 0.95 : 1.15) * (0.75 + 0.5 * size))
                grain.trait.x = seed
                grain.trait.y = min((radius - inner) / 260, 1)
                grain.trait.z = radius
                grains.append(grain)
            }
            radius += pitch * 0.88
            row += 1
        }
        return grains
    }

    private static func turn(from start: Float, to angle: Float) -> Float {
        let turns = (angle - start) / (2 * .pi)
        return (turns - turns.rounded(.down)) * 2 * .pi
    }
}

/// A ball of grains, divided among its parts: each covers as much of the ball as its share.
public enum CloudGlobe {
    public struct Part: Equatable {
        /// 0...1; all parts together are taken as the whole.
        public var share: Double
        /// The middle of its stretch of the ball, one unit long: x to the right, y down, z towards the eye.
        public var direction: SIMD3<Float>
        public var ink: SIMD3<Float>

        public init(share: Double, direction: SIMD3<Float>, ink: SIMD3<Float>) {
            self.share = share
            self.direction = direction
            self.ink = ink
        }
    }

    public static let eyeDistance: Float = 460
    static let largest: Float = 2.1
    /// A holding too small to see still has a few grains.
    static let least: Float = 0.012

    /// A direction by its angle round the upright axis (0 to the right, a quarter turn to the eye) and its height, down.
    public static func direction(degrees: Float, down: Float) -> SIMD3<Float> {
        let level = (1 - down * down).squareRoot(), angle = degrees * .pi / 180
        return SIMD3(level * cos(angle), down, level * sin(angle))
    }

    /// Evenly spread over a ball one unit wide.
    static func places(_ count: Int) -> [SIMD3<Float>] {
        (0 ..< count).map { index in
            let y = 1 - 2 * (Float(index) + 0.5) / Float(count)
            let level = max(1 - y * y, 0).squareRoot()
            let angle = Float(index) * 2.399_963_2
            return SIMD3(level * cos(angle), y, level * sin(angle))
        }
    }

    /// Which part each place belongs to, and how far it is from the border with the next (none with only one part).
    static func owners(of places: [SIMD3<Float>], parts: [Part]) -> [(part: Int, inside: Float)] {
        guard parts.count > 1, !places.isEmpty else { return places.map { _ in (0, 1) } }
        let whole = parts.reduce(0) { $0 + max($1.share, 0) }
        var shares = parts.map { whole > 0 ? max(Float(max($0.share, 0) / whole), least) : 1 / Float(parts.count) }
        let sum = shares.reduce(0, +)
        shares = shares.map { $0 / sum }
        var weights = [Float](repeating: 0, count: parts.count)
        func owner(_ place: SIMD3<Float>) -> (part: Int, inside: Float) {
            var best = 0, top = -Float.infinity, next = -Float.infinity
            for index in parts.indices {
                let value = dot(place, parts[index].direction) + weights[index]
                if value > top {
                    next = top
                    top = value
                    best = index
                } else if value > next {
                    next = value
                }
            }
            return (best, top - next)
        }
        // Each part's reach is let out or taken in until it covers its share.
        for step in 0 ..< 60 {
            var counts = [Float](repeating: 0, count: parts.count)
            places.forEach { counts[owner($0).part] += 1 }
            for index in parts.indices {
                weights[index] += (shares[index] - counts[index] / Float(places.count)) * (step < 30 ? 1.2 : 0.5)
            }
        }
        return places.map(owner)
    }

    static func grains(count: Int, radius: Float, parts: [Part]) -> [CloudGrain] {
        guard count > 0, !parts.isEmpty else { return [] }
        var dice = CloudDice(0xD1B5_4A32_D192_ED03)
        let places = places(count)
        // The fewer they are, the larger, so the ball is covered as well; but never as large as marbles.
        let size = min(radius * 0.7 / Float(count).squareRoot(), largest)
        return zip(places, owners(of: places, parts: parts)).map { place, owner in
            // A seam of small plain grains between two parts.
            let seam = owner.inside < 0.05
            var grain = CloudGrain()
            let seed = dice.next(), rise = dice.next(), start = dice.next()
            let at = place * (radius + (seam ? 0 : 1.5 * rise))
            grain.place = SIMD4(at.x, at.y, at.z, seam ? size * 0.6 : size)
            let ink = parts[owner.part].ink
            grain.ink = SIMD4(ink.x, ink.y, ink.z, seam ? 0 : 1)
            grain.trait = SIMD4(seed, start, radius, Float(owner.part))
            return grain
        }
    }

    static func turned(_ p: SIMD3<Float>, yaw: Float, pitch: Float) -> SIMD3<Float> {
        let a = SIMD3(p.x * cos(yaw) + p.z * sin(yaw), p.y, p.z * cos(yaw) - p.x * sin(yaw))
        return SIMD3(a.x, a.y * cos(pitch) - a.z * sin(pitch), a.z * cos(pitch) + a.y * sin(pitch))
    }

    /// Where a point in space is drawn, from the ball's centre, and how much larger than at the ball's middle.
    static func drawn(_ p: SIMD3<Float>) -> (at: CGPoint, scale: CGFloat) {
        let near = eyeDistance / max(eyeDistance - p.z, 40)
        return (CGPoint(x: CGFloat(p.x * near), y: CGFloat(p.y * near)), CGFloat(near))
    }
}

/// The strings of grains that hang from a chart's line.
enum CloudCurtain {
    static let across: CGFloat = 6.4
    static let down: CGFloat = 6.2

    static func grains(width: CGFloat, height: CGFloat) -> [CloudGrain] {
        guard width > 0, height > 0 else { return [] }
        var dice = CloudDice(0xA076_1D64_78BD_642F)
        let strings = max(Int(width / across), 2), rows = Int(height / down)
        var grains: [CloudGrain] = []
        grains.reserveCapacity(strings * rows)
        for string in 0 ... strings {
            for row in 0 ..< rows {
                let seed = dice.next(), size = dice.next(), plain = dice.next()
                var grain = CloudGrain()
                // Every other string hangs half a grain lower, as in a net.
                let drop = (CGFloat(row) + (string % 2 == 0 ? 0.9 : 1.4)) * down
                grain.place = SIMD4(Float(string) / Float(strings), Float(drop), 3 + 5 * seed, 0.95 + 0.45 * size)
                // The lower, the more of them are plain pearl.
                grain.ink.w = plain < 0.92 - 0.55 * Float(drop / height) ? 1 : 0
                grain.trait.x = seed
                grains.append(grain)
            }
        }
        return grains
    }
}
