import Metal
import UIKit
import simd

/// Strings of grains that hang from a chart's line: they drop as the line is drawn, swing when the phone turns and part
/// under a finger. At rest nothing is drawn.
final class CloudCurtainView: CloudView, LitLightListener {
    /// When the last grain has come to rest.
    static let dropping: CFTimeInterval = 2.4

    private let ink: SIMD3<Float>
    private var heights: [CGFloat] = []
    private var area: CGRect = .zero
    private var strings: MTLBuffer?
    private var laid: CGSize = .zero
    private var since: CFTimeInterval = CloudCurtainView.dropping
    private var finger: CGFloat?
    private var held: CGFloat = 0
    private var heldAt: CGFloat = 0
    private var tilt: CGPoint = .zero { didSet { if tilt != oldValue { setNeedsFrame() } } }

    init(color: UIColor) {
        ink = CloudGlobeView.ink(color)
        super.init(frame: .zero)
        LitLightRig.shared.add(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The line they hang from: its heights at evenly spaced places, 0 at the bottom of `area` and 1 at its top.
    func hang(from newHeights: [CGFloat], in newArea: CGRect) {
        guard newHeights != heights || newArea != area else { return }
        heights = newHeights
        area = newArea
        setNeedsFrame()
    }

    /// Lets them drop, from the moment the line begins to be drawn.
    func drop() {
        guard LitMotion.allowed else { return }
        since = 0
        setNeedsFrame()
    }

    func settle() {
        guard since < Self.dropping else { return }
        since = Self.dropping
        setNeedsFrame()
    }

    /// The place along the line under the finger, 0...1, or nil once it is lifted.
    func part(at x: CGFloat?) {
        guard finger != x else { return }
        finger = x
        if let x { heldAt = x }
        if !LitMotion.allowed { held = x == nil ? 0 : 1 }
        setNeedsFrame()
    }

    func lightDidMove(x: CGFloat, y: CGFloat) { tilt = CGPoint(x: x, y: y) }
    var isLitOnScreen: Bool { window != nil && LitStage.isShown(layer) }

    private var wanted: CGFloat { finger == nil ? 0 : 1 }
    override var isSettling: Bool { !heights.isEmpty && (since < Self.dropping || abs(held - wanted) > 0.004) }

    override func advance(_ dt: CFTimeInterval) {
        since = min(since + dt, Self.dropping)
        held += (wanted - held) * min(CGFloat(dt) * 14, 1)
        if abs(held - wanted) <= 0.004 { held = wanted }
    }

    override func draw(with pipeline: CloudPipeline, in encoder: MTLRenderCommandEncoder, scale: CGFloat) {
        guard heights.count == CloudCurtainUniforms.places, area.width > 0, area.height > 0 else { return }
        if strings == nil || laid != bounds.size {
            laid = bounds.size
            strings = pipeline.buffer(CloudCurtain.grains(width: area.width, height: bounds.height))
        }
        guard let strings else { return }
        var curtain = CloudCurtainUniforms()
        curtain.view = SIMD4(Float(bounds.width), Float(bounds.height), Float(scale), 0)
        curtain.area = SIMD4(Float(area.minX), Float(area.minY), Float(area.width), Float(area.height))
        curtain.pose = SIMD4(Float(tilt.x) * 0.5, Float(tilt.y) * 0.5, Float(tilt.x * PearlChartGeometry.lamp), Float(tilt.y * PearlChartGeometry.lamp))
        curtain.state = SIMD4(Float(LitChartMotion.drawing), Float(since), Float(heldAt), Float(held))
        curtain.ink = SIMD4(ink, 0)
        for (index, height) in heights.enumerated() { curtain.heights[index / 4][index % 4] = Float(height) }
        pipeline.draw(.curtain, strings, uniforms: curtain.packed, in: encoder)
    }
}
