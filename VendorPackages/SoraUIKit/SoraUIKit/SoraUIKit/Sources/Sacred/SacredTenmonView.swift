import Metal
import QuartzCore
import UIKit
import simd

/// Something that plays the launch flight: to a stop, then on once the wallet is ready.
/// A launch scene the splash can play: the traced one or the plain one.
public protocol SacredFlight: AnyObject {
    /// Plays up to where it waits. `completion` runs when it has come to rest there.
    func playIntro(completion: @escaping () -> Void)
    /// Goes on from where it waits. `completion` runs on arrival.
    func playOutro(completion: @escaping () -> Void)
    /// Stops where it waits with nothing moving; a pending completion is dropped.
    func rest()
    /// Shows where it ends, with nothing played.
    func showArrival()
}

extension SacredRingsView: SacredFlight {}

/// The launch scene's shader, built once for the process and off the main thread.
public final class SacredTenmonPipeline {
    public static let shared = SacredTenmonPipeline()

    let device: MTLDevice?
    let queue: MTLCommandQueue?
    private let lock = NSLock()
    private var built: MTLRenderPipelineState?
    private var failed = false
    private var started = false
    private var waiters: [(Bool) -> Void] = []

    private init() {
        device = MTLCreateSystemDefaultDevice()
        queue = device?.makeCommandQueue()
    }

    /// False on a machine with no GPU to draw with, or once the shader has failed to build.
    public var isAvailable: Bool {
        guard device != nil, queue != nil else { return false }
        lock.lock()
        defer { lock.unlock() }
        return !failed
    }

    public var isReady: Bool { state != nil }

    var state: MTLRenderPipelineState? {
        lock.lock()
        defer { lock.unlock() }
        return built
    }

    /// Starts building. Calling it again does nothing.
    public func prepare() {
        lock.lock()
        let begin = !started
        started = true
        lock.unlock()
        guard begin, let device else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            var result: MTLRenderPipelineState?
            if let library = try? device.makeLibrary(source: SacredTenmonShader.source, options: nil) {
                let descriptor = MTLRenderPipelineDescriptor()
                descriptor.vertexFunction = library.makeFunction(name: "tenmonVertex")
                descriptor.fragmentFunction = library.makeFunction(name: "tenmonFragment")
                descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
                result = try? device.makeRenderPipelineState(descriptor: descriptor)
            }
            self.lock.lock()
            self.built = result
            self.failed = result == nil
            let waiting = self.waiters
            self.waiters = []
            self.lock.unlock()
            DispatchQueue.main.async { waiting.forEach { $0(result != nil) } }
        }
    }

    /// Answers once, on the main thread: at once if the shader is built, when it is, or with `false`
    /// after `limit`. Call it on the main thread.
    public func whenReady(within limit: TimeInterval, _ block: @escaping (Bool) -> Void) {
        prepare()
        var answered = false
        let answer: (Bool) -> Void = { ready in
            guard !answered else { return }
            answered = true
            block(ready)
        }
        lock.lock()
        if built != nil {
            lock.unlock()
            answer(true)
            return
        }
        if failed || device == nil {
            lock.unlock()
            answer(false)
            return
        }
        waiters.append(answer)
        lock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + limit) { answer(false) }
    }
}

/// Plays the launch scene (`SacredTenmonScene`, drawn by `SacredTenmonShader`): the mark comes down onto
/// the page, rings of mother of pearl spread out from under it, and it flies to where the next screen
/// shows it. The shell's colours and the shadows answer the phone's tilt.
///
/// Frames are drawn on a thread of their own, so the scene keeps its pace while the main thread starts
/// the wallet, and each phase ends on the clock whether or not a frame was drawn.
public final class SacredTenmonView: UIView, SacredFlight, LitLightListener {
    /// Tests turn the scene off to time the splash on the plain scene.
    public static var isEnabled = true
    /// Whether this device and its settings fly the scene: a GPU, and the full motion tier.
    /// The motion policy is asked first, so a phone that will not draw it never opens the GPU for it.
    public static var canFly: Bool {
        isEnabled && FxPolicy.current.litMotion && SacredTenmonPipeline.shared.isAvailable
    }

