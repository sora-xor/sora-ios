import Metal
import QuartzCore
import UIKit
import simd

/// The compiled shader, one for the whole app. Building it from source takes up to a couple of seconds the first time
/// (the system keeps the result for later launches), so it never happens on the main thread.
private final class PearlChartPipeline {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let state: MTLRenderPipelineState

    private enum Status {
        case idle
        case building
        case ready(PearlChartPipeline)
        case failed
    }

    private static var status = Status.idle
    private static var waiting: [(PearlChartPipeline?) -> Void] = []

    /// Main thread only, and calls back on it: at once if the shader is already built, nil if it cannot be.
    static func request(_ completion: @escaping (PearlChartPipeline?) -> Void) {
        switch status {
        case let .ready(pipeline):
            completion(pipeline)
        case .failed:
            completion(nil)
        case .building:
            waiting.append(completion)
        case .idle:
            status = .building
            waiting.append(completion)
            DispatchQueue.global(qos: .userInitiated).async {
                let pipeline = PearlChartPipeline()
                DispatchQueue.main.async {
                    status = pipeline.map(Status.ready) ?? .failed
                    let callbacks = waiting
                    waiting = []
                    callbacks.forEach { $0(pipeline) }
                }
            }
        }
    }

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: PearlChartShader.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "pearlVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "pearlFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            state = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            return nil
        }
        self.device = device
        self.queue = queue
    }
}

/// The stack of discs the chart is drawn on, in points. One set of numbers for the shader, the plain drawing and the
/// hit test.
public enum PearlChartGeometry {
    public static let markRadius: CGFloat = 31
    public static let collarRadius: CGFloat = 38
    public static let networkDisc: CGFloat = 60
    public static let groupDisc: CGFloat = 90
    public static let baseRadius: CGFloat = 101
    /// The pieces' middle line and half width on each ring.
    public static let groupMiddle: CGFloat = 75
    public static let groupHalf: CGFloat = 11.5
    public static let networkMiddle: CGFloat = 49
    public static let networkHalf: CGFloat = 8
    /// How far apart two neighbours lie.
    public static let gap: CGFloat = 2.2
    /// How far a disc stands above the one it lies on.
    static let step: CGFloat = 3.4
    /// How far a ring's disc lies under the top of the stack, which the mark stands on.
    public static let groupDepth: CGFloat = 2 * step
    public static let networkDepth: CGFloat = step
    /// How far the stack leans at full deflection, per point of height, and how far the lamp moves.
    public static let lean: CGFloat = 0.75
    static let lamp: CGFloat = 0.5
    /// Round the base plain rings go on to the edges of the header. How wide the first one is, less what every ring
    /// adds, and how much wider each is than the one before by half: ring k ends k * (ringWidth + ringWidening * k)
    /// beyond the base.
    static let ringWidth: CGFloat = 25
    static let ringWidening: CGFloat = 1
    /// The most discs the shader looks through.
    static let discLimit = 24

    /// The radius of a disc, counted from the collar (0) outwards: the inner ring's, the outer ring's, the base, and
    /// the rings round it.
    public static func radius(ofDisc index: Int) -> CGFloat {
        switch index {
        case ...0: return collarRadius
        case 1: return networkDisc
        case 2: return groupDisc
        default:
            let ring = CGFloat(index - 3)
            return baseRadius + ring * (ringWidth + ringWidening * ring)
        }
    }

    /// The first disc that covers everything up to `reach` from the mark, however the stack leans.
    public static func widestDisc(reaching reach: CGFloat) -> Int {
        (3..<discLimit).first { index in
            let slide = CGFloat(index) * step * lean * CGFloat(2).squareRoot()
            return radius(ofDisc: index) >= reach + slide + 4
        } ?? discLimit - 1
    }

    /// How much of a ring outside the base is there: its shell is thin, and the page shows through.
    public static func body(ofDisc index: Int) -> CGFloat {
        index < 4 ? 1 : max(0.86 - 0.03 * CGFloat(index - 4), 0.70)
    }
}

/// The wave that runs out through the shell once, and what it does to the mark it starts from. Android has the same
/// curves.
public enum PearlRipple {
    /// Seconds from the mark to beyond the header's farthest corner.
    public static let duration: CFTimeInterval = 1.5
    /// Seconds until the mark has come to rest.
    static let settling: CFTimeInterval = 0.9

