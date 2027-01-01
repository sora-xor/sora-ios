import Accessibility
import UIKit

/// The charts of the kit: a line of red lacquer over the sheet, bars, a sparkline, and the control that picks how far
/// back they look. They draw what they are given; nothing here reads or works out a figure.
///
/// Motion: a line draws in from the left with a bead of glass at its tip and turns into the next one when the range
/// changes; bars grow one after another. Under Reduce Motion all of it is a plain fade. Nothing loops.

// MARK: - The numbers of the motion

public enum LitChartMotion {
    public static let drawing: CFTimeInterval = 0.9
    /// When a line that turns into another one has come to rest.
    static let morphing: CFTimeInterval = 0.62
    /// Seconds between one bar and the next.
    static let barStep: CFTimeInterval = 0.012
    /// How many places of two lines are matched while one turns into the other.
    static let places = 96

    /// Quick off the mark, slow to arrive.
    static func easeOut(_ t: CGFloat) -> CGFloat {
        let rest = 1 - min(max(t, 0), 1)
        return 1 - rest * rest * rest
    }

    /// A spring let go at 0 that settles at 1, a touch beyond it on the way.
    static func spring(_ seconds: CFTimeInterval) -> CGFloat {
        guard seconds > 0 else { return 0 }
        guard seconds < morphing else { return 1 }
        let pull = 13.0, damping = 0.82
        let swing = pull * (1 - damping * damping).squareRoot()
        let fade = exp(-damping * pull * seconds)
        return CGFloat(1 - fade * (cos(swing * seconds) + damping * pull / swing * sin(swing * seconds)))
    }
}

/// Calls back on every frame until it is told to stop.
private final class LitFrames: NSObject {
    private var link: CADisplayLink?
    private var action: ((CFTimeInterval) -> Bool)?
    private var started: CFTimeInterval = 0

    /// `action` gets the seconds since now and answers whether it wants another frame.
    func run(_ action: @escaping (CFTimeInterval) -> Bool) {
        stop()
        self.action = action
        started = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        action = nil
    }

    var isRunning: Bool { link != nil }

    @objc private func tick() {
        if action?(CACurrentMediaTime() - started) != true { stop() }
    }
}

private extension CATransaction {
    static func performWithoutActions(_ changes: () -> Void) {
        begin()
        setDisableActions(true)
        changes()
        commit()
    }
}

// MARK: - Scrubbing

/// A finger drawn along a chart. It takes sideways drags and a finger held still, so the page under it still scrolls.
private final class LitScrub: NSObject, UIGestureRecognizerDelegate {
    var onMove: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private weak var view: UIView?
    private let tick = UISelectionFeedbackGenerator()
    private var lastTick: CFTimeInterval = 0

    init(on view: UIView) {
        self.view = view
        super.init()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(moved(_:)))
        hold.minimumPressDuration = 0.16
        [pan, hold].forEach {
            $0.delegate = self
            view.addGestureRecognizer($0)
        }
    }

    func feel() {
        let now = CACurrentMediaTime()
        guard now - lastTick > 0.03 else { return }
        lastTick = now
        tick.selectionChanged()
        tick.prepare()
    }

    @objc private func moved(_ recognizer: UIGestureRecognizer) {
        switch recognizer.state {
        case .began:
            tick.prepare()
            onMove?(recognizer.location(in: view).x)
        case .changed:
            onMove?(recognizer.location(in: view).x)
        default:
            onEnd?()
        }
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: view)
        return abs(speed.x) > abs(speed.y) * 1.2
    }
}

// MARK: - A line

public final class LitLineChart: UIView {
    public struct Point: Equatable {
        /// 0 at the start of the range, 1 at its end.
        public var x: CGFloat
        public var value: Double
        /// Nothing is known about the time between the point before and this one: the way to it is dashed.
        public var followsHole: Bool

        public init(x: CGFloat, value: Double, followsHole: Bool = false) {
            self.x = x
            self.value = value
            self.followsHole = followsHole
        }
    }

    /// The point under the finger, or nil once it is lifted.
    public var onScrub: ((Int?) -> Void)?
    /// Room between the line and the view's edges. The bead at the line's end needs some.
    public var insets = UIEdgeInsets(top: 10, left: 0, bottom: 8, right: 12) { didSet { setNeedsLayout() } }
    /// What VoiceOver plays as an audio graph.
    public var chartDescription: (() -> AXChartDescriptor?)?

