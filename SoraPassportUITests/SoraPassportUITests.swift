import XCTest

final class SoraPassportUITests: XCTestCase {
    func testExample() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 60))
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 30))
    }
}

/// Opt-in UI acceptance for an already-created, disposable simulator wallet.
/// It never creates an account, accepts terms, signs, or submits a transaction.
final class WalletUXVisualAcceptanceTests: XCTestCase {
    private func openPreparedApplication(showHoldings: Bool = false) throws -> XCUIApplication {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        guard let bundle = env["SORA_SIMULATOR_APP_BUNDLE"] else {
            // Preserve the manually prepared, already running development target.
            let app = XCUIApplication(bundleIdentifier: "co.jp.soramitsu.sora.dev.flex")
            app.activate()
            return app
        }
        guard bundle == "co.jp.soramitsu.sora.dev",
              env["SORA_SIMULATOR_FIXTURES"] == "PUBLIC_FIXTURES_ONLY",
              let expected = env["SORA_SIMULATOR_EXPECTED_UDID"], !expected.isEmpty,
              env["SIMULATOR_UDID"] == expected else {
            throw XCTSkip("The development fixture belongs to a different simulator")
        }
        let app = XCUIApplication(bundleIdentifier: bundle)
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-selectedLocalization", "en",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        if showHoldings {
            // An empty wallet has no asset button. Use the Debug portfolio's
            // fixed balances so the row is independent of a live node.
            app.launchArguments += ["-PortfolioSample", "full"]
        }
        app.launch()
        return app
        #else
        throw XCTSkip("UX fixtures require a disposable simulator")
        #endif
    }

    func testOnboardingScrollingKeyboardAndRecoveryChoices() throws {
        guard ProcessInfo.processInfo.environment["SORA_UX_ONBOARDING"] == "1" else {
            throw XCTSkip("Requires the isolated empty UX simulator")
        }
        continueAfterFailure = false
        let app = try openPreparedApplication()
        let create = app.buttons["Create account"]
        XCTAssertTrue(create.waitForExistence(timeout: 20))
        for _ in 0 ..< 8 where !create.isHittable { app.swipeUp() }
        XCTAssertTrue(create.isHittable)
        keep(app, name: "Maximum text onboarding actions")
        create.tap()
        let field = app.textFields["Account name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("UX Layout")
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let proceed = app.buttons["Continue"]
        for _ in 0 ..< 5 where !proceed.isHittable { app.swipeUp() }
        XCTAssertTrue(proceed.isHittable)
        keep(app, name: "Maximum text name entry and keyboard")
        proceed.tap()
        let choices = [
            "If I lose my passphrase, my funds will be lost forever.",
            "If I expose or share my passphrase to anybody, my funds can get stolen.",
            "It is my full responsibility to keep my passphrase secure."
        ]
        for title in choices {
            let choice = app.buttons[title]
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            for _ in 0 ..< 5 where !choice.isHittable { app.swipeUp() }
            XCTAssertTrue(choice.isHittable)
            choice.tap()
            XCTAssertTrue(choice.isSelected)
        }
        for _ in 0 ..< 5 where !app.buttons["Continue"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["Continue"].isEnabled)
        keep(app, name: "Maximum text recovery selections")
    }

    private func keep(_ app: XCUIApplication, name: String) {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testPreparedSampleWalletScrollingAndNavigation() throws {
        guard ProcessInfo.processInfo.environment["SORA_UX_SAMPLE_WALLET"] == "1" else {
            throw XCTSkip("Requires the isolated UX sample wallet simulator")
        }
        continueAfterFailure = false
        let automated = ProcessInfo.processInfo.environment["SORA_SIMULATOR_APP_BUNDLE"] != nil
        let app = try openPreparedApplication(showHoldings: automated)
        // A wallet without its owner PIN binding shows the explanation instead.
        let pinPrompt = app.staticTexts.matching(NSPredicate(format: "label IN %@", [
            "Enter Pin Code",
            "Enter your PIN. SORA needs it once to protect the wallets on this iPhone."
        ])).firstMatch
        if automated {
            XCTAssertTrue(app.otherElements["MainViewAccessibilityId"].waitForExistence(timeout: 60))
        }
        if automated || pinPrompt.waitForExistence(timeout: 5) {
            let pin = try XCTUnwrap(ProcessInfo.processInfo.environment["SORA_UX_SAMPLE_PIN"])
            for digit in pin {
                let button = app.buttons[String(digit)]
                if button.exists { button.tap() } else { app.staticTexts[String(digit)].firstMatch.tap() }
            }
        }
        let scope = app.buttons[automated ? "All wallets" : "UX Sample"]
        XCTAssertTrue(scope.waitForExistence(timeout: 60))
        let table = app.tables.firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: 10))
        let token = NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "XOR, ", " XOR")
        // The table can expose offscreen controls with a zero frame. Resolve
        // the row again after scrolling instead of steering by its old frame.
        var holdings: XCUIElement { table.buttons.matching(token).firstMatch }
        table.swipeUp()
        for _ in 0 ..< 6 {
            if holdings.exists && holdings.isHittable { break }
            table.swipeUp(velocity: .slow)
        }
        keep(app, name: "Sample wallet scrolled holdings")
        XCTAssertTrue(holdings.exists && holdings.isHittable,
                      "Holdings must remain reachable below the enlarged wallet header")
        table.swipeDown()
        let activity = app.tabBars.buttons["Activity"]
        XCTAssertTrue(activity.exists)
        activity.tap()
        XCTAssertTrue(activity.isSelected)
        keep(app, name: "Sample wallet Activity")
        let wallet = app.tabBars.buttons["Wallet"]
        XCTAssertTrue(wallet.exists)
        wallet.tap()
        XCTAssertTrue(wallet.isSelected)
    }
}