    /// How far out the crest is and how strong, `elapsed` seconds after it set out. Nil once it is over.
    static func crest(after elapsed: CFTimeInterval, reach: CGFloat) -> (distance: CGFloat, strength: CGFloat)? {
        guard elapsed >= 0, elapsed < duration else { return nil }
        let t = CGFloat(elapsed / duration)
        let strength = min(t / 0.05, 1) * (1 - min(max((t - 0.5) / 0.5, 0), 1))
        return (10 + (reach + 40) * t * (1.45 - 0.45 * t), strength)
    }

    /// When the crest passes a place this far from the mark: the inverse of `crest`.
    public static func time(reaching distance: CGFloat, reach: CGFloat) -> CFTimeInterval {
        let way = min(max((distance - 10) / max(reach + 40, 1), 0), 1)
        return CFTimeInterval((1.45 - (1.45 * 1.45 - 1.8 * way).squareRoot()) / 0.9) * duration
    }

    /// The mark gives under the finger and springs back.
    static func markScale(after elapsed: CFTimeInterval) -> CGFloat {
        guard elapsed >= 0, elapsed < settling else { return 1 }
        return 1 - 0.13 * CGFloat(exp(-6.5 * elapsed) * sin(15 * elapsed))
    }
}

/// Draws the ring chart with `PearlChartShader` into a Metal layer. Frames are drawn only while something moves: the
/// sheen, the discs spreading, the chart being laid, a highlight easing, or the phone turning.
public final class PearlChartView: UIView {
    /// One piece of shell on a ring. Angles in radians from the top, clockwise.
    public struct Piece: Equatable {
        public var start: CGFloat
        public var sweep: CGFloat
        public var color: UIColor
        /// 1 keeps its dye; 0 is plain shell, as the others are while one is chosen.
        public var strength: CGFloat
        /// 1 stands up from the ring: the chosen one.
        public var lift: CGFloat

        public init(start: CGFloat, sweep: CGFloat, color: UIColor, strength: CGFloat = 1, lift: CGFloat = 0) {
            self.start = start
            self.sweep = sweep
            self.color = color
            self.strength = strength
            self.lift = lift
        }

        fileprivate func isSamePlace(as other: Piece) -> Bool {
            start == other.start && sweep == other.sweep && color == other.color
        }

        fileprivate func isFar(from other: Piece) -> Bool {
            abs(strength - other.strength) > 0.002 || abs(lift - other.lift) > 0.002
        }
    }

    /// The most pieces each ring can carry.
    public static let groupLimit = PearlChartUniforms.groupLimit
    public static let networkLimit = PearlChartUniforms.networkLimit

    /// False if this device cannot draw the scene; the caller keeps its plain drawing. True from the start on any
    /// device with Metal; a shader that then fails to build turns it false and calls `onUnavailable`.
    public private(set) var isAvailable = false
    public var onUnavailable: (() -> Void)?

    public override class var layerClass: AnyClass { CAMetalLayer.self }
    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    private var renderer: PearlChartPipeline?
    private var link: CADisplayLink?
    private var uniforms = PearlChartUniforms()
    private var needsFrame = true

    // Scene state
    public var markCenter: CGPoint = .zero { didSet { if markCenter != oldValue { setNeedsFrame() } } }
    public var tilt: CGPoint = .zero { didSet { if tilt != oldValue { setNeedsFrame() } } }
    public var isDarkPage = false { didSet { if isDarkPage != oldValue { setNeedsFrame() } } }
    /// How much of the view, from its top, is out of sight and need not be drawn.
    public var hiddenTop: CGFloat = 0 { didSet { if hiddenTop != oldValue { setNeedsFrame() } } }
    /// Down to here the grains over the rings stand back: something is written over them.
    public var quietTop: CGFloat = 0 { didSet { if quietTop != oldValue { setNeedsFrame() } } }
    /// The widest disc: it covers the view's farthest corner. It grows when the mark moves away from a corner and
    /// starts again only with a new size, so the discs are not counted anew while the phone turns.
    private var widestDisc = 0