    /// The line to show is on its way: the one before stands back, or a dotted line keeps its place.
    public var isWaiting = false {
        didSet {
            guard isWaiting != oldValue else { return }
            place { drawWaiting() }
            let changes = { self.plot.opacity = self.isWaiting ? 0.4 : 1 }
            guard window != nil else { return CATransaction.performWithoutActions(changes) }
            changes()
        }
    }

    public private(set) var points: [Point] = []
    public private(set) var scrubbed: Int?

    /// Nothing smaller than this part of the value fills the height: a stable coin's noise stays a flat line.
    static let leastSpan = 0.01

    private let lineColor: UIColor
    private let plot = CALayer()
    /// What of the plot is seen: all of it at rest, as far as the bead while it draws in, dimmed beyond the finger.
    private let veil = CAGradientLayer()
    private let fill = CAGradientLayer()
    private let fillShape = CAShapeLayer()
    private let shade = CAShapeLayer()
    private let line = CAShapeLayer()
    private let gloss = CAShapeLayer()
    private let holes = CAShapeLayer()
    private let baseline = CAShapeLayer()
    private let hairline = CALayer()
    private let halo = CALayer()
    private let bead = LitBeadView(diameter: 9)
    /// Grains hang from the line; where they cannot be drawn the fill stands alone.
    private let curtain: CloudCurtainView
    private let frames = LitFrames()
    private lazy var scrub = LitScrub(on: self)
    private var laidOut: CGRect = .zero
    /// The heights shown now, 0 at the bottom and 1 at the top, evenly spaced.
    private var shape: [CGFloat] = []
    private var isDrawingIn = false
    private var waitsToDraw = false

