// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import NexusTransferCodec
import SSFUtils
import SoraFoundation
import UIKit
import XCTest
@testable import SoraPassport

@MainActor
@available(iOS 26, macOS 26, *)
final class IrohaConnectScreenFlowTests: XCTestCase {
    private var language = "en"
    private var fixtures: [ConnectScreenFixture] = []
    override func setUp() { super.setUp(); language = LocalizationManager.shared.selectedLocalization; LocalizationManager.shared.selectedLocalization = "en" }
    override func tearDown() { fixtures.forEach { $0.screen.applicationDidEnterBackground(); $0.window.isHidden = true }; fixtures.removeAll(); LocalizationManager.shared.selectedLocalization = language; super.tearDown() }
    private func make(start: Bool = true, age: TimeInterval = 0, version: Int = 1) throws -> ConnectScreenFixture { let f = try ConnectScreenFixture(age: age, version: version); fixtures.append(f); f.screen.loadViewIfNeeded(); if start { f.screen.viewDidAppear(false) }; return f }
    private func wait(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async { for _ in 0..<100 { if condition() { return }; try? await Task.sleep(nanoseconds: 10_000_000) }; XCTFail("Connect screen did not reach the expected state", file: file, line: line) }
    func testInitialScreenShowsNetworkAccountAndDisabledConnectAction() throws { let f = try make(start: false); XCTAssertTrue(f.text.contains("SORA Taira Testnet")); XCTAssertTrue(f.text.contains(f.account.connectID)); XCTAssertFalse(try f.button("Connecting…").isEnabled); XCTAssertEqual(f.socket.connects, 0) }
    func testFirstAppearanceUsesOnlyTheQualifiedRelayAndProtocol() throws { let f = try make(); XCTAssertEqual(f.socket.connects, 1); XCTAssertEqual(f.transportURL, f.launch.webSocketURL); XCTAssertEqual(f.transportProtocol, f.launch.webSocketProtocol) }
    func testRepeatedAppearanceDoesNotCreateAnotherSocket() throws { let f = try make(); f.screen.viewDidAppear(false); XCTAssertEqual(f.socket.connects, 1) }
    func testOpenedRelayWaitsForAnAppWithoutEnablingApproval() throws { let f = try make(); f.socket.onOpen?(); XCTAssertTrue(f.text.contains("waiting for the app")); XCTAssertFalse(try f.button("Connecting…").isEnabled); XCTAssertTrue(f.signatures.isEmpty) }
    func testOpenFrameDisplaysExactAppIdentityAndRequestedDomains() throws { let f = try make(); try f.open(); XCTAssertTrue(f.text.contains("Fixture app")); XCTAssertTrue(f.text.contains("https://example.app")); XCTAssertTrue(f.text.contains("example.app")); XCTAssertTrue(try f.button("Authenticate & connect").isEnabled); XCTAssertFalse(try f.button("Decline connection").isHidden) }
    func testMissingAppMetadataIsShownAsUnknownWithoutInventingAName() throws { let f = try make(); try f.open(metadata: nil); XCTAssertTrue(f.text.contains("Unknown app")); XCTAssertTrue(f.signatures.isEmpty) }
    func testConnectOnlyPermissionDoesNotOfferSigningAccess() throws { let f = try make(); try f.open(permissions: nil); XCTAssertTrue(f.text.contains("Connect only (no signing)")) }
    func testTransactionPermissionIsDisclosedBeforeApproval() throws {
        let f = try make()
        try f.open(permissions: .init(methods: ["sign_transaction"], events: [], resources: nil))
        XCTAssertTrue(f.visibleText.contains("Uranai buy and sell approvals"))
        XCTAssertFalse(f.visibleText.contains("Message signatures"))
        XCTAssertTrue(try f.button("Authenticate & connect").isEnabled)
        XCTAssertTrue(f.auth.completions.isEmpty)
        XCTAssertTrue(f.signatures.isEmpty)
    }
    func testAuthenticationStartsOnlyAfterTheApproveButtonIsTapped() throws { let f = try make(); try f.open(); XCTAssertTrue(f.auth.completions.isEmpty); try f.button("Authenticate & connect").sendActions(for: .touchUpInside); XCTAssertEqual(f.auth.completions.count, 1); XCTAssertTrue(f.signatures.isEmpty); XCTAssertFalse(try f.button("Authenticate & connect").isEnabled) }
    func testAuthenticationCancellationAllowsAReviewRetryWithoutSigning() throws { let f = try make(); try f.open(); try f.button("Authenticate & connect").sendActions(for: .touchUpInside); f.auth.finish(.failure(IrohaConnectError.authenticationFailed)); XCTAssertTrue(f.text.contains("Nothing was approved")); XCTAssertTrue(try f.button("Authenticate & connect").isEnabled); XCTAssertTrue(f.signatures.isEmpty) }
    func testSuccessfulApprovalReturnsARealAccountBoundProof() throws { let f = try make(); try f.approve(); XCTAssertEqual(f.signatures.count, 1); XCTAssertTrue(f.text.contains("Connected securely")); XCTAssertFalse(try f.button("Waiting for a request…").isEnabled); let frame = try IrohaConnectWire.decodeFrame(try XCTUnwrap(f.socket.sent.first)); guard case let .control(.approve(_, account, _, _, signature)) = frame.kind else { return XCTFail("Expected approval proof") }; XCTAssertEqual(account, f.account.connectID); XCTAssertTrue(f.signingKey.publicKey.isValidSignature(signature, for: f.signatures[0])) }
    func testConnectAndSignCountOnlyOnceTheRequestHasBeenInFrontForAMoment() async throws {
        let f = try ConnectScreenFixture(age: 0, reviewTime: 0.3)
        fixtures.append(f); f.screen.loadViewIfNeeded(); f.screen.viewDidAppear(false)
        func checkWait(_ title: String) async throws {
            let button = try f.button(title)
            XCTAssertFalse(button.isEnabled, title)
            button.sendActions(for: .touchUpInside)
            XCTAssertTrue(f.auth.completions.isEmpty, title)
            await wait { button.isEnabled }
            // Another app or the wallet's own lock was in front: the time starts again.
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            XCTAssertFalse(button.isEnabled, title)
            button.sendActions(for: .touchUpInside)
            XCTAssertTrue(f.auth.completions.isEmpty, title)
            await wait { button.isEnabled }
        }
        try f.open()
        try await checkWait("Authenticate & connect")
        try f.button("Authenticate & connect").sendActions(for: .touchUpInside)
        // The notice that the app is active again comes back from Face ID, too. It enables nothing.
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertFalse(try f.button("Authenticate & connect").isEnabled)
        f.auth.finish(.success(()))
        guard case let .control(.approve(walletKey, _, _, _, _)) = try IrohaConnectWire.decodeFrame(XCTUnwrap(f.socket.sent.first)).kind
        else { return XCTFail("Expected an approval") }
        f.keys = IrohaConnectCrypto.directionKeys(sessionKey: try f.appPrivate.decapsulate(walletKey), sid: f.launch.sid)
        try f.request()
        // Declining never waits.
        XCTAssertTrue(try f.button("Decline signature").isEnabled)
        try await checkWait("Sign message")
        try f.button("Sign message").sendActions(for: .touchUpInside)
        f.auth.finish(.success(()))
        await wait { f.socket.sent.count == 2 }
        try f.checkSigned(frameCount: 2)
    }
    func testALinkWaitsWhileTheWalletSendsOrAPageMustStayOpen() async throws {
        let coordinator = IrohaConnectCoordinator(isWalletPage: { _ in true })
        let window = try XCTUnwrap(UIWindow.makeSoraSceneWindow())
        let root = UINavigationController(rootViewController: UIViewController()), page = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer { window.isHidden = true }
        XCTAssertFalse(coordinator.isOccupied(window))

        let wireframe = ConfirmWireframe()
        wireframe.showActivityIndicator()
        XCTAssertTrue(coordinator.isOccupied(window))
        wireframe.hideActivityIndicator()
        XCTAssertFalse(coordinator.isOccupied(window))

        // A link also waits while the page is still opening.
        root.present(UINavigationController(rootViewController: page), animated: false)
        await wait { !coordinator.isOccupied(window) }
        page.isModalInPresentation = true
        XCTAssertTrue(coordinator.isOccupied(window))

        // The link opens nothing above the page. Once the page can be left, it opens, and the tests' wallet says that it has no account.
        XCTAssertTrue(coordinator.handle(try ConnectScreenFixture(age: 0, version: 2).link, in: window))
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(page.presentedViewController)
        page.isModalInPresentation = false
        await wait { page.presentedViewController != nil }
        coordinator.applicationDidEnterBackground()
    }
    func testOnlyTheWalletsOwnPagesAreFreeForARequest() {
        let coordinator = IrohaConnectCoordinator(), window = UIWindow(frame: UIScreen.main.bounds)
        func isOccupied(_ root: UIViewController?) -> Bool { window.rootViewController = root; return coordinator.isOccupied(window) }
        let opening = WalletOpeningViewController(makeWallet: { throw WalletOpeningError.connectionNotReady }, refresh: {},
            makeNodes: { nil }, recheckWallet: {}, opened: { _ in })
        let pages = UINavigationController(rootViewController: opening)
        // The opening picture, the PIN at the start and the page that opens the wallet are roots of their own.
        XCTAssertTrue(isOccupied(nil))
        XCTAssertTrue(isOccupied(SplashViewController()))
        XCTAssertTrue(isOccupied(UIViewController()))
        XCTAssertTrue(isOccupied(pages))
        // Taira can be used without SORA2.
        pages.setViewControllers([opening, NexusPortfolioViewController(assetsProvider: nil)], animated: false)
        XCTAssertFalse(isOccupied(pages))
        XCTAssertFalse(isOccupied(MainTabBarViewController()))
        window.rootViewController = nil
    }
    func testALinkThatStartsTheWalletOpensAboveTheMainPage() async throws {
        let start = UIViewController(), home = UIViewController()
        let (coordinator, window) = try startingWallet(start, home: home)
        defer { window.isHidden = true }
        XCTAssertTrue(coordinator.handle(try ConnectScreenFixture(age: 0, version: 2).link, in: window))
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(start.presentedViewController)
        window.rootViewController = home
        // The tests' wallet has no account, and the wallet says so above the main page.
        await wait { home.presentedViewController != nil }
        XCTAssertEqual((home.presentedViewController as? UIAlertController)?.title, "IrohaConnect request blocked")
    }
    func testAWalletPageWithoutAWalletRefusesALinkAtOnce() async throws {
        let welcome = WelcomeBackgroundViewController()
        let (coordinator, window) = try startingWallet(welcome, home: UIViewController())
        defer { window.isHidden = true }
        XCTAssertTrue(coordinator.handle(try ConnectScreenFixture(age: 0, version: 2).link, in: window))
        await wait { welcome.presentedViewController != nil }
        XCTAssertEqual((welcome.presentedViewController as? UIAlertController)?.message,
                       IrohaConnectError.walletUnavailable.localizedDescription)
    }
    func testTheWalletSaysThatAWaitingLinkWasDropped() async throws {
        let text = "Your connection link was not opened in time, so please open it again."
        let link = try ConnectScreenFixture(age: 0, version: 2).link
        for isBackground in [false, true] {
            let start = UIViewController(), home = UIViewController()
            let (coordinator, window) = try startingWallet(start, home: home)
            defer { window.isHidden = true }
            if isBackground {
                coordinator.open(link, receivedAt: Date(), in: window)
                coordinator.applicationDidEnterBackground()
            } else {
                coordinator.open(link, receivedAt: Date(timeIntervalSinceNow: -IrohaConnectSessionEngine.approvalLifetime), in: window)
            }
            try await Task.sleep(nanoseconds: 400_000_000)
            XCTAssertNil(start.presentedViewController)
            window.rootViewController = home
            await wait { home.presentedViewController != nil }
            let notice = try XCTUnwrap(home.presentedViewController as? UIAlertController)
            XCTAssertEqual(notice.message, text)
            XCTAssertNil(notice.title)
        }
        // Without a waiting link there is nothing to say.
        let home = UIViewController()
        let (coordinator, window) = try startingWallet(home, home: home)
        defer { window.isHidden = true }
        coordinator.applicationDidEnterBackground()
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertNil(home.presentedViewController)
    }
    func testALinkOpensOnceTheClosedConnectionIsLeft() async throws {
        let link = try ConnectScreenFixture(age: 0, version: 2).link
        for isExpired in [false, true] {
            let f = try make(start: false), home = UIViewController()
            let (coordinator, window) = try startingWallet(home, home: home)
            defer { window.isHidden = true }
            coordinator.present(f.screen, in: window)
            await wait { f.socket.connects == 1 && !f.screen.isBeingPresented }
            // An open connection refuses the link and says so.
            coordinator.open(link, receivedAt: Date(), in: window)
            XCTAssertTrue(f.text.contains("Finish or close the current IrohaConnect request"))
            f.socket.onClosed?("App finished")
            XCTAssertTrue(f.text.contains("Connection closed"))
            let receivedAt = isExpired ? Date(timeIntervalSinceNow: -IrohaConnectSessionEngine.approvalLifetime) : Date()
            coordinator.open(link, receivedAt: receivedAt, in: window)
            try await Task.sleep(nanoseconds: 700_000_000)
            XCTAssertTrue(home.presentedViewController === f.screen)
            XCTAssertNil(f.screen.presentedViewController)
            try f.button("Done").sendActions(for: .touchUpInside)
            await wait { f.screen.presentingViewController == nil }
            await wait { home.presentedViewController is UIAlertController }
            let alert = try XCTUnwrap(home.presentedViewController as? UIAlertController)
            // The link opens, and the tests' wallet says that it has no account. One that came too late is reported.
            XCTAssertEqual(alert.title, isExpired ? nil : "IrohaConnect request blocked")
            XCTAssertEqual(alert.message == "Your connection link was not opened in time, so please open it again.", isExpired)
        }
    }
    func testLeavingTheWalletDuringThePinQuestionClosesBothPages() async throws {
        enum Moment: CaseIterable { case pinOpens, pinAsks, appClosedTheConnection, noticeOnTop }
        for moment in Moment.allCases {
            let authenticator = IrohaConnectAuthenticator(), home = UIViewController()
            let f = try ConnectScreenFixture(age: 0, authenticator: authenticator)
            fixtures.append(f)
            let (coordinator, window) = try startingWallet(home, home: home)
            // The real PIN page opens in the key window.
            let keyWindow = UIApplication.shared.keyWindow
            window.makeKey()
            defer { authenticator.cancel {}; window.isHidden = true; keyWindow?.makeKey() }
            coordinator.present(f.screen, in: window)
            await wait { f.socket.connects == 1 && !f.screen.isBeingPresented }
            try f.open()
            if moment == .noticeOnTop {
                f.screen.present(UIAlertController(title: "Notice", message: nil, preferredStyle: .alert), animated: false)
            } else {
                try f.button("Authenticate & connect").sendActions(for: .touchUpInside)
                await wait { coordinator.isAuthorizing }
            }
            XCTAssertNotNil(f.screen.presentedViewController, "\(moment)")
            if moment != .pinOpens { await wait { f.screen.presentedViewController?.isBeingPresented == false } }
            if moment == .appClosedTheConnection { f.socket.onClosed?("App finished") }

            coordinator.applicationDidEnterBackground()
            await wait { !coordinator.isAuthorizing }
            await wait { f.screen.presentedViewController == nil }
            await wait { home.presentedViewController == nil }
            await wait { !coordinator.isOccupied(window) }
            XCTAssertFalse(coordinator.isAuthorizing, "\(moment)")
            XCTAssertTrue(f.signatures.isEmpty, "\(moment)")
        }
    }
    private func startingWallet(_ start: UIViewController, home: UIViewController) throws -> (IrohaConnectCoordinator, UIWindow) {
        let window = try XCTUnwrap(UIWindow.makeSoraSceneWindow())
        window.rootViewController = start
        window.isHidden = false
        return (IrohaConnectCoordinator(isWalletPage: { $0 === home }), window)
    }
    func testTheShortLinkOfAQRCodeConnectsAndReturnsASignature() throws { let f = try make(version: 2); try f.approve(); XCTAssertTrue(f.text.contains("Connected securely")); try f.request(); XCTAssertTrue(f.text.contains("Review me")) }
    func testARelayThatPutsInItsOwnKeyIsBlockedBeforeAnyReview() throws {
        for version in 1 ... 2 {
            let f = try make(version: version)
            try f.open(appPublicKey: MLKEM768.PrivateKey.generate().publicKey.rawRepresentation)
            XCTAssertTrue(f.text.contains("Request blocked"))
            XCTAssertFalse(f.text.contains("Fixture app"))
            XCTAssertTrue(f.socket.sent.isEmpty); XCTAssertTrue(f.signatures.isEmpty); XCTAssertTrue(f.auth.completions.isEmpty)
            XCTAssertGreaterThan(f.socket.cancels, 0)
        }
    }
    func testApprovalSigningFailureBlocksSession() throws { let f = try make(); f.rejectSigning = true; try f.open(); try f.button("Authenticate & connect").sendActions(for: .touchUpInside); f.auth.finish(.success(())); XCTAssertTrue(f.text.contains("Request blocked")); XCTAssertGreaterThan(f.socket.cancels, 0) }
    func testBackgroundingDuringAuthenticationCannotApproveLater() throws { let f = try make(); try f.open(); try f.button("Authenticate & connect").sendActions(for: .touchUpInside); f.screen.applicationDidEnterBackground(); f.auth.finish(.success(())); XCTAssertTrue(f.signatures.isEmpty); XCTAssertGreaterThan(f.socket.cancels, 0) }
    func testBackgroundingBeforeAppearanceCannotStartANewConnection() throws { let f = try make(start: false); f.screen.applicationDidEnterBackground(); f.screen.viewDidAppear(false); XCTAssertEqual(f.socket.connects, 0) }
    func testDecliningPairingSendsRejectionWithoutAuthentication() throws { let f = try make(); try f.open(); try f.button("Decline connection").sendActions(for: .touchUpInside); XCTAssertTrue(f.auth.completions.isEmpty); XCTAssertTrue(f.signatures.isEmpty); XCTAssertGreaterThan(f.socket.cancels, 0); let frame = try IrohaConnectWire.decodeFrame(try XCTUnwrap(f.socket.sent.first)); guard case .control(.reject) = frame.kind else { return XCTFail("Expected pairing rejection") } }
    func testMalformedFrameTerminatesTheSession() throws { let f = try make(); f.socket.onData?(Data([0])); XCTAssertTrue(f.text.contains("Request blocked")); XCTAssertGreaterThan(f.socket.cancels, 0); XCTAssertTrue(try f.button("Done").isEnabled) }
    func testSocketFailureShowsAClosedReviewWithoutSigning() throws { let f = try make(); f.socket.onFailure?(IrohaConnectError.connectionFailed); XCTAssertTrue(f.text.contains("Request blocked")); XCTAssertTrue(f.signatures.isEmpty) }
    func testSigningKeySurvivesImmediateRegistrationDisconnectOnlyAfterConsent() throws {
        for blocked in [false, true] {
            let f = try make()
            let literal = "ed0120" + f.registration.publicKey.map { String(format: "%02X", $0) }.joined()
            XCTAssertFalse(f.visibleText.contains(literal))
            try f.approve(permissions: .init(methods: ["sign_transaction", "sign_raw"], events: [],
                                             resources: [IrohaConnectPermissions.torii]))
            XCTAssertTrue(f.visibleText.contains(literal))
            if blocked {
                f.socket.onFailure?(IrohaConnectError.authenticationFailed)
            } else {
                f.socket.onClosed?("Signing key required")
            }
            XCTAssertTrue(f.visibleText.contains(literal))
            XCTAssertTrue(f.visibleText.contains(f.account.connectID))
            XCTAssertTrue(try f.button("Done").isEnabled)
            XCTAssertEqual(f.signatures.count, 1)
        }
        let unapproved = try make()
        unapproved.socket.onClosed?("Cancelled")
        XCTAssertFalse(unapproved.visibleText.contains("ed0120"))
    }

    func testAMissingSigningKeyIsSaidPlainlyAndOffersNoSetup() async throws {
        let f = try make()
        try f.approve()
        try f.request()
        f.registrationError = IrohaConnectError.signingKeyMissing
        try f.button("Sign message").sendActions(for: .touchUpInside)
        f.auth.finish(.success(()))
        await wait { f.text.contains("Request blocked") }
        XCTAssertTrue(f.visibleText.contains("This account has no Connect signing key on Taira yet, so nothing was signed."))
        XCTAssertTrue(f.visibleText.contains("This wallet cannot register the Connect signing key on Taira."))
        XCTAssertEqual(f.signatures.count, 1)
        let buttons = f.descendants(f.screen.view).compactMap { $0 as? UIButton }.filter { !$0.isHidden }
        XCTAssertEqual(buttons.compactMap { $0.configuration?.title ?? $0.title(for: .normal) }, ["Done"])
    }

    func testRemoteCloseShowsTheProvidedReason() throws { let f = try make(); f.socket.onClosed?("App finished"); XCTAssertTrue(f.text.contains("Connection closed")); XCTAssertTrue(f.text.contains("App finished")); XCTAssertTrue(try f.button("Done").isEnabled) }
    func testLateSocketOpenCannotReplaceTerminalState() throws { let f = try make(); f.socket.onClosed?("Finished"); f.socket.onOpen?(); XCTAssertTrue(f.text.contains("Connection closed")) }
    func testLateIncomingFrameCannotReopenClosedSession() throws { let f = try make(); f.socket.onClosed?("Finished"); try f.open(); XCTAssertTrue(f.text.contains("Connection closed")); XCTAssertTrue(f.signatures.isEmpty) }
    func testTransientMessageCannotReplaceTerminalStatus() throws { let f = try make(); f.socket.onClosed?("Finished"); f.screen.showTransientMessage("A different request"); XCTAssertTrue(f.text.contains("Connection closed")); XCTAssertFalse(f.text.contains("A different request")) }
    func testExpiredLaunchNeverEnablesApproval() async throws { let f = try make(age: IrohaConnectSessionEngine.approvalLifetime + 1); await wait { f.text.contains("Request blocked") }; XCTAssertTrue(f.signatures.isEmpty); XCTAssertGreaterThan(f.socket.cancels, 0) }
    func testReadableMessageIsDisplayedCompletelyBeforeSigning() throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("Authorize exact message\nAmount: 12 XOR".utf8)))); XCTAssertTrue(f.text.contains("Authorize exact message\nAmount: 12 XOR")); XCTAssertTrue(f.text.contains("Sign this message?")); XCTAssertTrue(try f.button("Sign message").isEnabled); XCTAssertEqual(f.signatures.count, 1) }
    // Generated by submitFundedContractCallBatch with the public test controller.
    // The same bytes as uranai-buy.bin in the Android app. A new contract hash changes them, and the binding digest too.
    private func fundedOrder() throws -> Data {
        try XCTUnwrap(Data(base64Encoded: """
        JQAAAAAgJTb1liitiUUci1SkOtN9WcegAjgdOAQaaCYkYk/67ls6MgAAAAAAAAAEAfIfb0Zjp9VTc2C72rIV90JYyUYbftKE
        pnjPEuX5U2JNEolRq6p35TTq/r4Uilw3RQgAUFwYowEAAOEGBAAAANsGAgAAAAAAAAD3AQAAAADxAQ8OaXJvaGEudHJhbnNm
        ZXLfAdcAAAAAAAAATlJUMAAApBdMeNY0H4+Y/Cra6O1nuQCvAAAAAAAAABhhFmHPOofzAgIAAACpAWE6MgAAAAAAAAAEAfIf
        b0Zjp9VTc2C72rIV90JYyUYbftKEpnjPEuX5U2JNEolRq6p35TTq/r4Uilw3RSABhwFaAQ0B+wFZAZgBQQFnAZIBsQFuATAB
        ggGVATcBLQQAAAAACwUBAAAABwQAAAAAOjIAAAAAAAAAFAAA564cSyZZYRoJ683zaH52Ur8PJ0GzTR2Fg8gqrvIp5rjD7/vd
        ukc71V+rXF+jyg7YBAEAAADSBD08aXJvaGFjMXF5cXFxcXFxcXFxcXFxOXJkbm5uY3V3c2VmbHp0cXdobXBwbDBmeXZjMzd3
        OGdxOXE2cHhsIBHOUidEMSXHcTVuji9i9I1z7wI77LQZziLPDcuP0VGBBANidXnsAwHpA+EBAAAAAAAATlJUMAAAh+q9BaDa
        5HGeQhyoFfNESQC5AQAAAAAAALyulZisWaTvAiCcrmPuJl/Fxh1PmIfeZ+RTxdkLtUXAUKtBexAdxuZn75YDBAAAAAAAAABo
        AgAAAGNbAAAAAAAAAAADAQAAADROUlQwAAC3Omv00p5bZ7xzYNfcXqW5AAwAAAAAAAAAcBWkZXX3ZPsCC3Rlc3QtbWFya2V0
        ZJLbNEYEq+OanlUsOOuHcWYbX7yGwoAL18HQlrPzNFFgAgAAAFtTAAAAAAAAAAARAQAAACxOUlQwAAAHwDlFc2O54dNrvTHZ
        PexKAAQAAAAAAAAAS58bHjWGpfQAAAAAAGvJuPh654jeUJpvkDQTM96xuKgEasSGjaH5iRhHXMHXYQIAAABcVAAAAAAAAAAA
        EQEAAAAtTlJUMAAAB8A5RXNjueHTa70x2T3sSgAFAAAAAAAAAGxh74nSHLOrAAEAAAAHSAkf6ME6XkuiYeJwag6yWb6nnk6F
        W1zDnrsL3GEA1MFhAgAAAFxUAAAAAAAAAAARAQAAAC1OUlQwAAAHwDlFc2O54dNrvTHZPexKAAUAAAAAAAAABJ8g3gHp5yQA
        AQAAAAFJLqm8Xp5wzz05zj47sn8W6sZfmipdWpiroa7x/1WnvwoBCKC7DQAAAAAAAQBMAAAAAEc7AQAAAAAAAAAyBAAAAAAg
        AYcBWgENAfsBWQGYAUEBZwGSAbEBbgEwAYIBlQE3AS0LBQEAAAAZBAMAAAAKAQhADQMAAAAAANIGAgAAAAAAAACrBhoZY29u
        dHJhY3RfYmF0Y2hfYmluZGluZ192MY4GjAaKBnsiYmluZGluZyI6eyJpdGVtcyI6W3siaW5kZXgiOjAsImluc3RydWN0aW9u
        X2RpZ2VzdF9oZXgiOiJmZWEzNDFiYjY3NzdmYmU2MWY5NDE1MmMxNTRjODJkZTFhMmRlNWQ4N2E4Y2E5ZTk5Mzg1ZTRhMjQw
        ODEzZDg4Iiwia2luZCI6Imluc3RydWN0aW9uIiwid2lyZV9pZCI6Imlyb2hhLnRyYW5zZmVyIn0seyJhYmlfaGFzaF9oZXgi
        OiI1MzcwNGY1M2Q4Y2E1ZWVmMjEwNzdmM2Y2NzhiODlkY2QzZDI0OGE3YWQyNWViNWUzMzUxNDc0M2RjZDcyY2E1IiwiYXJn
        dW1lbnRzX2RpZ2VzdF9oZXgiOiJiZjlhYjNmOTc2NGIyYzEzNjlmMzk2MWNhMjNjNTFlMmZiNThhZWQyYTYzNDI2YzNlY2Rl
        MDZiNjNkZmZlM2Q2IiwiY29kZV9oYXNoX2hleCI6IjExY2U1MjI3NDQzMTI1Yzc3MTM1NmU4ZTJmNjJmNDhkNzNlZjAyM2Jl
        Y2I0MTljZTIyY2YwZGNiOGZkMTUxODEiLCJjb250cmFjdF9hZGRyZXNzIjoiaXJvaGFjMXF5cXFxcXFxcXFxcXFxOXJkbm5u
        Y3V3c2VmbHp0cXdobXBwbDBmeXZjMzd3OGdxOXE2cHhsIiwiZGF0YXNwYWNlIjoidW5pdmVyc2FsIiwiZW50cnlwb2ludCI6
        ImJ1eSIsImluZGV4IjoxLCJraW5kIjoiY29udHJhY3RfY2FsbCIsInBheWxvYWRfZGlnZXN0X2hleCI6IjEwMDAyNjhjNzZl
        OTE5ODdhZTE5OTc2NmUxZGI1MjIxNjM0ZjYwZjQ4MmRlNjUzY2E0Nzk5ZDA0ZThlNTU3MzcifV0sInZlcnNpb24iOjF9LCJi
        aW5kaW5nX2RpZ2VzdF9oZXgiOiJhMGY4NmRmYWU2MjQwNDg2ODZlZjFmN2NiNzkwNDZkZWQwNTU5MzU2N2UxMDExNzY4Y2Jh
        YzQzMGM3ZTYyNmNiIn0cBwZzb3VyY2UTEhEiaXJvaGFCYXRjaC50ZXN0IgEA
        """, options: .ignoreUnknownCharacters))
    }

    func testToriiApprovalAndBuyUseSeparateKeysAndSeparateAuthentication() async throws {
        let f = try make()
        let domain = IrohaConnectPermissions.torii
        try f.approve(permissions: .init(methods: ["sign_transaction", "sign_raw"],
                                         events: [], resources: [domain]))
        let digest = String(repeating: "ac", count: 32)
        let request = Data("iroha.app.request.network.v1\0".utf8) + f.launch.network.bytes +
            Data("POST\n/v1/fees/quote\n\n\(digest)\n1800000000000\nnonce".utf8)
        try f.send(.signRequest(.raw(domain: domain, bytes: request)))
        XCTAssertTrue(f.visibleText.contains("Authenticate POST /v1/fees/quote"))
        XCTAssertTrue(f.visibleText.contains(digest))
        try f.button("Sign message").sendActions(for: .touchUpInside)
        XCTAssertEqual(f.signatures.count, 1)
        f.auth.finish(.success(()))
        await wait { f.socket.sent.count == 2 }
        let auth = try f.registration.signingInput(network: f.launch.network.bytes,
            controller: f.account.publicKey, domain: domain, bytes: request)
        XCTAssertEqual(f.signatures.last, auth)
        guard case let .signResult(proof) = try f.lastPayload() else { return XCTFail("Missing request proof") }
        XCTAssertTrue(f.offchainKey.publicKey.isValidSignature(proof, for: auth))
        XCTAssertFalse(f.signingKey.publicKey.isValidSignature(proof, for: auth))

        let order = try fundedOrder()
        try f.send(.signRequest(.transaction(bytes: order)))
        try f.button("Sign transaction").sendActions(for: .touchUpInside)
        XCTAssertEqual(f.signatures.count, 2)
        f.auth.finish(.success(()))
        guard case let .signResult(signature) = try f.lastPayload() else { return XCTFail("Missing order signature") }
        var hash = Blake2b.hash256(order)
        hash[31] |= 1
        XCTAssertEqual(f.signatures.count, 3)
        XCTAssertTrue(f.signingKey.publicKey.isValidSignature(signature, for: hash))
        XCTAssertFalse(f.offchainKey.publicKey.isValidSignature(signature, for: hash))
    }

    func testFundedBuyRequiresReviewAndSignsTheExactMarkedHash() throws {
        let f = try make()
        let order = try fundedOrder()
        try f.approve(permissions: .init(methods: ["sign_transaction", "sign_raw"], events: [],
                                         resources: [IrohaConnectPermissions.torii]))
        try f.send(.signRequest(.transaction(bytes: order)))
        for text in ["test-market", "Outcome index: 0", "Transfer: 7", "Minimum shares: 1",
                     "Nexus fee cap: 0.025", "Gas limit: 200000", "Vault: test", "Contract: irohac1"] {
            XCTAssertTrue(f.text.contains(text), text)
        }
        XCTAssertEqual(f.signatures.count, 1)
        try f.button("Sign transaction").sendActions(for: .touchUpInside)
        XCTAssertEqual(f.signatures.count, 1)
        f.auth.finish(.success(()))
        guard case let .signResult(signature) = try f.lastPayload() else { return XCTFail("Expected signature") }
        var digest = Blake2b.hash256(order)
        digest[31] |= 1
        XCTAssertEqual(f.signatures.last, digest)
        XCTAssertTrue(f.signingKey.publicKey.isValidSignature(signature, for: digest))
    }

    func testSaleReviewsSharesAndMinimumBeforeSigningTheStandaloneCall() throws {
        let f = try make()
        // Production TypeScript prepareSell plus native codec. The same bytes as uranai-sell.bin in the Android app.
        let sale = try XCTUnwrap(Data(base64Encoded: """
        JQAAAAAgJTb1liitiUUci1SkOtN9WcegAjgdOAQaaCYkYk/67ls6MgAAAAAAAAAEAfIfb0Zjp9VTc2C72rIV90JYyUYbftKE
        pnjPEuX5U2JNEolRq6p35TTq/r4Uilw3RQgAUFwYowEAAOoEBAAAAOQEAQAAAAAAAADaBAEAAADUBD08aXJvaGFjMXF5cXFx
        cXFxcXFxcXFxOXJkbm5uY3V3c2VmbHp0cXdobXBwbDBmeXZjMzd3OGdxOXE2cHhsIBHOUidEMSXHcTVuji9i9I1z7wI77LQZ
        ziLPDcuP0VGBBQRzZWxs7QMB6gPiAQAAAAAAAE5SVDAAAIfqvQWg2uRxnkIcqBXzREkAugEAAAAAAABnJxyF+oCaRwIgSc5l
        KgbV9PKG+0NlJ1HBImnnEHuE8VYBACbJPuPqsOWXAwQAAAAAAAAAaAIAAABjWwAAAAAAAAAAAwEAAAA0TlJUMAAAtzpr9NKe
        W2e8c2DX3F6luQAMAAAAAAAAAHAVpGV192T7Agt0ZXN0LW1hcmtldGSS2zRGBKvjmp5VLDjrh3FmG1+8hsKAC9fB0Jaz8zRR
        YQIAAABcVAAAAAAAAAAAEQEAAAAtTlJUMAAAB8A5RXNjueHTa70x2T3sSgAFAAAAAAAAAASfIN4B6eckAAEAAAABSS6pvF6e
        cM89Oc4+O7J/FurGX5oqXVqYq6Gu8f9Vp79hAgAAAFxUAAAAAAAAAAARAQAAAC1OUlQwAAAHwDlFc2O54dNrvTHZPexKAAUA
        AAAAAAAAbGHvidIcs6sAAQAAAAdICR/owTpeS6Jh4nBqDrJZvqeeToVbXMOeuwvcYQDUwWECAAAAXFQAAAAAAAAAABEBAAAA
        LU5SVDAAAAfAOUVzY7nh02u9Mdk97EoABQAAAAAAAABYnggiO2YZ7AABAAAABJEt46NA+DKU1wfuZdROE4k/8Wm4KZ//18hW
        dJxuLq1zCgEIoLsNAAAAAAABAEwAAAAARzsBAAAAAAAAADIEAQAAACABhwFaAQ0B+wFZAZgBQQFnAZIBsQFuATABggGVATcB
        LQsFAQAAAAEECQAAAAoBCGDjFgAAAAAAngUBAAAAAAAAAJQFGhljb250cmFjdF9iYXRjaF9iaW5kaW5nX3Yx9wT1BPMEeyJi
        aW5kaW5nIjp7Iml0ZW1zIjpbeyJhYmlfaGFzaF9oZXgiOiI1MzcwNGY1M2Q4Y2E1ZWVmMjEwNzdmM2Y2NzhiODlkY2QzZDI0
        OGE3YWQyNWViNWUzMzUxNDc0M2RjZDcyY2E1IiwiYXJndW1lbnRzX2RpZ2VzdF9oZXgiOiI1MjUzZDhkZDZmYjI5YmNlMzAz
        MzRhMzNhYzY0NDI2YzdkODNiODE4YzMwMjZkOWI1ZmRiZDM3ZWQ4ZTI2MDU4IiwiY29kZV9oYXNoX2hleCI6IjExY2U1MjI3
        NDQzMTI1Yzc3MTM1NmU4ZTJmNjJmNDhkNzNlZjAyM2JlY2I0MTljZTIyY2YwZGNiOGZkMTUxODEiLCJjb250cmFjdF9hZGRy
        ZXNzIjoiaXJvaGFjMXF5cXFxcXFxcXFxcXFxOXJkbm5uY3V3c2VmbHp0cXdobXBwbDBmeXZjMzd3OGdxOXE2cHhsIiwiZGF0
        YXNwYWNlIjoidW5pdmVyc2FsIiwiZW50cnlwb2ludCI6InNlbGwiLCJpbmRleCI6MCwia2luZCI6ImNvbnRyYWN0X2NhbGwi
        LCJwYXlsb2FkX2RpZ2VzdF9oZXgiOiIzYTdmNTkwODlhNWU2NWIzZGQ4NDRmNzgyOTQ0ZDc3MTg0Nzg2M2ZjMzFhNWM4NGY2
        YjRmNDQ2ZjI0M2MyYTE5In1dLCJ2ZXJzaW9uIjoxfSwiYmluZGluZ19kaWdlc3RfaGV4IjoiZTM3M2NjOTViYWE5ZWI4ZTJh
        YmNiYTk4ZDI2NmRhOWRhMTJjMGFiMGNiZmRkOWRhMTZkOTgwY2NhMDQ0NTEzZiJ9AQA=
        """, options: .ignoreUnknownCharacters))
        try f.approve(permissions: .init(methods: ["sign_transaction", "sign_raw"], events: [],
                                         resources: [IrohaConnectPermissions.torii]))
        try f.send(.signRequest(.transaction(bytes: sale)))
        for text in ["Review Uranai sale", "Shares to sell: 7", "Minimum proceeds: 4 XOR before fees",
                     "Outcome index: 1", "Pipeline gas fee cap: 0.000000001", "Contract: irohac1"] {
            XCTAssertTrue(f.text.contains(text), text)
        }
        XCTAssertFalse(f.text.contains("Transfer:"))
        try f.button("Sign transaction").sendActions(for: .touchUpInside)
        XCTAssertEqual(f.signatures.count, 1)
        f.auth.finish(.success(()))
        guard case let .signResult(signature) = try f.lastPayload() else { return XCTFail("Expected signature") }
        var digest = Blake2b.hash256(sale)
        digest[31] |= 1
        XCTAssertEqual(f.signatures.last, digest)
        XCTAssertTrue(f.signingKey.publicKey.isValidSignature(signature, for: digest))
    }

    func testBuyRejectsSubstitutionTruncationAndExpiredAuthorization() throws {
        let f = try make()
        let bytes = try fundedOrder()
        func valid(_ value: Data, key: Data? = nil, age: TimeInterval = 0) -> Bool {
            IrohaConnectSigningReview(request: .transaction(bytes: value), key: key ?? f.account.publicKey,
                network: f.launch.network.bytes, now: f.now.addingTimeInterval(age)).canSign
        }
        XCTAssertTrue(valid(bytes))
        var changedFee = bytes
        XCTAssertEqual(changedFee[1048], 3) // scale of the 0.025 XOR fee cap
        changedFee[1048] = 9
        XCTAssertTrue(valid(changedFee))
        changedFee[1048] = 10
        XCTAssertFalse(valid(changedFee))
        XCTAssertFalse(valid(bytes, age: 900))
        XCTAssertFalse(valid(bytes, key: Data(repeating: 1, count: 32)))
        XCTAssertFalse(valid(bytes + Data([0])))
        for offset in stride(from: 0, to: bytes.count, by: 19) {
            XCTAssertFalse(valid(Data(bytes.prefix(offset))))
            var changed = bytes
            changed[offset] ^= 1
            // Check identity, executable and binding. A fee or time edit can be a valid new order.
            if offset < 97 || (110..<960).contains(offset) || (1070..<1887).contains(offset) {
                XCTAssertFalse(valid(changed), "Substitution at byte \(offset)")
            }
        }
    }

    func testOpaqueTransactionRemainsUnsignable() throws { let f = try make(); try f.approve(permissions: .init(methods: ["sign_transaction"], events: [], resources: nil)); try f.send(.signRequest(.transaction(bytes: Data([1, 2, 3])))); XCTAssertTrue(f.text.contains("Cannot review request")); XCTAssertFalse(try f.button("Cannot sign this request").isEnabled); XCTAssertEqual(f.signatures.count, 1) }
    func testUnreadableMessageRemainsUnsignable() throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data([0xff])))); XCTAssertTrue(f.text.contains("Signing unavailable")); XCTAssertFalse(try f.button("Cannot sign this request").isEnabled); XCTAssertEqual(f.signatures.count, 1) }
    func testDiagnosticDisclosureStartsCollapsedAndContainsExactDigest() throws { let f = try make(); try f.approve(); let bytes = Data("Review me".utf8); try f.send(.signRequest(.raw(domain: "example.app", bytes: bytes))); let button = try f.button("Technical details"); XCTAssertEqual(button.accessibilityValue, "Collapsed"); button.sendActions(for: .touchUpInside); XCTAssertEqual(button.accessibilityValue, "Expanded"); let digest = Data(SHA256.hash(data: bytes)).map { String(format: "%02x", $0) }.joined(); XCTAssertTrue(f.visibleText.contains(digest)); button.sendActions(for: .touchUpInside); XCTAssertEqual(button.accessibilityValue, "Collapsed"); XCTAssertFalse(f.visibleText.contains(digest)) }
    func testDecliningSignatureReturnsEncryptedRejectionAndKeepsConnectionOpen() throws {
        let f = try make()
        try f.approve()
        try f.request()
        try f.button("Decline signature").sendActions(for: .touchUpInside)
        XCTAssertTrue(f.text.contains("connection remains open"))
        try f.checkRejection("USER_REJECTED")
    }

    func testAuthenticationAtDeadlineOrAfterClockRollbackCannotReportSuccess() async throws {
        for elapsed in [IrohaConnectSessionEngine.requestLifetime, -1] {
            let f = try make()
            try f.approve()
            try f.request()
            try f.button("Sign message").sendActions(for: .touchUpInside)
            f.now = f.now.addingTimeInterval(elapsed)
            f.auth.finish(.success(()))
            await wait { f.socket.sent.count == 2 }
            try f.checkRejection("REQUEST_EXPIRED")
            f.screen.expirePendingSignature(sequence: 2)
            XCTAssertEqual(f.socket.sent.count, 2)
        }
    }

    func testDeclineAfterDeadlineDisplaysTheEncryptedExpiryOutcome() throws {
        let f = try make()
        try f.approve()
        try f.request()
        f.now = f.now.addingTimeInterval(IrohaConnectSessionEngine.requestLifetime + 1)
        try f.button("Decline signature").sendActions(for: .touchUpInside)
        try f.checkRejection("REQUEST_EXPIRED")
        XCTAssertFalse(f.text.contains("Signature declined"))
    }

    func testOldTimerAndLateAuthenticationCannotAffectAnIdenticalNewReview() async throws {
        let f = try make()
        try f.approve()
        try f.request()
        try f.button("Sign message").sendActions(for: .touchUpInside)
        let late = try f.auth.takeCompletion()
        f.now = f.now.addingTimeInterval(IrohaConnectSessionEngine.requestLifetime)
        f.screen.expirePendingSignature(sequence: 2)
        try f.checkRejection("REQUEST_EXPIRED")

        try f.request()
        try f.button("Sign message").sendActions(for: .touchUpInside)
        let current = try f.auth.takeCompletion()
        f.screen.expirePendingSignature(sequence: 2)
        late(.success(()))
        late(.failure(IrohaConnectError.authenticationFailed))
        XCTAssertTrue(f.text.contains("Authenticating signature…"))
        XCTAssertFalse(f.text.contains("Signature returned securely"))
        XCTAssertEqual(f.socket.sent.count, 2)
        XCTAssertEqual(f.signatures.count, 1)
        XCTAssertEqual(f.socket.cancels, 0)
        current(.success(()))
        await wait { f.socket.sent.count == 3 }
        try f.checkSigned(frameCount: 3)
    }

    func testDuplicateAuthenticationCompletionCannotUseRetryOrSignTwice() async throws {
        let f = try make()
        try f.approve()
        try f.request()
        try f.button("Sign message").sendActions(for: .touchUpInside)
        let cancelled = try f.auth.takeCompletion()
        cancelled(.failure(IrohaConnectError.authenticationFailed))
        try f.button("Authenticate & sign").sendActions(for: .touchUpInside)
        let retry = try f.auth.takeCompletion()
        cancelled(.success(()))
        XCTAssertEqual(f.socket.sent.count, 1)
        XCTAssertEqual(f.signatures.count, 1)
        XCTAssertTrue(f.text.contains("Authenticating signature…"))
        retry(.success(()))
        retry(.success(()))
        await wait { f.socket.sent.count == 2 }
        try f.checkSigned(frameCount: 2)
    }

    func testThrowingSignatureProviderClosesWithoutReportingSuccess() async throws {
        let f = try make()
        try f.approve()
        try f.request()
        f.rejectSigning = true
        try f.button("Sign message").sendActions(for: .touchUpInside)
        let finish = try f.auth.takeCompletion()
        finish(.success(()))
        finish(.success(()))
        await wait { f.text.contains("Request blocked") }
        XCTAssertTrue(f.text.contains("Request blocked"))
        XCTAssertFalse(f.text.contains("Signature returned securely"))
        XCTAssertEqual(f.socket.sent.count, 2)
        XCTAssertEqual(f.signatures.count, 2)
        XCTAssertGreaterThan(f.socket.cancels, 0)
        guard case .close = try f.lastPayload() else { return XCTFail("Expected encrypted close") }
    }
    func testDecliningSignatureHidesItsDiagnosticDisclosure() throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("Review me".utf8)))); try f.button("Technical details").sendActions(for: .touchUpInside); try f.button("Decline signature").sendActions(for: .touchUpInside); XCTAssertTrue(try f.button("Technical details").isHidden); XCTAssertFalse(f.visibleText.contains("SHA-256")) }
    func testSignatureAuthenticationCancellationDoesNotSign() throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("Review me".utf8)))); try f.button("Sign message").sendActions(for: .touchUpInside); f.auth.finish(.failure(IrohaConnectError.authenticationFailed)); XCTAssertEqual(f.signatures.count, 1); XCTAssertTrue(f.text.contains("request remains unsigned")); XCTAssertTrue(try f.button("Authenticate & sign").isEnabled) }
    func testSigningReturnsARealSignatureForTheReviewedRequest() async throws { let f = try make(); try f.approve(); let bytes = Data("Review me".utf8); try f.send(.signRequest(.raw(domain: "example.app", bytes: bytes))); try f.button("Sign message").sendActions(for: .touchUpInside); f.auth.finish(.success(())); await wait { f.socket.sent.count == 2 }; XCTAssertEqual(f.signatures.count, 2); XCTAssertTrue(f.text.contains("Signature returned securely")); guard case let .signResult(signature) = try f.lastPayload() else { return XCTFail("Expected signature") }; XCTAssertTrue(f.offchainKey.publicKey.isValidSignature(signature, for: try XCTUnwrap(f.signatures.last))) }
    func testSuccessfulSigningHidesThePreviousDiagnosticDisclosure() async throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("Review me".utf8)))); try f.button("Technical details").sendActions(for: .touchUpInside); try f.button("Sign message").sendActions(for: .touchUpInside); f.auth.finish(.success(())); await wait { f.socket.sent.count == 2 }; XCTAssertTrue(try f.button("Technical details").isHidden); XCTAssertFalse(f.visibleText.contains("SHA-256")) }
    func testBackgroundingDuringSignatureAuthenticationPreventsSigning() async throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("Review me".utf8)))); try f.button("Sign message").sendActions(for: .touchUpInside); f.screen.applicationDidEnterBackground(); f.auth.finish(.success(())); try await Task.sleep(nanoseconds: 100_000_000); XCTAssertEqual(f.signatures.count, 1) }
    func testFreshSignatureRequestResetsThePreviousDisclosure() throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("First message".utf8)))); try f.button("Technical details").sendActions(for: .touchUpInside); try f.button("Decline signature").sendActions(for: .touchUpInside); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("Second message".utf8)))); XCTAssertEqual(try f.button("Technical details").accessibilityValue, "Collapsed"); XCTAssertFalse(f.visibleText.contains("First message")); XCTAssertTrue(f.visibleText.contains("Second message")) }
    func testDisplayEventUpdatesTheConnectedScreenWithoutSigning() throws { let f = try make(); try f.approve(); try f.send(.display(title: "Request complete", body: "You can return to the app")); XCTAssertTrue(f.text.contains("Request complete")); XCTAssertTrue(f.text.contains("You can return to the app")); XCTAssertEqual(f.signatures.count, 1) }
    func testTerminalSessionHidesAnEarlierRequestDisclosure() throws { let f = try make(); try f.approve(); try f.send(.signRequest(.raw(domain: "example.app", bytes: Data("Review me".utf8)))); try f.button("Technical details").sendActions(for: .touchUpInside); f.socket.onClosed?("Finished"); XCTAssertTrue(try f.button("Technical details").isHidden); XCTAssertFalse(f.visibleText.contains("SHA-256")) }
}

