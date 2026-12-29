// SPDX-License-Identifier: Apache-2.0
import SoraUIKit
import UIKit
import XCTest

@testable import SoraPassport

@MainActor final class AuthorizationNavigationFlowTests: XCTestCase {
  private var fixtures = [AuthorizationFixture]()
  private func make() -> AuthorizationFixture {
    let f = AuthorizationFixture()
    fixtures.append(f)
    return f
  }
  override func tearDown() {
    for f in fixtures { f.showAuthorizationCompletion(with: false) }
    fixtures = []
    super.tearDown()
  }
  func testWalletCoverIsSharedAndRemovedAcrossPresenters() throws {
    final class Presenter: SecuredPresentable {}
    let scene = try XCTUnwrap(UIApplication.shared.soraWindowScene)
    let previous = scene.keyWindow
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIViewController()
    window.makeKeyAndVisible()
    let first = Presenter()
    let second = Presenter()
    defer {
      first.unsecurePresentingView()
      window.isHidden = true
      previous?.makeKey()
    }
    func covers() -> [UIView] {
      window.subviews.filter { $0.accessibilityIdentifier == "wallet-private-app-switcher-cover" }
    }
    first.securePresentingView(animated: false)
    let cover = try XCTUnwrap(covers().first)
    second.securePresentingView(animated: false)
    XCTAssertEqual(covers().count, 1)
    XCTAssertTrue(covers().first === cover)
    second.unsecurePresentingView()
    XCTAssertTrue(covers().isEmpty)
    XCTAssertNil(cover.superview)
  }

