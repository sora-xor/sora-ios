import SoraFoundation
import SoraUIKit
// SPDX-License-Identifier: Apache-2.0
import UIKit
import XCTest

@testable import SoraPassport

@MainActor final class WalletCardCellRenderingTests: XCTestCase {
  private func descendants(_ view: UIView) -> [UIView] {
    [view] + view.subviews.flatMap { descendants($0) }
  }
  private func rows(_ cell: EnabledCell) -> [EnabledView] {
    descendants(cell).compactMap { $0 as? EnabledView }
  }
  private func item(_ values: [(Int, String, State)]) -> EnabledItem {
    let i = EnabledItem()
    i.enabledViewModels = values.map { EnabledViewModel(id: $0.0, title: $0.1, state: $0.2) }
    return i
  }
  private var enabled: Int {
    ApplicationConfig.shared.getAvailableApplicationSections().first ?? Cards.referralProgram.id
  }
  func testEmptyItemHasNoVisibleCardRows() {
    let c = EnabledCell()
    c.set(item: item([]), context: nil)
    XCTAssertTrue(rows(c).isEmpty)
  }
  func testEnabledCardDisplaysItsTitle() {
    let c = EnabledCell()
    c.set(item: item([(enabled, "Referral", .selected)]), context: nil)
    XCTAssertEqual(rows(c).first?.titleLabel.sora.text, "Referral")
  }
  func testDisabledCardDisplaysItsTitle() {
    let c = EnabledCell()
    c.set(item: item([(-1, "Unavailable", .selected)]), context: nil)
    XCTAssertEqual(rows(c).first?.titleLabel.sora.text, "Unavailable")
  }
  func testEnabledSelectedCardShowsAnEnabledCheckmark() {
    let c = EnabledCell()
    c.set(item: item([(enabled, "Card", .selected)]), context: nil)
    XCTAssertEqual(rows(c).first?.checkmarkButton.isEnabled, true)
  }
  func testEnabledDisabledCardShowsADisabledCheckmark() {
    let c = EnabledCell()
    c.set(item: item([(enabled, "Card", .disabled)]), context: nil)
    XCTAssertEqual(rows(c).first?.checkmarkButton.isEnabled, false)
  }
  func testEnabledCardTapReportsItsStableIdentifier() {
    let c = EnabledCell()
    let i = item([(enabled, "Card", .selected)])
    var values = [Int]()
    i.onTap = { values.append($0) }
    c.set(item: i, context: nil)
    rows(c).first?.tappableArea.sendActions(for: .touchUpInside)
    XCTAssertEqual(values, [enabled])
  }
  func testDisabledCardTapReportsItsStableIdentifier() {
    let c = EnabledCell()
    let i = item([(-1, "Card", .disabled)])
    var values = [Int]()
    i.onTap = { values.append($0) }
    c.set(item: i, context: nil)
    rows(c).first?.tappableArea.sendActions(for: .touchUpInside)
    XCTAssertEqual(values, [-1])
  }
  func testRebindingRemovesOldRows() {
    let c = EnabledCell()
    c.set(item: item([(enabled, "Old", .selected), (-1, "Unavailable", .disabled)]), context: nil)
    c.set(item: item([(enabled, "New", .selected)]), context: nil)
    XCTAssertEqual(rows(c).count, 1)
    XCTAssertEqual(rows(c).first?.titleLabel.sora.text, "New")
  }
  func testRebindingToEmptyRemovesBothSectionsRows() {
    let c = EnabledCell()
    c.set(item: item([(enabled, "Old", .selected), (-1, "Unavailable", .disabled)]), context: nil)
    c.set(item: item([]), context: nil)
    XCTAssertTrue(rows(c).isEmpty)
  }
  func testRebindingDoesNotAccumulateTapHandlers() {
    let c = EnabledCell()
    let old = item([(enabled, "Old", .selected)])
    let new = item([(enabled, "New", .selected)])
    var oldCalls = 0
    var newCalls = 0
    old.onTap = { _ in oldCalls += 1 }
    new.onTap = { _ in newCalls += 1 }
    c.set(item: old, context: nil)
    c.set(item: new, context: nil)
    rows(c).first?.tappableArea.sendActions(for: .touchUpInside)
    XCTAssertEqual(oldCalls, 0)
    XCTAssertEqual(newCalls, 1)
  }
  func testDiscardedCardItemIsNotRetainedByRemovedRows() {
    let c = EnabledCell()
    var old: EnabledItem? = item([(enabled, "Old", .selected)])
    weak let weakOld = old
    c.set(item: old!, context: nil)
    let priorRows = rows(c)
    c.set(item: item([]), context: nil)
    old = nil
    XCTAssertNil(weakOld)
    withExtendedLifetime(priorRows) {}
  }
  func testRenderingUnavailableCardDoesNotMutateItsInputModel() {
    let c = EnabledCell()
    let i = item([(-1, "Unavailable", .selected)])
    c.set(item: i, context: nil)
    XCTAssertEqual(i.enabledViewModels.first?.state, .selected)
  }
  func testCardsRemainInTheirInputOrderWithinEachSection() {
    let c = EnabledCell()
    c.set(item: item([(-1, "One", .disabled), (-2, "Two", .disabled)]), context: nil)
    XCTAssertEqual(rows(c).map { $0.titleLabel.sora.text }, ["One", "Two"])
  }
  func testCardTappableAreaCoversTheWholeRow() {
    let v = EnabledView()
    v.frame = CGRect(x: 0, y: 0, width: 280, height: 56)
    v.layoutIfNeeded()
    XCTAssertEqual(v.tappableArea.frame, v.bounds)
    XCTAssertEqual(v.stackView.frame, v.bounds)
  }
  func testNestedCardLabelsDoNotInterceptTouches() {
    let v = EnabledView()
    XCTAssertFalse(v.titleLabel.isUserInteractionEnabled)
    XCTAssertFalse(v.checkmarkButton.isUserInteractionEnabled)
    XCTAssertFalse(v.stackView.isUserInteractionEnabled)
  }
  func testNewCardStartsWithItsTapAreaHidden() {
    XCTAssertTrue(EnabledView().tappableArea.isHidden)
  }
  func testBindingMakesTheCardTapAreaVisible() {
    let c = EnabledCell()
    c.set(item: item([(enabled, "Card", .selected)]), context: nil)
    XCTAssertEqual(rows(c).first?.tappableArea.isHidden, false)
  }
  func testCardItemDeclaresTheMatchingCellAndAllowsOverflow() {
    let i = EnabledItem()
    XCTAssertTrue(i.cellType === EnabledCell.self)
    XCTAssertFalse(i.clipsToBounds)
  }
}