    /// Whether a sheen goes round the rings. When off it fades out and the view stops drawing.
    public var isSheenRunning = false { didSet { if isSheenRunning != oldValue { updateLink() } } }
    /// Seconds per lap.
    public var lapDuration: CFTimeInterval = 9
    /// A pulse runs out through the discs while the wallet reads its balances.
    public var isPulsing = false { didSet { if isPulsing != oldValue { updateLink() } } }

    /// How far the discs have spread from under the mark, and how much of the chart has been laid: 0...1.
    public private(set) var rise: CGFloat = 1
    public private(set) var laid: CGFloat = 1
    private var riseFrom: CFTimeInterval?
    private var layFrom: CFTimeInterval?
    private var riseDuration: CFTimeInterval = 0.9
    private var layDuration: CFTimeInterval = 1.1
    private var riseWaiting = false
    private var layWaiting = false

    private struct Ring {
        var targets: [Piece] = []
        var shown: [Piece] = []

        var isEasing: Bool { zip(targets, shown).contains { $0.isFar(from: $1) } }

        /// New colours or places take effect at once; strength and lift ease over a moment.
        mutating func set(_ pieces: [Piece]) {
            targets = pieces
            if pieces.count != shown.count || !zip(pieces, shown).allSatisfy({ $0.isSamePlace(as: $1) }) {
                shown = pieces
            }
        }

        mutating func ease(_ amount: CGFloat) {
            for index in shown.indices where index < targets.count {
                shown[index].strength += (targets[index].strength - shown[index].strength) * amount
                shown[index].lift += (targets[index].lift - shown[index].lift) * amount
            }
        }
    }

