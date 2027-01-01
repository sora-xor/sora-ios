// SPDX-License-Identifier: Apache-2.0
@testable import SoraUIKit
import Metal
import UIKit
import XCTest
@testable import SoraPassport

/// The materials: which surfaces are glass or pads, that their baked images exist and stay readable, that the
/// ray-traced hero builds its shader, and the motion that must keep the numbers true.
@MainActor
final class LitMaterialsTests: XCTestCase {
    private func plates(in view: UIView) -> [LitPlateLayer] {
        view.layer.sublayers?.compactMap { $0 as? LitPlateLayer } ?? []
    }

    // MARK: Clouds

    // The numbers are Android's as well (`CloudMathTest`): both apps draw the same grains.

    func testTheSheetHasTheSameGrainsOnBothApps() {
        let third = 2 * Float.pi / 3, ink = SIMD4<Float>(1, 0, 0, 1)
        let pieces = [CloudSheet.Piece(start: -.pi / 2, sweep: 2 * third, ink: ink),
                      CloudSheet.Piece(start: -.pi / 2 + 2 * third, sweep: third, ink: ink)]
        let sheet = CloudSheet.grains(in: CGRect(x: -196, y: -140, width: 392, height: 280), pieces: pieces)
        XCTAssertEqual(sheet.count, 1833)
        XCTAssertEqual([-1, 0, 1].map { piece in sheet.filter { $0.trait.w == piece }.count }, [882, 632, 319])
        XCTAssertEqual(sheet[100].place.x, 68.907, accuracy: 0.001)
        XCTAssertEqual(sheet[100].place.y, 89.16508, accuracy: 0.001)
        XCTAssertTrue(sheet.allSatisfy { $0.trait.z >= CloudSheet.inner }, "the chart stays clear")
        XCTAssertTrue(CloudSheet.grains(in: .zero, pieces: pieces).isEmpty)
    }

    func testEachNetworkCoversItsShareOfTheGlobe() {
        let ink = SIMD3<Float>(1, 0, 0)
        let parts = [(0.7, 149, 0.06), (0.25, 31, 0.02), (0.05, 96, 0.86)].map { share, degrees, down in
            CloudGlobe.Part(share: share, direction: CloudGlobe.direction(degrees: Float(degrees), down: Float(down)), ink: ink)
        }
        let globe = CloudGlobe.grains(count: 2100, radius: 84, parts: parts)
        XCTAssertEqual([0, 1, 2].map { part in globe.filter { $0.trait.w == part }.count }, [1470, 525, 105])
        XCTAssertEqual(globe.filter { $0.ink.w == 0 }.count, 110, "a seam of plain grains")
        XCTAssertEqual(CloudGlobe.grains(count: 120, radius: 56, parts: [parts[0]])[7].place.w, 2.1, "few grains are no marbles")
        XCTAssertTrue(CloudGlobe.grains(count: 100, radius: 84, parts: []).isEmpty)
    }

    func testTheCurtainHasTheSameStringsOnBothApps() {
        let curtain = CloudCurtain.grains(width: 300, height: 90)
        XCTAssertEqual(curtain.count, 658)
        XCTAssertEqual(curtain.filter { $0.ink.w == 1 }.count, 435)
        XCTAssertTrue(CloudCurtain.grains(width: 0, height: 90).isEmpty)
    }

    /// The front of the globe goes against the eye: it is nearer than the page.
    func testTheGlobeTurnsWithTheFingerAndAgainstTheEye() {
        let globe = CloudGlobeView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
        let front = CloudGlobe.direction(degrees: 90, down: 0)
        globe.set(parts: [.init(share: 1, direction: front, ink: SIMD3(1, 0, 0))], radius: 84, grains: 200)
        globe.middle = CGPoint(x: 100, y: 100)
        let rest = globe.place(of: front).at
        globe.tilt = CGPoint(x: 1, y: 1)
        XCTAssertLessThan(globe.place(of: front).at.x, rest.x - 15)
        XCTAssertLessThan(globe.place(of: front).at.y, rest.y - 5)
    }

    func testCardsStandUprightOnceTheyAreWellIn() {
        XCTAssertTrue(CATransform3DIsIdentity(LitDepth.entering(depth: LitDepth.entrance, height: 300)))
        XCTAssertFalse(CATransform3DIsIdentity(LitDepth.entering(depth: 60, height: 300)))
        let level = LitDepth.leaning(x: 0, y: 0, degrees: 2.6)
        XCTAssertEqual([level.m11, level.m22, level.m13, level.m23], [1, 1, 0, 0], "a phone held straight turns no card")
    }

    /// Lying back brings the lower rows nearer to the eye, so they get wider. What shows above the bottom of the page
    /// stays well inside the 16 points beside the card, on a phone and in an iPad's column.
    func testACardThatIsComingInStaysInsideItsMarginWhereItShows() {
        let height: CGFloat = 900
        var most: CGFloat = 0
        for half in [CGFloat(171.5), 204, 340] {
            for depth in stride(from: CGFloat(0), through: LitDepth.entrance, by: 5) {
                let turn = LitDepth.entering(depth: depth, height: height)
                for top in stride(from: CGFloat(0), through: height, by: 5) {
                    let y = top - height / 2
                    let w = half * turn.m14 + y * turn.m24 + turn.m44
                    let shown = (half * turn.m12 + y * turn.m22 + turn.m42) / w + height / 2
                    guard shown <= depth else { break }
                    most = max(most, (half * turn.m11 + y * turn.m21 + turn.m41) / w - half)
                }
            }
        }
        XCTAssertGreaterThan(most, 0.5, "the card does lie back")
        XCTAssertLessThan(most, 3)
    }

