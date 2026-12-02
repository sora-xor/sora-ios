import Foundation
import simd

/// The launch scene, as the numbers its shader is given each frame.
///
/// The mark (the red disc with 天) comes down out of the lens onto the page. Where it lands, seven rings of
/// mother of pearl spread out from under it like the ripples of a drop and stay: a stack of polished discs
/// with the mark on top, lit from the upper left. While the wallet gets ready a pulse runs out through
/// them. Then the mark lifts off, the rings sink back into the page, and the mark sets down where the next
/// screen shows it. Turning the phone leans the stack, moves the lamp and runs the shell's colours.
/// Android computes the same numbers.
public struct SacredTenmonScene: Equatable {
    public enum Phase: Equatable {
        case intro
        case hold
        case outro
    }

    public static let introDuration: TimeInterval = 1.0
    public static let outroDuration: TimeInterval = 0.6
    /// The pulse leaves the mark once in this many seconds. Matches PULSE_PERIOD in the shader.
    public static let pulsePeriod: Float = 1.9
    /// The rings, counted from the innermost. One stands this far above the next, in units of the mark's
    /// radius at rest. Matches STEP in the shader.
    public static let ringCount = 7
    public static let ringStep: Float = 0.10
    /// The share of the intro the mark spends coming down, and the share its landing gives under it.
    static let fall: Float = 0.26
    static let give: Float = 0.24
    /// How many times its resting size larger the mark is when it first shows, out of focus at the lens.
    static let nearness: Float = 2.6
    /// The mark's radius at rest, as a share of the width. A window that is wide for its height (an
    /// unfolded screen, a folded cover) measures by 0.6 of its height instead, so the rings fill it as
    /// they fill a phone. No classic iPhone is wider than 0.6 of its height, so none changes.
    static let markShare: Float = 0.155
    static let widestFrame: Float = 0.6
    /// How far a full tilt of the phone leans the stack, and moves the lamp.
    static let tiltLean: Float = 0.9
    static let tiltLamp: Float = 0.5

    /// The drawable's size in pixels, and how many of them make a point.
    public let size: SIMD2<Float>
    public let pixelsPerPoint: Float
    /// Where the mark lands and its radius there, in pixels.
    public let landing: SIMD2<Float>
    public let landingRadius: Float
    /// The page the rings sink into, as sRGB.
    public let page: SIMD3<Float>
    /// Whether the mark stays when everything else has given way to the page.
    public let keepsMark: Bool

    public init(size: SIMD2<Float>, pixelsPerPoint: Float, landing: SIMD2<Float>, landingRadius: Float,
                page: SIMD3<Float>, keepsMark: Bool) {
        self.size = size
        self.pixelsPerPoint = pixelsPerPoint
        self.landing = landing
        self.landingRadius = max(1, landingRadius)
        self.page = page
        self.keepsMark = keepsMark
    }

    /// The mark's radius at rest on a screen of this size, in the size's own measure: the unit the
    /// rings are drawn in.
    public static func restRadius(width: Float, height: Float) -> Float {
        markShare * min(width, height * widestFrame)
    }

    public var rest: Float { Self.restRadius(width: size.x, height: size.y) }