    public init(color: UIColor = Lit.lacquerRed) {
        lineColor = color
        curtain = CloudCurtainView(color: color)
        super.init(frame: .zero)
        backgroundColor = .clear
        // Time runs from left to right in every language.
        semanticContentAttribute = .forceLeftToRight
        isAccessibilityElement = true
        accessibilityTraits = .image
        tint()
        curtain.onUnavailable = { [weak self] in self?.tint() }
        addSubview(curtain)
        fill.locations = [0, 0.55, 1]
        fill.mask = fillShape
        for (layer, tint, width) in [(shade, UIColor(litHex: 0x3A2F2B, alpha: 0.20), 3.0), (line, color, 2.2),
                                     (gloss, UIColor.white.withAlphaComponent(0.42), 0.7), (holes, color.withAlphaComponent(0.45), 1.4)] {
            layer.fillColor = nil
            layer.strokeColor = tint.cgColor
            layer.lineWidth = width
            layer.lineJoin = .round
            layer.lineCap = .round
        }
        holes.lineDashPattern = [2, 5]
        baseline.fillColor = nil
        baseline.strokeColor = Lit.outline.withAlphaComponent(0.45).cgColor
        baseline.lineWidth = 1
        baseline.lineCap = .round
        baseline.lineDashPattern = [0.5, 5]
        veil.startPoint = CGPoint(x: 0, y: 0.5)
        veil.endPoint = CGPoint(x: 1, y: 0.5)
        plot.mask = veil
        [fill, shade, holes, line, gloss].forEach(plot.addSublayer)
        hairline.backgroundColor = Lit.outline.withAlphaComponent(0.7).cgColor
        hairline.opacity = 0
        halo.backgroundColor = color.withAlphaComponent(0.34).cgColor
        halo.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
        halo.cornerRadius = 5
        halo.opacity = 0
        [baseline, plot, hairline, halo].forEach(layer.addSublayer)
        addSubview(bead)
        bead.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
        bead.isHidden = true
        scrub.onMove = { [weak self] x in self?.scrub(to: x) }
        scrub.onEnd = { [weak self] in self?.endScrub() }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// What lies under the line: less of it where the grains hang.
    private func tint() {
        let part: CGFloat = curtain.isAvailable ? 0.45 : 1
        fill.colors = [0.20, 0.055, 0].map { lineColor.withAlphaComponent($0 * part).cgColor }
    }

    /// Shows a line. The first one draws in; a later one is what the first turns into.
    public func set(_ newPoints: [Point], animated: Bool) {
        guard newPoints != points else { return }
        let had = !points.isEmpty
        if scrubbed != nil { endScrub() }
        points = newPoints
        guard !newPoints.isEmpty else {
            frames.stop()
            isDrawingIn = false
            shape = []
            place { }
            return
        }
        guard bounds.width > 0, bounds.height > 0 else {
            waitsToDraw = animated && !had
            return
        }
        let target = Self.heights(of: newPoints, places: LitChartMotion.places)
        guard animated, window != nil else { return rest() }
        guard LitMotion.allowed else {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            layer.add(fade, forKey: "lit.fade")
            return rest()
        }
        if had, shape.count == target.count, !isDrawingIn { morph(to: target) } else { drawIn() }
    }

    /// The line draws itself again: its page has just come into view.
    public func drawIn() {
        guard !points.isEmpty, bounds.width > 0 else { return }
        guard LitMotion.allowed, window != nil else { return rest() }
        isDrawingIn = true
        place { drawAtRest() }
        curtain.drop()
        frames.run { [weak self] seconds in
            guard let self else { return false }
            let part = LitChartMotion.easeOut(CGFloat(seconds / LitChartMotion.drawing))
            self.reveal(part)
            guard part < 1 else {
                self.isDrawingIn = false
                self.arrive()
                return false
            }
            return true
        }
    }

    private func morph(to target: [CGFloat]) {
        let from = shape
        frames.run { [weak self] seconds in
            guard let self else { return false }
            let part = LitChartMotion.spring(seconds)
            self.shape = zip(from, target).map { $0 + ($1 - $0) * part }
            if part == 1 || seconds >= LitChartMotion.morphing {
                self.rest()
                return false
            }
            self.place { self.drawShape() }
            return true
        }
    }

    private func rest() {
        frames.stop()
        isDrawingIn = false
        curtain.settle()
        place {
            drawAtRest()
            setVeil(1, beyond: 1)
        }
    }

    /// One ring goes out from the bead: the line has got to now.
    private func arrive() {
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.8
        grow.toValue = 3
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        let ring = CAAnimationGroup()
        ring.animations = [grow, fade]
        ring.duration = 1.1
        ring.repeatCount = 2
        ring.timingFunction = CAMediaTimingFunction(name: .easeOut)
        halo.add(ring, forKey: "arrive")
    }

    // MARK: Drawing

    private func place(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        let empty = points.isEmpty
        plot.isHidden = empty
        baseline.isHidden = empty && !isWaiting
        curtain.isHidden = empty
        curtain.alpha = isWaiting ? 0.4 : 1
        bead.isHidden = empty
        CATransaction.commit()
    }

    /// The dotted line that keeps the place of the first one.
    private func drawWaiting() {
        guard isWaiting, points.isEmpty else { return }
        let middle = UIBezierPath()
        middle.move(to: CGPoint(x: area.minX + 18, y: area.midY))
        middle.addLine(to: CGPoint(x: max(area.maxX - 6, area.minX + 18), y: area.midY))
        baseline.path = middle.cgPath
    }

    private var area: CGRect { bounds.inset(by: insets) }

    private static func span(of points: [Point]) -> (low: Double, height: Double) {
        let values = points.map(\.value)
        let low = values.min() ?? 0, high = values.max() ?? 0
        let least = max(abs(high) * leastSpan, .leastNonzeroMagnitude)
        guard high - low < least else { return (low, high - low) }
        return ((high + low - least) / 2, least)
    }

    /// A line's heights at evenly spaced places.
    static func heights(of points: [Point], places: Int) -> [CGFloat] {
        let span = span(of: points)
        guard points.count > 1 else { return Array(repeating: 0.5, count: places) }
        var index = 0
        return (0 ..< places).map { place in
            let x = CGFloat(place) / CGFloat(places - 1)
            while index + 2 < points.count, points[index + 1].x < x { index += 1 }
            let from = points[index], to = points[index + 1]
            let part = to.x > from.x ? min(max((x - from.x) / (to.x - from.x), 0), 1) : 1
            return CGFloat((from.value + (to.value - from.value) * Double(part) - span.low) / span.height)
        }
    }

    private func spot(_ x: CGFloat, _ height: CGFloat) -> CGPoint {
        CGPoint(x: area.minX + x * area.width, y: area.maxY - height * area.height)
    }

    private func spots() -> [CGPoint] {
        let span = Self.span(of: points)
        return points.map { spot($0.x, CGFloat(($0.value - span.low) / span.height)) }
    }

    /// The points themselves.
    private func drawAtRest() {
        guard !points.isEmpty else { return }
        shape = Self.heights(of: points, places: LitChartMotion.places)
        let spots = spots()
        let known = UIBezierPath(), unknown = UIBezierPath(), outline = UIBezierPath()
        for (index, spot) in spots.enumerated() {
            if index == 0 {
                known.move(to: spot)
                outline.move(to: spot)
                continue
            }
            outline.addLine(to: spot)
            if points[index].followsHole {
                unknown.move(to: spots[index - 1])
                unknown.addLine(to: spot)
                known.move(to: spot)
            } else {
                known.addLine(to: spot)
            }
        }
        draw(known, holes: unknown, outline: outline, first: spots[0], last: spots[spots.count - 1])
    }

    /// The line on its way from one shape to another.
    private func drawShape() {
        let path = UIBezierPath()
        let spots = shape.enumerated().map { spot(CGFloat($0.offset) / CGFloat(max(shape.count - 1, 1)), $0.element) }
        guard let first = spots.first, let last = spots.last else { return }
        path.move(to: first)
        spots.dropFirst().forEach(path.addLine)
        draw(path, holes: UIBezierPath(), outline: path, first: first, last: last)
    }

    private func draw(_ known: UIBezierPath, holes unknown: UIBezierPath, outline: UIBezierPath, first: CGPoint, last: CGPoint) {
        line.path = known.cgPath
        shade.path = known.cgPath
        gloss.path = known.cgPath
        holes.path = unknown.cgPath
        let under = UIBezierPath(cgPath: outline.cgPath)
        under.addLine(to: CGPoint(x: last.x, y: bounds.maxY))
        under.addLine(to: CGPoint(x: first.x, y: bounds.maxY))
        under.close()
        fillShape.path = under.cgPath
        curtain.hang(from: shape, in: area)
        // Where the range began: above it is a gain, below it a loss.
        let start = UIBezierPath()
        start.move(to: CGPoint(x: area.minX + 4, y: first.y))
        start.addLine(to: CGPoint(x: area.maxX, y: first.y))
        baseline.path = start.cgPath
        if scrubbed == nil, !isDrawingIn {
            bead.center = last
            halo.position = last
        }
    }

    /// Draws the line as far as `part` of its width, with the bead at its tip and the fill coming up behind it.
    private func reveal(_ part: CGFloat) {
        place {
            let place = part * CGFloat(max(shape.count - 1, 1))
            let index = min(Int(place), max(shape.count - 2, 0))
            guard shape.count > 1 else { return }
            let height = shape[index] + (shape[index + 1] - shape[index]) * (place - CGFloat(index))
            let tip = spot(part, height)
            setVeil(bounds.width > 0 ? tip.x / bounds.width : 1, beyond: 0)
            fill.opacity = Float(min(part * 1.25, 1))
            bead.center = tip
            halo.position = tip
        }
    }

    private func setVeil(_ x: CGFloat, beyond: CGFloat) {
        let seen = UIColor.black.cgColor, hidden = UIColor.black.withAlphaComponent(beyond).cgColor
        veil.colors = [seen, seen, hidden, hidden]
        veil.locations = [0, max(x - 0.004, 0), min(x + 0.004, 1), 1] as [NSNumber]
        if beyond == 1 { fill.opacity = 1 }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds != laidOut else { return }
        laidOut = bounds
        place {
            plot.frame = bounds
            curtain.frame = bounds
            veil.frame = bounds
            fill.frame = bounds
            fillShape.frame = bounds
            [line, holes].forEach { $0.frame = bounds }
            shade.frame = bounds.offsetBy(dx: 0.6, dy: 1.8)
            gloss.frame = bounds.offsetBy(dx: 0, dy: -0.5)
            baseline.frame = bounds
            drawWaiting()
        }
        guard !points.isEmpty else { return }
        if waitsToDraw, window != nil {
            waitsToDraw = false
            drawIn()
        } else if !frames.isRunning {
            rest()
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            if frames.isRunning { rest() }
        } else if waitsToDraw, bounds.width > 0 {
            waitsToDraw = false
            drawIn()
        }
    }

    // MARK: The finger

    private func scrub(to x: CGFloat) {
        guard points.count > 1, area.width > 0 else { return }
        if frames.isRunning { rest() }
        let place = min(max((x - area.minX) / area.width, 0), 1)
        let index = points.indices.min { abs(points[$0].x - place) < abs(points[$1].x - place) } ?? 0
        guard index != scrubbed else { return }
        let starts = scrubbed == nil
        scrubbed = index
        scrub.feel()
        let spot = spots()[index]
        self.place {
            hairline.frame = CGRect(x: spot.x - 0.5, y: 0, width: 1, height: bounds.height)
            hairline.opacity = 1
            setVeil(spot.x / bounds.width, beyond: 0.28)
            halo.removeAnimation(forKey: "arrive")
        }
        curtain.part(at: points[index].x)
        if starts, LitMotion.allowed {
            UIView.animate(withDuration: 0.16, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                self.bead.transform = CGAffineTransform(scaleX: 1.45, y: 1.45)
                self.bead.center = spot
            }
        } else {
            bead.center = spot
        }
        onScrub?(index)
    }

    private func endScrub() {
        guard scrubbed != nil else { return }
        curtain.part(at: nil)
        scrubbed = nil
        place {
            hairline.opacity = 0
            setVeil(1, beyond: 1)
        }
        let home = spots().last ?? bead.center
        halo.position = home
        if LitMotion.allowed, window != nil {
            UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0, options: .beginFromCurrentState) {
                self.bead.transform = .identity
                self.bead.center = home
            }
        } else {
            bead.transform = .identity
            bead.center = home
        }
        onScrub?(nil)
    }
}

