// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import AudioToolbox
import Metal
import SoraFoundation
import SoraKeystore
import UIKit
import XCTest

@testable import SoraPassport
@testable import SoraUIKit

/// The scene as numbers: every picture is a function of what happened and of now.
final class SacredSendSceneTests: XCTestCase {
  private func scene(_ events: [(SacredSendScene.Step, Double)], checking: Double? = nil) -> SacredSendScene {
    var scene = SacredSendScene(start: 0)
    var checking = checking
    for (step, time) in events {
      if let at = checking, at <= time {
        scene.beginChecking(at: at)
        checking = nil
      }
      XCTAssertTrue(scene.advance(to: step, at: time))
    }
    if let checking { scene.beginChecking(at: checking) }
    return scene
  }

  func testStepsOnlyGoForwardAndAnEndIsTheEnd() {
    var scene = SacredSendScene(start: 0)
    XCTAssertTrue(scene.advance(to: .received, at: 1))
    XCTAssertFalse(scene.advance(to: .sending, at: 2))
    XCTAssertFalse(scene.advance(to: .received, at: 2))
    XCTAssertTrue(scene.advance(to: .succeeded, at: 3))
    XCTAssertFalse(scene.advance(to: .failed, at: 4))
    XCTAssertFalse(scene.advance(to: .unknown, at: 4))
    XCTAssertEqual(scene.step, .succeeded)
    // A send nobody could find is found after all.
    var late = SacredSendScene(start: 0)
    late.advance(to: .unknown, at: 1)
    XCTAssertFalse(late.isMoving(at: 10))
    XCTAssertTrue(late.advance(to: .succeeded, at: 20))
    XCTAssertTrue(late.isMoving(at: 20.5))
    XCTAssertEqual(late.frame(at: 25).tick, 1)
  }

  func testEachStepRunsInItsOwnRingAndClosesIt() {
    let scene = scene([(.sending, 1), (.received, 2), (.succeeded, 3)])
    let signing = scene.frame(at: 0.9)
    XCTAssertGreaterThan(signing.arcs[0].span, 0.3)
    XCTAssertEqual(signing.arcs[1].span, 0)
    XCTAssertEqual(signing.arcs[2].span, 0)
    let sending = scene.frame(at: 1.9)
    XCTAssertTrue(sending.arcs[0].isClosed)
    XCTAssertGreaterThan(sending.arcs[1].span, 0.3)
    XCTAssertEqual(sending.arcs[2].span, 0)
    let confirming = scene.frame(at: 2.9)
    XCTAssertTrue(confirming.arcs[1].isClosed)
    XCTAssertGreaterThan(confirming.arcs[2].span, 0.3)
    XCTAssertTrue(scene.frame(at: 3 + SacredSendScene.closing).arcs.allSatisfy(\.isClosed))
  }

  func testSuccessInterruptsAnyStepAtOnce() {
    for events: [(SacredSendScene.Step, Double)] in [[], [(.sending, 1)], [(.sending, 1), (.received, 1.4)]] {
      let before = scene(events)
      var after = before
      let time = 1.5
      XCTAssertEqual(before.frame(at: time), after.frame(at: time))
      XCTAssertTrue(after.advance(to: .succeeded, at: time))
      // Nothing jumps in the frame success comes in...
      XCTAssertEqual(after.frame(at: time).lift, before.frame(at: time).lift, accuracy: 0.001)
      // ...and everything open is closed, down and turning over right after it.
      let soon = after.frame(at: time + 0.25)
      XCTAssertTrue(soon.arcs.allSatisfy(\.isClosed))
      XCTAssertEqual(soon.lift, 0, accuracy: 0.001)
      XCTAssertGreaterThan(soon.ripple, 0)
      XCTAssertGreaterThan(soon.flip, 0)
      let done = after.frame(at: time + SacredSendScene.settling)
      XCTAssertEqual(done.flip, .pi, accuracy: 0.0001)
      XCTAssertEqual(done.tick, 1)
      XCTAssertEqual(done.ripple, -1)
      XCTAssertFalse(after.isMoving(at: time + SacredSendScene.settling))
      XCTAssertTrue(before.isMoving(at: 1_000))
    }
  }