@MainActor
@available(iOS 26, macOS 26, *)
final class ConnectScreenFixture {
    let link: URL
    let launch: IrohaConnectLaunch
    let appPrivate: MLKEM768.PrivateKey
    let signingKey: Curve25519.Signing.PrivateKey
    let offchainKey = Curve25519.Signing.PrivateKey()
    var registrationError: Error?
    var registration: IrohaConnectRegistration { .init(publicKey: offchainKey.publicKey.rawRepresentation, generation: 1) }
    let account: IrohaConnectWalletContext
    let socket = ConnectScreenSocket()
    let auth = ConnectScreenAuth()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    let directory: URL
    var signatures: [Data] = [], rejectSigning = false
    var transportURL: URL?, transportProtocol: String?
    var keys: IrohaConnectDirectionKeys?
    var now: Date
    var sequence: UInt64 = 2
    lazy var screen: IrohaConnectViewController = {
        let provider = try! IrohaConnectWalletProvider(store: WalletNetworkStore(baseURL: directory), selectedAccount: { nil })
        return IrohaConnectViewController(
            launch: launch, account: account, walletProvider: provider, authenticator: authenticator ?? auth,
            socketFactory: { [unowned self] url, proto in
                self.transportURL = url
                self.transportProtocol = proto
                return self.socket
            }, signer: { [unowned self] bytes, _ in
                self.signatures.append(bytes)
                if self.rejectSigning { throw IrohaConnectError.authenticationFailed }
                return try self.signingKey.signature(for: bytes)
            }, registration: { [unowned self] _, _ in
                if let registrationError = self.registrationError { throw registrationError }
                return self.registration
            },
            offchain: { [unowned self] input, _ in
                guard let input else { return self.registration.publicKey }
                self.signatures.append(input)
                if self.rejectSigning { throw IrohaConnectError.authenticationFailed }
                return try self.offchainKey.signature(for: input)
            }, now: { [unowned self] in self.now }, reviewTime: reviewTime
        )
    }()
    private let reviewTime: TimeInterval
    private let authenticator: IrohaConnectAuthenticating?
    init(age: TimeInterval, reviewTime: TimeInterval = 0, authenticator: IrohaConnectAuthenticating? = nil, version: Int = 1, networkId: String = IrohaConnectLaunch.tairaNetworkId,
         node: String = TairaClient.origin.absoluteString, hasBridge: Bool = TairaClient.hasBridge) throws {
        self.reviewTime = reviewTime
        self.authenticator = authenticator
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ConnectScreen-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        appPrivate = try MLKEM768.PrivateKey.generate()
        // Public test vector shared with Uranai's funded order regression.
        signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation:
            XCTUnwrap(Data(base64Encoded: "zPMdheOzKkvqWZh84MeOO44tuTiBRoqyQ1/kXVydzVM=")))
        account = IrohaConnectWalletContext(walletId: "fixture-wallet", networkId: .taira, accountId: "fixture-account-i105", publicKey: signingKey.publicKey.rawRepresentation)
        let network = try IrohaConnectNetworkLiteral(networkId), nonce = Data((0..<16).map { UInt8($0) })
        let sid = try (Data("iroha-connect|sid|ml-kem-768|".utf8) + network.bytes + appPrivate.publicKey.rawRepresentation + nonce).blake2b32()
        var url = URLComponents(); url.scheme = "irohaconnect"; url.host = "connect"
        url.queryItems = [URLQueryItem(name: "sid", value: sid.screenBase64URL), URLQueryItem(name: "network_id", value: network.literal), URLQueryItem(name: "app_pk", value: appPrivate.publicKey.rawRepresentation.screenBase64URL), URLQueryItem(name: "nonce", value: nonce.screenBase64URL), URLQueryItem(name: "node", value: node), URLQueryItem(name: "v", value: String(version)), URLQueryItem(name: "role", value: "wallet"), URLQueryItem(name: "token", value: Data(repeating: 0xa1, count: 32).screenBase64URL), URLQueryItem(name: "relay", value: Data(repeating: 0xb2, count: 32).screenBase64URL), URLQueryItem(name: "s", value: Data(repeating: 0xc3, count: 16).screenBase64URL)].filter { $0.name != (version == 1 ? "s" : "app_pk") }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        now = start
        link = try XCTUnwrap(url.url)
        launch = try IrohaConnectLaunch.parse(link, hasBridge: hasBridge, receivedAt: start.addingTimeInterval(-age))
        window.rootViewController = UIViewController()
    }
    deinit { keys?.wipe(); try? FileManager.default.removeItem(at: directory) }
    func request() throws {
        try send(.signRequest(.raw(domain: "example.app", bytes: Data("Review me".utf8))))
    }
    func checkRejection(_ expected: String) throws {
        XCTAssertEqual(socket.sent.count, 2)
        XCTAssertEqual(socket.cancels, 0)
        XCTAssertEqual(signatures.count, 1)
        XCTAssertFalse(text.contains("Signature returned securely"))
        XCTAssertEqual(text.contains("Signature request expired"), expected == "REQUEST_EXPIRED")
        guard case let .signError(code, _) = try lastPayload() else { return XCTFail("Expected encrypted error") }
        XCTAssertEqual(code, expected)
    }
    func checkSigned(frameCount: Int) throws {
        XCTAssertEqual(socket.sent.count, frameCount)
        XCTAssertEqual(socket.cancels, 0)
        XCTAssertEqual(signatures.count, 2)
        let bytes = try registration.signingInput(network: launch.network.bytes, controller: account.publicKey,
            domain: "example.app", bytes: Data("Review me".utf8))
        XCTAssertEqual(signatures.last, bytes)
        XCTAssertTrue(text.contains("Signature returned securely"))
        guard case let .signResult(signature) = try lastPayload() else { return XCTFail("Expected encrypted signature") }
        XCTAssertTrue(offchainKey.publicKey.isValidSignature(signature, for: bytes))
    }
    func open(metadata: IrohaConnectAppMetadata? = .init(name: "Fixture app", url: "https://example.app", iconHash: nil), permissions: IrohaConnectPermissions? = .init(methods: ["sign_raw"], events: [], resources: ["example.app"]), appPublicKey: Data? = nil) throws { socket.onData?(IrohaConnectWire.encodeOpenForTesting(sid: launch.sid, appPublicKey: appPublicKey ?? appPrivate.publicKey.rawRepresentation, network: launch.network, metadata: metadata, permissions: permissions)) }
    func approve(permissions: IrohaConnectPermissions? = .init(methods: ["sign_raw"], events: [], resources: ["example.app"])) throws { try open(permissions: permissions); try button("Authenticate & connect").sendActions(for: .touchUpInside); auth.finish(.success(())); let frame = try IrohaConnectWire.decodeFrame(XCTUnwrap(socket.sent.first)); guard case let .control(.approve(walletPublicKey, _, _, _, _)) = frame.kind else { throw IrohaConnectError.authenticationFailed }; keys = IrohaConnectCrypto.directionKeys(sessionKey: try appPrivate.decapsulate(walletPublicKey), sid: launch.sid) }
    func send(_ payload: IrohaConnectEnvelopePayload) throws { let envelope = try IrohaConnectWire.encodeEnvelope(sequence: sequence, payload: payload); let cipher = try IrohaConnectCrypto.encrypt(envelope: envelope, key: XCTUnwrap(keys).appToWallet, sid: launch.sid, direction: 0, sequence: sequence); socket.onData?(IrohaConnectWire.encodeCiphertext(sid: launch.sid, direction: 0, sequence: sequence, bytes: cipher)); sequence += 1 }
    func lastPayload() throws -> IrohaConnectEnvelopePayload { let frame = try IrohaConnectWire.decodeFrame(XCTUnwrap(socket.sent.last)); guard case let .ciphertext(_, data) = frame.kind else { throw IrohaConnectError.protocolViolation("Expected encrypted fixture response") }; let plain = try IrohaConnectCrypto.decrypt(ciphertext: data, key: XCTUnwrap(keys).walletToApp, sid: launch.sid, direction: 1, sequence: frame.sequence); return try IrohaConnectWire.decodeEnvelope(plain).1 }
    func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    func button(_ title: String) throws -> UIButton { try XCTUnwrap(descendants(screen.view).compactMap { $0 as? UIButton }.first { ($0.configuration?.title ?? $0.title(for: .normal)) == title }) }
    var text: String { descendants(screen.view).compactMap { ($0 as? UILabel)?.text ?? ($0 as? UITextView)?.text }.joined(separator: "\n") }
    var visibleText: String { descendants(screen.view).filter { !$0.isHidden }.compactMap { ($0 as? UILabel)?.text ?? ($0 as? UITextView)?.text }.joined(separator: "\n") }
}
final class ConnectScreenAuth: IrohaConnectAuthenticating {
    var completions: [(Result<Void, Error>) -> Void] = []; var reasons: [String] = []
    func authenticate(reason: String, completion: @escaping (Result<Void, Error>) -> Void) { reasons.append(reason); completions.append(completion) }
    func cancel(then done: @escaping () -> Void) { done() }
    func finish(_ result: Result<Void, Error>) { completions.removeFirst()(result) }
    func takeCompletion() throws -> (Result<Void, Error>) -> Void {
        XCTAssertEqual(completions.count, 1)
        let completion = try XCTUnwrap(completions.first)
        completions.removeFirst()
        return completion
    }
}
final class ConnectScreenSocket: IrohaConnectTransport {
    var onOpen: (() -> Void)?, onData: ((Data) -> Void)?, onClosed: ((String) -> Void)?, onFailure: ((Error) -> Void)?
    var connects = 0, cancels = 0; var sent: [Data] = []
    func connect() { connects += 1 }; func send(_ data: Data) { sent.append(data) }; func cancel() { cancels += 1 }
}

private extension Data { var screenBase64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") } }