extension LitLineChart: AXChart {
    public var accessibilityChartDescriptor: AXChartDescriptor? {
        get { points.isEmpty ? nil : chartDescription?() }
        set { chartDescription = { newValue } }
    }
}

// MARK: - A small line in a row

/// The shape of a month in the width of a word. Decorative: the row's text says the figures.
public final class LitSparkline: UIView {
    private let line = CAShapeLayer()
    private let shade = CAShapeLayer()
    public private(set) var values: [Double] = []

    public init(color: UIColor = Lit.lacquerRed) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        semanticContentAttribute = .forceLeftToRight
        for (layer, tint, width) in [(shade, UIColor(litHex: 0x3A2F2B, alpha: 0.16), 2.2), (line, color, 1.6)] {
            layer.fillColor = nil
            layer.strokeColor = tint.cgColor
            layer.lineWidth = width
            layer.lineJoin = .round
            layer.lineCap = .round
            self.layer.addSublayer(layer)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: CGSize { CGSize(width: 56, height: 24) }

    public func set(_ newValues: [Double], animated: Bool, after delay: CFTimeInterval = 0) {
        guard newValues != values else { return }
        let had = !values.isEmpty
        values = newValues
        redraw()
        guard animated, !had, !newValues.isEmpty, LitMotion.allowed, window != nil else { return }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = 0.7
        draw.beginTime = CACurrentMediaTime() + delay
        draw.fillMode = .backwards
        draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.2, 1)
        [line, shade].forEach { $0.add(draw, forKey: "draw") }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        redraw()
    }

