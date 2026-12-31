// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraUIKit
import UIKit

/// The stack of discs on screen at one deflection. A place on a ring is a turn: 0 at the top, clockwise, 1 all round.
struct PortfolioRingPose: Equatable {
    enum Ring: CaseIterable {
        case groups
        case networks

        var middle: CGFloat { self == .groups ? PearlChartGeometry.groupMiddle : PearlChartGeometry.networkMiddle }
        /// How far its disc lies under the top of the stack.
        var depth: CGFloat { self == .groups ? PearlChartGeometry.groupDepth : PearlChartGeometry.networkDepth }
    }

    /// The mark's centre, which the stack leans about.
    let center: CGPoint
    let tilt: CGPoint

    /// The centre of a ring's disc: the lower it lies, the further the lean carries it.
    func center(of ring: Ring) -> CGPoint {
        CGPoint(x: center.x - tilt.x * PearlChartGeometry.lean * ring.depth,
                y: center.y - tilt.y * PearlChartGeometry.lean * ring.depth)
    }

    /// The point of a ring at `turn`, on its pieces' middle line unless another radius is given.
    func point(_ turn: Double, on ring: Ring, radius: CGFloat? = nil) -> CGPoint {
        let middle = center(of: ring)
        let angle = CGFloat(turn) * 2 * .pi
        let reach = radius ?? ring.middle
        return CGPoint(x: middle.x + reach * sin(angle), y: middle.y - reach * cos(angle))
    }

    /// The ring under a point and the place on it. The inner ring reaches from the collar to the edge of its disc, the
    /// outer one from there to `slop` beyond its pieces; the mark and its collar take nothing.
    func place(of point: CGPoint, slop: CGFloat) -> (ring: Ring, turn: Double)? {
        func offset(_ ring: Ring) -> (distance: CGFloat, turn: Double) {
            let middle = center(of: ring)
            let x = point.x - middle.x
            let y = point.y - middle.y
            let turn = Double(atan2(x, -y) / (2 * .pi))
            return (hypot(x, y), turn < 0 ? turn + 1 : turn)
        }
        let inner = offset(.networks)
        if inner.distance <= PearlChartGeometry.networkDisc {
            return inner.distance > PearlChartGeometry.collarRadius ? (.networks, inner.turn) : nil
        }
        let outer = offset(.groups)
        let edge = PearlChartGeometry.groupMiddle + PearlChartGeometry.groupHalf + slop
        return outer.distance <= edge ? (.groups, outer.turn) : nil
    }
}

/// The hero of the home and of a token's page: the SORA mark, or the token's coin, on a stack of mother of pearl, drawn
/// per pixel in `PearlChartView`, whose rings go on to every edge of the header. Two of its discs are the chart: pieces
/// of dyed shell let into the outer one for what is held, into the inner one for the networks it is held on, each laid
/// along its network. A token's page has the outer one alone, divided among the networks that hold the token. A sheen
/// goes round them while they are on screen, and a pulse runs out through them while balances are read. Where Metal
/// cannot be set up, plain layers draw the same scene. Decorative for accessibility; the legend chips are the real
/// buttons.
final class PortfolioSkyView: UIView {
    /// Stands for the stack as it moves with the parallax: only its transform is read.
    let stackAnchor = PortfolioLayerView()

    /// Called with a piece's key when a ring is tapped.
    var onPieceTap: ((String) -> Void)?

    /// The mark's centre below the safe area.
    var centerY: CGFloat = PortfolioTheme.Sky.centerY {
        didSet { if centerY != oldValue { setNeedsLayout() } }
    }

