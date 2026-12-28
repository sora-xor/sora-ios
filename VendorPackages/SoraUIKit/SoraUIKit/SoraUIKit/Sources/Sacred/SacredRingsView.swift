import UIKit

/// Plays the launch scene with plain layers: what a phone saving power, or one whose shader is not built
/// in time, shows instead of the traced scene (`SacredTenmonView`). The same mark, rings and times, in
/// plain pearl white: without the shell's colours and without the tilt.
///
/// Each phase is worked out ahead and handed to Core Animation as keyframes, so it keeps its pace while
/// the main thread is busy starting the wallet. The phase always ends on the clock, whether or not a frame
/// was drawn.
public final class SacredRingsView: UIView {
    public enum Phase: Equatable {
        case idle
        case intro
        /// The rings lie spread under the mark, and a pulse runs out through them while the wallet gets ready.
        case holding
        case outro
        case arrived
    }

    public private(set) var phase: Phase = .idle
    /// Where the mark lands. Unset, it lands where a PIN screen shows its emblem.
    public var landing: SacredEmblemLayout.Placement? { didSet { placement = nil } }
    /// The placement the scene is using.
    public private(set) var placement: SacredEmblemLayout.Placement?
    /// The page the rings sink into.
    public var page: UIColor = Lit.page { didSet { backgroundColor = page } }

    /// Outermost first, so each ring lies on the one before it.
    private let ringLayers: [CALayer] = (0..<SacredTenmonScene.ringCount).map { _ in CALayer() }
    private let markLayer = CALayer()
    private var laidOut = CGSize.zero
    private var unit: CGFloat = 0
    private var clock = 0