  func testNothingInThePictureJumpsFromFrameToFrame() {
    let scene = scene([(.sending, 0.9), (.received, 1.6), (.succeeded, 4)], checking: 2.5)
    var last = scene.frame(at: 0)
    for step in 1...720 {
      let frame = scene.frame(at: Double(step) / 120)
      for ring in 0..<3 {
        let a = last.arcs[ring], b = frame.arcs[ring]
        XCTAssertLessThan(abs(b.span - a.span), 0.12, "span of \(ring) at \(step)")
        // The head goes round clockwise and never back.
        let moved = (b.head - a.head + 1).truncatingRemainder(dividingBy: 1)
        XCTAssertTrue(moved < 0.1 || moved > 0.9999 || a.span == 0, "head of \(ring) at \(step): \(moved)")
      }
      XCTAssertLessThan(abs(frame.lift - last.lift), 0.16, "lift at \(step)")
      XCTAssertLessThan(abs(frame.flip - last.flip), 0.2, "flip at \(step)")
      XCTAssertLessThan(abs(frame.tick - last.tick), 0.12)
      last = frame
    }
  }

  func testTheTokenIsInTheAirOnlyWhileItIsOnItsWay() {
    let scene = scene([(.sending, 1), (.succeeded, 2)])
    XCTAssertEqual(scene.frame(at: 0.99).lift, 0)
    XCTAssertGreaterThan(scene.frame(at: 1.6).lift, 0.85)
    XCTAssertEqual(scene.frame(at: 2.2).lift, 0, accuracy: 0.001)
  }

  func testCheckingTakesTheWaitingColourAndSuccessGivesItBack() {
    let waiting = scene([(.sending, 1)], checking: 2)
    XCTAssertTrue(waiting.isChecking)
    XCTAssertEqual(waiting.frame(at: 1.99).checking, 0)
    XCTAssertEqual(waiting.frame(at: 2.4).checking, 1)
    var found = waiting
    found.advance(to: .succeeded, at: 3)
    XCTAssertEqual(found.frame(at: 3.2).checking, 0)
    XCTAssertFalse(found.isChecking)
  }

  func testAFailureDrainsTheRedAndTurnsNothingOver() {
    let scene = scene([(.sending, 1), (.failed, 2)])
    let end = scene.frame(at: 4)
    XCTAssertEqual(end.drained, 1)
    XCTAssertEqual(end.flip, 0)
    XCTAssertEqual(end.tick, 0)
    XCTAssertEqual(end.ripple, -1)
    XCTAssertEqual(end.lift, 0, accuracy: 0.001)
    XCTAssertFalse(end.arcs[2].isClosed)
  }

  func testTheStillPictureSaysTheSameWithoutMotion() {
    XCTAssertEqual(scene([]).still().arcs.map(\.span), [0.5, 0, 0])
    XCTAssertEqual(scene([(.sending, 1)]).still().arcs.map(\.span), [1, 0.5, 0])
    XCTAssertEqual(scene([(.sending, 1), (.received, 2)]).still().arcs.map(\.span), [1, 1, 0.5])
    let done = scene([(.succeeded, 1)]).still()
    XCTAssertEqual(done.arcs.map(\.span), [1, 1, 1])
    XCTAssertEqual(done.flip, .pi)
    XCTAssertEqual(done.tick, 1)
    XCTAssertEqual(scene([(.failed, 1)]).still().drained, 1)
  }

  func testTheShaderBuildsAndReadsTheUniformsItIsGiven() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No GPU") }
    XCTAssertNotNil(SacredSendPipeline.make(on: device))
    XCTAssertEqual(MemoryLayout<SacredSendUniforms>.stride, 8 * 16)
    let u = SacredSendView.uniforms(for: scene([(.sending, 1)]).frame(at: 1.8), pixels: 720, seconds: 1, tilt: [0.5, -0.5])
    XCTAssertEqual(u.token.w, 100)
    XCTAssertEqual(u.view.w, 1, "The token lies flat")
    XCTAssertEqual(u.ring0.y, 1)
    XCTAssertGreaterThan(u.ring1.y, 0.3)
    XCTAssertEqual(u.ring2.y, 0)
    XCTAssertEqual(u.lamp.x, 0.25)
  }
}

