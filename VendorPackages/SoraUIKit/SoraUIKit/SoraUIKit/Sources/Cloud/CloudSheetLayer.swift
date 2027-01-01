import Metal
import QuartzCore
import UIKit
import simd

/// The sheet of grains as `PearlChartView` wears it over its rings. It keeps the grains for the size and the pieces it was
/// last given, and draws them into the chart's own pass: same frame, same lean, same lamp.
final class CloudSheetLayer {
    /// Seconds until every grain lies in its place.
    static let gathering: CFTimeInterval = 1.9
    /// Room round what is seen, so the mark can move with the tilt without the grains being laid out anew.
    private static let margin: CGFloat = 40

    private var pipeline: CloudPipeline?
    private var grains: MTLBuffer?
    private var area: CGRect = .null
    private var pieces: [CloudSheet.Piece] = []
    private(set) var count = 0
    /// How far the grains have come, 0...1, and the waves' clock.
    private(set) var come: CGFloat = 1
    private(set) var clock: CFTimeInterval = 0
    private var isGathering = false

    /// Calls back once the shaders are there, unless they already are.
    init(onArrival: @escaping () -> Void) {
        CloudPipeline.request { [weak self] in
            self?.pipeline = $0
            onArrival()
        }
    }

    var isReady: Bool { pipeline != nil }
    /// The grains are on their way to their places.
    var isMoving: Bool { isReady && isGathering }

    func gather() {
        come = 0
        isGathering = true
    }

    func settle() {
        come = 1
        isGathering = false
    }

    /// `waves` says whether the sheet swells; without that it lies still in the shape it has.
    func advance(_ dt: CFTimeInterval, waves: Bool) {
        if waves { clock = (clock + dt).truncatingRemainder(dividingBy: CFTimeInterval(CloudSheet.clock)) }
        guard isMoving else { return }
        come = min(come + CGFloat(dt / Self.gathering), 1)
        if come == 1 { isGathering = false }
    }

    /// Lays the grains out for a chart of this size, if they do not already lie so.
    private func lay(size: CGSize, mark: CGPoint, chart: PearlChartUniforms, with pipeline: CloudPipeline) {
        let seen = CGRect(x: -mark.x, y: -mark.y, width: size.width, height: size.height)
        let wanted = (0 ..< Int(chart.info.x)).map {
            CloudSheet.Piece(start: chart.groupArcs[$0].x, sweep: chart.groupArcs[$0].y, ink: chart.groupInks[$0])
        }
        // A size that shrank leaves grains out of sight; one twice as large as needed is laid out anew.
        let fits = area.contains(seen) && area.width <= seen.width + 4 * Self.margin && area.height <= seen.height + 4 * Self.margin
        guard !fits || wanted != pieces else { return }
        area = fits ? area : seen.insetBy(dx: -Self.margin, dy: -Self.margin)
        pieces = wanted
        let laid = CloudSheet.grains(in: area, pieces: wanted)
        count = laid.count
        grains = pipeline.buffer(laid)
    }

    /// `quiet`: down to here, from the view's top, the grains stand back.
    func draw(over chart: PearlChartUniforms, size: CGSize, mark: CGPoint, quiet: CGFloat, in encoder: MTLRenderCommandEncoder) {
        guard let pipeline else { return }
        lay(size: size, mark: mark, chart: chart, with: pipeline)
        guard let grains, come > 0 else { return }
        var sheet = CloudSheetUniforms()
        sheet.view = SIMD4(chart.view.x, chart.view.y, chart.view.z, CloudSheet.eye)
        sheet.center = SIMD4(chart.center.x, chart.center.y, chart.center.w, Float(clock))
        sheet.pose = chart.pose
        let shown = pieces.indices.map { (strength: chart.groupArcs[$0].z, lift: chart.groupArcs[$0].w) }
        let choice = 1 - (shown.map(\.strength).min() ?? 1)
        sheet.state = SIMD4(Float(come), chart.state.z, choice, Float(quiet))
        sheet.ripples = chart.ripples
        sheet.swell = SIMD4(CloudSheet.height, CloudSheet.length, chart.state.w, chart.state.y)
        // All that belongs to a chosen network stands up, as the chosen token does.
        for (index, piece) in shown.enumerated() {
            sheet.pieces[index] = SIMD4(piece.strength, max(piece.lift, choice * piece.strength), 0, 0)
        }
        let packed = sheet.packed
        pipeline.draw(.sheetShadow, grains, uniforms: packed, in: encoder)
        pipeline.draw(.sheet, grains, uniforms: packed, in: encoder)
    }
}