    private func redraw() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let points = values.enumerated().map {
            LitLineChart.Point(x: CGFloat($0.offset) / CGFloat(max(values.count - 1, 1)), value: $0.element)
        }
        guard points.count > 1, bounds.width > 4, bounds.height > 6 else {
            [line, shade].forEach { $0.path = nil }
            return
        }
        // As many places as the width can tell apart.
        let count = min(max(Int(bounds.width / 1.5), 2), 60)
        let heights = LitLineChart.heights(of: points, places: count)
        let area = bounds.insetBy(dx: 1.5, dy: 3)
        let path = UIBezierPath()
        for (index, height) in heights.enumerated() {
            let spot = CGPoint(x: area.minX + area.width * CGFloat(index) / CGFloat(count - 1), y: area.maxY - height * area.height)
            index == 0 ? path.move(to: spot) : path.addLine(to: spot)
        }
        line.frame = bounds
        shade.frame = bounds.offsetBy(dx: 0.4, dy: 1.2)
        line.path = path.cgPath
        shade.path = path.cgPath
    }
}

// MARK: - Bars

public final class LitBarChart: UIView {
    public struct Part: Equatable {
        public var value: Double
        public var color: UIColor

        public init(value: Double, color: UIColor) {
            self.value = value
            self.color = color
        }
    }