    // MARK: The launch scene knows whether it reaches the screen

    /// A frame the GPU was handed is not yet a frame on screen: only one it finished without an error
    /// counts, and a failure after good frames is noticed as well.
    func testTheTracedSceneCountsOnlyFramesTheGPUFinished() {
        let scene = SacredTenmonView()
        XCTAssertEqual(scene.framesCompleted, 0)
        XCTAssertFalse(scene.isReachingTheScreen, "nothing drawn yet")
        scene.frameFinished(withoutError: false, gpuSeconds: 0)
        XCTAssertEqual(scene.framesCompleted, 0, "a failed frame is not a drawn one")
        XCTAssertFalse(scene.isReachingTheScreen)
        scene.frameFinished(withoutError: true, gpuSeconds: 0.004)
        scene.frameFinished(withoutError: true, gpuSeconds: 0.004)
        XCTAssertEqual(scene.framesCompleted, 2)
        XCTAssertTrue(scene.isReachingTheScreen)
        scene.frameFinished(withoutError: false, gpuSeconds: 0)
        XCTAssertEqual(scene.framesCompleted, 2)
        XCTAssertFalse(scene.isReachingTheScreen, "the GPU failed after it had drawn")
        scene.frameFinished(withoutError: true, gpuSeconds: 0.004)
        XCTAssertTrue(scene.isReachingTheScreen, "and recovered")
        XCTAssertTrue(SplashViewController.tracedSceneIsDrawing(scene), "the splash asks exactly this")
        // Frames that cannot even be handed to the GPU (no drawable, no command buffer): one or two can
        // be a hiccup; three in a row and the scene is not reaching the screen, however well it drew.
        for _ in 1..<SacredTenmonView.unsentFramesBeforeFailing { scene.frameNotSent() }
        XCTAssertTrue(scene.isReachingTheScreen, "a hiccup")
        scene.frameNotSent()
        XCTAssertFalse(scene.isReachingTheScreen, "the layer stopped giving frames")
        XCTAssertFalse(SplashViewController.tracedSceneIsDrawing(scene))
        scene.frameFinished(withoutError: true, gpuSeconds: 0.004)
        XCTAssertTrue(scene.isReachingTheScreen, "a finished frame again")
    }

    // MARK: Which surfaces stand on a plate

    func testRoundedUnclippedSurfaceStandsOnAPlateInsteadOfAShadow() throws {
        let card = SoramitsuView()
        card.sora.backgroundColor = .bgSurface
        card.sora.cornerRadius = .max
        card.sora.clipsToBounds = false
        card.sora.shadow = .default
        card.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        let plate = try XCTUnwrap(plates(in: card).first)
        XCTAssertTrue(card.layer.sublayers?.first === plate, "behind all the card's content")
        XCTAssertEqual(plate.frame, card.bounds)
        XCTAssertEqual(plate.cornerRadiusValue, 18)
        XCTAssertEqual(card.layer.shadowOpacity, 0, "the sheet's own shadows replace the classic one")
        XCTAssertFalse(card.motionEffects.isEmpty, "a sheet floats nearer the eye: it moves when the phone tilts")
    }

    func testPlatesFollowTheSurfaceSize() throws {
        let card = SoramitsuView()
        card.sora.backgroundColor = .bgSurface
        card.sora.cornerRadius = .max
        card.sora.clipsToBounds = false
        card.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        card.bounds = CGRect(x: 0, y: 0, width: 200, height: 30)
        let plate = try XCTUnwrap(plates(in: card).first)
        XCTAssertEqual(plate.frame.size, CGSize(width: 200, height: 30))
        XCTAssertEqual(plate.cornerRadiusValue, 15, "never rounder than a capsule")
        XCTAssertEqual(plate.elevation, 9, "small things stand lower")
    }

    func testOtherViewsStayFlat() {
        let clipped = SoramitsuView()
        clipped.sora.backgroundColor = .bgSurface
        clipped.sora.cornerRadius = .max
        clipped.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertTrue(plates(in: clipped).isEmpty, "a clipped view could not show the plate's shadows")

        let solid = SoramitsuView()
        solid.sora.material = .solid
        solid.sora.backgroundColor = .bgSurface
        solid.sora.cornerRadius = .max
        solid.sora.clipsToBounds = false
        solid.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertTrue(plates(in: solid).isEmpty)

        let coloured = SoramitsuView()
        coloured.sora.backgroundColor = .accentPrimary
        coloured.sora.cornerRadius = .max
        coloured.sora.clipsToBounds = false
        coloured.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertTrue(plates(in: coloured).isEmpty)

        let square = SoramitsuView()
        square.sora.backgroundColor = .bgSurface
        square.sora.clipsToBounds = false
        square.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertTrue(plates(in: square).isEmpty)
    }

    func testAPlateIsRemovedWhenTheSurfaceStopsBeingOne() {
        let card = SoramitsuView()
        card.sora.backgroundColor = .bgSurface
        card.sora.cornerRadius = .max
        card.sora.clipsToBounds = false
        card.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        XCTAssertEqual(plates(in: card).count, 1)
        card.sora.backgroundColor = .accentPrimary
        XCTAssertTrue(plates(in: card).isEmpty)
    }

