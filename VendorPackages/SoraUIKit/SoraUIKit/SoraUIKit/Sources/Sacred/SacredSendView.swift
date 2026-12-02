import Metal
import QuartzCore
import UIKit
import simd

/// The send status scene's shader, built once for the process and off the main thread.
public final class SacredSendPipeline {
    public static let shared = SacredSendPipeline()

    let device: MTLDevice?
    let queue: MTLCommandQueue?
    private let lock = NSLock()
    private var built: MTLRenderPipelineState?
    private var started = false

    private init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
    }

    public var isReady: Bool { state != nil }

    var state: MTLRenderPipelineState? {
        lock.lock()
        defer { lock.unlock() }
        return built
    }

    /// Starts building, so that the scene is there when the send is confirmed. Calling it again does nothing.
    public func prepare() {
        lock.lock()
        let begin = !started
        started = true
        lock.unlock()
        guard begin, let device else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.make(on: device)
            self.lock.lock()
            self.built = result
            self.lock.unlock()
        }
    }

    static func make(on device: MTLDevice) -> MTLRenderPipelineState? {
        guard let library = try? device.makeLibrary(source: SacredSendShader.source, options: nil) else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "sendStatusVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "sendStatusFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }
}

/// Plays the send status scene (`SacredSendScene`): drawn per pixel where the device can and the owner wants
/// motion, and as still plain layers where not. Everything is worked out from the scene each frame, so a
/// step can come at any moment and shows in the next frame.
public final class SacredSendView: UIView, LitLightListener {
    /// The scene's side over the token's radius. Matches the shader's picture.
    public static let sideToRadius: CGFloat = 7.2
    /// Tests turn the traced scene off to look at the plain one.
    public static var tracesScene = true

    public private(set) var scene: SacredSendScene
    /// Frames drawn so far, traced or plain.
    public private(set) var framesDrawn = 0
    /// True while the display link runs.
    public var isRunning: Bool { link != nil }
    /// A ring has just closed.
    public var onRingClosed: ((Int) -> Void)?

    private let clock: () -> Double
    private let traced = CAMetalLayer()
    private lazy var renderer = SacredSendRenderer(layer: traced)
    private let plain = SacredSendPlainLayers()
    private let token = UIView()
    private let front = UIImageView()
    private let back = UIImageView()
    private let tickLayer = CAShapeLayer()
    private let shadow = CALayer()
    private var link: CADisplayLink?
    private var tilt = SIMD2<Float>(0, 0)
    private var closedRings = 0
    private var firstFrame: Double = 0
    private var tokenRadius: CGFloat { min(bounds.width, bounds.height) / Self.sideToRadius }