    public struct Bar: Equatable {
        /// From the bottom up.
        public var parts: [Part]
        /// The time it stands for is not over yet: it is drawn lighter.
        public var isPartial: Bool

        public init(parts: [Part], isPartial: Bool = false) {
            self.parts = parts
            self.isPartial = isPartial
        }

        var total: Double { parts.reduce(0) { $0 + max($1.value, 0) } }
    }

    /// The bar under the finger, or nil once it is lifted.
    public var onSelect: ((Int?) -> Void)?
    public var chartDescription: (() -> AXChartDescriptor?)?
    public private(set) var bars: [Bar] = []
    public private(set) var selected: Int?

    private final class Column {
        let layer = CALayer()
        var parts: [CALayer] = []
    }

    private var columns: [Column] = []
    private lazy var scrub = LitScrub(on: self)
    private var laidOut: CGSize = .zero
    private var waitsToGrow = false

    public init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        semanticContentAttribute = .forceLeftToRight
        isAccessibilityElement = true
        accessibilityTraits = .image
        scrub.onMove = { [weak self] x in self?.pick(at: x) }
        scrub.onEnd = { [weak self] in self?.letGo() }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func set(_ newBars: [Bar], animated: Bool) {
        guard newBars != bars else { return }
        let had = !bars.isEmpty
        if selected != nil { letGo() }
        bars = newBars
        while columns.count > bars.count { columns.removeLast().layer.removeFromSuperlayer() }
        while columns.count < bars.count {
            let column = Column()
            column.layer.anchorPoint = CGPoint(x: 0.5, y: 1)
            layer.addSublayer(column.layer)
            columns.append(column)
        }
        laidOut = .zero
        waitsToGrow = animated && !had
        setNeedsLayout()
        if animated, had, LitMotion.allowed {
            UIView.animate(withDuration: 0.3) { self.layoutIfNeeded() }
        }
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut, bounds.width > 0, !bars.isEmpty else { return }
        laidOut = bounds.size
        let highest = bars.map(\.total).max() ?? 0
        let slot = bounds.width / CGFloat(bars.count)
        let width = max(min(slot - 2, 14), 1.5)
        CATransaction.begin()
        CATransaction.setDisableActions(UIView.inheritedAnimationDuration == 0)
        for (index, bar) in bars.enumerated() {
            let column = columns[index]
            let height = highest > 0 ? bounds.height * CGFloat(bar.total / highest) : 0
            column.layer.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
            column.layer.position = CGPoint(x: slot * (CGFloat(index) + 0.5), y: bounds.height)
            column.layer.opacity = bar.isPartial ? 0.5 : 1
            lay(bar, height: height, width: width, in: column)
        }
        CATransaction.commit()
        if waitsToGrow, window != nil {
            waitsToGrow = false
            grow()
        }
    }