    /// Height of the safe area above the sky's content (the sky runs under the status bar).
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { setNeedsLayout() } }
    }

    /// How far the header goes on past the sky's trailing edge: over the page beside this one, on a screen with two.
    var overhang: CGFloat = 0 {
        didSet { if overhang != oldValue { setNeedsLayout() } }
    }

    /// Where the rings show: whole down to the card's top edge, gone where the sky ends. It stays where it is while
    /// the scene moves under it.
    private let edges = CAGradientLayer()
    /// Everything that is drawn; the page's scroll moves it as one.
    private let stage = PortfolioLayerView()
    private let chart = PearlChartView()
    let plain = PortfolioPlainRings()
    let labels = PortfolioRingLabels()
    /// The token's coin, over the mark.
    private let coin = PortfolioTokenIconView(size: 2 * PearlChartGeometry.markRadius + 2)
    private var usesChart: Bool { chart.isAvailable }
    private let markTouch = UIImpactFeedbackGenerator(style: .light)
    private var isReading = false
    private var scrollOffset: CGFloat = 0
    private var model = PortfolioSkyModel()
    private var tilt: CGPoint = .zero
    private var laidOutSize: CGSize = .zero
    private var laidOutInset: CGFloat = -1
    private var laidOutOverhang: CGFloat = 0
    private var wantsLoops = false
    private var laidKeys: [String] = []
    private var pendingRise = true
    private var pendingLaying = false
    private var observers: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        edges.colors = [UIColor.clear, .black, .black, .clear].map(\.cgColor)
        layer.mask = edges
        [stackAnchor, stage].forEach {
            $0.isUserInteractionEnabled = false
            addSubview($0)
        }
        stackAnchor.isHidden = true
        stage.layer.addSublayer(plain.layer)
        stage.addSubview(chart)
        stage.addSubview(labels)
        coin.translatesAutoresizingMaskIntoConstraints = true
        coin.bounds.size = CGSize(width: 2 * PearlChartGeometry.markRadius + 2, height: 2 * PearlChartGeometry.markRadius + 2)
        coin.isHidden = true
        stage.addSubview(coin)
        chart.lapDuration = PortfolioTheme.Sky.sheenLap
        chart.onUnavailable = { [weak self] in self?.fallBackToPlainRings() }
        chart.isHidden = !usesChart
        plain.layer.isHidden = usesChart

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
        markTouch.prepare()
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) {
                [weak self] _ in self?.updateLoops()
            },
            center.addObserver(forName: .neonFxChanged, object: nil, queue: .main) { [weak self] _ in
                self?.applyTheme()
                self?.updateLoops()
            }
        ]
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: Geometry

    /// The mark's centre in the sky's coordinates, before the parallax moves it.
    var markCenter: CGPoint {
        CGPoint(x: bounds.midX, y: topInset + centerY)
    }

    /// What the rings fill, in the sky's coordinates: all of it, the room above it that a page pulled down shows, and
    /// the overhang.
    var ringsFrame: CGRect {
        let above = PortfolioTheme.Sky.overscan
        let leading = effectiveUserInterfaceLayoutDirection == .rightToLeft ? overhang : 0
        return CGRect(x: -leading, y: -above, width: bounds.width + overhang, height: bounds.height + above)
    }

    /// The stack as drawn now: it moves and leans with the tilt.
    var pose: PortfolioRingPose {
        let shift = stackAnchor.transform
        return PortfolioRingPose(center: CGPoint(x: markCenter.x + shift.tx, y: markCenter.y + shift.ty), tilt: tilt)
    }

    // MARK: Updates

    func apply(_ newModel: PortfolioSkyModel, animated: Bool) {
        let ringsChanged = newModel.rings != model.rings
        let highlightChanged = newModel.highlightedKey != model.highlightedKey
        coin.isHidden = newModel.coin == nil
        newModel.coin.map(coin.configure)
        model.coin = newModel.coin
        guard ringsChanged || highlightChanged else { return }
        model = newModel
        applyPieces(animated: animated && !ringsChanged)
        guard ringsChanged else { return }
        labels.set(model.rings)
        labels.highlight(model.highlightedKey, animated: false)
        labels.place(pose)
        // The chart lays itself once per set of pieces (first data, another wallet), not for every new price.
        let keys = model.rings.groups.map { $0.network.rawValue + "|" + $0.key }
        guard keys != laidKeys else { return }
        laidKeys = keys
        pendingLaying = !keys.isEmpty
        runIntroIfReady()
    }

    func applyTheme() {
        chart.isDarkPage = PortfolioTheme.isDark
        plain.applyTheme(dark: PortfolioTheme.isDark)
        labels.setNeedsDisplay()
    }

    /// Leans the stack and slides its light with the deflection.
    func setTilt(x: CGFloat, y: CGFloat) {
        tilt = CGPoint(x: x, y: y)
        placeStack()
    }

    private func placeStack() {
        let pose = self.pose
        let origin = chart.frame.origin
        chart.markCenter = CGPoint(x: pose.center.x - origin.x, y: pose.center.y - origin.y)
        chart.tilt = tilt
        if !usesChart { plain.place(pose) }
        labels.place(pose)
        coin.center = pose.center
        updateScroll()
    }

    /// The shader would not build on this device: the plain drawing takes over.
    private func fallBackToPlainRings() {
        chart.isHidden = true
        plain.layer.isHidden = false
        plain.reach(ringsFrame, from: markCenter)
        applyPieces(animated: false)
        placeStack()
        updateLoops()
    }

    /// How far the stack sits below its rest because the page has scrolled.
    private var scrollLag: CGFloat { max(scrollOffset, 0) * 0.24 }

    /// Scrolling moves the finished picture and draws no new frame: the stack lags, or swells about its centre.
    private func updateScroll() {
        // The rings above the screen are drawn once the page is pulled down to show them.
        chart.hiddenTop = scrollOffset < 0 ? 0 : PortfolioTheme.Sky.overscan - PortfolioTheme.Sky.overscanReady
        let swell = 1 + min(max(-scrollOffset, 0), 140) / 140 * 0.14
        let x = pose.center.x - bounds.midX
        let y = pose.center.y - bounds.midY
        stage.transform = CGAffineTransform(translationX: x, y: y + scrollLag)
            .scaledBy(x: swell, y: swell)
            .translatedBy(x: -x, y: -y)
    }

    /// Balances are being read: a pulse runs out through the discs, and the scene flares once when it ends.
    func setReading(_ reading: Bool) {
        if isReading, !reading { chart.flare() }
        isReading = reading
        updateLoops()
    }

    /// A wave runs out through the shell from under the mark: the coins on the ring hop as it passes them.
    func ripple(strength: CGFloat = 1) {
        guard LitMotion.allowed, window != nil else { return }
        coin.layer.add(PortfolioPlainRings.dip(strength: strength), forKey: "dip")
        if usesChart {
            guard let wait = chart.ripple(strength: strength, passing: PearlChartGeometry.groupMiddle) else { return }
            labels.hop(after: wait, strength: strength)
        } else {
            plain.dip(strength: strength)
            labels.hop(after: 0.18, strength: strength)
        }
    }

    /// The page moved under the sky: the stack lags behind it, so the card slides over it; pulled down past
    /// the top, the stack swells towards the viewer.
    func setScroll(offset: CGFloat) {
        guard scrollOffset != offset else { return }
        scrollOffset = offset
        updateScroll()
    }

    /// Runs the sheen round the rings while the sky is on screen (and the effect tier and Reduce Motion allow
    /// looping motion).
    func setLooping(_ on: Bool) {
        wantsLoops = on
        updateLoops()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLoops()
        runIntroIfReady()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOutSize || topInset != laidOutInset || overhang != laidOutOverhang else { return }
        laidOutSize = bounds.size
        laidOutInset = topInset
        laidOutOverhang = overhang
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Set this way because the views carry transforms.
        for view in [stackAnchor, stage] as [UIView] {
            view.bounds = CGRect(origin: .zero, size: bounds.size)
            view.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
        chart.frame = ringsFrame
        chart.quietTop = PortfolioTheme.Sky.overscan + topInset
        labels.frame = stage.bounds
        plain.layer.frame = stage.bounds
        if !usesChart { plain.reach(ringsFrame, from: markCenter) }
        edges.frame = ringsFrame
        let height = max(ringsFrame.height, 1)
        let sinking = PortfolioTheme.Sky.skirt + PortfolioTheme.Sky.cardOverlap
        edges.locations = [0, PortfolioTheme.Sky.overscanFade / height, max(1 - sinking / height, 0), 1] as [NSNumber]
        placeStack()
        CATransaction.commit()
    }

    private func applyPieces(animated: Bool) {
        func pieces(_ ring: [PortfolioRingPiece]) -> [PearlChartView.Piece] {
            ring.map { piece in
                PearlChartView.Piece(start: CGFloat(piece.start) * 2 * .pi, sweep: CGFloat(piece.sweep) * 2 * .pi,
                                     color: PortfolioTheme.color(for: piece.slot),
                                     strength: model.rings.isLit(piece, highlighting: model.highlightedKey) ? 1 : 0,
                                     lift: piece.key == model.highlightedKey ? 1 : 0)
            }
        }
        let groups = pieces(model.rings.groups)
        let networks = pieces(model.rings.networks)
        chart.setPieces(groups: groups, networks: networks)
        if !usesChart { plain.set(groups: groups, networks: networks, animated: animated) }
        labels.highlight(model.highlightedKey, animated: animated)
    }

    /// The discs spread from under the mark the first time the sky is seen, and the chart is laid on them.
    private func runIntroIfReady() {
        guard window != nil else { return }
        let rises = pendingRise
        if pendingRise {
            pendingRise = false
            if usesChart { chart.runRise(duration: PortfolioTheme.Sky.rise) }
        }
        guard pendingLaying else { return }
        pendingLaying = false
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        if usesChart { chart.runLaying(duration: PortfolioTheme.Sky.laying) }
        let wait = usesChart && rises ? PortfolioTheme.Sky.rise * 0.55 : 0
        labels.popIn(after: wait, over: PortfolioTheme.Sky.laying)
    }

    /// The whole entrance again: the mark has just been set down here by the PIN screen.
    func replayIntro() {
        pendingRise = true
        pendingLaying = !model.rings.isEmpty
        runIntroIfReady()
    }

    private func updateLoops() {
        let runs = usesChart && wantsLoops && window != nil && FxPolicy.current.litMotion
        chart.isSheenRunning = runs
        chart.isPulsing = runs && isReading
    }

    // MARK: Touch

    /// The mark is under this point.
    func isMark(at point: CGPoint) -> Bool {
        let center = pose.center
        return hypot(point.x - center.x, point.y - scrollLag - center.y) <= PearlChartGeometry.markRadius + 4
    }

    /// The piece under a point, or nothing: the mark, the white of the discs and the sky are none.
    func pieceKey(at point: CGPoint) -> String? {
        guard !model.rings.isEmpty else { return nil }
        // The page's scroll leaves the stack behind.
        let touch = CGPoint(x: point.x, y: point.y - scrollLag)
        guard let place = pose.place(of: touch, slop: PortfolioTheme.Sky.tapSlop) else { return nil }
        let pieces = place.ring == .groups ? model.rings.groups : model.rings.networks
        return (pieces.first { place.turn >= $0.start && place.turn < $0.end } ?? pieces.last)?.key
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if isMark(at: point) {
            guard LitMotion.allowed else { return }
            markTouch.impactOccurred()
            markTouch.prepare()
            ripple()
        } else if let key = pieceKey(at: point) {
            onPieceTap?(key)
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        // Only the mark and the rings take touches; everything else falls through to the controls above.
        isMark(at: point) || pieceKey(at: point) != nil
    }
}

/// What the rings wear: a coin of the token on each piece of the outer ring that has room for it, and each network's
/// name let into its piece: of the inner ring, or of the outer one where that is the only one.
final class PortfolioRingLabels: UIView {
    struct Coin {
        var piece: PortfolioRingPiece
        let view: PortfolioRingCoin
    }

    private var rings = PortfolioRings.empty
    private var highlighted: String?
    private(set) var coins: [Coin] = []
    private let names = PortfolioRingNames(on: .networks)
    private let outerNames = PortfolioRingNames(on: .groups)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        addSubview(names)
        addSubview(outerNames)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// The names this ring has room for, in its pieces' order.
    var shownNames: [String] { [names, outerNames].flatMap { names in names.pieces.compactMap(names.fittingName) } }

    func set(_ newRings: PortfolioRings) {
        rings = newRings
        let roomy = rings.groups.filter { piece in
            piece.icon != nil && CGFloat(piece.sweep) * 2 * .pi * PearlChartGeometry.groupMiddle >= PortfolioTheme.Sky.coinRoom
        }
        while coins.count > roomy.count { coins.removeLast().view.removeFromSuperview() }
        for (index, piece) in roomy.enumerated() {
            if index < coins.count {
                coins[index].piece = piece
            } else {
                let view = PortfolioRingCoin()
                addSubview(view)
                coins.append(Coin(piece: piece, view: view))
            }
            coins[index].view.layer.removeAllAnimations()
            coins[index].view.configure(piece)
        }
        names.set(rings, pieces: rings.networks)
        outerNames.set(rings, pieces: rings.networks.isEmpty ? rings.groups : [])
    }

    func highlight(_ key: String?, animated: Bool) {
        highlighted = key
        [names, outerNames].forEach { $0.highlighted = key }
        let changes = { [self] in
            for coin in coins {
                coin.view.alpha = rings.isLit(coin.piece, highlighting: key) ? 1 : PortfolioTheme.Sky.dimmedCoin
            }
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: NeonMotion.base, delay: 0, options: .beginFromCurrentState, animations: changes)
        } else {
            changes()
        }
    }

    func place(_ pose: PortfolioRingPose) {
        for coin in coins { coin.view.center = pose.point(coin.piece.middle, on: .groups) }
        [names, outerNames].forEach { $0.center = pose.center(of: $0.ring) }
    }

    /// The coins are set down as the laying reaches them, and the names come up with the inner ring.
    func popIn(after wait: CFTimeInterval, over duration: CFTimeInterval) {
        let now = CACurrentMediaTime()
        func show(_ layer: CALayer, at turn: Double, from scale: CGFloat) {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = scale
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            let pop = CAAnimationGroup()
            pop.animations = [grow, fade]
            pop.beginTime = now + wait + duration * Self.time(reaching: turn)
            pop.duration = 0.26
            pop.fillMode = .backwards
            pop.timingFunction = NeonMotion.standard
            layer.add(pop, forKey: "laid")
        }
        for coin in coins { show(coin.view.layer, at: coin.piece.middle, from: 0.4) }
        [names, outerNames].forEach { show($0.layer, at: 0.8, from: 1) }
    }

    /// The wave under them lifts the coins and sets them down.
    func hop(after wait: CFTimeInterval, strength: CGFloat) {
        let hop = CAKeyframeAnimation(keyPath: "transform.scale")
        hop.values = [1, 1 + 0.16 * strength, 1]
        hop.keyTimes = [0, 0.4, 1]
        hop.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeInEaseOut)]
        hop.duration = 0.34
        hop.beginTime = CACurrentMediaTime() + max(wait - 0.12, 0)
        for coin in coins { coin.view.layer.add(hop, forKey: "hop") }
    }

    /// When the laying, which eases in and out, gets to a turn of the ring: both from 0 to 1.
    static func time(reaching turn: Double) -> Double {
        0.5 - sin(asin(1 - 2 * min(max(turn, 0), 1)) / 3)
    }

    override func setNeedsDisplay() {
        super.setNeedsDisplay()
        [names, outerNames].forEach { $0.setNeedsDisplay() }
    }
}

