// SPDX-License-Identifier: Apache-2.0
import SoraUIKit
import UIKit
import XCTest
@testable import SoraPassport

/// The figures and proportions the motion is built on, the launch scene's numbers, the PIN screen's
/// lock ring, the seal on a sent transaction, and that the traced launch scene builds and draws.
@MainActor
final class SacredMotionTests: XCTestCase {
    private func shapes(in layer: CALayer) -> [CAShapeLayer] {
        (layer.sublayers ?? []).flatMap { ([$0 as? CAShapeLayer].compactMap { $0 }) + shapes(in: $0) }
    }

    /// The nearest any straight stroke of a path comes to the origin.
    private func nearestStraightStroke(_ path: CGPath) -> CGFloat {
        var nearest = CGFloat.greatestFiniteMagnitude
        var current = CGPoint.zero
        var start = CGPoint.zero
        func measure(_ a: CGPoint, _ b: CGPoint) {
            let ab = CGPoint(x: b.x - a.x, y: b.y - a.y)
            let length = ab.x * ab.x + ab.y * ab.y
            let along = length > 0 ? min(1, max(0, -(a.x * ab.x + a.y * ab.y) / length)) : 0
            nearest = min(nearest, hypot(a.x + ab.x * along, a.y + ab.y * along))
        }
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint:
                current = element.points[0]
                start = current
            case .addLineToPoint:
                measure(current, element.points[0])
                current = element.points[0]
            case .addQuadCurveToPoint:
                current = element.points[1]
            case .addCurveToPoint:
                current = element.points[2]
            case .closeSubpath:
                current = start
            @unknown default:
                break
            }
        }
        return nearest
    }

    // MARK: Figures and proportions

    func testBeatsStepByTheGoldenRatio() {
        XCTAssertEqual(SacredGeometry.beat(0), 0.110, accuracy: 0.0001)
        for step in 0..<5 {
            XCTAssertEqual(SacredGeometry.beat(step + 1) / SacredGeometry.beat(step), Double(SacredGeometry.phi), accuracy: 0.0001)
        }
        XCTAssertEqual(SacredGeometry.yamato * SacredGeometry.yamato, 2, accuracy: 0.0001)
    }

    func testTheSeedsSixCirclesStandOnAHexagonAndMeetInTheMiddle() {
        let centres = SacredGeometry.seedCentres(radius: 100)
        XCTAssertEqual(centres.count, 6)
        XCTAssertEqual(centres[0].x, 0, accuracy: 0.001)
        XCTAssertEqual(centres[0].y, -50, accuracy: 0.001, "the first stands at the top")
        XCTAssertGreaterThan(centres[1].x, 0, "and they go round clockwise")
        for (index, centre) in centres.enumerated() {
            XCTAssertEqual(hypot(centre.x, centre.y), 50, accuracy: 0.001)
            let next = centres[(index + 1) % 6]
            XCTAssertEqual(hypot(next.x - centre.x, next.y - centre.y), 50, accuracy: 0.001, "a hexagon's side")
            // Each circle is drawn from the middle, where the planet hides its start.
            let first = SacredGeometry.seedCircle(index, radius: 100).currentPoint
            XCTAssertEqual(hypot(first.x, first.y), 0, accuracy: 0.001)
        }
        XCTAssertEqual(SacredGeometry.shippoCentres(radius: 90).count, 19)
    }

    func testNoStraightStrokeComesNearTheMiddle() {
        // The red disc sits in the middle of every figure; lines leaving a red disc read as a flag.
        for figure in SacredGeometry.Figure.allCases {
            let path = SacredGeometry.path(for: figure, radius: 100)
            XCTAssertGreaterThan(nearestStraightStroke(path), 45, "\(figure)")
            XCTAssertLessThanOrEqual(path.boundingBoxOfPath.width, 213, "\(figure) stays in its circle")
        }
    }

    // MARK: The launch scene in plain layers

    private func animated(_ view: UIView) -> [CALayer] {
        (view.layer.sublayers ?? []).filter { !($0.animationKeys() ?? []).isEmpty }
    }

    func testThePlainSceneSpreadsItsRingsWaitsAndSetsTheMarkDown() throws {
        let view = SacredRingsView(frame: CGRect(x: 0, y: 0, width: 402, height: 874))
        let landing = SacredEmblemLayout.Placement(centre: CGPoint(x: 201, y: 152), ringRadius: 66)
        view.landing = landing
        let layers = try XCTUnwrap(view.layer.sublayers)
        XCTAssertEqual(layers.count, SacredTenmonScene.ringCount + 1, "seven rings and the mark")
        let mark = try XCTUnwrap(layers.last)

        var spread = false
        view.playIntro { spread = true }
        XCTAssertEqual(view.phase, .intro)
        XCTAssertFalse(spread, "the phase ends on the clock, not at once")
        XCTAssertEqual(animated(view).count, layers.count, "every layer is handed its keyframes ahead")
        XCTAssertEqual(view.placement, landing)

        // At rest: the rings lie spread, each inside the one before it, the mark in the middle on top.
        view.rest()
        XCTAssertEqual(view.phase, .holding)
        XCTAssertTrue(animated(view).isEmpty, "nothing moves at rest")
        let rest = CGFloat(SacredTenmonScene.restRadius(width: 402, height: 874))
        XCTAssertEqual(mark.bounds.width, rest * 2, accuracy: 0.01)
        XCTAssertEqual(mark.position, CGPoint(x: 201, y: 437))
        XCTAssertEqual(mark.opacity, 1)
        let rings = Array(layers.dropLast())
        for (outer, inner) in zip(rings, rings.dropFirst()) {
            XCTAssertGreaterThan(outer.bounds.width, inner.bounds.width, "outermost first, so each lies on the last")
        }
        XCTAssertTrue(rings.allSatisfy { $0.opacity == 1 && $0.position == mark.position })
        XCTAssertGreaterThan(try XCTUnwrap(rings.last).bounds.width, mark.bounds.width)
        XCTAssertNotNil(mark.contents, "the mark is the logo")

        // Arrived: the mark alone on the plain page, the size and place the next screen shows it.
        view.showArrival()
        XCTAssertEqual(view.phase, .arrived)
        XCTAssertTrue(animated(view).isEmpty)
        XCTAssertTrue(rings.allSatisfy { $0.opacity == 0 })
        XCTAssertEqual(mark.position, landing.centre)
        XCTAssertEqual(mark.frame.width, landing.planetRadius * 2, accuracy: 0.01)
        XCTAssertEqual(mark.shadowOpacity, 0, "flat, as the PIN screen's own mark is")
    }

    func testThePlainSceneRunsEachPhaseOnTheClock() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 667))
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window.windowScene = scene
        }
        let view = SacredRingsView(frame: window.bounds)
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        var spread = false
        var landed = false
        view.playIntro { spread = true }
        try await Task.sleep(nanoseconds: UInt64((SacredTenmonScene.introDuration + 0.3) * 1_000_000_000))
        XCTAssertTrue(spread)
        XCTAssertEqual(view.phase, .holding)
        XCTAssertFalse(animated(view).isEmpty, "the pulse runs while it waits")
        view.playOutro { landed = true }
        XCTAssertEqual(view.phase, .outro)
        try await Task.sleep(nanoseconds: UInt64((SacredTenmonScene.outroDuration + 0.3) * 1_000_000_000))
        XCTAssertTrue(landed)
        XCTAssertEqual(view.phase, .arrived)
        // A view with no size has nothing to play and says so at once.
        var skipped = false
        SacredRingsView(frame: .zero).playIntro { skipped = true }
        XCTAssertTrue(skipped)
    }

    // MARK: Where the emblem stands

    func testTheEmblemStandsAboveThePinTitleAndShortScreensGoWithout() throws {
        let tall = try XCTUnwrap(SacredEmblemLayout.pinPlacement(
            bounds: CGRect(x: 0, y: 0, width: 402, height: 874), safeArea: UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0)))
        XCTAssertEqual(tall.ringRadius, 66)
        XCTAssertEqual(tall.centre, CGPoint(x: 201, y: 152))
        XCTAssertEqual(tall.planetRadius, 66 / 2.05, accuracy: 0.001)
        XCTAssertLessThan(tall.frame.maxY, 246, "clear of a one-line title")
        XCTAssertNil(SacredEmblemLayout.pinPlacement(
            bounds: CGRect(x: 0, y: 0, width: 375, height: 667), safeArea: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)),
            "the keypad and title leave no room on the shortest phones")
        let fallback = SacredEmblemLayout.fallback(
            bounds: CGRect(x: 0, y: 0, width: 375, height: 667), safeArea: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
        XCTAssertEqual((fallback.centre.y - 20) / 647, 1 - 1 / SacredGeometry.phi, accuracy: 0.001, "on the golden section")
    }

    // MARK: The lock ring

    func testEachSixthOfTheCodeDrawsOneMoreCircleAndTheLastClosesTheRim() {
        let emblem = SacredEmblemView(frame: CGRect(x: 0, y: 0, width: 136, height: 136))
        emblem.layoutIfNeeded()
        XCTAssertEqual(emblem.ringRadius, 66)
        XCTAssertFalse(emblem.isAccessibilityElement, "the dots say how much is entered; this only shows it")
        let lit = shapes(in: emblem.layer).filter { $0.lineWidth == 1.6 }
        XCTAssertEqual(lit.count, 7, "six circles and the rim")
        func drawn() -> Int { lit.filter { $0.strokeEnd == 1 }.count }
        XCTAssertEqual(drawn(), 0)
        emblem.setShare(3.0 / 6, animated: false)
        XCTAssertEqual(drawn(), 3)
        emblem.setShare(2.0 / 4, animated: false)
        XCTAssertEqual(drawn(), 3, "half of a four-digit code is half the ring")
        emblem.setShare(1, animated: false)
        XCTAssertEqual(drawn(), 7)
        emblem.showError(color: .systemRed)
        XCTAssertTrue(lit.allSatisfy { $0.strokeColor == UIColor.systemRed.cgColor && $0.strokeEnd == 1 })
        emblem.setShare(0, animated: false)
        XCTAssertEqual(drawn(), 0)
        XCTAssertTrue(lit.allSatisfy { $0.strokeColor == SacredInk.gold.cgColor }, "the next try starts clean")
        XCTAssertNotNil(emblem.planetView.image)
    }

    // MARK: The seal

    func testTheSealIsOpenInFlightClosedAndFlatWhenSettledAndStaysOpenWhenBroken() throws {
        let seal = SacredSealView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        seal.layoutIfNeeded()
        let layers = shapes(in: seal.layer)
        XCTAssertEqual(layers.count, 4)
        let ring = layers[1], square = layers[2], mark = layers[3]
        XCTAssertEqual(seal.state, .working)
        XCTAssertEqual(ring.strokeEnd, 0.82, accuracy: 0.001, "the circle of heaven is open")
        XCTAssertNil(square.fillColor)
        XCTAssertFalse(CATransform3DIsIdentity(square.transform), "the square of earth stands on its corner")
        XCTAssertNil(mark.path)

        seal.setState(.settled, animated: false)
        XCTAssertEqual(ring.strokeEnd, 1)
        XCTAssertTrue(CATransform3DIsIdentity(square.transform), "it has come down flat")
        XCTAssertEqual(square.fillColor, seal.settledColor.cgColor)
        XCTAssertNotNil(mark.path)

        seal.setState(.broken, animated: false)
        XCTAssertEqual(ring.strokeEnd, 0.82, accuracy: 0.001)
        XCTAssertEqual(ring.strokeColor, seal.brokenColor.cgColor)
        XCTAssertNil(square.fillColor)
    }

    // MARK: The traced scene

    private func scene(keepsMark: Bool = true) -> SacredTenmonScene {
        SacredTenmonScene(size: SIMD2(603, 1311), pixelsPerPoint: 1.5, landing: SIMD2(301.5, 228),
                          landingRadius: 48, page: SIMD3(0.925, 0.914, 0.89), keepsMark: keepsMark)
    }

    func testTheMarkComesDownOutOfTheLensAndTheRingsSpreadFromUnderIt() {
        let scene = scene()
        XCTAssertEqual(scene.rest, 0.155 * 603, accuracy: 0.001, "the mark is the logo's old share of the width")
        let first = scene.uniforms(.intro, progress: 0, clock: 0, waited: 0)
        XCTAssertEqual(first.lens.x, 301.5)
        XCTAssertEqual(first.lens.y, 655.5)
        XCTAssertEqual(first.lens.z, scene.rest * 3.6, accuracy: 0.01, "large and out of focus at the lens")
        XCTAssertEqual(first.lens.w, scene.rest)
        XCTAssertEqual(first.state.z, 1, "still at the lens: nothing of it is seen yet")
        XCTAssertEqual(first.state.x, 0, "no ring before it lands")
        XCTAssertEqual(SacredTenmonScene.markArriving(at: 0).seen, 0)

        let landed = SacredTenmonScene.markArriving(at: 0.26)
        XCTAssertEqual(landed.lift, 0, accuracy: 0.0001)
        XCTAssertEqual(landed.seen, 1)
        XCTAssertLessThan(SacredTenmonScene.markArriving(at: 0.36).scale, 1, "the page gives under it")
        XCTAssertEqual(SacredTenmonScene.markArriving(at: 1).scale, 1, accuracy: 0.0001)
        XCTAssertLessThan(SacredTenmonScene.bloom(at: 0.2), 0.0001, "the rings start as it lands")
        XCTAssertEqual(SacredTenmonScene.bloom(at: 1), 1)

        // Seven rings, each wider than the last and all wider than the mark; the outermost leaves
        // first, and every one has arrived when the clock has run out.
        for index in 0..<SacredTenmonScene.ringCount {
            XCTAssertEqual(SacredTenmonScene.ringSpread(index, bloom: 0), 0, accuracy: 0.0001)
            XCTAssertEqual(SacredTenmonScene.ringSpread(index, bloom: 1), 1, accuracy: 0.0001)
            XCTAssertLessThanOrEqual(SacredTenmonScene.ringSpread(index, bloom: 0.6), 1.06, "a twentieth over at most")
            XCTAssertGreaterThan(SacredTenmonScene.ringRadius(index), index == 0 ? 1.4 : SacredTenmonScene.ringRadius(index - 1))
        }
        XCTAssertGreaterThan(SacredTenmonScene.ringSpread(6, bloom: 0.1), 0)
        XCTAssertEqual(SacredTenmonScene.ringSpread(0, bloom: 0.1), 0, accuracy: 0.0001)
        // The outermost reaches the corners of a phone, so the rings fill the page.
        XCTAssertGreaterThan(SacredTenmonScene.ringRadius(6) * scene.rest, hypot(603, 1311) / 2 * 0.98)
    }

    func testNothingJumpsWhereThePhasesMeet() {
        let scene = scene()
        let spread = scene.uniforms(.intro, progress: 1, clock: 1, waited: 0)
        let waiting = scene.uniforms(.hold, progress: 0, clock: 1, waited: 0)
        XCTAssertEqual(spread.flight, waiting.flight)
        XCTAssertEqual(spread.lens, waiting.lens)
        XCTAssertEqual(spread.state, waiting.state)
        XCTAssertEqual(waiting.lens.z, scene.rest, "the mark at rest in the middle")
        XCTAssertEqual(waiting.state, SIMD4(1, 0, 0, 0))

        // Whenever the wait ends, the way out begins exactly where the wait stood.
        for waited: Float in [0, 0.4, 1.3, 2.75, 9] {
            let held = scene.uniforms(.hold, progress: 0, clock: 3, waited: waited, tilt: SIMD2(0.3, -0.2))
            let leaving = scene.uniforms(.outro, progress: 0, clock: 3, waited: waited, tilt: SIMD2(0.3, -0.2))
            XCTAssertEqual(held.flight, leaving.flight)
            XCTAssertEqual(held.lens, leaving.lens)
            XCTAssertEqual(held.state, leaving.state)
        }
    }

    func testTheMarkSetsDownWhereTheNextScreenShowsItAndTheRingsAreGone() {
        let end = scene().uniforms(.outro, progress: 1, clock: 2, waited: 1.7)
        XCTAssertEqual(end.lens.x, 301.5, accuracy: 0.001)
        XCTAssertEqual(end.lens.y, 228, accuracy: 0.001)
        XCTAssertEqual(end.lens.z, 48, accuracy: 0.001, "the size the PIN screen draws it")
        XCTAssertEqual(end.state.z, 0, accuracy: 0.0001, "set down")
        XCTAssertEqual(end.state.w, 1, "the rings have sunk into the page")
        XCTAssertEqual(end.page, SIMD4(0.925, 0.914, 0.89, 0), "the mark stays for the PIN screen to take over")
        XCTAssertEqual(scene(keepsMark: false).uniforms(.outro, progress: 1, clock: 2, waited: 0).page.w, 1)
        // Halfway it is nearest the lens, and the rings are already going.
        let halfway = scene().uniforms(.outro, progress: 0.5, clock: 2, waited: 0)
        XCTAssertGreaterThan(halfway.state.z, 0.09)
        XCTAssertGreaterThan(halfway.state.w, 0.5)
        XCTAssertLessThan(halfway.state.w, 1)
    }

    func testThePulseLeavesTheMarkAndPassesTheRingsInTurn() {
        func crest(_ place: Int) -> Float {
            let samples = (0..<190).map { Float($0) * 0.01 + SacredTenmonScene.pulsePeriod }
            return samples.max { SacredTenmonScene.pulse(at: place, waiting: $0) < SacredTenmonScene.pulse(at: place, waiting: $1) } ?? 0
        }
        XCTAssertEqual(SacredTenmonScene.pulse(at: 0, waiting: 0), 0, "nothing stirs the moment the rings come to rest")
        var last = crest(0)
        for place in 1...SacredTenmonScene.ringCount {
            let here = crest(place)
            XCTAssertGreaterThan(here, last, "ring \(place - 1) swells after the one inside it")
            XCTAssertEqual(SacredTenmonScene.pulse(at: place, waiting: here), 1, accuracy: 0.02)
            last = here
        }
        XCTAssertEqual(SacredTenmonScene.pulse(at: 2, waiting: 3), SacredTenmonScene.pulse(at: 2, waiting: 3 + SacredTenmonScene.pulsePeriod),
                       accuracy: 0.0001, "once each period")
    }

    func testTurningThePhoneLeansTheStackAndMovesTheLamp() {
        let scene = scene()
        let straight = scene.uniforms(.hold, progress: 0, clock: 1, waited: 0)
        let turned = scene.uniforms(.hold, progress: 0, clock: 1, waited: 0, tilt: SIMD2(0.5, -1))
        XCTAssertEqual(straight.flight, SIMD4(0, 0, 0, 0))
        XCTAssertEqual(turned.flight, SIMD4(0.45, -0.9, 0.25, -0.5))
        XCTAssertEqual(straight.lens, turned.lens, "the mark stays where it is")
        // Left alone the lamp still wanders a little, so the shell is never quite still.
        let later = scene.uniforms(.hold, progress: 0, clock: 3, waited: 2)
        XCTAssertNotEqual(later.flight.z, 0)
        XCTAssertLessThan(abs(later.flight.z), 0.11)
        XCTAssertEqual(later.flight.x, 0)
    }

    func testTheTracedSceneBuildsItsShaderAndDraws() async throws {
        try XCTSkipUnless(SacredTenmonPipeline.shared.isAvailable, "no GPU on this machine")
        let built = expectation(description: "the launch scene's shader builds")
        var ready = false
        SacredTenmonPipeline.shared.whenReady(within: 90) { ready = $0; built.fulfill() }
        await fulfillment(of: [built], timeout: 100)
        XCTAssertTrue(ready, "the Metal source must compile")
        XCTAssertTrue(SacredTenmonPipeline.shared.isReady)

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 200, height: 420))
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window.windowScene = scene
        }
        let view = SacredTenmonView(frame: window.bounds)
        window.addSubview(view)
        window.isHidden = false
        defer { window.isHidden = true }
        var stopped = false
        view.playIntro { stopped = true }
        XCTAssertEqual(view.phase, .intro)
        // Until the phase has ended on the clock and the GPU has given back frames (its handler runs after
        // the frame is handed over, on its own time).
        for _ in 0..<60 where !(stopped && view.framesDrawn > 2 && view.framesCompleted > 0) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(stopped, "the phase ends on the clock")
        XCTAssertEqual(view.phase, .holding)
        XCTAssertGreaterThan(view.framesDrawn, 2)
        XCTAssertGreaterThan(view.framesCompleted, 0, "the GPU finished frames, not only received them")
        XCTAssertTrue(SplashViewController.tracedSceneIsDrawing(view), "so the splash keeps the traced scene")
        XCTAssertNotNil(view.placement)
    }
}