    public enum Phase: Equatable {
        case idle
        case intro
        case holding
        case outro
        case arrived
    }

    public private(set) var phase: Phase = .idle
    /// Where the mark lands. Unset, it lands where a PIN screen shows its emblem.
    public var landing: SacredEmblemLayout.Placement? { didSet { rebuildScene() } }
    public private(set) var placement: SacredEmblemLayout.Placement?
    /// The page the rings sink into.
    public var page: UIColor = Lit.page { didSet { backgroundColor = page; rebuildScene() } }
    /// Whether the mark stays when the rest has given way to the page.
    public var keepsMark = true { didSet { rebuildScene() } }

    private let renderLayer = CAMetalLayer()
    private let lock = NSLock()
    // Everything below is shared with the drawing thread, under the lock.
    private var scene: SacredTenmonScene?
    private var part: SacredTenmonScene.Phase = .intro
    private var partStart: CFTimeInterval = 0
    private var partDuration: CFTimeInterval = 1
    private var holdStart: CFTimeInterval = 0
    private var waitedAtOutro: Float = 0
    private var tilt = SIMD2<Float>(0, 0)
    private var firstDraw: CFTimeInterval = 0
    private var wantsFrames = false
    private var drawsOnce = false
    private var threadRunning = false
    private var drawn = 0
    private var completed = 0
    private var lastFrameFailed = false
    /// Frames in a row that could not even be handed to the GPU (no drawable, no command buffer).
    private var unsentFrames = 0
    /// That many in a row (about three seconds when the layer has no drawable to give) and the scene is
    /// not reaching the screen, however well it drew before.
    static let unsentFramesBeforeFailing = 3
    private var slowFrames = 0
    // Main thread only.
    private var pixelsPerPoint: CGFloat = min(UIScreen.main.scale, 2) * 0.75
    private var clock = 0
    private var laidOutSize: CGSize?

    /// Frames handed to the GPU so far.
    public var framesDrawn: Int {
        lock.lock()
        defer { lock.unlock() }
        return drawn
    }

    /// Frames the GPU has finished without an error: what has really reached the screen.
    public var framesCompleted: Int {
        lock.lock()
        defer { lock.unlock() }
        return completed
    }