/// A token's coin on its piece of the ring: its icon in a white rim, standing a hair above the shell.
final class PortfolioRingCoin: UIView {
    private let face = UIImageView()
    private let letters = UILabel()
    private static let rim: CGFloat = 1.4

    init() {
        let side = PortfolioTheme.Sky.coin
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        isAccessibilityElement = false
        backgroundColor = .white
        layer.cornerRadius = side / 2
        layer.shadowColor = UIColor(portfolioHex: 0x3A2F2B).cgColor
        layer.shadowOpacity = 0.34
        layer.shadowRadius = 1.8
        layer.shadowOffset = CGSize(width: 0.5, height: 1.2)
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        face.frame = bounds.insetBy(dx: Self.rim, dy: Self.rim)
        face.contentMode = .scaleAspectFit
        face.layer.cornerRadius = face.bounds.width / 2
        face.clipsToBounds = true
        letters.frame = face.bounds.insetBy(dx: 1, dy: 1)
        letters.textAlignment = .center
        letters.textColor = .white
        letters.adjustsFontSizeToFitWidth = true
        letters.minimumScaleFactor = 0.4
        addSubview(face)
        face.addSubview(letters)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ piece: PortfolioRingPiece) {
        let size = face.bounds.width
        let image: UIImage?
        switch piece.icon {
        case let .token(_, _, source): image = PortfolioIconCache.image(for: source, size: size)
        case let .network(network): image = PortfolioBadges.network(network, size: size)
        case let .wallet(id, name): image = PortfolioBadges.wallet(id: id, name: name, size: size)
        case .allWallets: image = PortfolioBadges.allWallets(size: size)
        case nil: image = nil
        }
        face.image = image
        face.backgroundColor = image == nil ? PortfolioTheme.color(for: piece.slot) : .clear
        letters.isHidden = image != nil
        letters.text = String(piece.title.prefix(3))
        letters.font = FontType.textBoldXS.font.withSize(7)
    }
}