/// The screen: one word at a time, success in the frame it is told, no step back.
@MainActor
final class SendStatusScreenTests: XCTestCase {
  private var time = 1_000.0
  private func make(_ recipient: String = "testQﾌVｱVGvfﾐﾓﾕｾ9bgｿCeｻﾏﾁNwｾeﾁﾊwｿaYaｻｴﾚﾘﾖｹﾅk8ｾYﾇﾓEｲa2ﾓｴﾋﾎﾎPYﾜ9f9P5VCG",
                    sound: SendSound = SendSound(play: { _ in })) -> SendStatusViewController {
    let screen = SendStatusViewController(
      content: SendStatusContent(amount: "12.5 XOR", tokenImage: nil, recipient: recipient), clock: { self.time }, sendSound: sound)
    screen.loadViewIfNeeded()
    screen.view.frame = CGRect(x: 0, y: 0, width: 402, height: 760)
    screen.view.layoutIfNeeded()
    return screen
  }

  func testOnlySuccessPlaysTheBundledSoundOnceIncludingLateConfirmation() throws {
    var played: [URL] = []
    let sound = SendSound(settings: InMemorySettingsManager()) { played.append($0) }
    let screen = make(sound: sound)
    for step: SendStatusStep in [.signing, .sending, .received, .checking(nil), .unknown(nil)] {
      screen.show(step)
    }
    make(sound: sound).show(.rejected(nil))
    make(sound: sound).show(.expired(nil))
    XCTAssertTrue(played.isEmpty)
    screen.show(.succeeded)
    screen.show(.succeeded)
    XCTAssertEqual(played.count, 1)
    let url = try XCTUnwrap(played.first)
    var id = SystemSoundID()
    let result = AudioServicesCreateSystemSoundID(url as CFURL, &id)
    XCTAssertEqual(result, kAudioServicesNoError)
    if result == kAudioServicesNoError { AudioServicesDisposeSystemSoundID(id) }
  }

  func testImmediateSuccessChecksTheLatestPreferenceBeforeTheViewLoads() {
    let settings = InMemorySettingsManager()
    var plays = 0
    let sound = SendSound(settings: settings) { _ in plays += 1 }
    let content = SendStatusContent(amount: "1 XOR", tokenImage: nil, recipient: "recipient")
    let muted = SendStatusViewController(content: content, sendSound: sound)
    settings.isSendSoundEnabled = false
    muted.show(.succeeded)
    XCTAssertEqual(plays, 0)
    XCTAssertEqual(muted.step, .succeeded)
    settings.isSendSoundEnabled = true
    muted.show(.succeeded)
    XCTAssertEqual(plays, 0)
    let next = SendStatusViewController(content: content, sendSound: sound)
    next.show(.succeeded)
    XCTAssertEqual(plays, 1)
    next.loadViewIfNeeded()
    XCTAssertEqual(plays, 1)
  }

  func testEveryStepHasItsWordAndEndsAreTheOnlyOnesWithButtons() {
    let screen = make()
    XCTAssertEqual(screen.wordText, SendStatusStep.preparing.word)
    for step: SendStatusStep in [.signing, .sending, .received, .checking("note")] {
      XCTAssertTrue(screen.show(step))
      XCTAssertEqual(screen.wordText, step.word)
      XCTAssertFalse(screen.showsButtons)
      XCTAssertNil(screen.elapsedText)
    }
    XCTAssertEqual(screen.noteText, "note")
    XCTAssertTrue(screen.show(.succeeded))
    XCTAssertEqual(screen.wordText, SendStatusStep.succeeded.word)
    XCTAssertTrue(screen.showsButtons)
    XCTAssertNil(screen.noteText, "Success needs no explanation")
    let words: [SendStatusStep] = [.preparing, .signing, .sending, .received, .checking(nil), .succeeded, .rejected(nil), .expired(nil), .unknown(nil)]
    XCTAssertEqual(Set(words.map(\.word)).count, words.count, "No two steps look the same")
    XCTAssertTrue(words.allSatisfy { !$0.word.isEmpty && !$0.word.hasPrefix("send.status") })
  }