    private func lay(_ bar: Bar, height: CGFloat, width: CGFloat, in column: Column) {
        let shown = bar.parts.filter { $0.value > 0 }
        // A day without anything keeps a mark on the ground, so the row of days stays whole.
        let parts = shown.isEmpty ? [Part(value: 1, color: Lit.outline.withAlphaComponent(0.35))] : shown
        while column.parts.count > parts.count { column.parts.removeLast().removeFromSuperlayer() }
        while column.parts.count < parts.count {
            let part = CALayer()
            column.layer.addSublayer(part)
            column.parts.append(part)
        }
        let ground = bounds.height
        guard !shown.isEmpty else {
            column.parts[0].backgroundColor = parts[0].color.cgColor
            column.parts[0].cornerRadius = 1
            column.parts[0].frame = CGRect(x: 0, y: ground - 2, width: width, height: 2)
            return
        }
        let gap: CGFloat = 1.5
        let room = max(height, 3) - gap * CGFloat(parts.count - 1)
        var top = ground
        for (index, part) in parts.enumerated() {
            let tall = max(room * CGFloat(part.value / bar.total), 1.5)
            let layer = column.parts[index]
            layer.frame = CGRect(x: 0, y: top - tall, width: width, height: tall)
            layer.backgroundColor = part.color.cgColor
            let isTop = index == parts.count - 1
            layer.cornerRadius = isTop ? min(3, width / 2, tall / 2) : 0
            layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            top -= tall + gap
        }
    }

    private func grow() {
        guard LitMotion.allowed else { return }
        let now = CACurrentMediaTime()
        for (index, column) in columns.enumerated() {
            let rise = CASpringAnimation(keyPath: "transform.scale.y")
            rise.fromValue = 0
            rise.toValue = 1
            rise.damping = 15
            rise.stiffness = 170
            rise.mass = 1
            rise.duration = rise.settlingDuration
            rise.beginTime = now + Double(index) * LitChartMotion.barStep
            rise.fillMode = .backwards
            column.layer.add(rise, forKey: "grow")
        }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, waitsToGrow, laidOut.width > 0 {
            waitsToGrow = false
            grow()
        }
    }

    private func pick(at x: CGFloat) {
        guard !bars.isEmpty, bounds.width > 0 else { return }
        let index = min(max(Int(x / bounds.width * CGFloat(bars.count)), 0), bars.count - 1)
        guard index != selected else { return }
        selected = index
        scrub.feel()
        for (place, column) in columns.enumerated() { column.layer.opacity = place == index ? 1 : 0.32 }
        onSelect?(index)
    }

    private func letGo() {
        guard selected != nil else { return }
        selected = nil
        for (index, column) in columns.enumerated() where index < bars.count {
            column.layer.opacity = bars[index].isPartial ? 0.5 : 1
        }
        onSelect?(nil)
    }
}

extension LitBarChart: AXChart {
    public var accessibilityChartDescriptor: AXChartDescriptor? {
        get { bars.isEmpty ? nil : chartDescription?() }
        set { chartDescription = { newValue } }
    }
}

// MARK: - Between low and high

/// A groove from the lowest to the highest, with a bead where the value stands now.
public final class LitSpanView: UIView {
    private let well = LitWellLayer()
    private let bead = LitBeadView(diameter: 10)
    private var position: CGFloat?

    public init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        semanticContentAttribute = .forceLeftToRight
        well.cornerRadiusValue = 3
        well.depth = 1.5
        layer.addSublayer(well)
        addSubview(bead)
        bead.bounds = CGRect(x: 0, y: 0, width: 10, height: 10)
        bead.isHidden = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 14) }

    /// `newPosition` is 0 at the lowest and 1 at the highest.
    public func set(_ newPosition: CGFloat, animated: Bool) {
        let place = min(max(newPosition, 0), 1)
        let first = position == nil
        guard place != position else { return }
        position = place
        bead.isHidden = false
        guard animated, LitMotion.allowed, window != nil, bounds.width > 0 else { return lay() }
        if first { bead.center = CGPoint(x: 5, y: bounds.midY) }
        UIView.animate(withDuration: 0.7, delay: 0.1, usingSpringWithDamping: 0.8, initialSpringVelocity: 0, options: .beginFromCurrentState) {
            self.lay()
        }
    }

    private func lay() {
        guard let position else { return }
        bead.center = CGPoint(x: 5 + (bounds.width - 10) * position, y: bounds.midY)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        well.place(in: CGRect(x: 0, y: bounds.midY - 3, width: bounds.width, height: 6))
        lay()
    }
}

// MARK: - How far back

/// A few words in a well with a pad that glides to the chosen one.
public final class LitRangeControl: UIControl {
    /// One choice. VoiceOver reads and picks it like a button.
    private final class Choice: UILabel {
        var onPick: (() -> Void)?
        override func accessibilityActivate() -> Bool {
            onPick?()
            return true
        }
    }