/// The networks' names, set along their ring. Drawn when they change; the tilt only moves the picture.
private final class PortfolioRingNames: UIView {
    let ring: PortfolioRingPose.Ring
    private(set) var pieces: [PortfolioRingPiece] = []
    private var rings = PortfolioRings.empty
    var highlighted: String? { didSet { if highlighted != oldValue { setNeedsDisplay() } } }

    private static let tracking: CGFloat = 0.7
    private let font: UIFont

    init(on ring: PortfolioRingPose.Ring) {
        self.ring = ring
        font = FontType.textBoldXS.font.withSize(ring == .networks ? 9.5 : 10)
        let side = 2 * (ring == .networks ? PearlChartGeometry.networkDisc : PearlChartGeometry.groupDisc)
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func set(_ newRings: PortfolioRings, pieces newPieces: [PortfolioRingPiece]) {
        guard newRings != rings else { return }
        rings = newRings
        pieces = newPieces
        setNeedsDisplay()
    }

    private func width(_ text: String) -> CGFloat {
        text.reduce(0) { $0 + (String($1) as NSString).size(withAttributes: [.font: font]).width + Self.tracking }
    }

    /// The network's name if its piece has room for it, its last word if only that fits ("SORA Nexus", "Nexus").
    func fittingName(_ piece: PortfolioRingPiece) -> String? {
        let room = CGFloat(piece.sweep) * 2 * .pi * ring.middle - 10
        let short = piece.title.split(separator: " ").last.map(String.init)
        return [piece.title, short].compactMap { $0 }.first { width($0) <= room }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        for piece in pieces {
            guard let name = fittingName(piece) else { continue }
            draw(name, at: CGFloat(piece.middle) * 2 * .pi,
                 lit: rings.isLit(piece, highlighting: highlighted), in: context)
        }
    }

    private func draw(_ name: String, at middle: CGFloat, lit: Bool, in context: CGContext) {
        let shadow = NSShadow()
        shadow.shadowColor = UIColor.black.withAlphaComponent(0.55)
        shadow.shadowBlurRadius = 1.6
        shadow.shadowOffset = CGSize(width: 0, height: 0.6)
        var attributes: [NSAttributedString.Key: Any] = [.font: font,
                                                         .foregroundColor: lit ? UIColor.white : PortfolioTheme.textTertiary]
        if lit { attributes[.shadow] = shadow }
        // Under the mark the letters turn over, so the name still reads from left to right.
        let turnsOver = cos(middle) < -0.2
        let radius = ring.middle
        var along = -width(name) / 2
        for character in name {
            let letter = String(character) as NSString
            let size = letter.size(withAttributes: attributes)
            let advance = size.width + Self.tracking
            let angle = middle + (turnsOver ? -1 : 1) * (along + advance / 2) / radius
            along += advance
            context.saveGState()
            context.translateBy(x: bounds.midX + radius * sin(angle), y: bounds.midY - radius * cos(angle))
            context.rotate(by: turnsOver ? angle + .pi : angle)
            letter.draw(at: CGPoint(x: -size.width / 2, y: -font.ascender + font.capHeight / 2),
                        withAttributes: attributes)
            context.restoreGState()
        }
    }
}

/// The same scene in plain layers, for a device without the shader: white discs, pieces in their colours under a fixed
/// silk, and the mark.
final class PortfolioPlainRings {
    /// One ring's pieces and the silk over them.
    private final class Band {
        let layer = CALayer()
        let silk = CAGradientLayer()
        private(set) var pieces: [CAShapeLayer] = []
        private let middle: CGFloat
        private let half: CGFloat