    private static let keyframesPerSecond: Double = 30
    private static let key = "sacred.rings"
    private static let pearl = UIColor(litHex: 0xF1F0EE)
    private static let shadow = UIColor(litHex: 0x3A2F2B)

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        backgroundColor = page
        clipsToBounds = true
        for ring in ringLayers {
            ring.backgroundColor = Self.pearl.cgColor
            ring.borderColor = UIColor.white.withAlphaComponent(0.85).cgColor
            ring.borderWidth = 0.5
            ring.shadowColor = Self.shadow.cgColor
            ring.shadowOpacity = 0.2
            ring.opacity = 0
            layer.addSublayer(ring)
        }
        markLayer.shadowColor = Self.shadow.cgColor
        markLayer.shadowOpacity = 0.3
        markLayer.opacity = 0
        layer.addSublayer(markLayer)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        // A window resized under a scene at rest (a phone folded or unfolded mid-launch): the still is
        // laid out again for the new size. A scene on its way finishes as it began.
        guard laidOut != bounds.size, laidOut != .zero, bounds.width > 0, bounds.height > 0 else { return }
        switch phase {
        case .holding: showStill(arrived: false)
        case .arrived: showStill(arrived: true)
        default: break
        }
    }

    // MARK: Phases

    /// The mark comes down and the rings spread. `completion` runs when they have come to rest.
    public func playIntro(completion: @escaping () -> Void) {
        guard prepare() else { completion(); return }
        phase = .intro
        let duration = SacredTenmonScene.introDuration
        let steps = sampleCount(duration)
        var markScale: [CGFloat] = []
        var markSeen: [Float] = []
        var spreads = [[CGFloat]](repeating: [], count: ringLayers.count)
        var shown = [[Float]](repeating: [], count: ringLayers.count)
        for step in 0...steps {
            let t = Float(step) / Float(steps)
            let mark = SacredTenmonScene.markArriving(at: t)
            markScale.append(CGFloat(mark.scale))
            markSeen.append(mark.seen)
            let bloom = SacredTenmonScene.bloom(at: t)
            for (slot, index) in ringOrder.enumerated() {
                let spread = SacredTenmonScene.ringSpread(index, bloom: bloom)
                spreads[slot].append(CGFloat(max(0.001, spread)))
                shown[slot].append(spread > 0.002 ? 1 : 0)
            }
        }
        settle(arrived: false)
        animate(markLayer, "transform.scale", markScale, duration)
        animate(markLayer, "opacity", markSeen, duration)
        for (slot, ring) in ringLayers.enumerated() {
            animate(ring, "transform.scale", spreads[slot], duration)
            animate(ring, "opacity", shown[slot], duration)
        }
        after(duration) { [weak self] in
            guard let self else { return }
            self.phase = .holding
            self.startPulse()
            completion()
        }
    }

    /// The mark flies to where it lands and the rings sink into the page. `completion` runs on arrival.
    public func playOutro(completion: @escaping () -> Void) {
        guard prepare(), let place = placement else { completion(); return }
        removeMotion()
        phase = .outro
        let duration = SacredTenmonScene.outroDuration
        let steps = sampleCount(duration)
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        let landed = place.planetRadius / max(1, unit)
        var positions: [CGPoint] = []
        var scales: [CGFloat] = []
        var shadows: [Float] = []
        var widths: [CGFloat] = []
        var fades: [Float] = []
        for step in 0...steps {
            let t = Float(step) / Float(steps)
            let way = SacredTenmonScene.markLeaving(at: t)
            let move = CGFloat(way.move)
            positions.append(CGPoint(x: middle.x + (place.centre.x - middle.x) * move,
                                     y: middle.y + (place.centre.y - middle.y) * move))
            scales.append((1 + (landed - 1) * move) * CGFloat(1 + 0.9 * way.lift))
            shadows.append(0.3 * (1 - way.reveal))
            widths.append(CGFloat(1 + 0.5 * way.reveal * way.reveal))
            fades.append(1 - SacredTenmonScene.smooth(0.25, 0.95, way.reveal))
        }
        settle(arrived: true)
        animate(markLayer, "position", positions, duration)
        animate(markLayer, "transform.scale", scales, duration)
        animate(markLayer, "shadowOpacity", shadows, duration)
        for ring in ringLayers {
            animate(ring, "transform.scale", widths, duration)
            animate(ring, "opacity", fades, duration)
        }
        after(duration) { [weak self] in
            self?.phase = .arrived
            completion()
        }
    }

    /// Stops with the rings spread and nothing moving. A pending completion is dropped.
    public func rest() {
        showStill(arrived: false)
    }

    /// The end of the scene with no scene: the mark on the plain page, where it lands.
    public func showArrival() {
        showStill(arrived: true)
    }

    private func showStill(arrived: Bool) {
        clock += 1
        removeMotion()
        guard prepare() else { return }
        settle(arrived: arrived)
        phase = arrived ? .arrived : .holding
    }

    // MARK: Layers

    /// The rings' indices in the order of their layers: outermost first.
    private var ringOrder: [Int] { (0..<ringLayers.count).reversed() }

    /// Lays the layers out for this size. False while the view has none.
    private func prepare() -> Bool {
        guard bounds.width > 0, bounds.height > 0 else { return false }
        guard laidOut != bounds.size || placement == nil else { return true }
        laidOut = bounds.size
        placement = landing ?? SacredEmblemLayout.pinPlacement(bounds: bounds, safeArea: safeAreaInsets)
            ?? SacredEmblemLayout.fallback(bounds: bounds, safeArea: safeAreaInsets)
        unit = CGFloat(SacredTenmonScene.restRadius(width: Float(bounds.width), height: Float(bounds.height)))
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        // One ring stands a step above the next: its shadow falls down and to the right of it.
        let step = unit * CGFloat(SacredTenmonScene.ringStep)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (slot, index) in ringOrder.enumerated() {
            let ring = ringLayers[slot]
            let radius = unit * CGFloat(SacredTenmonScene.ringRadius(index))
            ring.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            ring.position = middle
            ring.cornerRadius = radius
            ring.shadowOffset = CGSize(width: step * 0.63, height: step * 0.83)
            ring.shadowRadius = step * 1.1
            ring.shadowPath = CGPath(ellipseIn: ring.bounds, transform: nil)
        }
        markLayer.bounds = CGRect(x: 0, y: 0, width: unit * 2, height: unit * 2)
        markLayer.contents = SacredPlanet.image(diameter: unit * 2).cgImage
        markLayer.shadowOffset = CGSize(width: step * 0.45, height: step * 0.6)
        markLayer.shadowRadius = step * 0.8
        markLayer.shadowPath = CGPath(ellipseIn: markLayer.bounds, transform: nil)
        CATransaction.commit()
        return true
    }

    /// Sets the layers where a phase leaves them: the rings spread under the mark, or the mark alone
    /// where it lands.
    private func settle(arrived: Bool) {
        guard let place = placement else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for ring in ringLayers {
            ring.transform = CATransform3DIdentity
            ring.opacity = arrived ? 0 : 1
        }
        markLayer.opacity = 1
        if arrived {
            let landed = place.planetRadius / max(1, unit)
            markLayer.position = place.centre
            markLayer.transform = CATransform3DMakeScale(landed, landed, 1)
            markLayer.shadowOpacity = 0
        } else {
            markLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            markLayer.transform = CATransform3DIdentity
            markLayer.shadowOpacity = 0.3
        }
        CATransaction.commit()
    }

    /// The pulse: each ring swells a hair as the wave passes it, the mark first, again and again.
    private func startPulse() {
        let period = Double(SacredTenmonScene.pulsePeriod)
        let steps = sampleCount(period)
        var beat: [CGFloat] = []
        var swells = [[CGFloat]](repeating: [], count: ringLayers.count)
        for step in 0...steps {
            let seconds = Float(period) * Float(step) / Float(steps)
            beat.append(CGFloat(1 + 0.035 * SacredTenmonScene.pulse(at: 0, waiting: seconds)))
            for (slot, index) in ringOrder.enumerated() {
                swells[slot].append(CGFloat(1 + 0.012 * SacredTenmonScene.pulse(at: index + 1, waiting: seconds)))
            }
        }
        animate(markLayer, "transform.scale", beat, period, repeats: true)
        for (slot, ring) in ringLayers.enumerated() {
            animate(ring, "transform.scale", swells[slot], period, repeats: true)
        }
    }

    private func sampleCount(_ duration: TimeInterval) -> Int {
        max(2, Int((duration * Self.keyframesPerSecond).rounded()))
    }

    private func animate(_ target: CALayer, _ keyPath: String, _ values: [Any], _ duration: TimeInterval,
                         repeats: Bool = false) {
        let motion = CAKeyframeAnimation(keyPath: keyPath)
        motion.values = values
        motion.duration = duration
        motion.calculationMode = .linear
        motion.repeatCount = repeats ? .infinity : 0
        target.add(motion, forKey: "\(Self.key).\(keyPath)")
    }

    private func removeMotion() {
        for target in ringLayers + [markLayer] {
            for name in target.animationKeys() ?? [] where name.hasPrefix(Self.key) {
                target.removeAnimation(forKey: name)
            }
        }
    }

    private func after(_ delay: TimeInterval, _ block: @escaping () -> Void) {
        clock += 1
        let mine = clock
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.clock == mine else { return }
            block()
        }
    }
}