  func testStepsOnlyGoForward() {
    let screen = make()
    XCTAssertTrue(screen.show(.received))
    XCTAssertFalse(screen.show(.sending))
    XCTAssertFalse(screen.show(.signing))
    XCTAssertTrue(screen.show(.succeeded))
    XCTAssertFalse(screen.show(.unknown("late")))
    XCTAssertFalse(screen.show(.rejected("late")))
    XCTAssertEqual(screen.step, .succeeded)
    XCTAssertEqual(screen.scene.scene.step, .succeeded)
  }

  func testSuccessShowsItsTimeAndOnlySuccessDoes() {
    let screen = make()
    time += 1.44
    screen.show(.succeeded)
    XCTAssertEqual(screen.elapsedText, SendStatusFormat.elapsed(1.44))
    let failed = make()
    time += 1
    failed.show(.rejected("why"))
    XCTAssertNil(failed.elapsedText)
    XCTAssertEqual(failed.noteText, "why")
    XCTAssertTrue(failed.showsButtons)
    XCTAssertEqual(failed.scene.scene.step, .failed)
  }

  func testElapsedTimes() {
    let english = Locale(identifier: "en_US")
    XCTAssertEqual(SendStatusFormat.elapsed(1.44, locale: english)?.hasPrefix("1.4"), true)
    XCTAssertEqual(SendStatusFormat.elapsed(0, locale: english)?.hasPrefix("0.1"), true)
    XCTAssertEqual(SendStatusFormat.elapsed(1.44, locale: Locale(identifier: "de_DE"))?.hasPrefix("1,4"), true)
    XCTAssertNil(SendStatusFormat.elapsed(60))
    XCTAssertNil(SendStatusFormat.elapsed(-1))
    XCTAssertNil(SendStatusFormat.elapsed(.nan))
  }

  func testTheScreenCanBeClosedOnlyOnceTheTransferHasLeft() {
    let screen = make()
    XCTAssertNil(screen.navigationItem.rightBarButtonItem)
    screen.show(.signing)
    XCTAssertNil(screen.navigationItem.rightBarButtonItem)
    screen.show(.sending)
    XCTAssertNotNil(screen.navigationItem.rightBarButtonItem)
    screen.show(.succeeded)
    XCTAssertNil(screen.navigationItem.rightBarButtonItem, "Done closes it now")
  }

  func testDoneAndDetails() throws {
    let screen = make()
    var done = 0, details = 0
    screen.onDone = { done += 1 }
    screen.onDetails = { details += 1 }
    screen.show(.succeeded)
    try XCTUnwrap(button("send.status.done", in: screen.view)).sendActions(for: .touchUpInside)
    try XCTUnwrap(button("send.status.details", in: screen.view)).sendActions(for: .touchUpInside)
    XCTAssertEqual(done, 1)
    XCTAssertEqual(details, 1)
    let bare = make()
    bare.show(.succeeded)
    XCTAssertEqual(button("send.status.details", in: bare.view)?.isHidden, true)
  }

  func testClosingAnUnconfirmedSendDoesNotLookLikeSuccessAndALateResultReplacesIt() throws {
    let screen = make()
    screen.onDetails = {}
    screen.show(.unknown(WalletUX.statusDetail(.submissionUnknown)))
    let close = try XCTUnwrap(button("send.status.done", in: screen.view))
    XCTAssertEqual(close.configuration?.title, WalletUX.text("Close"))
    XCTAssertEqual(screen.wordText, WalletUX.text("Unconfirmed"))
    XCTAssertEqual(button("send.status.details", in: screen.view)?.isHidden, false)
    screen.show(.succeeded)
    XCTAssertEqual(close.configuration?.title, WalletUX.text("Done"))
    XCTAssertNil(screen.noteText)
  }