        init(middle: CGFloat, half: CGFloat) {
            self.middle = middle
            self.half = half
            let side = 2 * (middle + half + 2)
            layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            // A few soft streaks of light that cross the band, the same on every piece.
            silk.frame = layer.bounds
            silk.type = .conic
            silk.startPoint = CGPoint(x: 0.5, y: 0.5)
            silk.endPoint = CGPoint(x: 0.5, y: 0)
            let streaks: [CGFloat] = [0.02, 0.26, 0.06, 0.34, 0.10, 0.04, 0.28, 0.02, 0.18, 0.36, 0.08, 0.22, 0.02]
            silk.colors = streaks.map { UIColor.white.withAlphaComponent($0).cgColor }
            let mask = CAShapeLayer()
            mask.frame = layer.bounds
            mask.fillColor = nil
            mask.strokeColor = UIColor.black.cgColor
            mask.lineWidth = half * 2
            mask.path = arc(from: 0, sweep: 2 * .pi)
            silk.mask = mask
            silk.isHidden = true
            layer.addSublayer(silk)
        }

        private func arc(from: CGFloat, sweep: CGFloat) -> CGPath {
            UIBezierPath(arcCenter: CGPoint(x: layer.bounds.midX, y: layer.bounds.midY), radius: middle,
                         startAngle: from - .pi / 2, endAngle: from + sweep - .pi / 2, clockwise: true).cgPath
        }

