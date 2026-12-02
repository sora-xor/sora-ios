import Foundation
import simd

/// The send status scene, as the numbers its picture is made from at any moment.
///
/// Three discs of mother of pearl lie on the page with the token on top. Each has a channel near its rim:
/// the innermost stands for signed, the middle one for sent, the outer one for confirmed. The step under way
/// is a bead of red light running round its channel with a tail behind it; when the step is done the red runs
/// on round and closes, and the channel is an inlay of cut red glass. While the transfer is on its way the
/// token hovers over the stack. When it has succeeded everything open closes at once, the token comes down, a
/// ripple of shell colour runs out from where it lands, and it turns over to a red glass tick.
///
/// Nothing here is a running animation. What happened is kept as events with their times, and the picture is
/// a function of them and of now: the next event can come in any frame, and success never waits for anything
/// that is still moving. Android computes the same numbers.
public struct SacredSendScene: Equatable {
    /// How far the send has come. Only ever goes forward.
    public enum Step: Int, Comparable, CaseIterable {
        case signing
        case sending
        case received
        /// Nobody could say what became of it. An answer may still come.
        case unknown
        case succeeded
        case failed

        public static func < (a: Step, b: Step) -> Bool { a.rawValue < b.rawValue }
        public var isEnd: Bool { self >= .unknown }
        /// Nothing follows it.
        public var isFinal: Bool { self >= .succeeded }
    }

    public static let ringCount = 3
    /// One turn of the bead, and one while the send is only being checked on.
    static let turn: Double = 1.15
    static let slowTurn: Double = 2.4
    /// The share of the ring the bead's tail reaches back.
    static let tail: Float = 0.34
    public static let closing: Double = 0.18
    static let descent: Double = 0.16
    static let flipDelay: Double = 0.10
    static let flip: Double = 0.42
    static let tickDelay: Double = 0.34
    static let tick: Double = 0.24
    static let ripple: Double = 0.9
    /// After an end nothing moves any more once this many seconds have gone by.
    public static let settling: Double = 1.4
    static let spreading: Double = 0.5
    static let bead = SIMD3<Float>(0.95, 0.16, 0.16)
    static let ochre = SIMD3<Float>(0.541, 0.353, 0.047)

    /// One channel: where the arc's head is (turns, clockwise from the top), how much of the ring it fills,
    /// how bright its bead burns, and whether its tail runs out to a point (1) or is cut round (0).
    public struct Arc: Equatable {
        public var head: Float = 0
        public var span: Float = 0
        public var bead: Float = 0
        public var taper: Float = 1
        /// How hot the ring still burns from closing.
        public var flash: Float = 0

        public var isClosed: Bool { span >= 1 }
    }

    public struct Frame: Equatable {
        public var arcs = [Arc](repeating: Arc(), count: SacredSendScene.ringCount)
        public var spread: Float = 1
        /// How far the token is above the stack: 0 on it, 1 hovering.
        public var lift: Float = 0
        /// How far the ripple of the landing has run, 0...1; negative when there is none.
        public var ripple: Float = -1
        /// How far the token has turned over, in radians: 0 the token, pi the tick.
        public var flip: Float = 0
        /// How much of the tick is drawn.
        public var tick: Float = 0
        /// How far the bead has taken the colour of waiting.
        public var checking: Float = 0
        /// How far the red has left the channels.
        public var drained: Float = 0

        public var light: SIMD3<Float> {
            SacredSendScene.bead + (SacredSendScene.ochre - SacredSendScene.bead) * checking
        }

        public init() {}
    }

    public let start: Double
    public private(set) var step: Step = .signing
    private var sentAt: Double?
    private var receivedAt: Double?
    private var checkingAt: Double?
    private var endedAt: Double?

    public init(start: Double) {
        self.start = start
    }

    /// The send came to `next`. False if it is already there or further: a step never goes back.
    @discardableResult
    public mutating func advance(to next: Step, at time: Double) -> Bool {
        guard next > step, !step.isFinal else { return false }
        step = next
        switch next {
        case .signing: break
        case .sending: sentAt = time
        case .received:
            receivedAt = time
            sentAt = sentAt ?? time
        case .succeeded, .failed, .unknown: endedAt = time
        }
        return true
    }

    /// The call that sent it failed, and whether it arrived is being read.
    public mutating func beginChecking(at time: Double) {
        guard !step.isEnd, checkingAt == nil else { return }
        checkingAt = time
    }

    public var isChecking: Bool { checkingAt != nil && !step.isEnd }

    /// Whether the picture is still changing at `now`.
    public func isMoving(at now: Double) -> Bool {
        guard let endedAt else { return true }
        return now < endedAt + Self.settling
    }

    // MARK: The picture

    public func frame(at now: Double) -> Frame {
        var frame = Frame()
        frame.spread = unit((now - start) / Self.spreading)
        frame.checking = checkingAt.map { smooth(0, 0.3, now - $0) } ?? 0
        for ring in 0..<Self.ringCount {
            frame.arcs[ring] = arc(ring, at: now)
        }
        frame.lift = lift(at: now)
        if let endedAt {
            let since = now - endedAt
            switch step {
            case .succeeded:
                let ripple = (since - Self.descent * 0.85) / Self.ripple
                frame.ripple = ripple > 0 && ripple < 1 ? Float(ripple) : -1
                frame.flip = Float.pi * turnOver(unit((since - Self.flipDelay) / Self.flip))
                frame.tick = easeOut(unit((since - Self.tickDelay) / Self.tick))
                // Red again from the first frame of success, whatever was being waited for.
                frame.checking *= 1 - unit(since / 0.1)
            case .failed:
                frame.drained = smooth(0, 0.3, since)
            default:
                break
            }
        }
        return frame
    }