    /// `clock` is the time steps are taken at: seconds of the media clock, and a hand-held one in tests.
    public init(tokenImage: UIImage?, clock: @escaping () -> Double = CACurrentMediaTime) {
        self.clock = clock
        scene = SacredSendScene(start: clock())
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        traced.device = SacredSendPipeline.shared.device
        traced.pixelFormat = .bgra8Unorm
        traced.framebufferOnly = true
        traced.isOpaque = false
        traced.backgroundColor = UIColor.clear.cgColor
        layer.addSublayer(plain.root)
        layer.addSublayer(traced)
        shadow.shadowColor = UIColor(litHex: 0x3A2F2B).cgColor
        shadow.shadowOpacity = 0.28
        layer.addSublayer(shadow)
        addSubview(token)
        front.image = tokenImage
        front.contentMode = .scaleAspectFill
        front.clipsToBounds = true
        front.layer.isDoubleSided = false
        back.layer.isDoubleSided = false
        tickLayer.fillColor = UIColor.clear.cgColor
        tickLayer.strokeColor = UIColor(litHex: 0xFFFAF2).cgColor
        tickLayer.lineCap = .round
        tickLayer.lineJoin = .round
        tickLayer.strokeEnd = 0
        back.layer.addSublayer(tickLayer)
        token.addSubview(back)
        token.addSubview(front)
        SacredSendPipeline.shared.prepare()
        let center = NotificationCenter.default
        // Not `willEnterForeground`: the application still counts as in the background then.
        center.addObserver(self, selector: #selector(refresh), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(stop), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(refresh), name: .neonFxChanged, object: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit { link?.invalidate() }

    /// Whether the scene moves: the same policy as the launch scene and the home's hero.
    public static var moves: Bool { FxPolicy.current.litMotion }

    // MARK: Steps

    @discardableResult
    public func advance(to step: SacredSendScene.Step) -> Bool {
        guard scene.advance(to: step, at: clock()) else { return false }
        refresh()
        return true
    }

    public func beginChecking() {
        scene.beginChecking(at: clock())
        refresh()
    }

    // MARK: The phone's tilt

    public var isLitOnScreen: Bool { window != nil && !isHidden }

    public func lightDidMove(x: CGFloat, y: CGFloat) {
        tilt = SIMD2(Float(x), Float(y))
        if link == nil { drawFrame() }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        let rig = LitLightRig.shared
        guard window != nil else {
            rig.remove(self)
            stop()
            return
        }
        rig.add(self)
        tilt = SIMD2(Float(rig.x), Float(rig.y))
        refresh()
    }

    // MARK: Layout

    public override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        let square = CGRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side)
        let scale = min(UIScreen.main.scale, 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        traced.frame = square
        traced.contentsScale = scale
        let pixels = CGSize(width: (side * scale).rounded(), height: (side * scale).rounded())
        // Only when it changes: setting it again would throw away the frame the layer is showing.
        if traced.drawableSize != pixels { traced.drawableSize = pixels }
        plain.layout(in: square, unit: tokenRadius)
        let radius = tokenRadius
        token.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
        token.center = CGPoint(x: bounds.midX, y: bounds.midY)
        for face in [front, back] {
            // Not their frames: they may be turned.
            face.bounds = token.bounds
            face.center = CGPoint(x: radius, y: radius)
            face.layer.cornerRadius = radius
        }
        back.image = SacredSendGlass.image(diameter: radius * 2)
        shadow.bounds = token.bounds
        shadow.position = token.center
        shadow.shadowPath = CGPath(ellipseIn: token.bounds, transform: nil)
        tickLayer.frame = token.bounds
        tickLayer.lineWidth = radius * 0.19
        let path = CGMutablePath()
        path.move(to: CGPoint(x: radius * 0.54, y: radius * 1.02))
        path.addLine(to: CGPoint(x: radius * 0.87, y: radius * 1.36))
        path.addLine(to: CGPoint(x: radius * 1.50, y: radius * 0.66))
        tickLayer.path = path
        CATransaction.commit()
        drawFrame()
    }

    // MARK: Frames

    @objc private func stop() {
        link?.invalidate()
        link = nil
    }

    /// Draws as it stands, and goes on drawing while there is something left to move.
    @objc private func refresh() {
        guard window != nil, UIApplication.shared.applicationState != .background else {
            stop()
            return
        }
        drawFrame()
        guard Self.moves, scene.isMoving(at: clock()) else {
            stop()
            return
        }
        guard link == nil else { return }
        let link = CADisplayLink(target: SacredSendLink(self), selector: #selector(SacredSendLink.tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func tick() {
        drawFrame()
        if !scene.isMoving(at: clock()) { stop() }
    }

    private func drawFrame() {
        guard tokenRadius > 0 else { return }
        let now = clock()
        let moves = Self.moves
        let frame = moves ? scene.frame(at: now) : scene.still()
        framesDrawn += 1
        announceClosedRings(frame)
        let traces = Self.tracesScene && moves && SacredSendPipeline.shared.isReady
        if traces { drawTraced(frame, at: now) }
        // The plain layers stand in until the GPU has really finished a frame, and again if it stops to.
        let seen = traces && renderer.isReachingTheScreen
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        traced.isHidden = !traces
        plain.root.isHidden = seen
        if !seen { plain.show(frame) }
        // The traced scene throws the token's shadow itself.
        shadow.isHidden = seen
        showToken(frame)
        CATransaction.commit()
    }

    private func announceClosedRings(_ frame: SacredSendScene.Frame) {
        let closed = frame.arcs.filter(\.isClosed).count
        while closedRings < closed {
            closedRings += 1
            onRingClosed?(closedRings - 1)
        }
    }

    private func showToken(_ frame: SacredSendScene.Frame) {
        let radius = tokenRadius
        let lift = CGFloat(frame.lift)
        shadow.shadowOffset = CGSize(width: radius * (0.04 + 0.22 * lift), height: radius * (0.06 + 0.34 * lift))
        shadow.shadowRadius = radius * (0.06 + 0.26 * lift)
        var base = CATransform3DIdentity
        base.m34 = -1 / (radius * 11)
        base = CATransform3DTranslate(base, 0, -radius * 0.10 * lift, 0)
        base = CATransform3DScale(base, 1 + 0.07 * lift, 1 + 0.07 * lift, 1)
        let turn = CGFloat(frame.flip)
        front.layer.transform = CATransform3DRotate(base, turn, 0, 1, 0)
        back.layer.transform = CATransform3DRotate(base, turn - .pi, 0, 1, 0)
        tickLayer.strokeEnd = CGFloat(frame.tick)
        // A face a hair past edge-on is the other side's: without this the two flicker where they meet.
        front.isHidden = turn > .pi / 2
        back.isHidden = !front.isHidden
    }

    private func drawTraced(_ frame: SacredSendScene.Frame, at now: Double) {
        guard traced.drawableSize.width > 0 else { return }
        if firstFrame == 0 { firstFrame = now }
        renderer.draw(Self.uniforms(for: frame, pixels: Float(traced.drawableSize.width),
                                    seconds: Float(now - firstFrame), tilt: tilt))
    }

    static func uniforms(for frame: SacredSendScene.Frame, pixels: Float, seconds: Float,
                         tilt: SIMD2<Float>) -> SacredSendUniforms {
        var u = SacredSendUniforms()
        u.view = SIMD4(pixels, pixels, seconds, abs(cos(frame.flip)))
        u.lamp = SIMD4(tilt.x * 0.5, tilt.y * 0.5, tilt.x * 0.9, tilt.y * 0.9)
        func channel(_ arc: SacredSendScene.Arc) -> SIMD4<Float> { SIMD4(arc.head, arc.span, arc.bead, arc.taper) }
        u.ring0 = channel(frame.arcs[0])
        u.ring1 = channel(frame.arcs[1])
        u.ring2 = channel(frame.arcs[2])
        u.flash = SIMD4(frame.arcs[0].flash, frame.arcs[1].flash, frame.arcs[2].flash, frame.checking)
        u.token = SIMD4(frame.lift, frame.ripple, frame.spread, pixels / Float(sideToRadius))
        let light = frame.light
        u.tint = SIMD4(light.x, light.y, light.z, frame.drained)
        return u
    }
}

/// The display link's target: it must not keep the view.
private final class SacredSendLink {
    weak var view: SacredSendView?
    init(_ view: SacredSendView) { self.view = view }
    @objc func tick() { view?.tick() }
}

/// Draws the traced picture on a queue of its own. Asking a layer for its next drawable can wait, up to a
/// second when nothing composites the layer, and the main thread must never be the one that waits: the send
/// itself comes back to it between its steps. A frame that comes while one is still being drawn replaces the
/// one waiting behind it, so a slow GPU shows fewer frames and never late ones.
final class SacredSendRenderer {
    private let layer: CAMetalLayer
    private let queue = DispatchQueue(label: "sacred-send", qos: .userInteractive)
    private let lock = NSLock()
    private var waiting: SacredSendUniforms?
    private var isDrawing = false
    private var completed = 0
    private var failures = 0

    init(layer: CAMetalLayer) {
        self.layer = layer
    }

    /// The GPU has finished a frame, and the last ones it was given did not fail.
    var isReachingTheScreen: Bool { lock.withLock { completed > 0 && failures < 3 } }
    var framesCompleted: Int { lock.withLock { completed } }

    func draw(_ uniforms: SacredSendUniforms) {
        let begin: Bool = lock.withLock {
            waiting = uniforms
            defer { isDrawing = true }
            return !isDrawing
        }
        guard begin else { return }
        queue.async { [self] in drawWaiting() }
    }

    private func drawWaiting() {
        while let uniforms = take() {
            autoreleasepool {
                if !present(uniforms) { note(success: false) }
            }
        }
    }

    private func take() -> SacredSendUniforms? {
        lock.withLock {
            let next = waiting
            waiting = nil
            if next == nil { isDrawing = false }
            return next
        }
    }

    private func note(success: Bool) {
        lock.withLock {
            if success {
                completed += 1
                failures = 0
            } else {
                failures += 1
            }
        }
    }

    private func present(_ uniforms: SacredSendUniforms) -> Bool {
        let pipeline = SacredSendPipeline.shared
        guard let state = pipeline.state, let commands = pipeline.queue, let drawable = layer.nextDrawable(),
              let buffer = commands.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var uniforms = uniforms
        // The layer may have been resized since: what is drawn fills what it is drawn into.
        uniforms.view.x = Float(drawable.texture.width)
        uniforms.view.y = Float(drawable.texture.height)
        uniforms.token.w = uniforms.view.x / Float(SacredSendView.sideToRadius)
        encoder.setRenderPipelineState(state)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SacredSendUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.addCompletedHandler { [weak self] done in
            self?.note(success: done.status == .completed && done.error == nil)
        }
        buffer.present(drawable)
        buffer.commit()
        return true
    }
}

/// The same picture in plain layers, for a device or an owner that wants no traced, moving one.
final class SacredSendPlainLayers {
    let root = CALayer()
    private let discs: [CALayer] = (0..<SacredSendScene.ringCount).map { _ in CALayer() }
    private let beds: [CAShapeLayer] = (0..<SacredSendScene.ringCount).map { _ in CAShapeLayer() }
    private let arcs: [CAShapeLayer] = (0..<SacredSendScene.ringCount).map { _ in CAShapeLayer() }
    private var unit: CGFloat = 1

    static func radius(_ ring: Int) -> CGFloat { 1.55 + 0.64 * CGFloat(ring) + 0.015 * CGFloat(ring * ring) }
    static let inset: CGFloat = 0.19
    static let width: CGFloat = 0.132

    init() {
        for ring in (0..<SacredSendScene.ringCount).reversed() {
            let disc = discs[ring]
            disc.backgroundColor = UIColor(litHex: 0xF1F0EE).cgColor
            disc.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
            disc.borderWidth = 0.5
            disc.shadowColor = UIColor(litHex: 0x3A2F2B).cgColor
            disc.shadowOpacity = 0.2
            root.addSublayer(disc)
            for (layer, color) in [(beds[ring], UIColor(litHex: 0xDFDCD7)), (arcs[ring], Lit.lacquerRed)] {
                layer.fillColor = UIColor.clear.cgColor
                layer.strokeColor = color.cgColor
                root.addSublayer(layer)
            }
            arcs[ring].lineCap = .round
            arcs[ring].strokeEnd = 0
        }
    }

    func layout(in square: CGRect, unit: CGFloat) {
        self.unit = unit
        root.frame = square
        let middle = CGPoint(x: square.width / 2, y: square.height / 2)
        for ring in 0..<SacredSendScene.ringCount {
            let radius = Self.radius(ring) * unit
            let disc = discs[ring]
            disc.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            disc.position = middle
            disc.cornerRadius = radius
            disc.shadowOffset = CGSize(width: unit * 0.063, height: unit * 0.083)
            disc.shadowRadius = unit * 0.11
            disc.shadowPath = CGPath(ellipseIn: disc.bounds, transform: nil)
            let path = UIBezierPath(arcCenter: middle, radius: radius - Self.inset * unit, startAngle: -.pi / 2,
                                    endAngle: 1.5 * .pi, clockwise: true).cgPath
            for layer in [beds[ring], arcs[ring]] {
                layer.frame = CGRect(origin: .zero, size: square.size)
                layer.path = path
                layer.lineWidth = Self.width * unit
            }
        }
    }

    func show(_ frame: SacredSendScene.Frame) {
        for (ring, arc) in frame.arcs.enumerated() {
            let layer = arcs[ring]
            let span = CGFloat(min(1, arc.span))
            layer.isHidden = span <= 0.001
            // An arc that runs past the top is turned instead of split in two.
            layer.strokeStart = 0
            layer.strokeEnd = span
            let turned = CGFloat(arc.head) - span
            layer.transform = CATransform3DMakeRotation(turned * 2 * .pi, 0, 0, 1)
            let open = arc.bead > 0 && span < 1
            let color = frame.drained > 0.5 ? UIColor(litHex: 0xA39E9A)
                : (open && frame.checking > 0.5 ? UIColor(litHex: 0x8A5A0C) : Lit.lacquerRed)
            layer.strokeColor = color.cgColor
        }
    }
}

/// The disc of cut red glass a succeeded token turns over to. Drawn once per size.
enum SacredSendGlass {
    private static let cache = NSCache<NSString, UIImage>()

    static func image(diameter: CGFloat, scale: CGFloat = UIScreen.main.scale) -> UIImage {
        let side = max(2, diameter)
        let key = "\(Int((side * 10).rounded()))@\(scale)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let canvas = context.cgContext
            let space = CGColorSpaceCreateDeviceRGB()
            let disc = CGRect(origin: .zero, size: size)
            func fill(_ colors: [UIColor], _ locations: [CGFloat], from a: CGPoint, to b: CGPoint) {
                guard let gradient = CGGradient(colorsSpace: space, colors: colors.map(\.cgColor) as CFArray,
                                                locations: locations) else { return }
                canvas.drawLinearGradient(gradient, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            let near = CGPoint(x: side * 0.2, y: side * 0.1), far = CGPoint(x: side * 0.8, y: side * 0.9)
            // The bevel: lit on the lamp's side, dark on the other.
            canvas.saveGState()
            canvas.addEllipse(in: disc)
            canvas.clip()
            fill([UIColor(litHex: 0xF6696B), UIColor(litHex: 0xD21F2A), UIColor(litHex: 0x8E121B)], [0, 0.45, 1], from: near, to: far)
            canvas.restoreGState()
            // The flat face.
            canvas.saveGState()
            canvas.addEllipse(in: disc.insetBy(dx: side * 0.055, dy: side * 0.055))
            canvas.clip()
            fill([UIColor(litHex: 0xF23038), UIColor(litHex: 0xDA2530), UIColor(litHex: 0xB81A25)], [0, 0.55, 1], from: near, to: far)
            // Light pooled inside the far rim, and a soft streak across the near side.
            if let pool = CGGradient(colorsSpace: space, colors: [UIColor(litHex: 0xFF5A4E).withAlphaComponent(0.55).cgColor,
                                                                   UIColor(litHex: 0xFF5A4E).withAlphaComponent(0).cgColor] as CFArray,
                                     locations: [0, 1]) {
                let at = CGPoint(x: side * 0.70, y: side * 0.78)
                canvas.drawRadialGradient(pool, startCenter: at, startRadius: 0, endCenter: at, endRadius: side * 0.36, options: [])
            }
            canvas.restoreGState()
            // The cut's upper edge takes the lamp as a hard line.
            canvas.setLineCap(.round)
            canvas.setLineWidth(max(0.75, side * 0.012))
            canvas.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
            canvas.addArc(center: CGPoint(x: side / 2, y: side / 2), radius: side * 0.445, startAngle: .pi * 1.02,
                          endAngle: .pi * 1.58, clockwise: false)
            canvas.strokePath()
        }
        cache.setObject(image, forKey: key)
        return image
    }
}