    public private(set) var selectedIndex: Int
    private var choices: [Choice] = []
    private let well = LitWellLayer()
    private let thumb = UIView()
    private let pad = LitPlateLayer()
    private let tick = UISelectionFeedbackGenerator()
    private var startX: CGFloat = 0
    private var isSliding = false
    private static let height: CGFloat = 34

    /// `spoken` is what VoiceOver says for each title.
    public init(titles: [String], spoken: [String], selected: Int) {
        selectedIndex = selected
        super.init(frame: .zero)
        semanticContentAttribute = .forceLeftToRight
        layer.addSublayer(well)
        well.cornerRadiusValue = Self.height / 2
        well.depth = 2
        pad.material = .pad
        pad.elevation = 5
        pad.cornerRadiusValue = Self.height / 2 - 3
        thumb.layer.addSublayer(pad)
        thumb.isUserInteractionEnabled = false
        addSubview(thumb)
        for (index, title) in titles.enumerated() {
            let choice = Choice()
            choice.text = title
            choice.textAlignment = .center
            choice.adjustsFontSizeToFitWidth = true
            choice.minimumScaleFactor = 0.7
            choice.isAccessibilityElement = true
            choice.accessibilityLabel = spoken.indices.contains(index) ? spoken[index] : title
            choice.onPick = { [weak self] in self?.pick(index) }
            addSubview(choice)
            choices.append(choice)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The same choices in another language.
    public func rename(titles: [String], spoken: [String]) {
        for (index, choice) in choices.enumerated() where titles.indices.contains(index) && spoken.indices.contains(index) {
            choice.text = titles[index]
            choice.accessibilityLabel = spoken[index]
        }
    }

    public var font: UIFont = .systemFont(ofSize: 13, weight: .semibold) {
        didSet { choices.forEach { $0.font = font } }
    }

    public func applyTheme() {
        for (index, choice) in choices.enumerated() {
            choice.font = font
            choice.textColor = index == selectedIndex ? Lit.ink : Lit.inkTertiary
            choice.accessibilityTraits = index == selectedIndex ? [.button, .selected] : .button
        }
    }

    public override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: 44) }

    /// Shows a choice without telling anyone.
    public func select(_ index: Int, animated: Bool) {
        guard choices.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        let changes = {
            self.applyTheme()
            self.layThumb()
        }
        guard animated, LitMotion.allowed, window != nil else { return changes() }
        // Drawn out a little on its way, as a drop is.
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.76, initialSpringVelocity: 0.4,
                       options: [.beginFromCurrentState, .allowUserInteraction], animations: changes)
    }

    private func pick(_ index: Int) {
        guard index != selectedIndex, choices.indices.contains(index) else { return }
        select(index, animated: true)
        tick.selectionChanged()
        tick.prepare()
        sendActions(for: .valueChanged)
    }

    private var slot: CGFloat { bounds.width / CGFloat(max(choices.count, 1)) }
    private var track: CGRect { CGRect(x: 0, y: bounds.midY - Self.height / 2, width: bounds.width, height: Self.height) }

    private func layThumb() {
        thumb.frame = CGRect(x: slot * CGFloat(selectedIndex) + 3, y: track.minY + 3, width: slot - 6, height: Self.height - 6)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        well.place(in: track)
        layThumb()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pad.frame = CGRect(x: 0, y: 0, width: slot - 6, height: Self.height - 6)
        CATransaction.commit()
        for (index, choice) in choices.enumerated() {
            choice.frame = CGRect(x: slot * CGFloat(index) + 4, y: 0, width: slot - 8, height: bounds.height)
        }
    }

    // MARK: Touch

    public override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        startX = touch.location(in: self).x
        isSliding = false
        tick.prepare()
        return true
    }

    public override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let x = touch.location(in: self).x
        if abs(x - startX) > 10 { isSliding = true }
        if isSliding { pick(index(at: x)) }
        return true
    }

    public override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        guard let touch, !isSliding, bounds.insetBy(dx: 0, dy: -10).contains(touch.location(in: self)) else { return }
        pick(index(at: touch.location(in: self).x))
    }

    private func index(at x: CGFloat) -> Int {
        min(max(Int(x / max(slot, 1)), 0), choices.count - 1)
    }
}