    func testGlassViewIsAPlateInItsShape() {
        let capsule = GlassView()
        capsule.shape = .capsule
        capsule.bounds = CGRect(x: 0, y: 0, width: 160, height: 44)
        capsule.layoutIfNeeded()
        XCTAssertEqual(capsule.plate.frame, capsule.bounds)
        XCTAssertEqual(capsule.plate.cornerRadiusValue, 22)
        XCTAssertEqual(capsule.plate.elevation, 8)

        let card = GlassView()
        card.shape = .rounded(24)
        card.bounds = CGRect(x: 0, y: 0, width: 300, height: 200)
        card.layoutIfNeeded()
        XCTAssertEqual(card.plate.cornerRadiusValue, Lit.sheetRadius, "a sheet of glass keeps small corners")
        XCTAssertEqual(card.plate.elevation, 16)
        XCTAssertFalse(card.plate.isOverBackdrop)
        card.blursBackdrop = true
        XCTAssertTrue(card.plate.isOverBackdrop, "glass over something live thins its milk")
        XCTAssertTrue(card.subviews.contains { $0 is UIVisualEffectView })
        card.blursBackdrop = false
        XCTAssertFalse(card.subviews.contains { $0 is UIVisualEffectView })

        card.elevation = 18
        card.layoutIfNeeded()
        XCTAssertEqual(card.plate.elevation, 18)
    }

    // MARK: Buttons

    func testFilledButtonsAreCutGlassAndSurfaceButtonsArePads() throws {
        let filled = SoramitsuButton()
        filled.widthAnchor.constraint(equalToConstant: 200).isActive = true
        filled.layoutIfNeeded()
        XCTAssertFalse(filled.layer.masksToBounds)
        XCTAssertTrue(plates(in: filled).isEmpty)
        let glass = try XCTUnwrap(filled.layer.sublayers?.first, "the cut glass is the button's face, under its content")
        XCTAssertNotNil(glass.contents)
        XCTAssertGreaterThan(glass.frame.width, filled.bounds.width, "its shadow and the light it throws lie round it")
        XCTAssertEqual(filled.backgroundColor, .clear, "no flat fill showing round the cut edge")
        XCTAssertEqual(filled.layer.cornerRadius, Lit.controlRadius)

        let key = SoramitsuButton()
        key.sora.backgroundColor = .bgSurface
        key.sora.cornerRadius = .circle
        key.widthAnchor.constraint(equalToConstant: 200).isActive = true
        key.layoutIfNeeded()
        let plate = try XCTUnwrap(plates(in: key).first, "a surface-coloured button, like a PIN key, is a soft raised pad")
        XCTAssertEqual(plate.cornerRadiusValue, 28, "a capsule of the button's own height")
        XCTAssertEqual(key.layer.shadowOpacity, 0)

        let text = SoramitsuButton(size: .small, type: .text(.primary))
        text.widthAnchor.constraint(equalToConstant: 80).isActive = true
        text.layoutIfNeeded()
        XCTAssertTrue(plates(in: text).isEmpty)
        XCTAssertEqual(text.layer.shadowOpacity, 0)
    }

    func testADisabledFilledButtonLosesItsGlass() {
        let button = SoramitsuButton()
        button.widthAnchor.constraint(equalToConstant: 200).isActive = true
        button.layoutIfNeeded()
        XCTAssertNotNil(button.layer.sublayers?.first?.contents)
        button.sora.isEnabled = false
        button.layoutIfNeeded()
        XCTAssertNil(button.layer.sublayers?.first?.contents)
    }

    // MARK: Popups are sheets of glass

    func testGlassAskedForByNameIsGlassAtAnySize() throws {
        for size in [CGSize(width: 300, height: 200), CGSize(width: 300, height: 44)] {
            let card = SoramitsuView()
            card.sora.material = .glass
            card.sora.cornerRadius = .max
            card.bounds = CGRect(origin: .zero, size: size)
            let plate = try XCTUnwrap(plates(in: card).first)
            XCTAssertEqual(plate.material, .glass)
            XCTAssertEqual(plate.frame.size, size)
            XCTAssertFalse(card.clipsToBounds, "its shadow lies outside it")
        }
    }

    func testAGlassButtonIsStainedOnlyWhileItCanBePressed() throws {
        let button = SoramitsuButton()
        button.sora.material = .glass
        button.widthAnchor.constraint(equalToConstant: 200).isActive = true
        button.layoutIfNeeded()
        let plate = try XCTUnwrap(plates(in: button).first)
        XCTAssertEqual(plate.material, .glass)
        XCTAssertNotNil(plate.stain, "the one main action is tinted")
        button.sora.isEnabled = false
        button.layoutIfNeeded()
        XCTAssertNil(plate.stain, "and clear while it is off")
        XCTAssertEqual(plates(in: button).count, 1)
        button.sora.isEnabled = true
        button.layoutIfNeeded()
        XCTAssertNotNil(plate.stain)
    }

    /// A popup shows the screen behind it through its glass; a page that hides that screen stays opaque.
    func testAPopupIsASheetOfGlassAndAFullScreenPageIsNot() throws {
        let popup = BlurViewController()
        popup.loadViewIfNeeded()
        popup.beginAppearanceTransition(true, animated: false)
        popup.endAppearanceTransition()
        let glass = try XCTUnwrap(popup.view.subviews.first as? LitSheetGlassView, "under everything on the popup")
        XCTAssertEqual(glass.isTransparent, !UIAccessibility.isReduceTransparencyEnabled)
        XCTAssertFalse(glass.isUserInteractionEnabled)
        popup.beginAppearanceTransition(false, animated: false)
        popup.endAppearanceTransition()
        popup.beginAppearanceTransition(true, animated: false)
        popup.endAppearanceTransition()
        XCTAssertEqual(popup.view.subviews.filter { $0 is LitSheetGlassView }.count, 1, "laid once")

        let page = BlurViewController()
        page.modalPresentationStyle = .overFullScreen
        page.loadViewIfNeeded()
        page.beginAppearanceTransition(true, animated: false)
        page.endAppearanceTransition()
        XCTAssertTrue(page.view.subviews.first is AuroraView)
        XCTAssertFalse(page.view.subviews.contains { $0 is LitSheetGlassView })
    }