  func testNavigationAuthorizationPushesTheCreatedScreen() {
    let f = make()
    f.begin()
    XCTAssertTrue(f.navigation.topViewController === f.screen)
    XCTAssertEqual(f.creationFlags, [true])
    XCTAssertTrue(f.screen?.navigationItem.hidesBackButton == true)
    XCTAssertTrue(f.screen?.hidesBottomBarWhenPushed == true)
  }
  func testNavigationAuthorizationHonorsAnimationChoice() {
    let f = make()
    f.begin(animated: false)
    XCTAssertEqual(f.navigation.animation, false)
  }
  func testActiveAuthorizationIsVisibleToOtherFlows() {
    let f = make()
    f.begin()
    XCTAssertTrue((f as AuthorizationAccessible).isAuthorizing)
  }
  func testSuccessfulAuthorizationDeliversSuccessExactlyOnce() {
    let f = make()
    f.begin()
    f.showAuthorizationCompletion(with: true)
    f.showAuthorizationCompletion(with: true)
    XCTAssertEqual(f.results, [true])
  }
  func testCancelledAuthorizationDeliversFailure() {
    let f = make()
    f.begin()
    f.showAuthorizationCompletion(with: false)
    XCTAssertEqual(f.results, [false])
    XCTAssertEqual(f.navigation.viewControllers.count, 1)
  }
  func testCompletionRemovesTheExactScreenFromADeepStack() {
    let f = make()
    let detail = UIViewController()
    f.navigation.pushViewController(detail, animated: false)
    f.begin()
    f.showAuthorizationCompletion(with: true)
    XCTAssertEqual(f.navigation.viewControllers.count, 2)
    XCTAssertTrue(f.navigation.topViewController === detail)
    XCTAssertFalse(f.navigation.viewControllers.contains { $0 === f.screen })
  }
  func testCompletionRunsAfterTheAuthorizationScreenIsRemoved() {
    let f = make()
    var removed = false
    f.begin { _ in removed = !f.navigation.viewControllers.contains { $0 === f.screen } }
    f.showAuthorizationCompletion(with: true)
    XCTAssertTrue(removed)
  }
  func testMissingPresenterReportsFailureInsteadOfHanging() {
    let f = make()
    f.presenter = nil
    f.begin()
    XCTAssertEqual(f.results, [false])
    XCTAssertTrue(f.creationFlags.isEmpty)
  }
  func testMissingAuthorizationScreenReportsFailure() {
    let f = make()
    f.screen = nil
    f.begin()
    XCTAssertEqual(f.results, [false])
    XCTAssertEqual(f.navigation.viewControllers.count, 1)
  }
  func testDuplicateAuthorizationDoesNotPushTwoScreens() {
    let f = make()
    f.begin()
    f.begin()
    XCTAssertEqual(f.navigation.viewControllers.count, 2)
    XCTAssertEqual(f.creationFlags.count, 1)
  }
  func testDuplicateAuthorizationFailsTheNewRequestWithoutReplacingTheFirst() {
    let f = make()
    var first = [Bool]()
    var second = [Bool]()
    f.begin { first.append($0) }
    f.begin { second.append($0) }
    f.showAuthorizationCompletion(with: true)
    XCTAssertEqual(first, [true])
    XCTAssertEqual(second, [false])
  }
  func testNewAuthorizationMayStartFromTheCompletionCallback() {
    let f = make()
    let next = make()
    f.begin { _ in next.begin() }
    f.showAuthorizationCompletion(with: true)
    next.showAuthorizationCompletion(with: true)
    XCTAssertEqual(next.results, [true])
    XCTAssertEqual(next.navigation.viewControllers.count, 1)
  }
  func testCompletionWithoutAnActiveRequestDoesNothing() {
    let f = make()
    f.showAuthorizationCompletion(with: true)
    XCTAssertTrue(f.results.isEmpty)
    XCTAssertEqual(f.navigation.viewControllers.count, 1)
  }
  func testRemovingAnExistingScreenCancelsItsRequest() async {
    let f = make()
    f.begin()
    let done = expectation(description: "removed")
    f.removeExistingAuthViewIfPresented { done.fulfill() }
    await fulfillment(of: [done], timeout: 1)
    XCTAssertEqual(f.results, [false])
    XCTAssertEqual(f.navigation.viewControllers.count, 1)
  }
  func testRemovalCallbackRunsImmediatelyWhenNoRequestIsActive() {
    let f = make()
    var calls = 0
    f.removeExistingAuthViewIfPresented { calls += 1 }
    XCTAssertEqual(calls, 1)
  }
  func testFlickingThePinSheetClosedCancelsTheRequestAndAllowsTheNextOne() {
    let f = make()
    let sheet = BlurViewController()
    f.screen = sheet
    f.begin()
    // What BlurViewController's flick does once the sheet is gone.
    sheet.completionHandler?()
    XCTAssertEqual(f.results, [false])
    XCTAssertFalse((f as AuthorizationAccessible).isAuthorizing)
    XCTAssertFalse(f.navigation.viewControllers.contains { $0 === sheet })
    f.begin()
    XCTAssertEqual(f.creationFlags.count, 2)
    XCTAssertTrue((f as AuthorizationAccessible).isAuthorizing)
    f.showAuthorizationCompletion(with: true)
    XCTAssertEqual(f.results, [false, true])
  }
  func testNoncancellableRequestPassesTheChoiceToScreenFactory() {
    let f = make()
    f.authorize(animated: false, cancellable: false, inView: f.navigation) { _ in }
    XCTAssertEqual(f.creationFlags, [false])
  }
  /// Revealing or exporting a secret asks for the typed PIN screen, never the
  /// one that also offers Face ID or Touch ID.
  func testPinOnlyAuthorizationUsesThePinOnlyScreen() {
    let f = make()
    f.authorizeWithPin(animated: false, cancellable: true, inView: f.navigation) { [weak f] value in f?.results.append(value) }
    XCTAssertEqual(f.creationFlags, []); XCTAssertEqual(f.pinOnlyFlags, [true])
    XCTAssertTrue(f.navigation.topViewController === f.screen)
    f.showAuthorizationCompletion(with: true)
    XCTAssertEqual(f.results, [true])
  }
  func testAccountOptionsSecretsUseThePinOnlyScreen() {
    let f = make()
    AccountOptionsRouteEnvironment.app.authorize(f) { [weak f] value in f?.results.append(value) }
    XCTAssertEqual(f.creationFlags, []); XCTAssertEqual(f.pinOnlyFlags, [true])
    f.showAuthorizationCompletion(with: false)
    XCTAssertEqual(f.results, [false])
  }
}
@MainActor
private final class AuthorizationFixture: AuthorizationPresentable, AuthorizationAccessible {
  var presenter: UIViewController? = UIViewController(),
    screen: UIViewController? = UIViewController()
  let navigation = AuthorizationNavigation(rootViewController: UIViewController())
  var results = [Bool](), creationFlags = [Bool](), pinOnlyFlags = [Bool]()
  var authorizationPresentingController: UIViewController? { presenter }
  func createAuthorizationView(cancellable: Bool) -> UIViewController? {
    creationFlags.append(cancellable)
    if creationFlags.count > 1 { screen = UIViewController() }
    return screen
  }
  func createPinOnlyAuthorizationView(cancellable: Bool) -> UIViewController? {
    pinOnlyFlags.append(cancellable)
    return screen
  }
  func begin(animated: Bool = false, callback: ((Bool) -> Void)? = nil) {
    authorize(animated: animated, cancellable: true, inView: navigation) { [weak self] value in
      if let callback { callback(value) } else { self?.results.append(value) }
    }
  }
}
@MainActor private final class AuthorizationNavigation: UINavigationController {
  var animation: Bool?
  override func pushViewController(_ viewController: UIViewController, animated: Bool) {
    animation = animated
    super.pushViewController(viewController, animated: false)
  }
}