@MainActor final class PortfolioSurfaceInteractionTests: XCTestCase {
    private func stretch(_ network: PortfolioNetwork, _ shade: Int, _ entries: [(String, Int)]) -> PortfolioRings.Stretch {
        PortfolioRings.Stretch(network: network, slot: .network(shade), title: shade == 0 ? "SORA2" : "SORA Nexus",
                               entries: entries.enumerated().map { index, entry in
            PortfolioRings.Entry(key: entry.0, slot: .slot(index), icon: .token(id: entry.0, symbol: entry.0, icon: nil),
                                 title: entry.0, value: Decimal(entry.1))
        })
    }
    /// SORA2 40 + 35, SORA Nexus 22 + 3: the first token is on both.
    private var rings: PortfolioRings {
        PortfolioRings(stretches: [stretch(.sora2, 0, [("first", 40), ("second", 35)]),
                                   stretch(.minamoto, 1, [("first", 22), ("third", 3)])])
    }
    private func sky(_ rings: PortfolioRings? = nil) -> PortfolioSkyView {
        let view = PortfolioSkyView(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
        view.apply(.init(rings: rings ?? self.rings), animated: false)
        view.layoutIfNeeded(); return view
    }
    private func point(_ turn: Double, _ ring: PortfolioRingPose.Ring = .groups, in sky: PortfolioSkyView) -> CGPoint {
        sky.pose.point(turn, on: ring)
    }
    private func descendants<T: UIView>(_ type: T.Type, _ view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { descendants(type, $0) }
    }
    func testTheRingsTakeTapsExactlyWhereTheirPiecesLie() {
        let view = sky()
        for percent in 0..<100 {
            let turn = (Double(percent) + 0.5) / 100
            let token = percent < 40 ? "first" : (percent < 75 ? "second" : (percent < 97 ? "first" : "third"))
            XCTAssertEqual(view.pieceKey(at: point(turn, in: view)), token, "\(percent)")
            XCTAssertEqual(view.pieceKey(at: point(turn, .networks, in: view)), percent < 75 ? "sora2" : "minamoto", "\(percent)")
        }
    }
    func testAnEmptyChartAllowsTouchesToReachControlsBeneathIt() {
        let view = sky(.empty)
        for ring in PortfolioRingPose.Ring.allCases {
            let p = point(0.5, ring, in: view)
            XCTAssertNil(view.pieceKey(at: p)); XCTAssertFalse(view.point(inside: p, with: nil))
        }
    }
    func testTheMarkTakesRippleTapsAndTheSkyStillPassesTouchesThrough() {
        let view = sky(); let edge = PearlChartGeometry.groupMiddle + PearlChartGeometry.groupHalf + PortfolioTheme.Sky.tapSlop
        XCTAssertTrue(view.isMark(at: view.markCenter))
        XCTAssertTrue(view.point(inside: view.markCenter, with: nil))
        XCTAssertNil(view.pieceKey(at: view.markCenter), "The ripple must not select a token or network")
        for p in [view.pose.point(0.1, on: .networks, radius: PearlChartGeometry.collarRadius - 1),
                  view.pose.point(0.3, on: .groups, radius: edge + 1), view.pose.point(0.6, on: .groups, radius: edge + 40)] {
            XCTAssertNil(view.pieceKey(at: p)); XCTAssertFalse(view.point(inside: p, with: nil))
        }
        XCTAssertNotNil(view.pieceKey(at: view.pose.point(0.3, on: .groups, radius: edge - 1)))
    }
    func testEveryPointBetweenTheTwoRingsBelongsToOneOfThem() {
        let view = sky()
        for radius in stride(from: PearlChartGeometry.collarRadius + 0.5, to: PearlChartGeometry.groupDisc, by: 0.5) {
            XCTAssertNotNil(view.pieceKey(at: view.pose.point(0.2, on: .networks, radius: radius)), "\(radius)")
        }
    }
    func testTheRingsTakeTouchesWhereTheyAreDrawnOnceThePageHasScrolled() {
        let view = sky()
        let rest = view.pose.point(0.5, on: .groups, radius: PearlChartGeometry.groupMiddle + PearlChartGeometry.groupHalf)
        view.setScroll(offset: 200)
        XCTAssertEqual(view.pieceKey(at: CGPoint(x: rest.x, y: rest.y + 48)), "second", "the stack lags the page by 24 %")
        XCTAssertEqual(view.pieceKey(at: rest), "sora2", "the inner ring has come down to where the outer one was")
    }
    func testTheRingsAcceptTouchesAndVoiceOverUsesTheChips() {
        let view = sky()
        XCTAssertTrue(view.point(inside: point(0.2, in: view), with: nil))
        XCTAssertTrue(view.point(inside: point(0.9, .networks, in: view), with: nil))
        XCTAssertTrue(view.accessibilityElementsHidden); XCTAssertFalse(view.isAccessibilityElement)
    }
    func testATapDeliversThePieceUnderTheGesture() {
        let view = sky(); var selected = [String](); view.onPieceTap = { selected.append($0) }
        view.perform(NSSelectorFromString("handleTap:"), with: PortfolioTestTap(point(0.6, in: view)))
        view.perform(NSSelectorFromString("handleTap:"), with: PortfolioTestTap(view.markCenter))
        view.perform(NSSelectorFromString("handleTap:"), with: PortfolioTestTap(point(0.8, .networks, in: view)))
        XCTAssertEqual(selected, ["second", "minamoto"])
    }
    func testSafeAreaChangesMoveTheRingsAndTheirHitRegionsTogether() {
        let view = sky(); let before = view.markCenter
        view.topInset = 55; view.layoutIfNeeded()
        XCTAssertEqual(view.markCenter.y, before.y + 55)
        XCTAssertEqual(view.pieceKey(at: point(0.395, in: view)), "first")
        XCTAssertEqual(view.pieceKey(at: point(0.405, in: view)), "second")
    }
    func testTiltLeansTheStackAndItsHitRegionsTogether() {
        let view = sky(); let rest = view.pose
        view.setTilt(x: 1, y: -1)
        let leaning = view.pose
        XCTAssertEqual(leaning.center, rest.center, "the mark stays where it is; the discs under it slide")
        XCTAssertLessThan(leaning.center(of: .groups).x, leaning.center(of: .networks).x)
        XCTAssertLessThan(leaning.center(of: .networks).x, leaning.center.x)
        XCTAssertGreaterThan(leaning.center(of: .groups).y, leaning.center.y)
        XCTAssertEqual(view.pieceKey(at: point(0.395, in: view)), "first")
        XCTAssertEqual(view.pieceKey(at: point(0.405, in: view)), "second")
    }
    func testTheParallaxMovesTheStackAndItsHitRegionsTogether() {
        let view = sky(); let before = point(0.395, in: view)
        view.stackAnchor.transform = CGAffineTransform(translationX: 4, y: -2); view.setTilt(x: 0, y: 0)
        XCTAssertEqual(view.pose.center, CGPoint(x: view.markCenter.x + 4, y: view.markCenter.y - 2))
        XCTAssertEqual(point(0.395, in: view), CGPoint(x: before.x + 4, y: before.y - 2))
        XCTAssertEqual(view.pieceKey(at: point(0.395, in: view)), "first")
    }
    func testCoinsLieOnThePiecesThatHaveRoomForThem() {
        let view = sky()
        XCTAssertEqual(view.labels.coins.map(\.piece.title), ["first", "second", "first"], "3 % of the ring has no room for a coin")
        for coin in view.labels.coins {
            XCTAssertEqual(coin.view.center.x, view.pose.point(coin.piece.middle, on: .groups).x, accuracy: 0.01)
            XCTAssertEqual(coin.view.center.y, view.pose.point(coin.piece.middle, on: .groups).y, accuracy: 0.01)
        }
        view.setTilt(x: 1, y: 0.5)
        XCTAssertEqual(view.labels.coins[0].view.center.x, view.pose.point(0.2, on: .groups).x, accuracy: 0.01)
        view.apply(.init(rings: .empty), animated: false)
        XCTAssertTrue(view.labels.coins.isEmpty)
    }
    func testACoinIsSetDownWhenTheLayingReachesItsPiece() {
        for turn in stride(from: 0.0, through: 1, by: 0.05) {
            let time = PortfolioRingLabels.time(reaching: turn)
            XCTAssertEqual(time * time * (3 - 2 * time), turn, accuracy: 1e-6, "the laying eases in and out (PearlChartView.laid)")
        }
    }
    func testANetworkWearsItsNameInFullOrItsLastWordOrNothing() {
        let fifth = PortfolioRings(stretches: [stretch(.sora2, 0, [("first", 82)]), stretch(.minamoto, 1, [("first", 18)])])
        XCTAssertEqual(sky(fifth).labels.shownNames, ["SORA2", "Nexus"], "that much of the inner ring has no room for SORA Nexus")
        XCTAssertEqual(sky(PortfolioRings(stretches: [stretch(.minamoto, 1, [("first", 1)])])).labels.shownNames, ["SORA Nexus"])
        let sliver = PortfolioRings(stretches: [stretch(.sora2, 0, [("first", 96)]), stretch(.minamoto, 1, [("first", 4)])])
        XCTAssertEqual(sky(sliver).labels.shownNames, ["SORA2"])
    }
    /// A token's page has one ring, the outer one: its pieces are the networks, by name, and take the taps.
    func testATokensRingIsDividedAmongItsNetworks() {
        func place(_ network: PortfolioNetwork, _ shade: Int, _ title: String, _ amount: Int) -> PortfolioRings.Stretch {
            .init(network: network, slot: .network(shade), title: title, entries: [
                .init(key: network.rawValue, slot: .network(shade), icon: .none, title: title, value: Decimal(amount))])
        }
        let ring = PortfolioRings(places: [place(.sora2, 0, "SORA2", 90), place(.minamoto, 1, "SORA Nexus", 10)])
        XCTAssertEqual(ring.networks, [])
        XCTAssertEqual(ring.groups.map(\.sweep), [0.9, 0.1])
        let view = PortfolioSkyView(frame: CGRect(x: 0, y: 0, width: 390, height: 348))
        view.centerY = PortfolioTheme.Sky.tokenCenterY
        view.topInset = 116
        view.apply(.init(rings: ring, coin: .token(id: "val", symbol: "VAL", icon: nil)), animated: false)
        view.layoutIfNeeded()
        XCTAssertEqual(view.labels.shownNames, ["SORA2", "Nexus"], "a tenth of the outer ring has room for a short name")
        XCTAssertEqual(view.pieceKey(at: point(0.95, in: view)), "minamoto")
        XCTAssertEqual(view.pieceKey(at: point(0.3, in: view)), "sora2")
        XCTAssertEqual(view.pose.center, CGPoint(x: 195, y: 116 + PortfolioTheme.Sky.tokenCenterY))
        XCTAssertFalse(descendants(PortfolioTokenIconView.self, view).allSatisfy(\.isHidden), "the token's coin lies on the mark")
        XCTAssertTrue(descendants(PortfolioTokenIconView.self, sky()).allSatisfy(\.isHidden), "the home keeps SORA's mark")
    }
    func testAHighlightDimsTheCoinsOfTheOtherPieces() {
        let view = sky()
        func dimmed() -> [Bool] { view.labels.coins.map { $0.view.alpha < 0.5 } }
        view.apply(.init(rings: rings, highlightedKey: "second"), animated: false)
        XCTAssertEqual(dimmed(), [true, false, true])
        view.apply(.init(rings: rings, highlightedKey: "minamoto"), animated: false)
        XCTAssertEqual(dimmed(), [true, true, false])
        view.apply(.init(rings: rings), animated: true)
        XCTAssertEqual(view.labels.coins.map(\.view.alpha), [1, 1, 1])
    }
    func testNewPricesMoveThePiecesWithoutKeepingOldCoins() {
        let view = sky()
        let moved = PortfolioRings(stretches: [stretch(.sora2, 0, [("second", 60), ("first", 40)])])
        view.apply(.init(rings: moved), animated: true)
        XCTAssertEqual(view.labels.coins.map(\.piece.title), ["second", "first"])
        XCTAssertEqual(view.pieceKey(at: point(0.3, in: view)), "second")
        XCTAssertEqual(view.pieceKey(at: point(0.7, .networks, in: view)), "sora2")
    }
    private func piece(_ start: CGFloat, _ sweep: CGFloat, _ color: UIColor, strength: CGFloat = 1, lift: CGFloat = 0) -> PearlChartView.Piece {
        .init(start: start, sweep: sweep, color: color, strength: strength, lift: lift)
    }
    func testThePlainRingsLayOneArcPerPieceAndRaiseOnlyTheChosenOne() {
        let plain = PortfolioPlainRings()
        plain.set(groups: [piece(0, 2, .red), piece(2, 4.28, .blue)], networks: [piece(0, 2 * .pi, .gray)], animated: false)
        XCTAssertEqual(plain.groupLayers.map(\.strokeColor), [UIColor.red.cgColor, UIColor.blue.cgColor])
        XCTAssertEqual(plain.networkLayers.count, 1)
        let kept = plain.groupLayers[0]
        plain.set(groups: [piece(0, 2, .red, lift: 1), piece(2, 4.28, .blue, strength: 0)],
                  networks: [piece(0, 2 * .pi, .gray)], animated: true)
        XCTAssertTrue(plain.groupLayers[0] === kept)
        XCTAssertGreaterThan(plain.groupLayers[0].lineWidth, plain.groupLayers[1].lineWidth)
        XCTAssertEqual(plain.groupLayers[0].opacity, 1); XCTAssertLessThan(plain.groupLayers[1].opacity, 0.3)
        plain.set(groups: [], networks: [], animated: false)
        XCTAssertTrue(plain.groupLayers.isEmpty); XCTAssertNil(kept.superlayer)
    }
    func testThePlainRingsLeanWithTheTilt() throws {
        let plain = PortfolioPlainRings()
        plain.layer.frame = CGRect(x: 0, y: 0, width: 390, height: 258)
        plain.place(PortfolioRingPose(center: CGPoint(x: 195, y: 144), tilt: CGPoint(x: 1, y: 0)))
        let positions = try XCTUnwrap(plain.layer.sublayers).map(\.position.x)
        XCTAssertEqual(positions.first ?? 0, 195 - 5 * PearlChartGeometry.networkDepth * PearlChartGeometry.lean, accuracy: 0.001)
        XCTAssertEqual(positions.last, 195)
        plain.applyTheme(dark: true)
    }
    func testTheRingsRunFromAboveTheScreenToBehindTheCard() throws {
        let view = sky(); let chart = try XCTUnwrap(descendants(PearlChartView.self, view).first)
        XCTAssertEqual(view.ringsFrame, CGRect(x: 0, y: -160, width: 390, height: 560))
        XCTAssertEqual(chart.frame, view.ringsFrame)
        XCTAssertEqual(chart.markCenter, CGPoint(x: view.markCenter.x, y: view.markCenter.y + 160), "the mark has not moved")
        // Whole down to the card's top edge, and only then into the page.
        let edges = try XCTUnwrap(view.layer.mask as? CAGradientLayer)
        XCTAssertEqual(edges.frame, view.ringsFrame)
        let stops = try XCTUnwrap(edges.locations).map { CGFloat(truncating: $0) * 560 - 160 }
        XCTAssertLessThan(stops[1], 0, "the screen's top edge is covered")
        XCTAssertEqual(stops[2], 400 - PortfolioTheme.Sky.skirt - PortfolioTheme.Sky.cardOverlap, accuracy: 0.01)
        XCTAssertEqual(stops[3], 400, accuracy: 0.01)
    }
    func testTheRingsAboveTheScreenAreDrawnOnlyWhileThePageIsPulledDown() throws {
        let view = sky(); let chart = try XCTUnwrap(descendants(PearlChartView.self, view).first)
        XCTAssertEqual(chart.hiddenTop, 136)
        view.setScroll(offset: -1); XCTAssertEqual(chart.hiddenTop, 0)
        view.setScroll(offset: 60); XCTAssertEqual(chart.hiddenTop, 136)
    }
    func testTheRingsRunOnOverThePageBesideTheHero() throws {
        let view = sky(); let chart = try XCTUnwrap(descendants(PearlChartView.self, view).first); let mark = view.markCenter
        view.overhang = 500; view.layoutIfNeeded()
        XCTAssertEqual(chart.frame, CGRect(x: 0, y: -160, width: 890, height: 560)); XCTAssertEqual(chart.markCenter.x, mark.x)
        view.semanticContentAttribute = .forceRightToLeft; view.overhang = 400; view.layoutIfNeeded()
        XCTAssertEqual(chart.frame, CGRect(x: -400, y: -160, width: 790, height: 560)); XCTAssertEqual(chart.markCenter.x, mark.x + 400)
        XCTAssertEqual(view.markCenter, mark); XCTAssertEqual(view.pieceKey(at: point(0.1, in: view)), "first")
    }
    func testThePlainRingsReachTheCornersToo() throws {
        let plain = PortfolioPlainRings(); let frame = CGRect(x: 0, y: -160, width: 390, height: 560)
        plain.layer.frame = CGRect(x: 0, y: 0, width: 390, height: 400)
        for center in [CGPoint(x: 195, y: 206), CGPoint(x: 195, y: 164)] {
            plain.reach(frame, from: center)
            plain.place(PortfolioRingPose(center: center, tilt: CGPoint(x: 1, y: 1)))
            let widest = try XCTUnwrap(plain.layer.sublayers?.first)
            for corner in [CGPoint(x: 0, y: -160), CGPoint(x: 390, y: -160), CGPoint(x: 0, y: 400), CGPoint(x: 390, y: 400)] {
                XCTAssertLessThan(hypot(corner.x - widest.position.x, corner.y - widest.position.y), widest.cornerRadius, "\(corner)")
            }
            XCTAssertGreaterThanOrEqual(widest.backgroundColor?.alpha ?? 0, 0.7)
        }
    }
    func testTheChartDrawsEveryPieceTheRingsCanHold() {
        XCTAssertEqual(PortfolioRings.groupLimit, PearlChartView.groupLimit)
        XCTAssertEqual(PortfolioRings.networkLimit, PearlChartView.networkLimit)
    }
    func testLensSelectionDeliversCurrentLensAndRetappingDoesNothing() throws {
        let cell = PortfolioLensCell(style: .default, reuseIdentifier: nil); let item = PortfolioLensItem()
        var selected = [PortfolioLens](); item.onSelect = { selected.append($0) }; cell.set(item: item, context: nil)
        let buttons = descendants(UIButton.self, cell)
        buttons[0].sendActions(for: .touchUpInside); buttons[2].sendActions(for: .touchUpInside)
        XCTAssertEqual(selected, [.wallets])
    }
    func testLensReuseDisconnectsPreviousItemAndRejectsOutOfRangeIndex() throws {
        let cell = PortfolioLensCell(style: .default, reuseIdentifier: nil); let old = PortfolioLensItem(), current = PortfolioLensItem()
        var oldCalls = 0, selected = [PortfolioLens](); old.onSelect = { _ in oldCalls += 1 }
        current.lenses = [.networks, .wallets]; current.selected = .networks; current.onSelect = { selected.append($0) }
        cell.set(item: old, context: nil); cell.set(item: current, context: nil)
        let control = try XCTUnwrap(descendants(PortfolioSegmentedControl.self, cell).first)
        control.onSelect?(9); descendants(UIButton.self, control)[1].sendActions(for: .touchUpInside)
        old.selected = .wallets
        XCTAssertEqual(selected, [.wallets]); XCTAssertEqual(oldCalls, 0)
        XCTAssertEqual(descendants(UIButton.self, control).count, 2)
    }
    private func row(_ kind: PortfolioRow.Kind = .token, key: String = "token", amount: Int = 2,
                     icon: String? = nil, children: [PortfolioChildRow] = [], link: String? = nil) -> PortfolioRow {
        PortfolioRow(key: key, kind: kind, icon: .token(id: key, symbol: "XOR", icon: icon), title: "XOR", change: nil,
            direction: .flat, subtitle: "SORA", walletDots: [], value: "\(amount) XOR", detail: "$10", tag: nil,
            isExpandable: true, isExpanded: !children.isEmpty, children: children, link: link,
            accessibilityLabel: "XOR, \(amount) XOR, $10, SORA")
    }
    private func child() -> PortfolioChildRow {
        PortfolioChildRow(key: "holding", icon: .network(.sora2), title: "SORA", subtitle: "Wallet", walletSlot: .slot(0),
            value: "2 XOR", detail: "$10", tag: nil, target: .holding("holding"), accessibilityLabel: "SORA, Wallet, 2 XOR, $10")
    }
    private func list(_ rows: [PortfolioRow]) -> PortfolioListModel {
        .init(lenses: [.tokens], lens: .tokens, rows: rows, emptyText: nil)
    }
    func testOneChangedBalanceOnlyReconfiguresOneOfOneHundredRows() throws {
        let cell = PortfolioListCell(style: .default, reuseIdentifier: nil), item = PortfolioListItem()
        var rows = (0..<100).map { row(key: "token-\($0)") }
        item.model = list(rows)
        cell.set(item: item, context: nil)
        let views = try XCTUnwrap(cell.accessibilityElements).compactMap { $0 as? PortfolioRowView }
        XCTAssertEqual(views.count, rows.count)
        // Each configure creates fresh VoiceOver actions, even when it reuses the same view.
        let actions = try views.map { try XCTUnwrap($0.accessibilityCustomActions?.first) }
        rows[50] = row(key: "token-50", amount: 3)
        item.model = list(rows)
        let updated = try XCTUnwrap(cell.accessibilityElements).compactMap { $0 as? PortfolioRowView }
        XCTAssertTrue(updated.elementsEqual(views, by: ===))
        XCTAssertEqual(views.indices.filter { views[$0].accessibilityCustomActions?.first !== actions[$0] }, [50])
        let changed = try XCTUnwrap(views.dropFirst(50).first)
        XCTAssertEqual(changed.accessibilityLabel, rows[50].accessibilityLabel)
        _ = try shownLabel("3 XOR", in: changed)
        var taps = [PortfolioRow]()
        item.onRow = { taps.append($0) }
        item.onRowAction = { row, _ in taps.append(row) }
        views.first?.sendActions(for: .touchUpInside)
        changed.sendActions(for: .touchUpInside)
        let action = try XCTUnwrap(changed.accessibilityCustomActions?.first)
        XCTAssertEqual(action.actionHandler?(action), true)
        XCTAssertEqual(taps, [rows[0], rows[50], rows[50]])
    }
    func testReorderingUpdatesTheFirstSeparatorAndVoiceOverOrder() throws {
        let cell = PortfolioListCell(style: .default, reuseIdentifier: nil), item = PortfolioListItem()
        let a = row(key: "a"), b = row(key: "b", amount: 3)
        item.model = list([a, b])
        cell.set(item: item, context: nil)
        let before = try XCTUnwrap(cell.accessibilityElements).compactMap { $0 as? PortfolioRowView }
        let first = try XCTUnwrap(before.first), last = try XCTUnwrap(before.last)
        let stack = try XCTUnwrap(first.superview as? UIStackView)
        item.model = list([b, a])
        XCTAssertEqual(stack.arrangedSubviews.compactMap { $0 as? PortfolioRowView }, [last, first])
        XCTAssertEqual(cell.accessibilityElements?.compactMap { $0 as? PortfolioRowView }, [last, first])
        XCTAssertEqual(descendants(LitEngravedLine.self, last).first?.isHidden, true)
        XCTAssertEqual(descendants(LitEngravedLine.self, first).first?.isHidden, false)
    }
    func testUnchangedExpandedRowKeepsItsWellAndUpdatesItsLinkBeforeCollapse() throws {
        let cell = PortfolioListCell(style: .default, reuseIdentifier: nil), item = PortfolioListItem()
        item.model = list([row(), row(key: "other")])
        cell.set(item: item, context: nil)
        let open = row(children: [child()], link: "Open")
        item.model = list([open, row(key: "other")])
        let well = try XCTUnwrap(descendants(PortfolioWellView.self, cell).first)
        let holding = try XCTUnwrap(well.elements.first as? PortfolioChildRowView)
        let button = try XCTUnwrap(well.elements.last as? UIButton)
        item.model = list([open, row(key: "other", amount: 3)])
        XCTAssertTrue(descendants(PortfolioWellView.self, cell).first === well)
        XCTAssertTrue(well.elements.first === holding)
        let changed = row(children: [child()], link: "Open wallet")
        item.model = list([changed, row(key: "other", amount: 3)])
        var links = [PortfolioRow](), children = [PortfolioChildRow]()
        item.onLink = { links.append($0) }
        item.onChild = { children.append($0) }
        button.sendActions(for: .touchUpInside)
        holding.sendActions(for: .touchUpInside)
        XCTAssertEqual(links, [changed])
        XCTAssertEqual(children, [child()])
        let elements = try XCTUnwrap(cell.accessibilityElements as? [UIView])
        XCTAssertEqual(Array(elements.dropFirst(2).prefix(2)), [holding, button])
        item.model = list([row(), row(key: "other", amount: 3)])
        XCTAssertNil(well.superview)
        XCTAssertTrue(cell.accessibilityElements?.compactMap { $0 as? PortfolioChildRowView }.isEmpty == true)
    }
    func testRebindingAndPaletteChangesRefreshEvenIdenticalRows() throws {
        let cell = PortfolioListCell(style: .default, reuseIdentifier: nil)
        let old = PortfolioListItem(), new = PortfolioListItem()
        old.model = list([row()])
        new.model = old.model
        old.onRow = { _ in XCTFail("Tapped the previous item") }
        cell.set(item: old, context: nil)
        let view = try XCTUnwrap(descendants(PortfolioRowView.self, cell).first)
        view.accessibilityCustomActions = nil
        cell.set(item: new, context: nil)
        XCTAssertEqual(view.accessibilityCustomActions?.count, 3)
        view.accessibilityCustomActions = nil
        cell.styleDidChange(options: .palette)
        XCTAssertEqual(view.accessibilityCustomActions?.count, 3)
        var taps = [PortfolioRow]()
        new.onRow = { taps.append($0) }
        old.model = list([])
        view.sendActions(for: .touchUpInside)
        XCTAssertEqual(taps, [row()])
    }
    func testLanguageAndDynamicTypeChangesRefreshAnUnchangedRow() throws {
        let language = LocalizationManager.shared.selectedLocalization
        defer { LocalizationManager.shared.selectedLocalization = language }
        let cell = PortfolioListCell(style: .default, reuseIdentifier: nil), item = PortfolioListItem()
        item.model = list([row(), row(key: "other")])
        cell.set(item: item, context: nil)
        let view = try XCTUnwrap(cell.accessibilityElements?.compactMap { $0 as? PortfolioRowView }.first)
        view.accessibilityCustomActions = nil
        LocalizationManager.shared.selectedLocalization = language == "ja" ? "en" : "ja"
        item.model = list([row(), row(key: "other", amount: 3)])
        XCTAssertEqual(view.accessibilityCustomActions?.first?.name, PortfolioStrings.whereItLives)
        if #available(iOS 17.0, *) {
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
            window.rootViewController = UIViewController()
            cell.frame = window.bounds
            window.rootViewController?.view.addSubview(cell)
            window.isHidden = false
            defer { window.isHidden = true }
            let main = try XCTUnwrap(view.subviews.compactMap { $0 as? UIStackView }.first)
            view.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            view.updateTraitsIfNeeded()
            item.model = list([row(), row(key: "other", amount: 4)])
            XCTAssertEqual(main.axis, .vertical)
            view.traitOverrides.preferredContentSizeCategory = .large
            view.updateTraitsIfNeeded()
            item.model = list([row(), row(key: "other", amount: 5)])
            XCTAssertEqual(main.axis, .horizontal)
        }
    }
    func testIconOnlyChangeReplacesTheLetterFallback() throws {
        let cell = PortfolioListCell(style: .default, reuseIdentifier: nil), item = PortfolioListItem()
        item.model = list([row()])
        cell.set(item: item, context: nil)
        let icon = try XCTUnwrap(descendants(PortfolioTokenIconView.self, cell).first)
        let image = try XCTUnwrap(descendants(UIImageView.self, icon).first)
        XCTAssertTrue(image.isHidden)
        let data = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData {
            $0.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        item.model = list([row(icon: "data:image/png;base64," + data.base64EncodedString())])
        XCTAssertFalse(image.isHidden)
        XCTAssertNotNil(image.image)
    }
    func testTokenAccessibilityActionsKeepTheirDistinctIntent() throws {
        let view = PortfolioRowView(); view.configure(row(), showsSeparator: false)
        var calls = [PortfolioRowAction?](); view.onCustomAction = { calls.append($0) }
        let actions = try XCTUnwrap(view.accessibilityCustomActions)
        XCTAssertEqual(actions.count, 3)
        for action in actions { XCTAssertEqual(action.actionHandler?(action), true) }
        XCTAssertEqual(calls, [nil, .move, .swap])
    }
    func testNonTokenRowClearsOldTokenAccessibilityActions() {
        let view = PortfolioRowView(); view.configure(row(), showsSeparator: false)
        XCTAssertNotNil(view.accessibilityCustomActions)
        view.configure(row(.network), showsSeparator: true)
        XCTAssertNil(view.accessibilityCustomActions)
    }
    func testPortfolioRowTapAndHighlightDoNotChangeItsAccessibleIdentity() {
        let view = PortfolioRowView(); view.configure(row(), showsSeparator: false); var taps = 0; view.onTap = { taps += 1 }
        view.sendActions(for: .touchUpInside); view.isHighlighted = true
        XCTAssertEqual(view.backgroundColor, PortfolioTheme.tokens.glassFillPressed.withAlphaComponent(0.55))
        XCTAssertEqual(view.accessibilityLabel, row().accessibilityLabel)
        view.isHighlighted = false; XCTAssertEqual(view.backgroundColor, .clear); XCTAssertEqual(taps, 1)
    }
    func testExpandedHoldingTapAndHighlightKeepTheExactHolding() throws {
        let view = PortfolioWellView(); let expected = child(); var selected = [PortfolioChildRow]()
        view.configure([expected], link: nil); view.onChild = { selected.append($0) }
        let control = try XCTUnwrap(descendants(PortfolioChildRowView.self, view).first)
        control.isHighlighted = true
        control.sendActions(for: .touchUpInside); control.isHighlighted = false
        XCTAssertEqual(selected, [expected])
    }
    private func shownLabel(_ text: String, in view: UIView, file: StaticString = #filePath, line: UInt = #line) throws -> UILabel {
        try XCTUnwrap(descendants(UILabel.self, view).first { $0.text == text && !$0.isHidden }, text, file: file, line: line)
    }
    /// The token amount is the top line and the larger type; the dollar value sits under it, smaller.
    private func assertAmount(_ amount: String, over fiat: String, in view: UIView,
                              file: StaticString = #filePath, line: UInt = #line) throws {
        view.frame = CGRect(x: 0, y: 0, width: 375, height: 96)
        view.setNeedsLayout(); view.layoutIfNeeded()
        let top = try shownLabel(amount, in: view, file: file, line: line)
        let bottom = try shownLabel(fiat, in: view, file: file, line: line)
        let topFrame = top.convert(top.bounds, to: view), bottomFrame = bottom.convert(bottom.bounds, to: view)
        XCTAssertLessThanOrEqual(topFrame.maxY, bottomFrame.minY + 0.5, "\(amount) above \(fiat)", file: file, line: line)
        XCTAssertGreaterThan(top.font.pointSize, bottom.font.pointSize, file: file, line: line)
        XCTAssertEqual(top.textColor, PortfolioTheme.tokens.textPrimary, file: file, line: line)
        XCTAssertEqual(bottom.textColor, PortfolioTheme.tokens.textSecondary, file: file, line: line)
    }
    func testPortfolioRowDrawsTheTokenAmountOverItsDollarValue() throws {
        let view = PortfolioRowView(); view.configure(row(), showsSeparator: false)
        try assertAmount("2 XOR", over: "$10", in: view)
    }
    func testPortfolioRowWithoutADollarValueShowsTheAmountAlone() throws {
        let unpriced = PortfolioRow(key: "meme", kind: .token, icon: .token(id: "meme", symbol: "MEME", icon: nil), title: "MEME",
            change: nil, direction: .flat, subtitle: "MEME", walletDots: [], value: "77 MEME", detail: "", tag: nil,
            isExpandable: false, isExpanded: false, children: [], link: nil, accessibilityLabel: "MEME, 77 MEME, MEME")
        let view = PortfolioRowView(); view.configure(row(), showsSeparator: false); view.configure(unpriced, showsSeparator: false)
        view.frame = CGRect(x: 0, y: 0, width: 375, height: 96); view.layoutIfNeeded()
        _ = try shownLabel("77 MEME", in: view)
        XCTAssertFalse(descendants(UILabel.self, view).contains { !$0.isHidden && ($0.text == "$10" || $0.text == "—") })
    }
    func testExpandedHoldingDrawsTheTokenAmountOverItsDollarValue() throws {
        let view = PortfolioChildRowView(); view.configure(child(), showsSeparator: false)
        try assertAmount("2 XOR", over: "$10", in: view)
    }
    func testWhereItLivesRowDrawsTheTokenAmountOverItsDollarValue() throws {
        let view = PortfolioDetailHoldingRow()
        view.configure(PortfolioDetailModel.Holding(id: "h", network: .sora2, walletName: "Main", walletSlot: nil,
                                                    amount: "2 XOR", value: "$10", availability: "Transferable 1 · Locked 1",
                                                    tag: nil, isSelected: false,
                                                    accessibilityLabel: "SORA2, Main, 2 XOR, $10, Transferable 1 · Locked 1"), showsSeparator: false)
        try assertAmount("2 XOR", over: "$10", in: view)
        _ = try shownLabel("Transferable 1 · Locked 1", in: view)
    }
    func testPickerRowDrawsTheTokenAmountOverItsDollarValue() throws {
        let view = PortfolioOptionRow()
        view.configure(icon: .token(id: "token", symbol: "XOR", icon: nil), title: "XOR", subtitle: "SORA2 · Main",
                       value: "2 XOR", detail: "$10", selected: false)
        try assertAmount("2 XOR", over: "$10", in: view)
    }
    /// A long amount beside the symbol is never cut: the title keeps its word, the amount scales down.
    func testPickerRowNeverCutsALongAmount() throws {
        let view = PortfolioOptionRow()
        view.configure(icon: .token(id: "pswap", symbol: "PSWAP", icon: nil), title: "PSWAP", subtitle: "SORA2 · Main",
                       value: "123,456,789.123456 PSWAP", detail: "$1,234,567.89", selected: false)
        view.frame = CGRect(x: 0, y: 0, width: 375, height: 96)
        view.setNeedsLayout(); view.layoutIfNeeded()
        for text in ["123,456,789.123456 PSWAP", "PSWAP"] {
            let label = try shownLabel(text, in: view)
            let scale = label.adjustsFontSizeToFitWidth ? label.minimumScaleFactor : 1
            let width = ceil((text as NSString).size(withAttributes: [.font: label.font as Any]).width)
            XCTAssertLessThanOrEqual(width * scale, label.bounds.width + 0.5, "\(text) is cut in \(label.bounds.width) pt")
        }
    }
    /// The picker inside its sheet at 320 and 375 points and at a large accessibility size: the long
    /// amount is never cut (it scales, then puts its symbol on a second line), nor is the title.
    func testPickerRowFitsInsideItsSheetAtEveryWidthAndTextSize() throws {
        let sizes: [(CGFloat, UIContentSizeCategory)] = [
            (320, .large), (375, .large), (320, .accessibilityExtraLarge), (375, .accessibilityExtraLarge),
            (320, .accessibilityExtraExtraExtraLarge), (375, .accessibilityExtraExtraExtraLarge)
        ]
        for (width, category) in sizes {
            let sheet = PortfolioPickerSheet(title: "Move")
            sheet.options = [.init(id: "p", icon: .token(id: "pswap", symbol: "PSWAP", icon: nil), title: "PSWAP",
                                   subtitle: "SORA2 · Main", value: "123,456,789.123456 PSWAP", detail: "$1,234,567.89")]
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 800))
            if #available(iOS 17.0, *) { window.traitOverrides.preferredContentSizeCategory = category }
            window.rootViewController = sheet
            window.makeKeyAndVisible()
            sheet.loadViewIfNeeded()
            sheet.rebuild()
            for _ in 0..<3 { window.setNeedsLayout(); window.layoutIfNeeded() }
            let context = "\(Int(width)) pt, \(category.rawValue)"
            let row = try XCTUnwrap(descendants(PortfolioOptionRow.self, sheet.view).first, context)
            XCTAssertFalse(row.hasAmbiguousLayout, context)
            let icons = descendants(PortfolioTokenIconView.self, row)
            let labels = descendants(UILabel.self, row).filter { label in
                !label.isHidden && !icons.contains { label.isDescendant(of: $0) }
            }
            XCTAssertTrue(labels.contains { $0.text?.hasPrefix("123,456,789.123456") == true }, context)
            labels.forEach { assertLabelShowsAllItsText($0, context) }
            XCTAssertEqual(row.accessibilityLabel?.contains("123,456,789.123456 PSWAP"), true, context)
            window.isHidden = true
            window.rootViewController = nil
        }
    }
    /// The picker's amount stands beside the title while it fits there at seven tenths of its size; past
    /// that it stands under the title with the row's whole text column, then puts its symbol on a line of
    /// its own, and only a number wider than the column runs on to the next line. Never cut.
    func testPickerAmountStandsBesideThenUnderTheTitleAndIsNeverCut() {
        let font = UIFont.systemFont(ofSize: 30, weight: .bold), small = UIFont.systemFont(ofSize: 26)
        let text = "123,456,789.123456 PSWAP"
        let wide = ceil((text as NSString).size(withAttributes: [.font: font]).width)
        let number = ceil(("123,456,789.123456" as NSString).size(withAttributes: [.font: font]).width)
        func fit(beside: CGFloat, column: CGFloat, detail: String? = nil, _ amount: String = text) -> PortfolioOptionRow.ValueFit {
            PortfolioOptionRow.fit(amount, font: font, detail: detail, detailFont: small, beside: beside, column: column)
        }
        XCTAssertEqual(fit(beside: wide, column: wide + 60), .init(under: false, text: text, breaksInsideNumber: false))
        XCTAssertEqual(fit(beside: wide * 0.7 + 1, column: wide + 60), .init(under: false, text: text, breaksInsideNumber: false),
                       "beside down to seven tenths")
        XCTAssertEqual(fit(beside: wide * 0.6, column: wide), .init(under: true, text: text, breaksInsideNumber: false),
                       "then under the title, on one line while the column holds it")
        XCTAssertEqual(fit(beside: 40, column: number * 0.85), .init(under: true, text: "123,456,789.123456\nPSWAP", breaksInsideNumber: false),
                       "the symbol on a line of its own")
        XCTAssertEqual(fit(beside: 40, column: number * 0.6), .init(under: true, text: "123,456,789.123456\nPSWAP", breaksInsideNumber: true),
                       "a number wider than the column runs on")
        XCTAssertTrue(fit(beside: 60, column: 300, detail: "$1,234,567,890.12", "1 XOR").under,
                      "a dollar line too wide beside the title takes the amount under it too")
    }
    func testOtherNetworkRowDrawsItsAmountInTheTokenAmountType() throws {
        let account = NetworkAccount(walletId: "A", networkId: .taira, derivationVersion: 1,
                                     publicKey: Data(repeating: 1, count: 32), address: "testQ-a")
        let view = PortfolioNetworkAssetRowView()
        view.configure(NetworkAssetRow(account: account, title: "XOR · Taira", amount: "5,000 XOR", tag: .testnet, icon: nil))
        view.frame = CGRect(x: 0, y: 0, width: 375, height: PortfolioNetworkAssetRowView.height); view.layoutIfNeeded()
        let title = try shownLabel("XOR · Taira", in: view), amount = try shownLabel("5,000 XOR", in: view)
        XCTAssertTrue(amount.font.fontDescriptor.symbolicTraits.contains(.traitBold))
        XCTAssertGreaterThanOrEqual(amount.font.pointSize, title.font.pointSize)
        XCTAssertEqual(amount.textColor, PortfolioTheme.textPrimary)
    }
    func testExpandedWalletLinkIsIndependentFromHoldingSelection() throws {
        let view = PortfolioWellView(); var links = 0, children = 0
        view.configure([child()], link: "Open wallet"); view.onLink = { links += 1 }; view.onChild = { _ in children += 1 }
        try XCTUnwrap(descendants(UIButton.self, view).first).sendActions(for: .touchUpInside)
        XCTAssertEqual(links, 1); XCTAssertEqual(children, 0)
    }
}
private final class PortfolioTestTap: UITapGestureRecognizer {
    let point: CGPoint
    init(_ point: CGPoint) { self.point = point; super.init(target: nil, action: nil) }
    override func location(in view: UIView?) -> CGPoint { point }
}
