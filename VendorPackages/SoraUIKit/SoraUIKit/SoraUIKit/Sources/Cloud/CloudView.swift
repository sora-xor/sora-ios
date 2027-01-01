import Metal
import QuartzCore
import UIKit
import simd

/// The clouds' compiled shaders, one set for the whole app, built off the main thread.
final class CloudPipeline {
    enum Kind: String, CaseIterable {
        case sheet = "sheetVertex"
        case sheetShadow = "sheetShadowVertex"
        case globe = "globeVertex"
        case curtain = "curtainVertex"
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private let states: [Kind: MTLRenderPipelineState]

    private enum Status {
        case idle
        case building
        case ready(CloudPipeline)
        case failed
    }

    private static var status = Status.idle
    private static var waiting: [(CloudPipeline?) -> Void] = []

    /// Main thread only, and calls back on it: at once if the shaders are already built, nil if they cannot be.
    static func request(_ completion: @escaping (CloudPipeline?) -> Void) {
        switch status {
        case let .ready(pipeline): completion(pipeline)
        case .failed: completion(nil)
        case .building: waiting.append(completion)
        case .idle:
            status = .building
            waiting.append(completion)
            DispatchQueue.global(qos: .userInitiated).async {
                let pipeline = CloudPipeline()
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
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: CloudShader.source, options: nil) else { return nil }
        var states: [Kind: MTLRenderPipelineState] = [:]
        for kind in Kind.allCases {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: kind.rawValue)
            descriptor.fragmentFunction = library.makeFunction(name: kind == .sheetShadow ? "shadowFragment" : "beadFragment")
            guard let target = descriptor.colorAttachments[0] else { return nil }
            target.pixelFormat = .bgra8Unorm
            target.isBlendingEnabled = true
            target.sourceRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let state = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
            states[kind] = state
        }
        self.device = device
        self.queue = queue
        self.states = states
    }

    func buffer(_ grains: [CloudGrain]) -> MTLBuffer? {
        guard !grains.isEmpty else { return nil }
        return device.makeBuffer(bytes: grains, length: MemoryLayout<CloudGrain>.stride * grains.count, options: .storageModeShared)
    }

    func draw(_ kind: Kind, _ grains: MTLBuffer, uniforms: [SIMD4<Float>], in encoder: MTLRenderCommandEncoder) {
        guard let state = states[kind] else { return }
        encoder.setRenderPipelineState(state)
        encoder.setVertexBuffer(grains, offset: 0, index: 0)
        encoder.setVertexBytes(uniforms, length: MemoryLayout<SIMD4<Float>>.stride * uniforms.count, index: 1)
        encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: grains.length / MemoryLayout<CloudGrain>.stride)
    }
}

/// A Metal view that draws only while something in it moves and it can be seen. What it shows is up to its subclasses.
public class CloudView: UIView {
    public override class var layerClass: AnyClass { CAMetalLayer.self }

    private(set) var pipeline: CloudPipeline?
    /// False if this device cannot draw clouds: whoever shows one keeps to plain drawing.
    public private(set) var isAvailable = false
    public var onUnavailable: (() -> Void)?

    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var needsFrame = true
    private var cadence = 0
    private var isInBackground = false
    private var hiddenCheck: Timer?
    private var observers: [NSObjectProtocol] = []
    private let inFlight = LitFrameCount()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        isOpaque = false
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
            center.addObserver(forName: LitStage.didChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.setNeedsFrame() },
            center.addObserver(forName: UIWindow.didBecomeVisibleNotification, object: nil, queue: .main) { [weak self] _ in self?.setNeedsFrame() },
            center.addObserver(forName: .neonFxChanged, object: nil, queue: .main) { [weak self] _ in self?.setNeedsFrame() }
        ]
        guard let metal = layer as? CAMetalLayer, let device = MTLCreateSystemDefaultDevice() else { return }
        metal.device = device
        metal.pixelFormat = .bgra8Unorm
        metal.isOpaque = false
        metal.framebufferOnly = true
        metal.maximumDrawableCount = 3
        isAvailable = true
        CloudPipeline.request { [weak self] pipeline in self?.arrived(pipeline) }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        hiddenCheck?.invalidate()
        link?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    /// Builds the shaders ahead of the first cloud. Call it from the main thread, early at launch.
    public static func preload() { CloudPipeline.request { _ in } }

    private func arrived(_ built: CloudPipeline?) {
        pipeline = built
        isAvailable = built != nil
        if built == nil { onUnavailable?() } else { pipelineDidArrive() }
        setNeedsFrame()
    }

    // MARK: For subclasses

    func pipelineDidArrive() {}
    /// Moves everything on by `dt` seconds.
    func advance(_ dt: CFTimeInterval) {}
    /// Something moves once and then rests: sixty frames a second until it does.
    var isSettling: Bool { false }
    /// Something goes on by itself: thirty frames a second.
    var isAlive: Bool { false }
    func draw(with pipeline: CloudPipeline, in encoder: MTLRenderCommandEncoder, scale: CGFloat) {}

    // MARK: The frame loop

    func setNeedsFrame() {
        needsFrame = true
        updateLink()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsFrame()
    }

    public override var isHidden: Bool { didSet { if isHidden != oldValue { setNeedsFrame() } } }

    public override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsFrame()
    }

    private var isShown: Bool { window != nil && !isInBackground && LitStage.isShown(layer) }

    private func updateLink() {
        let shown = isShown
        // Hidden but in a window: whoever hides it may show it again without telling anyone.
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
        guard pipeline != nil, shown, needsFrame || isSettling || isAlive else {
            link?.invalidate()
            link = nil
            return
        }
        if link == nil {
            lastTick = CACurrentMediaTime()
            let target = LitLinkTarget { [weak self] in self?.tick() }
            let created = CADisplayLink(target: target, selector: #selector(LitLinkTarget.tick))
            created.add(to: .main, forMode: .common)
            link = created
            cadence = 0
        }
        let wanted = needsFrame || isSettling ? 60 : 30
        if wanted != cadence {
            cadence = wanted
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: Float(wanted) / 2, maximum: Float(wanted), preferred: Float(wanted))
        }
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.1)
        lastTick = now
        // Frames still on the GPU: a later tick draws, and the main thread does not wait.
        guard inFlight.value < 2 else { return }
        needsFrame = false
        advance(dt)
        render()
        updateLink()
    }

    private func render() {
        guard let metal = layer as? CAMetalLayer, let pipeline, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.screen.scale ?? max(traitCollection.displayScale, 1)
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        metal.contentsScale = scale
        if metal.drawableSize != size { metal.drawableSize = size }
        guard let drawable = metal.nextDrawable(), let buffer = pipeline.queue.makeCommandBuffer() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        draw(with: pipeline, in: encoder, scale: scale)
        encoder.endEncoding()
        inFlight.add(1)
        buffer.addCompletedHandler { [inFlight] _ in inFlight.add(-1) }
        buffer.present(drawable)
        buffer.commit()
    }
}