  func testExactSendAmountWrapsAtTheLargestTextSizeAndReflowsWhenSpaceReturns() throws {
    let amount = "123,456.123456789123456789 XOR"
    let screen = SendStatusViewController(content: SendStatusContent(amount: amount, tokenImage: nil, recipient: "recipient"))
    let parent = UIViewController()
    parent.addChild(screen)
    parent.view.addSubview(screen.view)
    screen.didMove(toParent: parent)
    screen.onDetails = {}
    screen.show(.unknown(WalletUX.statusDetail(.submissionUnknown)))
    let label = try XCTUnwrap(labels(in: screen.view).first { $0.accessibilityIdentifier == "send.status.amount" })
    for (width, category) in [(CGFloat(320), UIContentSizeCategory.accessibilityExtraExtraExtraLarge),
                              (CGFloat(650), .large), (CGFloat(393), .large), (CGFloat(320), .large)] {
      parent.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: screen)
      parent.view.frame = CGRect(x: 0, y: 0, width: width, height: 548)
      screen.view.frame = parent.view.bounds
      parent.view.layoutIfNeeded()
      screen.view.layoutIfNeeded()
      XCTAssertEqual(label.text, amount)
      XCTAssertEqual(label.accessibilityLabel, amount)
      let measured = (amount as NSString).size(withAttributes: [.font: label.font!]).width
      if width == 320 {
        XCTAssertEqual(label.numberOfLines, 0)
        XCTAssertFalse(label.adjustsFontSizeToFitWidth)
        XCTAssertGreaterThan(label.bounds.height, label.font.lineHeight)
        XCTAssertGreaterThanOrEqual(label.bounds.height + 1, label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude)).height)
      } else if width == 650 {
        XCTAssertEqual(label.numberOfLines, 1)
      }
      if measured > label.bounds.width {
        XCTAssertEqual(label.numberOfLines, 0, "The token must not be clipped on the first layout")
        XCTAssertGreaterThan(label.bounds.height, label.font.lineHeight)
      }
    }
  }

  func testEverythingFitsFromASmallPhoneToTheLargestText() {
    for size in [CGSize(width: 320, height: 548), CGSize(width: 375, height: 647), CGSize(width: 430, height: 860)] {
      for category: UIContentSizeCategory in [.large, .accessibilityExtraExtraExtraLarge] {
        let screen = SendStatusViewController(
          content: SendStatusContent(amount: "1234567.123456789 XOR", tokenImage: nil, recipient: String(repeating: "ﾀ", count: 60)),
          clock: { self.time })
        let parent = UIViewController()
        parent.addChild(screen)
        parent.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: category), forChild: screen)
        parent.view.frame = CGRect(origin: .zero, size: size)
        parent.view.addSubview(screen.view)
        screen.view.frame = parent.view.bounds
        screen.onDetails = {}
        screen.show(.unknown(WalletUX.statusDetail(.submissionUnknown)))
        parent.view.layoutIfNeeded()
        let done = button("send.status.done", in: screen.view)
        let frame = done.map { $0.convert($0.bounds, to: screen.view) } ?? .zero
        XCTAssertTrue(screen.view.bounds.contains(frame), "\(size) \(category.rawValue): \(frame)")
        XCTAssertGreaterThanOrEqual(frame.height, 44)
        for label in labels(in: screen.view) where !label.isHidden {
          let inside = label.convert(label.bounds, to: screen.view)
          XCTAssertGreaterThanOrEqual(inside.minX, 0, label.text ?? "")
          XCTAssertLessThanOrEqual(inside.maxX, size.width, label.text ?? "")
        }
        XCTAssertGreaterThan(screen.scene.bounds.height, 100)
      }
    }
  }

  func testTheSceneIsNotReadAloudAndTheWordIs() {
    let screen = make()
    XCTAssertTrue(screen.scene.accessibilityElementsHidden)
    let word = labels(in: screen.view).first { $0.accessibilityIdentifier == "send.status.word" }
    XCTAssertEqual(word?.accessibilityTraits.contains(.updatesFrequently), true)
  }

  private func labels(in view: UIView) -> [UILabel] {
    (view as? UILabel).map { [$0] } ?? view.subviews.flatMap { labels(in: $0) }
  }
  private func button(_ id: String, in view: UIView) -> UIButton? {
    if let button = view as? UIButton, button.accessibilityIdentifier == id { return button }
    return view.subviews.lazy.compactMap { self.button(id, in: $0) }.first
  }
}