    /// A screen with a page of its own (the bridge's token list) must not cover the popup's glass with it.
    func testAPageOnAPopupLetsTheGlassThrough() throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: UIScreen.main.bounds)
        defer { window.isHidden = true; window.rootViewController = nil }
        for (style, hidden) in [(UIModalPresentationStyle.pageSheet, true), (.overFullScreen, false)] {
            let popup = BlurViewController()
            popup.modalPresentationStyle = style
            let screen = UIViewController()
            let page = AuroraView(style: .standard)
            screen.view.addSubview(page)
            popup.add(screen)
            window.rootViewController = popup
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            XCTAssertEqual(page.isHidden, hidden)
        }
    }

    /// UIKit's own background under a full-height sheet is opaque: with it the glass has nothing to blur.
    func testSheetsOfGlassHaveNoSystemBackground() throws {
        guard #available(iOS 26.1, *) else { throw XCTSkip("Detents have a background effect since iOS 26.1") }
        for detent in LitSheetGlassView.detents([.medium(), .large()]) { XCTAssertNotNil(detent.backgroundEffect) }
        XCTAssertNil(UISheetPresentationController.Detent.large().backgroundEffect, "other sheets keep UIKit's")
    }

    /// iOS 27 takes the alpha away from this control's background: a clear one came out as a black disc.
    func testThePasteButtonHasABackgroundOfItsOwn() throws {
        let color = try XCTUnwrap(SendRecipientCard().pasteButton.configuration.baseBackgroundColor)
        XCTAssertEqual(color.cgColor.alpha, 1)
        XCTAssertGreaterThan(SoramitsuButton.luminance(of: color), 0.9)
    }

    // MARK: Baked images

    func testWellsGlassAndMarksHaveTheirImages() {
        let well = LitWellLayer()
        well.cornerRadiusValue = 18
        XCTAssertNotNil(well.contents)
        well.place(in: CGRect(x: 10, y: 10, width: 100, height: 36))
        XCTAssertEqual(well.frame, CGRect(x: 10, y: 10, width: 100, height: 36), "let into the surface: nothing outside its shape")
        let plain = well.contents as AnyObject
        well.isRuled = true
        XCTAssertFalse(plain === (well.contents as AnyObject), "a well that takes input has a boundary of its own")

        let tinted = LitWellLayer()
        tinted.floorColor = UIColor(litHex: 0xDDE7DF)
        XCTAssertNotNil(tinted.contents)

        let disc = LitCutGlassView(size: CGSize(width: 56, height: 56), cornerRadius: 28)
        XCTAssertEqual(disc.intrinsicContentSize, CGSize(width: 56, height: 56))
        disc.setGlyph(UIImage(systemName: "circle.fill"), key: "test")
        disc.layoutIfNeeded()
        let rest = disc.layer.sublayers?.first?.position
        disc.setPressed(true)
        XCTAssertEqual(disc.layer.sublayers?.first?.position.y ?? 0, (rest?.y ?? 0) + 1, accuracy: 0.01, "set down a point")
        disc.setPressed(false)
        XCTAssertEqual(disc.layer.sublayers?.first?.position, rest)

        let dot = LitDotView(diameter: 8)
        dot.setColor(.green)
        dot.pulse(true)
        dot.pulse(false)

        let bead = LitBeadView(diameter: 12)
        XCTAssertEqual(bead.intrinsicContentSize, CGSize(width: 12, height: 12))
        bead.drop()

        let coin = LitCoinImageView(diameter: 40)
        XCTAssertEqual(coin.imageView.layer.cornerRadius, 20)
    }

    func testPressedWellsAndEngravedLinesLayOut() {
        let line = LitEngravedLine(frame: CGRect(x: 0, y: 0, width: 100, height: 2))
        line.layoutIfNeeded()
        XCTAssertEqual(line.layer.sublayers?.count, 2)
        XCTAssertEqual(line.intrinsicContentSize.height, 2)

        let page = LitPageView(frame: CGRect(x: 0, y: 0, width: 300, height: 600))
        page.layoutIfNeeded()
        XCTAssertNotNil(page.backgroundColor, "washi")
        XCTAssertGreaterThanOrEqual(page.layer.sublayers?.count ?? 0, 3, "the mica print, the light's falloff and its moving pool")
    }

    // MARK: Text stays readable on the new surfaces

    func testTextContrastOnWhite() {
        for background in [Lit.page, Lit.padLit, Lit.padShade, Lit.surface] {
            XCTAssertGreaterThanOrEqual(WalletUX.contrast(Lit.ink, background), 7)
            XCTAssertGreaterThanOrEqual(WalletUX.contrast(Lit.inkSecondary, background), 4.5)
            XCTAssertGreaterThanOrEqual(WalletUX.contrast(Lit.inkTertiary, background), 3)
        }
        XCTAssertGreaterThanOrEqual(WalletUX.contrast(Lit.inkSecondary, Lit.wellFloor), 4.5)
        XCTAssertGreaterThanOrEqual(WalletUX.contrast(NeonTokens.lit.success, Lit.wellFloor), 3)
        // Red as ink on every white, and white type on the red.
        for background in [Lit.page, Lit.padShade, Lit.surface, Lit.wellFloor] {
            XCTAssertGreaterThanOrEqual(WalletUX.contrast(Lit.lacquerText, background), 4.5)
        }
        XCTAssertGreaterThanOrEqual(WalletUX.contrast(Lit.inlay, Lit.lacquerRed), 4.5)
    }

    func testTheAppDrawsWithTheLitTokens() {
        XCTAssertEqual(NeonTokens.current.canvas, Lit.page)
        XCTAssertEqual(SoramitsuThemeType.light.palette.color(.bgPage), Lit.page)
        XCTAssertEqual(SoramitsuThemeType.light.palette.color(.bgSurface), Lit.surface)
        XCTAssertEqual(SoramitsuThemeType.light.palette.color(.fgSecondary), Lit.inkSecondary)
    }

    // MARK: The hero

    private func hostedChart() throws -> (PearlChartView, UIWindow) {
        let chart = PearlChartView(frame: CGRect(x: 0, y: 0, width: 390, height: 258))
        try XCTSkipUnless(chart.isAvailable, "no Metal device on this host")
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        window.addSubview(chart)
        chart.markCenter = CGPoint(x: 195, y: 144)
        return (chart, window)
    }

    private func piece(_ start: CGFloat, _ sweep: CGFloat, _ color: UIColor, strength: CGFloat = 1, lift: CGFloat = 0) -> PearlChartView.Piece {
        PearlChartView.Piece(start: start, sweep: sweep, color: color, strength: strength, lift: lift)
    }

    func testChartShaderBuildsAndDrawsItsStates() throws {
        let built = expectation(description: "the shader built off the main thread")
        PearlChartView.preload { built.fulfill() }
        wait(for: [built], timeout: 60)
        let (chart, window) = try hostedChart()
        defer { window.isHidden = true }
        chart.setPieces(groups: [piece(0, 3, .red), piece(3, 3.28, .blue, strength: 0, lift: 1)],
                        networks: [piece(0, 2 * .pi, .gray)])
        chart.isSheenRunning = true
        chart.isPulsing = true
        chart.runRise(duration: 0.1)
        chart.runLaying(duration: 0.1)
        chart.flare()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        XCTAssertTrue(chart.isAvailable)
        chart.isSheenRunning = false
        chart.isPulsing = false
        chart.tilt = CGPoint(x: 0.6, y: -0.4)
        chart.isDarkPage = true
        chart.setPieces(groups: [], networks: [])
        chart.setNeedsFrame()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let finished = expectation(for: NSPredicate { _, _ in chart.rise == 1 && chart.laid == 1 }, evaluatedWith: nil)
        wait(for: [finished], timeout: 60)
    }

    func testAChartMadeBeforeTheShaderIsBuiltLaysItselfOnceItIs() throws {
        // No wait for the shader here: whichever comes first, the chart is still laid to the end.
        let (chart, window) = try hostedChart()
        defer { window.isHidden = true }
        chart.setPieces(groups: [piece(0, 2 * .pi, .red)], networks: [piece(0, 2 * .pi, .gray)])
        chart.runRise(duration: 0.1)
        chart.runLaying(duration: 0.1)
        let finished = expectation(for: NSPredicate { _, _ in chart.rise == 1 && chart.laid == 1 }, evaluatedWith: nil)
        wait(for: [finished], timeout: 60)
    }

    func testAFullRingOfPiecesIsCutToWhatTheShaderHolds() throws {
        let (chart, window) = try hostedChart()
        defer { window.isHidden = true }
        let sweep = 2 * CGFloat.pi / 20
        chart.setPieces(groups: (0..<20).map { piece(CGFloat($0) * sweep, sweep, .red) },
                        networks: (0..<9).map { piece(CGFloat($0) * sweep, sweep, .gray) })
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(chart.isAvailable)
    }

    func testTheTwoRingsAndTheMarkNeverOverlap() {
        typealias Geometry = PearlChartGeometry
        XCTAssertLessThan(Geometry.markRadius, Geometry.collarRadius)
        XCTAssertLessThan(Geometry.collarRadius, Geometry.networkMiddle - Geometry.networkHalf)
        XCTAssertLessThan(Geometry.networkMiddle + Geometry.networkHalf, Geometry.networkDisc)
        XCTAssertLessThan(Geometry.networkDisc, Geometry.groupMiddle - Geometry.groupHalf)
        XCTAssertLessThan(Geometry.groupMiddle + Geometry.groupHalf, Geometry.groupDisc)
        XCTAssertLessThan(Geometry.groupDisc, Geometry.baseRadius)
        let radii = (0..<Geometry.discLimit).map(Geometry.radius(ofDisc:))
        XCTAssertEqual(Array(radii.prefix(4)), [Geometry.collarRadius, Geometry.networkDisc, Geometry.groupDisc, Geometry.baseRadius])
        let widths = zip(radii.dropFirst(3), radii.dropFirst(4)).map { $1 - $0 }
        XCTAssertEqual(widths, widths.sorted(), "each ring round the chart is wider than the one before it")
        XCTAssertGreaterThan(widths.first ?? 0, 20)
    }

    func testTheWidestDiscCoversTheHeaderHoweverTheStackLeans() {
        typealias Geometry = PearlChartGeometry
        for reach in stride(from: CGFloat(150), through: 900, by: 10) {
            let widest = Geometry.widestDisc(reaching: reach)
            let slide = CGFloat(widest) * Geometry.networkDepth * Geometry.lean * CGFloat(2).squareRoot()
            XCTAssertGreaterThanOrEqual(Geometry.radius(ofDisc: widest) - slide, reach, "\(reach)")
            XCTAssertLessThan(widest, Geometry.discLimit)
        }
    }

    func testTheShaderCountsTheRingsAsTheGeometryDoes() {
        typealias Geometry = PearlChartGeometry
        for line in ["#define STEP \(Double(Geometry.networkDepth))", "#define WIDTH \(Double(Geometry.ringWidth))",
                     "#define WIDENING \(Double(Geometry.ringWidening))", "n < \(Geometry.discLimit); n++"] {
            XCTAssertTrue(PearlChartShader.source.contains(line), line)
        }
    }

    /// The header as the shader draws it at one point per pixel, read back: how much of the page each pixel covers.
    private func coverage(_ size: CGSize, mark: CGPoint, tilt: CGPoint = .zero, rise: Float = 1) throws -> (Int, Int) -> CGFloat {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw XCTSkip("no Metal device on this host")
        }
        typealias Geometry = PearlChartGeometry
        let library = try device.makeLibrary(source: PearlChartShader.source, options: nil)
        let state = MTLRenderPipelineDescriptor()
        state.vertexFunction = library.makeFunction(name: "pearlVertex")
        state.fragmentFunction = library.makeFunction(name: "pearlFragment")
        state.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline = try device.makeRenderPipelineState(descriptor: state)
        let width = Int(size.width), height = Int(size.height), row = (width * 4 + 255) / 256 * 256
        let picture = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        picture.usage = .renderTarget
        picture.storageMode = .private
        let texture = try XCTUnwrap(device.makeTexture(descriptor: picture))
        let bytes = try XCTUnwrap(device.makeBuffer(length: row * height, options: .storageModeShared))
        var uniforms = PearlChartUniforms()
        let reach = hypot(max(mark.x, size.width - mark.x), max(mark.y, size.height - mark.y))
        uniforms.view = SIMD4(Float(width), Float(height), 1, Float(Geometry.widestDisc(reaching: reach)))
        uniforms.center = SIMD4(Float(mark.x), Float(mark.y), Float(Geometry.markRadius), 0)
        uniforms.pose = SIMD4(Float(tilt.x * Geometry.lean), Float(tilt.y * Geometry.lean), 0, 0)
        uniforms.state = SIMD4(rise, 1, 0, -1)
        uniforms.bands = SIMD4(Float(Geometry.groupMiddle), Float(Geometry.groupHalf), Float(Geometry.networkMiddle), Float(Geometry.networkHalf))
        uniforms.discs = SIMD4(Float(Geometry.collarRadius), Float(Geometry.networkDisc), Float(Geometry.groupDisc), Float(Geometry.baseRadius))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let encoder = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(pipeline)
        let packed = uniforms.packed
        encoder.setFragmentBytes(packed, length: MemoryLayout<SIMD4<Float>>.stride * packed.count, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        let copy = try XCTUnwrap(commands.makeBlitCommandEncoder())
        copy.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: bytes, destinationOffset: 0,
                  destinationBytesPerRow: row, destinationBytesPerImage: row * height)
        copy.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return { x, y in CGFloat(bytes.contents().load(fromByteOffset: y * row + x * 4 + 3, as: UInt8.self)) / 255 }
    }

    func testTheRingsFillTheHeaderToEveryEdge() throws {
        // The smallest phone, a phone with an island, the largest one, and a tablet on its side.
        for (width, inset) in [(320, 20), (402, 62), (440, 62), (1366, 24)] as [(CGFloat, CGFloat)] {
            let size = CGSize(width: width, height: inset + PortfolioTheme.Sky.height + PortfolioTheme.Sky.skirt)
            let mark = CGPoint(x: width / 2, y: inset + PortfolioTheme.Sky.centerY)
            for tilt in [CGPoint.zero, CGPoint(x: 1, y: 1), CGPoint(x: -1, y: 1), CGPoint(x: 1, y: -1)] {
                let covered = try coverage(size, mark: mark, tilt: tilt)
                var least: CGFloat = 1
                for x in 0..<Int(size.width) { least = min(least, covered(x, 0), covered(x, Int(size.height) - 1)) }
                for y in 0..<Int(size.height) { least = min(least, covered(0, y), covered(Int(size.width) - 1, y)) }
                XCTAssertGreaterThan(least, 0.65, "\(width) wide, leaning \(tilt): the page shows bare at the edge")
            }
        }
    }

    func testBeforeTheRingsSpreadThePageIsBare() throws {
        let covered = try coverage(CGSize(width: 402, height: 352), mark: CGPoint(x: 201, y: 206), rise: 0)
        XCTAssertEqual(covered(0, 0), 0, accuracy: 0.01)
        XCTAssertGreaterThan(covered(201, 206), 0.99, "the mark is there from the start")
    }

    func testRingPlacesSurviveTheLean() {
        // The drawing and the tap test must agree: a point put on a ring at a turn is found at that turn.
        let pose = PortfolioRingPose(center: CGPoint(x: 195, y: 144), tilt: CGPoint(x: 0.7, y: -0.9))
        for ring in PortfolioRingPose.Ring.allCases {
            for turn in stride(from: 0.02, to: 1, by: 0.07) {
                let place = pose.place(of: pose.point(turn, on: ring), slop: 10)
                XCTAssertEqual(place?.ring, ring)
                XCTAssertEqual(place?.turn ?? -1, turn, accuracy: 1e-6)
            }
        }
    }

    // MARK: Moving light

    func testTheLightMovesPlatesAndComesBackToRest() {
        LitLightRig.shared.set(x: 0, y: 0)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        defer { window.isHidden = true }
        let plate = LitPlateLayer()
        plate.elevation = 16
        plate.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        window.layer.addSublayer(plate)
        plate.layoutSublayers()
        let shadow = try? XCTUnwrap(plate.sublayers?.first)
        let rest = shadow?.frame.origin
        LitLightRig.shared.set(x: 1, y: 0)
        XCTAssertNotEqual(shadow?.frame.origin, rest)
        LitLightRig.shared.set(x: 0, y: 0)
        XCTAssertEqual(shadow?.frame.origin, rest)
    }

    func testASheetOffScreenIsNotToldAboutTheLightAndTakesItWhenItIsLaidOut() {
        LitLightRig.shared.set(x: 0, y: 0)
        defer { LitLightRig.shared.set(x: 0, y: 0) }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        defer { window.isHidden = true }
        let covered = UIView(frame: window.bounds)
        window.addSubview(covered)
        func sheet(in layer: CALayer?) -> (LitPlateLayer, CALayer?) {
            let plate = LitPlateLayer()
            plate.elevation = 16
            plate.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
            layer?.addSublayer(plate)
            plate.layoutSublayers()
            return (plate, plate.sublayers?.first)
        }
        let shown = sheet(in: window.layer), hidden = sheet(in: covered.layer), nowhere = sheet(in: nil)
        let rest = shown.1?.frame.origin
        XCTAssertTrue(shown.0.isLitOnScreen)
        covered.isHidden = true
        XCTAssertFalse(hidden.0.isLitOnScreen, "under a hidden screen")
        XCTAssertFalse(nowhere.0.isLitOnScreen, "in no window")

        LitLightRig.shared.set(x: 1, y: 0)
        XCTAssertNotEqual(shown.1?.frame.origin, rest)
        XCTAssertEqual(hidden.1?.frame.origin, rest, "a covered sheet costs nothing while the light moves")
        XCTAssertEqual(nowhere.1?.frame.origin, rest)

        // Shown again and laid out, each takes the light as it stands.
        covered.isHidden = false
        hidden.0.layoutSublayers()
        nowhere.0.layoutSublayers()
        XCTAssertEqual(hidden.1?.frame.origin, shown.1?.frame.origin)
        XCTAssertEqual(nowhere.1?.frame.origin, shown.1?.frame.origin)
    }

    /// A hand holding the phone trembles by a fraction of a degree. That moved the old light on most
    /// frames, and every step redrew every surface on screen; it does not move the light now.
    func testAHandsTremorDoesNotMoveTheLight() {
        let sensor = StillPhone()
        let rig = LitLightRig(source: sensor)
        let surface = LightSteps()
        rig.add(surface)
        var time: TimeInterval = 10
        var before = 0
        var old = 0.0
        // Ten seconds at thirty samples a second: a third of a degree to and fro, nine times a second.
        for frame in 0..<300 {
            time += 1 / LitLightRig.movingRate
            let wobble = 0.006 * sin(2 * Double.pi * 9 * Double(frame) / LitLightRig.movingRate)
            rig.sensed(x: 0.10 + wobble, y: -0.70 + wobble * 0.7, time: time)
            if rig.isAnimating { rig.step() }
            // The light as it was eased before: every step of more than 0.003 was drawn.
            let next = old + (wobble * 3.4 - old) * 0.22
            if abs(next - old) > 0.003 {
                old = next
                before += 1
            }
        }
        print("LIGHT-TREMOR frames 300, redrawn before \(before), now \(surface.steps)")
        XCTAssertEqual(surface.steps, 0, "a tremor redraws nothing")
        XCTAssertFalse(rig.isAnimating, "and the frame loop has stopped")
        XCTAssertGreaterThan(before, 30, "the same trace kept the old light moving")
        rig.remove(surface)
    }

    /// A phone lying still runs no frame loop for the light; a tilt starts it again.
    func testTheLightRestsWhenThePhoneIsStillAndWakesOnATilt() async throws {
        let sensor = StillPhone()
        let rig = LitLightRig(source: sensor)
        let plate = LitPlateLayer()
        rig.add(plate)
        XCTAssertTrue(sensor.isRunning)
        XCTAssertTrue(rig.isAnimating)
        XCTAssertEqual(sensor.interval, 1 / LitLightRig.movingRate, accuracy: 0.0001)

        // Held still: the light does not move, and after a moment the frame loop stops.
        var time: TimeInterval = 100
        func hold(x: Double, y: Double, frames: Int) async {
            for _ in 0..<frames {
                time += 1 / LitLightRig.movingRate
                rig.sensed(x: x, y: y, time: time)
                // A wake is handed to the main thread: let it arrive.
                if !rig.isAnimating { try? await Task.sleep(nanoseconds: 1_000_000) }
                if rig.isAnimating { rig.step() }
            }
        }
        await hold(x: 0.10, y: -0.70, frames: LitLightRig.restAfter + 2)
        XCTAssertFalse(rig.isAnimating, "no frame loop on a still phone")
        XCTAssertEqual(rig.x, 0, accuracy: 0.001)
        XCTAssertEqual(sensor.interval, 1 / LitLightRig.restingRate, accuracy: 0.0001, "the sensor is read less often at rest")

        // Sensor noise on a table does not wake it.
        await hold(x: 0.1005, y: -0.7004, frames: 30)
        XCTAssertFalse(rig.isAnimating)

        // A tilt does, on the main thread, and the light follows it.
        time += 0.1
        rig.sensed(x: 0.30, y: -0.70, time: time)
        for _ in 0..<50 where !rig.isAnimating { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(rig.isAnimating, "a tilt starts the frame loop again")
        XCTAssertEqual(sensor.interval, 1 / LitLightRig.movingRate, accuracy: 0.0001)
        await hold(x: 0.30, y: -0.70, frames: 6)
        XCTAssertGreaterThan(rig.x, 0.2, "the light moved towards the tilt")

        // Held in the new posture, that posture becomes straight and the light comes back to rest.
        await hold(x: 0.30, y: -0.70, frames: Int(LitLightRig.movingRate * 30))
        // Within the dead band of straight: nearer than a tilt that would set it off again.
        XCTAssertLessThan(abs(rig.x), LitLightRig.startDistance + 2 * LitLightRig.settleStep)
        // With its last surface gone the sensor stops too, at rest or not.
        rig.remove(plate)
        XCTAssertFalse(sensor.isRunning)
        XCTAssertFalse(rig.isAnimating)
    }

    /// Surfaces go away by being released, not by saying so. With the light at rest nothing on the main thread
    /// looks at them, so the resting sensor asks every ten seconds whether any is left, and stops when none is.
    func testTheSensorStopsOnceItsLastSurfaceIsReleasedAtRest() async throws {
        let sensor = StillPhone()
        let rig = LitLightRig(source: sensor)
        var time: TimeInterval = 100
        autoreleasepool {
            let plate = LitPlateLayer()
            rig.add(plate)
            for _ in 0..<(LitLightRig.restAfter + 2) {
                time += 1 / LitLightRig.movingRate
                rig.sensed(x: 0.10, y: -0.70, time: time)
                if rig.isAnimating { rig.step() }
            }
        }
        XCTAssertFalse(rig.isAnimating, "at rest")
        XCTAssertTrue(sensor.isRunning, "the resting sensor still reads the phone")
        // A layer made outside a transaction is held by Core Animation's implicit transaction until the run loop
        // commits it: commit it, and let the run loop turn, before asking whether the surface was released.
        CATransaction.flush()
        for _ in 0..<50 where rig.listenerCount > 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(rig.listenerCount, 0, "the surface is gone")
        for _ in 0..<Int(LitLightRig.restingRate * 10) + 2 {
            time += 1 / LitLightRig.restingRate
            rig.sensed(x: 0.10, y: -0.70, time: time)
        }
        for _ in 0..<100 where sensor.isRunning { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(sensor.isRunning, "nothing is left to light")
    }

    // MARK: A number that rolls still ends on the true value

    func testRollEndsOnTheNewTextAndWithoutItsOverlay() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.isHidden = false
        defer { window.isHidden = true }
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
        window.addSubview(label)
        let attributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 40).litTabularDigits]
        label.attributedText = NSAttributedString(string: "$21,426", attributes: attributes)
        let next = NSAttributedString(string: "$21,431", attributes: attributes)
        LitRoller.setText(next, on: label, animated: true)
        XCTAssertEqual(label.attributedText?.string, "$21,431", "accessibility and tests read the new value at once")
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        XCTAssertEqual(label.attributedText, next)
        XCTAssertTrue(label.subviews.isEmpty)
    }

    func testRollFallsBackToACrossfadeWhenTheLengthChanges() {
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
        label.attributedText = NSAttributedString(string: "$999")
        let next = NSAttributedString(string: "$1,000")
        LitRoller.setText(next, on: label, animated: true)
        XCTAssertEqual(label.attributedText, next)
        XCTAssertTrue(label.subviews.isEmpty)
    }

    func testNotAnimatedMeansAtOnce() {
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: 300, height: 60))
        label.attributedText = NSAttributedString(string: "$100")
        let next = NSAttributedString(string: "$200")
        LitRoller.setText(next, on: label, animated: false)
        XCTAssertEqual(label.attributedText, next)
    }

    // MARK: Tab bar

    func testTheSelectionWellSlidesToTheSelectedTab() throws {
        let cover = ClassicTabBarCover(frame: CGRect(x: 0, y: 0, width: 390, height: 83))
        let items = (0 ..< 5).map { UITabBarItem(title: "Tab \($0)", image: UIImage(systemName: "circle.fill"), tag: $0) }
        cover.update(items: items, selectedIndex: 0)
        cover.layoutIfNeeded()
        let well = try XCTUnwrap(cover.layer.sublayers?.first { $0 is LitWellLayer })
        let first = well.position
        XCTAssertEqual(first.x, cover.itemControls[0].frame.midX, accuracy: 0.5)
        cover.update(items: items, selectedIndex: 3)
        cover.layoutIfNeeded()
        XCTAssertEqual(well.position.x, cover.itemControls[3].frame.midX, accuracy: 0.5)
    }

    // MARK: Swap

    /// Polkaswap is the only swap the wallet has, so Swap wears its flower, never a generic glyph.
    func testSwapActionsWearTheFlower() throws {
        let swap = PortfolioQuickActionView(action: .swap)
        XCTAssertEqual(swap.accessibilityLabel, PortfolioStrings.swap)
        let cell = TransferableCell(style: .default, reuseIdentifier: nil)
        let button = try XCTUnwrap(descendants(cell).compactMap { $0 as? AssetActionView }
            .first { $0.accessibilityIdentifier == "assetDetails.swap" }).button
        XCTAssertNotNil(button.sora.leftImage)
        XCTAssertEqual(button.sora.leftImage?.renderingMode, .alwaysOriginal)
        XCTAssertEqual(button.sora.leftImage?.pngData(), PortfolioGlyphs.polkaswapMark?.pngData())
        XCTAssertNotEqual(button.sora.leftImage?.pngData(), R.image.wallet.polkaswap()?.pngData(), "the flower in the app's red, not its own pink")
    }

    private func descendants(_ view: UIView) -> [UIView] {
        view.subviews + view.subviews.flatMap(descendants)
    }
}

/// Counts the steps of the light it is told about.
private final class LightSteps: LitLightListener {
    var steps = 0
    func lightDidMove(x: CGFloat, y: CGFloat) { steps += 1 }
}

/// A tilt sensor fed by hand.
private final class StillPhone: LitTiltSource {
    var isAvailable: Bool { true }
    private(set) var isRunning = false
    private(set) var interval: TimeInterval = 0

    func start(interval: TimeInterval, handler: @escaping (Double, Double, TimeInterval) -> Void) {
        isRunning = true
        self.interval = interval
    }

    func setInterval(_ interval: TimeInterval) { self.interval = interval }

    func stop() { isRunning = false }
}