    private var groups = Ring()
    private var networks = Ring()
    private var sheenAngle: CGFloat = .pi / 2
    private var sheenPower: CGFloat = 0
    private var pulseClock: CFTimeInterval = -1
    private var lastTick: CFTimeInterval = 0
    private var bloom: CGFloat = 0
    /// When the waves on their way out began, and how strong each is. The shader draws two.
    private var waves: [(from: CFTimeInterval, strength: CGFloat)] = []
    private var dipFrom: CFTimeInterval?
    /// From the mark to the view's farthest corner.
    private var reach: CGFloat {
        hypot(max(markCenter.x, bounds.width - markCenter.x), max(markCenter.y, bounds.height - markCenter.y))
    }
    /// The GPU fell behind the sheen for over a second: it rests until then. A busy moment passes, so it tries again
    /// after a rest that doubles each time it is needed.
    private static var restUntil: CFTimeInterval = 0
    private static var restSeconds: CFTimeInterval = 30
    private var lateTicks = 0
    private var motionStarted: CFTimeInterval?
    /// Frames handed to the GPU and not yet finished. Counted where the GPU says so, under a lock: handing
    /// each one back through the main queue woke the main thread thirty more times a second.
    private let inFlight = LitFrameCount()
    /// The grains that lie over the plain rings.
    private lazy var sheet = CloudSheetLayer { [weak self] in self?.setNeedsFrame() }
    private var isRested: Bool { CACurrentMediaTime() >= Self.restUntil }
    private var sheenShouldRun: Bool { isSheenRunning && isRested }
    private var pulseShouldRun: Bool { isPulsing && isRested && !UIAccessibility.isReduceMotionEnabled }
    private var isOnScreen = false
    /// Looks again, once a second, while the scene is in a window but hidden: whoever hides it may show it
    /// again without telling anyone.
    private var hiddenCheck: Timer?
    /// The GPU was behind and a frame was skipped: it is drawn on a later tick. Kept apart from `needsFrame`,
    /// which says something other than the sheen changed and asks for sixty frames a second.
    private var retryFrame = false
    private var missedFrames = 0
    private var isInBackground = false
    private var observers: [NSObjectProtocol] = []

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        isOpaque = false
        setUpRenderer()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.isInBackground = true
                self?.updateLink()
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                self?.isInBackground = false
                self?.setNeedsFrame()
            },
            // A screen that covers this one whole hides it: the scene stops drawing until it shows again.
            center.addObserver(forName: LitStage.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.updateLink()
            },
            center.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main) { [weak self] _ in
                self?.updateLink()
            }
        ]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        hiddenCheck?.invalidate()
        link?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Builds the shader ahead of the first chart, off the main thread. Call it from the main thread, early at launch.
    public static func preload(then completion: (() -> Void)? = nil) {
        PearlChartPipeline.request { _ in completion?() }
    }

    private func setUpRenderer() {
        guard let metalLayer, let device = MTLCreateSystemDefaultDevice() else { return }
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.framebufferOnly = true
        metalLayer.presentsWithTransaction = false
        metalLayer.maximumDrawableCount = 3
        isAvailable = true
        var isSettingUp = true
        PearlChartPipeline.request { [weak self] built in self?.rendererArrived(built, late: !isSettingUp) }
        isSettingUp = false
    }

    private func rendererArrived(_ built: PearlChartPipeline?, late: Bool) {
        guard let built else {
            isAvailable = false
            onUnavailable?()
            return
        }
        renderer = built
        _ = sheet
        // Only the first launch after an update can get here with the home already up: the scene fades in.
        if late, window != nil, LitMotion.allowed {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.35
            layer.add(fade, forKey: "arrive")
        }
        if riseWaiting {
            riseWaiting = false
            riseFrom = CACurrentMediaTime()
        }
        if layWaiting {
            layWaiting = false
            layFrom = CACurrentMediaTime() + (riseFrom == nil ? 0 : riseDuration * 0.55)
        }
        setNeedsFrame()
    }

    // MARK: Scene updates

    /// Sets the two rings, outer first. A ring without pieces shows the empty place for them.
    public func setPieces(groups newGroups: [Piece], networks newNetworks: [Piece]) {
        groups.set(Array(newGroups.prefix(Self.groupLimit)))
        networks.set(Array(newNetworks.prefix(Self.networkLimit)))
        setNeedsFrame()
    }

    /// The discs spread out from under the mark.
    public func runRise(duration: CFTimeInterval) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            rise = 1
            sheet.settle()
            setNeedsFrame()
            return
        }
        rise = 0
        sheet.gather()
        riseDuration = duration
        if renderer == nil {
            riseWaiting = true
        } else {
            riseFrom = CACurrentMediaTime()
        }
        setNeedsFrame()
    }

    /// Lays the chart's pieces one after the other, clockwise from the top.
    public func runLaying(duration: CFTimeInterval) {
        guard !UIAccessibility.isReduceMotionEnabled else {
            laid = 1
            setNeedsFrame()
            return
        }
        laid = 0
        layDuration = duration
        if renderer == nil {
            layWaiting = true
        } else {
            // On discs that are still spreading the laying waits until they nearly lie.
            layFrom = CACurrentMediaTime() + (riseFrom == nil ? 0 : riseDuration * 0.55)
        }
        setNeedsFrame()
    }

    /// One soft flare of the whole scene: a read has just finished.
    public func flare() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        bloom = 1
        setNeedsFrame()
    }

    /// A wave runs out through the shell, once, and the mark dips and springs back. Returns the seconds until it passes
    /// `distance` from the mark, for what lies on the shell; nil if nothing will move.
    @discardableResult
    public func ripple(strength: CGFloat = 1, passing distance: CGFloat = 0) -> CFTimeInterval? {
        guard LitMotion.allowed, renderer != nil, window != nil else { return nil }
        let now = CACurrentMediaTime()
        waves.removeAll { now - $0.from >= PearlRipple.duration }
        // The third takes the place of the first, which is nearly out.
        if waves.count == 2 { waves.removeFirst() }
        waves.append((now, strength))
        dipFrom = now
        setNeedsFrame()
        return PearlRipple.time(reaching: distance, reach: reach)
    }

    public func setNeedsFrame() {
        needsFrame = true
        updateLink()
    }

    // MARK: Frame loop

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            updateDrawableSize()
            needsFrame = true
        }
        updateLink()
    }

    public override var isHidden: Bool {
        didSet { if isHidden != oldValue { updateLink() } }
    }

    /// Whether the scene can be seen: in a window, with nothing hidden above it. Looked at afresh each
    /// time a frame is asked for; a scene that has just come back into view draws at once.
    private func lookWhetherShown() {
        let shown = window != nil && LitStage.isShown(layer)
        if shown, !isOnScreen {
            updateDrawableSize()
            needsFrame = true
        }
        isOnScreen = shown
        // In a window but hidden (a screen covers this one, or an ancestor was hidden): look again shortly.
        // Not while the app is in the background: coming to the front asks again by itself.
        if window != nil, !shown, !isInBackground {
            if hiddenCheck == nil {
                let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.updateLink() }
                timer.tolerance = 0.5
                RunLoop.main.add(timer, forMode: .common)
                hiddenCheck = timer
            }
        } else {
            hiddenCheck?.invalidate()
            hiddenCheck = nil
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawableSize()
        setNeedsFrame()
    }

    private func updateDrawableSize() {
        guard let metalLayer else { return }
        let scale = window?.screen.scale ?? traitCollection.displayScale
        guard scale > 0 else { return }
        metalLayer.contentsScale = scale
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if size.width > 0, size.height > 0, metalLayer.drawableSize != size {
            metalLayer.drawableSize = size
            widestDisc = 0
        }
    }

    /// The sheen and the pulse, which go on by themselves.
    private var isAlive: Bool { sheenShouldRun || sheenPower > 0.001 || pulseShouldRun || pulseClock >= 0 }
    /// Everything that moves once and then rests.
    private var isSettling: Bool {
        riseFrom != nil || layFrom != nil || bloom > 0.003 || !waves.isEmpty || dipFrom != nil || groups.isEasing || networks.isEasing
            || sheet.isMoving
    }

    private func updateLink() {
        lookWhetherShown()
        guard renderer != nil, isOnScreen, !isInBackground, needsFrame || retryFrame || isAlive || isSettling else {
            link?.invalidate()
            link = nil
            return
        }
        guard link == nil else { return }
        lastTick = CACurrentMediaTime()
        let target = LitLinkTarget { [weak self] in self?.tick() }
        let displayLink = CADisplayLink(target: target, selector: #selector(LitLinkTarget.tick))
        displayLink.preferredFrameRateRange = Self.frameRates(60)
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
        cadence = 60
    }

    private static func frameRates(_ cadence: Int) -> CAFrameRateRange {
        cadence == 30 ? CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
            : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    }

    /// Frames a second the frame loop asks for: thirty while only the sheen or the pulse moves, sixty for anything else.
    private var cadence = 60

    private func setCadence(_ wanted: Int) {
        guard wanted != cadence, let link else { return }
        cadence = wanted
        link.preferredFrameRateRange = Self.frameRates(wanted)
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = CGFloat(min(now - lastTick, 0.1))
        lastTick = now

        sheenPower += ((sheenShouldRun ? 1 : 0) - sheenPower) * min(dt * 3.5, 1)
        if sheenPower < 0.002, !sheenShouldRun { sheenPower = 0 }
        if sheenPower > 0 {
            sheenAngle += dt * 2 * .pi / CGFloat(lapDuration)
            sheenAngle = sheenAngle.truncatingRemainder(dividingBy: 2 * .pi)
        }
        // A pulse that has begun runs out to the last disc before it stops.
        if pulseClock >= 0 || pulseShouldRun {
            let before = max(pulseClock, 0)
            pulseClock = before + CFTimeInterval(dt)
            if !pulseShouldRun, Int(before / Self.pulsePeriod) != Int(pulseClock / Self.pulsePeriod) { pulseClock = -1 }
        }
        if bloom > 0 {
            bloom *= CGFloat(exp(-Double(dt) * 3.4))
            if bloom <= 0.003 { bloom = 0 }
        }
        waves.removeAll { now - $0.from >= PearlRipple.duration }
        if let from = dipFrom, now - from >= PearlRipple.settling { dipFrom = nil }
        if let from = riseFrom {
            rise = CGFloat(min(max((now - from) / riseDuration, 0), 1))
            if rise >= 1 { riseFrom = nil }
        }
        if let from = layFrom {
            let t = min(max((now - from) / layDuration, 0), 1)
            laid = CGFloat(t * t * (3 - 2 * t))
            if t >= 1 { layFrom = nil }
        }
        // The grains set out once the first discs lie.
        if rise > 0.3 { sheet.advance(CFTimeInterval(dt), waves: sheenShouldRun) }
        groups.ease(min(dt * 11, 1))
        networks.ease(min(dt * 11, 1))
        // Alone, the sheen and the pulse need only thirty frames a second; anything else that moves gets sixty. The
        // frame loop itself slows to thirty then.
        setCadence(!needsFrame && !isSettling ? 30 : 60)
        needsFrame = false
        retryFrame = false
        drawFrame()
        updateLink()
    }

    private static let pulsePeriod: CFTimeInterval = 1.9

    /// Whether the GPU is keeping up with the sheen, the one thing that asks for frames on its own. Frames waiting
    /// on the GPU more often than not, over a second and more: it cannot carry the sheen on this phone. What else the
    /// first moments on screen are busy with does not count.
    private func notePace(behind: Bool) {
        guard sheenShouldRun else {
            motionStarted = nil
            lateTicks = 0
            return
        }
        let now = CACurrentMediaTime()
        guard let started = motionStarted else {
            motionStarted = now
            return
        }
        guard now - started > 1.5 else { return }
        lateTicks = behind ? lateTicks + 1 : max(lateTicks - 1, 0)
        guard lateTicks >= 24 else { return }
        lateTicks = 0
        motionStarted = nil
        let rest = Self.restSeconds
        Self.restUntil = now + rest
        Self.restSeconds = min(rest * 2, 600)
        DispatchQueue.main.asyncAfter(deadline: .now() + rest + 0.1) { [weak self] in self?.updateLink() }
    }

    private func drawFrame() {
        // Frames still on the GPU: a later tick draws instead of holding up the main thread for a drawable.
        guard inFlight.value < 2 else {
            retryFrame = true
            notePace(behind: true)
            return
        }
        notePace(behind: false)
        guard let metalLayer, let renderer, bounds.width > 0, bounds.height > 0 else { return }
        fillUniforms(scale: metalLayer.contentsScale)
        guard let drawable = metalLayer.nextDrawable(), let buffer = renderer.queue.makeCommandBuffer() else {
            missFrame()
            return
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            missFrame()
            return
        }
        encoder.setRenderPipelineState(renderer.state)
        let width = drawable.texture.width, height = drawable.texture.height
        let skipped = min(max(Int(hiddenTop * metalLayer.contentsScale), 0), height - 1)
        encoder.setScissorRect(MTLScissorRect(x: 0, y: skipped, width: width, height: height - skipped))
        let packed = uniforms.packed
        encoder.setFragmentBytes(packed, length: MemoryLayout<SIMD4<Float>>.stride * packed.count, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        sheet.draw(over: uniforms, size: bounds.size, mark: markCenter, quiet: quietTop, in: encoder)
        encoder.endEncoding()
        inFlight.add(1)
        buffer.addCompletedHandler { [inFlight] _ in inFlight.add(-1) }
        buffer.present(drawable)
        buffer.commit()
        missedFrames = 0
    }

    /// No drawable or no buffer this once: the frame that was asked for is still owed, so the next tick tries
    /// again. Not for ever: after half a second of misses it waits for the next thing that asks for a frame.
    private func missFrame() {
        missedFrames += 1
        if missedFrames <= 30 { retryFrame = true }
    }

    private func fillUniforms(scale: CGFloat) {
        typealias Geometry = PearlChartGeometry
        let reach = self.reach
        let now = CACurrentMediaTime()
        widestDisc = max(widestDisc, Geometry.widestDisc(reaching: reach))
        uniforms.view = SIMD4(Float(bounds.width), Float(bounds.height), Float(scale), Float(widestDisc))
        let mark = dipFrom.map { PearlRipple.markScale(after: now - $0) } ?? 1
        uniforms.center = SIMD4(Float(markCenter.x), Float(markCenter.y), Float(Geometry.markRadius * mark), isDarkPage ? 1 : 0)
        uniforms.pose = SIMD4(Float(tilt.x * Geometry.lean), Float(tilt.y * Geometry.lean),
                              Float(tilt.x * Geometry.lamp), Float(tilt.y * Geometry.lamp))
        uniforms.state = SIMD4(Float(rise), Float(laid), Float(bloom), Float(pulseClock))
        uniforms.info = SIMD4(Float(groups.shown.count), Float(networks.shown.count), Float(sheenAngle), Float(sheenPower))
        uniforms.bands = SIMD4(Float(Geometry.groupMiddle), Float(Geometry.groupHalf),
                               Float(Geometry.networkMiddle), Float(Geometry.networkHalf))
        uniforms.discs = SIMD4(Float(Geometry.collarRadius), Float(Geometry.networkDisc),
                               Float(Geometry.groupDisc), Float(Geometry.baseRadius))
        let crests = waves.map { wave in
            PearlRipple.crest(after: now - wave.from, reach: reach).map {
                (Float($0.distance), Float($0.strength * wave.strength))
            } ?? (0, 0)
        }
        let first = crests.first ?? (0, 0), second = crests.count > 1 ? crests[1] : (0, 0)
        uniforms.ripples = SIMD4(first.0, first.1, second.0, second.1)
        let outer = Self.places(groups.shown, limit: PearlChartUniforms.groupLimit)
        uniforms.groupArcs = outer.arcs
        uniforms.groupInks = outer.inks
        let inner = Self.places(networks.shown, limit: PearlChartUniforms.networkLimit)
        uniforms.networkArcs = inner.arcs
        uniforms.networkInks = inner.inks
    }

    private static func places(_ pieces: [Piece], limit: Int) -> (arcs: [SIMD4<Float>], inks: [SIMD4<Float>]) {
        var arcs = [SIMD4<Float>](repeating: .zero, count: limit)
        var inks = arcs
        for (index, piece) in pieces.prefix(limit).enumerated() {
            arcs[index] = SIMD4(Float(piece.start - .pi / 2), Float(piece.sweep), Float(piece.strength), Float(piece.lift))
            inks[index] = ink(piece.color)
        }
        return (arcs, inks)
    }

    private static func ink(_ color: UIColor) -> SIMD4<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4(Float(r), Float(g), Float(b), 1)
    }
}