    /// The same moment with nothing moving: for Reduce Motion and for devices that draw the scene in plain
    /// layers. A step under way is a ring half drawn.
    public func still() -> Frame {
        var frame = Frame()
        for ring in 0..<Self.ringCount {
            let closed = closedAt(ring) != nil
            let active = startedAt(ring) != nil && !closed
            frame.arcs[ring] = Arc(head: closed ? 0 : 0.5, span: closed ? 1 : (active ? 0.5 : 0),
                                   bead: active && !step.isEnd ? 1 : 0, taper: closed ? 0 : 1, flash: 0)
        }
        frame.checking = isChecking ? 1 : 0
        frame.lift = step == .sending || step == .received ? 1 : 0
        if step == .succeeded {
            frame.flip = .pi
            frame.tick = 1
        }
        frame.drained = step == .failed ? 1 : 0
        return frame
    }

    /// When a ring's step began and was done. Nil while it has not been.
    private func startedAt(_ ring: Int) -> Double? {
        switch ring {
        case 0: return start
        case 1: return sentAt ?? successTime
        default: return receivedAt ?? successTime
        }
    }

    private func closedAt(_ ring: Int) -> Double? {
        switch ring {
        case 0: return sentAt ?? successTime
        case 1: return receivedAt ?? successTime
        default: return successTime
        }
    }

    private var successTime: Double? { step == .succeeded ? endedAt : nil }

    private func arc(_ ring: Int, at now: Double) -> Arc {
        guard let began = startedAt(ring), now >= began else { return Arc() }
        let closes = closedAt(ring)
        // An end that is not success stops the bead where it is.
        let stops = closes ?? endedAt
        let moving = min(now, stops ?? now)
        let head = headOf(ring, began: began, at: moving)
        let grown = Self.tail * Float(smooth(0, 0.35, moving - began))
        var arc = Arc(head: fraction(head), span: grown, bead: unit((moving - began) / 0.12), taper: 1, flash: 0)
        if let closes {
            let way = easeOut(unit((now - closes) / Self.closing))
            arc.head = fraction(head + Double((1 - grown) * way))
            arc.span = grown + (1 - grown) * way
            arc.bead *= 1 - way
            arc.taper = 1 - way
            let since = now - closes - Self.closing * 0.6
            arc.flash = unit(since / 0.08) * (1 - smooth(0.12, 0.7, since))
        } else if let endedAt, now >= endedAt {
            arc.bead *= 1 - unit((now - endedAt) / 0.2)
        }
        return arc
    }

    /// How many turns the bead has made. It hurries a little through the top of each turn and lingers at
    /// the bottom, and slows down once the send is only being checked on, without a jump.
    private func headOf(_ ring: Int, began: Double, at now: Double) -> Double {
        let lead = Double(ring) * 0.07
        func turns(_ seconds: Double) -> Double {
            let u = seconds / Self.turn
            return u - 0.045 * sin(2 * .pi * u)
        }
        guard let checkingAt, checkingAt < now else { return lead + turns(now - began) }
        let until = max(checkingAt, began)
        return lead + turns(until - began) + (now - until) / Self.slowTurn
    }

    private func lift(at now: Double) -> Float {
        guard let sentAt, now >= sentAt else { return 0 }
        func hover(_ time: Double) -> Float {
            let rise = rising(unit((time - sentAt) / 0.38))
            return rise * (1 + 0.07 * Float(sin(2 * .pi * (time - sentAt) / 1.6)))
        }
        guard let endedAt, now >= endedAt else { return hover(now) }
        let from = hover(endedAt)
        switch step {
        case .succeeded:
            let x = unit((now - endedAt) / Self.descent)
            return from * (1 - x * x)
        default:
            return from * (1 - Float(smooth(0, 0.45, now - endedAt)))
        }
    }

    // MARK: Curves

    private func unit(_ x: Double) -> Float { Float(min(1, max(0, x))) }

    private func smooth(_ a: Double, _ b: Double, _ x: Double) -> Float {
        let t = unit((x - a) / (b - a))
        return t * t * (3 - 2 * t)
    }

    private func easeOut(_ t: Float) -> Float { 1 - (1 - t) * (1 - t) * (1 - t) }

    /// Runs a little past its end and comes back.
    private func rising(_ t: Float) -> Float {
        let y = t - 1
        return 1 + 2.4 * y * y * y + 1.4 * y * y
    }

    /// Starts and stops gently, and tips a hair past flat before it lies still.
    private func turnOver(_ t: Float) -> Float {
        guard t < 1 else { return 1 }
        let eased = t * t * (3 - 2 * t)
        return eased + 0.06 * sin(.pi * t) * t
    }

    private func fraction(_ x: Double) -> Float { Float(x - x.rounded(.down)) }
}