    static func easeInOut(_ t: Float) -> Float { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    static func easeOut(_ t: Float) -> Float { 1 - pow(1 - t, 3) }
    static func unit(_ value: Float) -> Float { min(1, max(0, value)) }
    static func smooth(_ from: Float, _ to: Float, _ value: Float) -> Float {
        let t = unit((value - from) / (to - from))
        return t * t * (3 - 2 * t)
    }

    // MARK: The rings. These match the shader, which draws them from the same clocks.

    /// Ring `index`'s radius at rest, in units of the mark's.
    public static func ringRadius(_ index: Int) -> Float {
        let i = Float(index)
        return 1.52 + 0.60 * i + 0.07 * i * i
    }

    /// How far the rings' clock has run at `progress` through the intro: they start as the mark lands.
    public static func bloom(at progress: Float) -> Float {
        unit((unit(progress) - fall + 0.02) / (1 - fall + 0.02))
    }

    /// How far ring `index` has spread, 0...1 and a twentieth over on the way. The outermost leaves
    /// first and arrives last, as the first ripple of a drop does.
    public static func ringSpread(_ index: Int, bloom: Float) -> Float {
        let i = Float(index)
        let start = 0.045 * (6 - i)
        let end = 0.74 + 0.04 * i
        let back = unit((bloom - start) / (end - start)) - 1
        return 1 + 2.2 * back * back * back + 1.2 * back * back
    }

    /// The pulse at the mark (`place` 0) or at ring `place - 1`, after waiting `seconds`: 0...1. It
    /// leaves the mark once each period and passes the rings one after another.
    public static func pulse(at place: Int, waiting seconds: Float) -> Float {
        let waited = max(0, seconds)
        let head = (waited / pulsePeriod).truncatingRemainder(dividingBy: 1) * 13 - 2.5
        let apart = head - Float(place)
        return exp(-apart * apart * 0.9) * smooth(0, 0.2, waited)
    }

    // MARK: The mark

    /// The mark on its way down, at `progress` through the intro: how many times its resting size it
    /// shows, how far above the page it still is (1 at the lens, 0 landed), and how much of it is seen.
    public static func markArriving(at progress: Float) -> (scale: Float, lift: Float, seen: Float) {
        let t = unit(progress)
        // Faster as it comes; the page gives a little under it and springs back.
        let down = unit(t / fall)
        let lift = 1 - down * down
        let hit = unit((t - fall) / give)
        let squash = sin(.pi * hit) * 0.07 * (1 - hit)
        return ((1 + nearness * lift) * (1 - squash), lift, 1 - smooth(0.5, 1, lift))
    }

    /// The mark on its way to where it lands, at `progress` through the outro: how far along it is,
    /// how far it has lifted towards the lens (most halfway), and how far the rings have given way.
    public static func markLeaving(at progress: Float) -> (move: Float, lift: Float, reveal: Float) {
        let t = unit(progress)
        return (easeInOut(t), max(0, sin(.pi * t)) * 0.10, smooth(0, 0.85, t))
    }

    /// How far the lamp has wandered after waiting `seconds`, so the shell is never quite still.
    static func drift(waiting seconds: Float) -> SIMD2<Float> {
        let waited = max(0, seconds)
        return SIMD2(0.10 * sin(0.9 * waited), 0.08 * (1 - cos(0.7 * waited)))
    }

    /// - Parameters:
    ///   - progress: 0...1 through the phase (unused while holding).
    ///   - clock: seconds since the scene first drew; the grain runs on it.
    ///   - waited: seconds since the rings came to rest; the pulse and the lamp's drift run on it.
    ///   - tilt: how the phone is held, each axis -1...1.
    public func uniforms(_ phase: Phase, progress: Float, clock: Float, waited: Float,
                         tilt: SIMD2<Float> = .zero) -> SacredTenmonUniforms {
        let t = Self.unit(progress)
        let middle = size / 2
        let lean = tilt * Self.tiltLean
        let lamp = tilt * Self.tiltLamp + Self.drift(waiting: waited)
        // The mark swells a little each time the pulse leaves it.
        let swell = 0.035 * Self.pulse(at: 0, waiting: waited)
        var result = SacredTenmonUniforms()
        result.view = SIMD4(size.x, size.y, clock, pixelsPerPoint)
        result.page = SIMD4(page.x, page.y, page.z, keepsMark ? 0 : 1)
        switch phase {
        case .intro:
            let mark = Self.markArriving(at: t)
            // The camera starts off to one side of the stack and comes over it as the rings spread.
            let swing = 1 - Self.easeOut(Self.unit((t - 0.1) / 0.9))
            result.flight = SIMD4(0.22 * swing + lean.x, -1.15 * swing + lean.y, lamp.x, lamp.y)
            result.lens = SIMD4(middle.x, middle.y, rest * mark.scale, rest)
            result.state = SIMD4(Self.bloom(at: t), 0, mark.lift, 0)
        case .hold:
            result.flight = SIMD4(lean.x, lean.y, lamp.x, lamp.y)
            result.lens = SIMD4(middle.x, middle.y, rest * (1 + swell), rest)
            result.state = SIMD4(1, waited, 0, 0)
        case .outro:
            // Up off the stack, across to where it lands, and down.
            let way = Self.markLeaving(at: t)
            let centre = middle + (landing - middle) * way.move
            let standing = rest * (1 + swell * (1 - way.move))
            let radius = (standing + (landingRadius - standing) * way.move) * (1 + 0.9 * way.lift)
            result.flight = SIMD4(lean.x, lean.y, lamp.x, lamp.y)
            result.lens = SIMD4(centre.x, centre.y, radius, rest)
            result.state = SIMD4(1, waited, way.lift, way.reveal)
        }
        return result
    }
}