        func set(_ newPieces: [PearlChartView.Piece]) {
            while pieces.count > newPieces.count { pieces.removeLast().removeFromSuperlayer() }
            while pieces.count < newPieces.count {
                let shape = CAShapeLayer()
                shape.frame = layer.bounds
                shape.fillColor = nil
                shape.lineCap = .butt
                layer.insertSublayer(shape, below: silk)
                pieces.append(shape)
            }
            silk.isHidden = newPieces.isEmpty
            for (shape, piece) in zip(pieces, newPieces) {
                let gap = piece.sweep > 2 * .pi - 0.001 ? 0 : PearlChartGeometry.gap / middle
                shape.path = arc(from: piece.start + gap / 2, sweep: max(piece.sweep - gap, 0.01))
                shape.strokeColor = piece.color.cgColor
                shape.opacity = piece.strength > 0.5 ? 1 : 0.16
                shape.lineWidth = half * 2 + (piece.lift > 0.5 ? 2.6 : 0)
            }
        }
    }

    let layer = CALayer()
    /// Counted from the collar outwards; each lies on the one after it.
    private var discs: [CALayer] = []
    private var isDark = false
    private let groups = Band(middle: PearlChartGeometry.groupMiddle, half: PearlChartGeometry.groupHalf)
    private let networks = Band(middle: PearlChartGeometry.networkMiddle, half: PearlChartGeometry.networkHalf)
    private let mark = CALayer()
    var groupLayers: [CAShapeLayer] { groups.pieces }
    var networkLayers: [CAShapeLayer] { networks.pieces }