/// A count shared with the GPU's completion thread.
final class LitFrameCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func add(_ change: Int) {
        lock.lock()
        count += change
        lock.unlock()
    }
}

final class LitLinkTarget: NSObject {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func tick() { action() }
}

/// The 天 outline on its 22-unit disc.
enum PortfolioLitMark {
    static func path(side: CGFloat) -> CGPath {
        let scale = side / 22
        var transform = CGAffineTransform(scaleX: scale, y: scale)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 5.8, y: 20.7), transform: transform)
        path.addCurve(to: CGPoint(x: 11.1, y: 12.9), control1: CGPoint(x: 7.5, y: 18.1), control2: CGPoint(x: 9.3, y: 15.5), transform: transform)
        path.addLine(to: CGPoint(x: 16.3, y: 20.7), transform: transform)
        path.addCurve(to: CGPoint(x: 17.1, y: 20.2), control1: CGPoint(x: 16.6, y: 20.6), control2: CGPoint(x: 16.8, y: 20.4), transform: transform)
        path.addCurve(to: CGPoint(x: 17.8, y: 19.7), control1: CGPoint(x: 17.4, y: 20), control2: CGPoint(x: 17.6, y: 19.9), transform: transform)
        path.addCurve(to: CGPoint(x: 12, y: 11), control1: CGPoint(x: 15.9, y: 16.8), control2: CGPoint(x: 13.9, y: 13.9), transform: transform)
        let corners: [(CGFloat, CGFloat)] = [(17.8, 11), (17.8, 9.2), (12, 9.2), (12, 7.3), (17.8, 7.3), (17.8, 5.5), (4.3, 5.5),
                                             (4.3, 7.3), (10.1, 7.3), (10.1, 9.2), (4.3, 9.2), (4.3, 11), (10.1, 11), (4.3, 19.7)]
        for (x, y) in corners { path.addLine(to: CGPoint(x: x, y: y), transform: transform) }
        path.addCurve(to: CGPoint(x: 5, y: 20.2), control1: CGPoint(x: 4.5, y: 19.9), control2: CGPoint(x: 4.7, y: 20), transform: transform)
        path.addCurve(to: CGPoint(x: 5.8, y: 20.7), control1: CGPoint(x: 5.3, y: 20.4), control2: CGPoint(x: 5.5, y: 20.6), transform: transform)
        path.closeSubpath()
        transform = .identity
        return path
    }
}
