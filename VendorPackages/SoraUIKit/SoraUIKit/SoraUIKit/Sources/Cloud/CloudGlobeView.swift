import Metal
import UIKit
import simd

/// A ball of grains that can be turned.
public final class CloudGlobeView: CloudView, LitLightListener {
    /// The ball's centre in the view, and its radius.
    public var middle: CGPoint = .zero { didSet { if middle != oldValue { setNeedsFrame() } } }
    public private(set) var radius: CGFloat = 0
    /// How the phone leans, -1...1 on both axes.
    public var tilt: CGPoint = .zero { didSet { if tilt != oldValue { setNeedsFrame() } } }
    public var isDarkPage = false { didSet { if isDarkPage != oldValue { setNeedsFrame() } } }
    /// How fast it goes round by itself, in radians a second.
    public var drift: CGFloat = 0

    static let gathering: CFTimeInterval = 1.5
    /// What stands on the ball stands this far above it.
    static let above: Float = 6

    private var parts: [CloudGlobe.Part] = []
    private var amount = 0
    private var ball: MTLBuffer?
    private var come: CGFloat = 1
    private var isGathering = false
    private var turned: CGFloat = 0

    public override init(frame: CGRect) {
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: What it shows

    /// Divides the ball among its parts. `grains`: how many cover it.
    public func set(parts newParts: [CloudGlobe.Part], radius newRadius: CGFloat, grains: Int) {
        let limited = Array(newParts.prefix(CloudGlobeUniforms.partLimit))
        guard limited != parts || newRadius != radius || grains != amount else { return }
        parts = limited
        radius = newRadius
        amount = grains
        ball = nil
        setNeedsFrame()
    }

    /// The grains come in from far out and close into the ball.
    public func gather() {
        guard LitMotion.allowed else { return }
        come = 0
        isGathering = true
        setNeedsFrame()
    }

    private var yaw: CGFloat { turned - tilt.x * 0.30 }
    private var pitch: CGFloat { -0.18 + tilt.y * 0.16 }

    /// Where a place on the ball is drawn: its point in the view, how much larger than at the ball's middle, and how near
    /// it is, from -1 at the back to 1 in front.
    func place(of direction: SIMD3<Float>) -> (at: CGPoint, scale: CGFloat, near: CGFloat) {
        let point = CloudGlobe.turned(direction * (Float(radius) + Self.above), yaw: Float(yaw), pitch: Float(pitch))
        let drawn = CloudGlobe.drawn(point)
        return (CGPoint(x: middle.x + drawn.at.x, y: middle.y + drawn.at.y), drawn.scale,
                CGFloat(point.z) / (radius + CGFloat(Self.above)))
    }

    // MARK: The light

    /// Follows the light rig by itself; whoever sets `tilt` does not need it.
    public func followLight() { LitLightRig.shared.add(self) }
    public func lightDidMove(x: CGFloat, y: CGFloat) { tilt = CGPoint(x: -x, y: -y) }
    public var isLitOnScreen: Bool { window != nil && LitStage.isShown(layer) }

    // MARK: Frames

    override var isSettling: Bool { isGathering }
    override var isAlive: Bool { drift != 0 && FxPolicy.current.litMotion }

    override func advance(_ dt: CFTimeInterval) {
        let step = CGFloat(dt)
        if isAlive { turned += drift * step }
        if isGathering {
            come = min(come + step / CGFloat(Self.gathering), 1)
            if come == 1 { isGathering = false }
        }
    }

    override func draw(with pipeline: CloudPipeline, in encoder: MTLRenderCommandEncoder, scale: CGFloat) {
        guard radius > 0, !parts.isEmpty else { return }
        if ball == nil { ball = pipeline.buffer(CloudGlobe.grains(count: amount, radius: Float(radius), parts: parts)) }
        guard let ball else { return }
        var globe = CloudGlobeUniforms()
        globe.view = SIMD4(Float(bounds.width), Float(bounds.height), Float(scale), CloudGlobe.eyeDistance)
        globe.center = SIMD4(Float(middle.x), Float(middle.y), isDarkPage ? 1 : 0, -1)
        globe.turn = SIMD4(Float(yaw), Float(pitch), 0, Float(radius))
        globe.pose = SIMD4(0, 0, Float(tilt.x * PearlChartGeometry.lamp), Float(tilt.y * PearlChartGeometry.lamp))
        globe.state = SIMD4(Float(come), 0, 0.16, 0)
        pipeline.draw(.globe, ball, uniforms: globe.packed, in: encoder)
        globe.center.w = 1
        pipeline.draw(.globe, ball, uniforms: globe.packed, in: encoder)
    }

    /// A colour as the shaders take it.
    public static func ink(_ color: UIColor) -> SIMD3<Float> {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD3(Float(r), Float(g), Float(b))
    }
}