    init() {
        lay(to: 5)
        // Each ring's pieces lie on its disc, under the next one in.
        layer.insertSublayer(groups.layer, above: discs[2])
        layer.insertSublayer(networks.layer, above: discs[1])
        let side = 2 * PearlChartGeometry.markRadius
        mark.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        mark.contents = SacredPlanet.image(diameter: side, scale: UIScreen.main.scale).cgImage
        mark.shadowColor = UIColor(portfolioHex: 0x6E1A16).cgColor
        mark.shadowOpacity = 0.34
        mark.shadowRadius = 4
        mark.shadowOffset = CGSize(width: 2, height: 3.4)
        mark.shadowPath = UIBezierPath(ovalIn: mark.bounds).cgPath
        layer.addSublayer(mark)
        applyTheme(dark: false)
    }

    /// Lays discs out to `widest`, each under the one before it.
    private func lay(to widest: Int) {
        while discs.count > widest + 1 { discs.removeLast().removeFromSuperlayer() }
        while discs.count <= widest {
            let disc = CALayer()
            let radius = PearlChartGeometry.radius(ofDisc: discs.count)
            disc.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            disc.cornerRadius = radius
            disc.borderWidth = 0.5
            disc.shadowColor = UIColor(portfolioHex: 0x3A2F2B).cgColor
            disc.shadowOpacity = 0.16
            disc.shadowRadius = 3.5
            disc.shadowOffset = CGSize(width: 1.6, height: 2.6)
            disc.shadowPath = UIBezierPath(ovalIn: disc.bounds).cgPath
            layer.insertSublayer(disc, at: 0)
            discs.append(disc)
        }
    }

    /// Lays as many discs as it takes to cover `frame` round a mark at `center`.
    func reach(_ frame: CGRect, from center: CGPoint) {
        let reach = hypot(max(center.x - frame.minX, frame.maxX - center.x), max(center.y - frame.minY, frame.maxY - center.y))
        let widest = PearlChartGeometry.widestDisc(reaching: reach)
        guard widest != discs.count - 1 else { return }
        lay(to: widest)
        applyTheme(dark: isDark)
    }