    /// Whether the scene is reaching the screen: the GPU has finished a frame, it did not fail the last
    /// one it was given, and frames are still being handed to it. A GPU that drew at first and fails
    /// later, or a layer that stops giving drawables, is noticed too, so the splash can ask again before
    /// the mark flies off.
    public var isReachingTheScreen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return completed > 0 && !lastFrameFailed
    }

    /// A frame could not be handed to the GPU. Called from the drawing thread.
    func frameNotSent() {
        lock.lock()
        unsentFrames += 1
        if unsentFrames >= Self.unsentFramesBeforeFailing { lastFrameFailed = true }
        lock.unlock()
    }

    /// A frame came back from the GPU, finished or failed. Called from the command buffer's handler.
    func frameFinished(withoutError: Bool, gpuSeconds: CFTimeInterval) {
        lock.lock()
        if withoutError { completed += 1 }
        lastFrameFailed = !withoutError
        lock.unlock()
        if withoutError { note(gpuSeconds: gpuSeconds) }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = page
        renderLayer.device = SacredTenmonPipeline.shared.device
        renderLayer.pixelFormat = .bgra8Unorm
        renderLayer.framebufferOnly = true
        renderLayer.isOpaque = true
        layer.addSublayer(renderLayer)
        SacredTenmonPipeline.shared.prepare()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(pause), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    deinit {
        lock.lock()
        wantsFrames = false
        lock.unlock()
    }

    // MARK: The phone's tilt

    public var isLitOnScreen: Bool { window != nil && !isHidden }

    public func lightDidMove(x: CGFloat, y: CGFloat) {
        lock.lock()
        tilt = SIMD2(Float(x), Float(y))
        lock.unlock()
        // A scene at rest drew its one frame; it draws another for the new light.
        if phase == .holding { redrawIfResting() }
    }

    /// The tilt is read only while the scene is on screen: a scene that was made but never shown
    /// (its shader came too late) starts no sensor.
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        let rig = LitLightRig.shared
        guard window != nil else {
            rig.remove(self)
            return
        }
        rig.add(self)
        lock.lock()
        tilt = SIMD2(Float(rig.x), Float(rig.y))
        lock.unlock()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        renderLayer.frame = bounds
        CATransaction.commit()
        let resized = laidOutSize != bounds.size
        laidOutSize = bounds.size
        rebuildScene()
        // A scene at rest drew its one frame for the old size. When the window is resized under it
        // (a phone folded or unfolded mid-launch), that frame is drawn again for the new one.
        if resized, phase == .holding || phase == .arrived { redrawIfResting() }
    }

    private func redrawIfResting() {
        lock.lock()
        let resting = !wantsFrames
        lock.unlock()
        if resting { drawOnce() }
    }

    private func rebuildScene() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = pixelsPerPoint
        let pixels = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        // Only when it changes: setting it again would throw away the frame the layer is showing.
        if renderLayer.drawableSize != pixels { renderLayer.drawableSize = pixels }
        let place = landing ?? SacredEmblemLayout.pinPlacement(bounds: bounds, safeArea: safeAreaInsets)
            ?? SacredEmblemLayout.fallback(bounds: bounds, safeArea: safeAreaInsets)
        placement = place
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        page.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let next = SacredTenmonScene(
            size: SIMD2(Float(pixels.width), Float(pixels.height)), pixelsPerPoint: Float(scale),
            landing: SIMD2(Float(place.centre.x * scale), Float(place.centre.y * scale)),
            landingRadius: Float(place.planetRadius * scale),
            page: SIMD3(Float(red), Float(green), Float(blue)), keepsMark: keepsMark)
        lock.lock()
        scene = next
        lock.unlock()
    }

    // MARK: Phases

    public func playIntro(completion: @escaping () -> Void) {
        layoutIfNeeded()
        phase = .intro
        let now = CACurrentMediaTime()
        lock.lock()
        part = .intro
        partStart = now
        partDuration = SacredTenmonScene.introDuration
        drawsOnce = false
        lock.unlock()
        startDrawing()
        after(SacredTenmonScene.introDuration) { [weak self] in
            guard let self else { return }
            self.phase = .holding
            self.lock.lock()
            self.part = .hold
            self.holdStart = CACurrentMediaTime()
            self.lock.unlock()
            completion()
        }
    }

    public func playOutro(completion: @escaping () -> Void) {
        layoutIfNeeded()
        phase = .outro
        let now = CACurrentMediaTime()
        lock.lock()
        waitedAtOutro = part == .hold && !drawsOnce ? Float(now - holdStart) : 0
        part = .outro
        partStart = now
        partDuration = SacredTenmonScene.outroDuration
        drawsOnce = false
        lock.unlock()
        startDrawing()
        after(SacredTenmonScene.outroDuration) { [weak self] in
            guard let self else { return }
            self.phase = .arrived
            // One last frame at the very end of the way, then nothing more is drawn.
            self.drawOnce()
            completion()
        }
    }

    public func rest() {
        clock += 1
        layoutIfNeeded()
        phase = .holding
        lock.lock()
        part = .hold
        holdStart = CACurrentMediaTime()
        lock.unlock()
        drawOnce()
    }

    public func showArrival() {
        clock += 1
        layoutIfNeeded()
        phase = .arrived
        lock.lock()
        part = .outro
        partStart = CACurrentMediaTime() - SacredTenmonScene.outroDuration
        partDuration = SacredTenmonScene.outroDuration
        waitedAtOutro = 0
        lock.unlock()
        drawOnce()
    }

    private func after(_ delay: TimeInterval, _ block: @escaping () -> Void) {
        clock += 1
        let mine = clock
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.clock == mine else { return }
            block()
        }
    }

    // MARK: Drawing

    private func drawOnce() {
        lock.lock()
        drawsOnce = true
        lock.unlock()
        startDrawing()
    }

    private func startDrawing() {
        guard UIApplication.shared.applicationState != .background else { return }
        lock.lock()
        wantsFrames = true
        let spawn = !threadRunning
        threadRunning = true
        lock.unlock()
        guard spawn else { return }
        let box = WeakView(self)
        let thread = Thread { SacredTenmonView.run(box) }
        thread.name = "sacred-tenmon"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    @objc private func pause() {
        lock.lock()
        wantsFrames = false
        lock.unlock()
    }

    @objc private func resume() {
        switch phase {
        case .intro, .outro: startDrawing()
        case .holding, .arrived: drawOnce()
        case .idle: break
        }
    }

    private final class WeakView {
        weak var view: SacredTenmonView?
        init(_ view: SacredTenmonView) { self.view = view }
    }

    private static func run(_ box: WeakView) {
        var next = CACurrentMediaTime()
        while true {
            let goesOn: Bool = autoreleasepool {
                guard let view = box.view else { return false }
                return view.drawFrame()
            }
            guard goesOn else { return }
            // Sixty frames a second at most, whatever the screen can show.
            next = max(next + 1.0 / 60.0, CACurrentMediaTime() + 0.002)
            Thread.sleep(forTimeInterval: max(0.001, next - CACurrentMediaTime()))
        }
    }

    /// On the drawing thread. Returns false when the thread should end.
    private func drawFrame() -> Bool {
        let pipeline = SacredTenmonPipeline.shared
        lock.lock()
        guard wantsFrames else {
            threadRunning = false
            lock.unlock()
            return false
        }
        guard let scene, let state = pipeline.state, let queue = pipeline.queue else {
            // Not laid out, or the shader is still building: look again next frame.
            lock.unlock()
            return true
        }
        let now = CACurrentMediaTime()
        if firstDraw == 0 { firstDraw = now }
        let part = self.part
        let progress = Float(min(1, max(0, (now - partStart) / max(0.001, partDuration))))
        // The pulse runs on while the mark flies off, so nothing jumps when the wait ends.
        let waited: Float
        switch part {
        case .intro: waited = 0
        case .hold: waited = drawsOnce ? 0 : Float(now - holdStart)
        case .outro: waited = waitedAtOutro + Float(now - partStart)
        }
        let once = drawsOnce
        let seconds = Float(now - firstDraw)
        let held = tilt
        lock.unlock()

        var uniforms = scene.uniforms(part, progress: progress, clock: seconds, waited: waited, tilt: held)
        guard let drawable = renderLayer.nextDrawable(), let buffer = queue.makeCommandBuffer() else {
            frameNotSent()
            return true
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else {
            frameNotSent()
            return true
        }
        encoder.setRenderPipelineState(state)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SacredTenmonUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.addCompletedHandler { [weak self] finished in
            self?.frameFinished(withoutError: finished.status == .completed && finished.error == nil,
                                gpuSeconds: finished.gpuEndTime - finished.gpuStartTime)
        }
        buffer.present(drawable)
        buffer.commit()

        lock.lock()
        drawn += 1
        unsentFrames = 0
        if once, drawsOnce {
            wantsFrames = false
            threadRunning = false
            lock.unlock()
            return false
        }
        lock.unlock()
        return true
    }

    /// A GPU that cannot keep sixty frames gets fewer pixels to fill: one per point.
    private func note(gpuSeconds: CFTimeInterval) {
        guard gpuSeconds > 0.014 else { return }
        lock.lock()
        slowFrames += 1
        let lower = slowFrames == 6
        lock.unlock()
        guard lower else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pixelsPerPoint > 1 else { return }
            self.pixelsPerPoint = 1
            self.rebuildScene()
        }
    }
}