    func applyTheme(dark: Bool) {
        isDark = dark
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, disc) in discs.enumerated() {
            let shell = dark ? UIColor(portfolioHex: 0x343438) : UIColor(portfolioHex: 0xF3F1EE)
            disc.backgroundColor = shell.withAlphaComponent(PearlChartGeometry.body(ofDisc: index)).cgColor
            disc.borderColor = UIColor.white.withAlphaComponent(dark ? 0.12 : 0.85).cgColor
        }
        CATransaction.commit()
    }

    func set(groups newGroups: [PearlChartView.Piece], networks newNetworks: [PearlChartView.Piece], animated: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(NeonMotion.base)
        CATransaction.setAnimationTimingFunction(NeonMotion.standard)
        CATransaction.setDisableActions(!animated || UIAccessibility.isReduceMotionEnabled)
        groups.set(newGroups)
        networks.set(newNetworks)
        CATransaction.commit()
    }

    /// The mark gives and springs back, as the shader's does.
    func dip(strength: CGFloat) { mark.add(Self.dip(strength: strength), forKey: "dip") }

    static func dip(strength: CGFloat) -> CAAnimation {
        let dip = CAKeyframeAnimation(keyPath: "transform.scale")
        dip.values = [1, 1 - 0.09 * strength, 1 + 0.02 * strength, 1]
        dip.keyTimes = [0, 0.22, 0.6, 1]
        dip.duration = 0.5
        return dip
    }

    func place(_ pose: PortfolioRingPose) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, disc) in discs.enumerated() {
            let depth = CGFloat(index) * PearlChartGeometry.networkDepth * PearlChartGeometry.lean
            disc.position = CGPoint(x: pose.center.x - pose.tilt.x * depth, y: pose.center.y - pose.tilt.y * depth)
        }
        groups.layer.position = pose.center(of: .groups)
        networks.layer.position = pose.center(of: .networks)
        // The silk turns a little with the tilt, as the shell's does.
        let turn = CATransform3DMakeRotation((pose.tilt.x - 0.6 * pose.tilt.y) * 0.9, 0, 0, 1)
        groups.silk.transform = turn
        networks.silk.transform = turn
        mark.position = pose.center
        CATransaction.commit()
    }
}

/// A plain container whose transform the parallax controller drives.
final class PortfolioLayerView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

// MARK: - Arrival from the PIN screen

extension PortfolioSkyView {
    /// Where the mark is drawn, in this view.
    var markFrame: CGRect {
        let radius = PearlChartGeometry.markRadius
        return CGRect(x: markCenter.x - radius, y: markCenter.y - radius, width: radius * 2, height: radius * 2)
    }

    fileprivate static func first(in view: UIView) -> PortfolioSkyView? {
        // A token's coin is not where the mark lands.
        if let sky = view as? PortfolioSkyView { return sky.model.coin == nil ? sky : nil }
        for subview in view.subviews {
            if let sky = first(in: subview) { return sky }
        }
        return nil
    }
}

/// Hands the mark that flies in from the PIN screen to the home's own. The home's sky stays unseen
/// until the flying one lands on it, so there are never two marks; then the discs spread from under it.
@MainActor
final class PortfolioArrival {
    private weak var sky: PortfolioSkyView?
    private var homeSeen: CFTimeInterval?

    func destination(in window: UIWindow?) -> SacredUnlockFlight.Destination {
        guard let window else { return .nowhere }
        guard let home = window.rootViewController as? MainTabBarViewController, home.isViewLoaded else {
            return .waiting
        }
        if let sky = PortfolioSkyView.first(in: home.view), sky.window === window, sky.bounds.width > 0 {
            self.sky = sky
            sky.alpha = 0
            return .planet(sky.convert(sky.markFrame, to: window))
        }
        // The home is up. One that shows no sky has nowhere to land; its first layout gets a moment.
        let now = CACurrentMediaTime()
        guard let seen = homeSeen else {
            homeSeen = now
            return .waiting
        }
        return now - seen > 0.4 ? .nowhere : .waiting
    }

    func landed() {
        guard let sky else { return }
        sky.replayIntro()
        UIView.animate(withDuration: SacredGeometry.beat(1)) { sky.alpha = 1 }
    }
}
