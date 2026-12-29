// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import XCTest

/// The HASHI bridge through its real screens on a disposable simulator (opt in: SORA_HASHI_SCREENS=1),
/// on the Debug-only fixture chain (`-HashiBridgeFixture`): the app's real bridge service, transfer store,
/// signer and recovery code run against a SORA chain and an Ethereum chain kept in a file in the app's
/// container. Nothing touches a network; the Ethereum key is the public test phrase's.
///
/// The chain moves only when the app looks at it, and the test steers it through a control file
/// (SORA_HASHI_SCENARIO_FILE, words such as `hold=mining`, `refuse=1`, `bridge=guardian`); what it was
/// sent is mirrored to `<control file>.state.json`, which the test reads to prove nothing went out twice.
///
/// Each test asserts the states in order and attaches a screenshot of each (`<SORA_HASHI_TAG>-NNN-name`).
/// SORA_HASHI_LANG (en, ja) and SORA_HASHI_TEXT (`ax` = the largest accessibility text size) pick the
/// configuration.
final class HashiBridgeScreensUITests: XCTestCase {
    private var app: XCUIApplication!
    private var tag = "en"
    private var language = "en"
    private var largeText = false
    private var counter = 0
    private var controlFile: URL!
    private var taken: Set<String> = []

    private static let ownEthereumAccount = "0x9858EfFD232B4033E47d90003D41EC34EcaEda94"
    /// The HASHI bridge contract (HashiBridgeContract.bridgeText).
    private static let bridgeContract = "0x313416870A4da6F12505a550B67bB73c8E21D5d3"

    /// The screen texts the test checks, in the two languages it runs in.
    private static let texts: [String: [String: String]] = [
        "en": [
            "Submitted": "Submitted", "Waiting for confirmations": "Waiting for confirmations",
            "Waiting for signers": "Waiting for signers", "Ready to claim": "Ready to claim", "Claiming": "Claiming",
            "Claimed": "Claimed", "Already claimed": "Already claimed", "Approving": "Approving",
            "Waiting for you": "Waiting for you", "Received on SORA": "Received on SORA",
            "Reset to 0 first": "Reset to 0 first", "Paused by the bridge": "Paused by the bridge",
            "Needs bridge operators": "Needs bridge operators", "Failed": "Failed",
            "SORA network fee": "SORA network fee", "Ethereum gas": "Ethereum gas", "Recipient": "Recipient",
            "Token allowance": "Token allowance", "Allowance for": "Allowance for", "Not sent (watched)": "Not sent (watched)",
            "reason.signersUnverified": "The bridge operators haven't confirmed that the signers are online.",
            "reason.guardianHalt": "The bridge guardians have stopped the signers.",
            "reason.wrongNetwork": "The Ethereum connection is on the wrong network. Nothing was sent.",
            "reason.ethereumUnreachable": "Ethereum can't be reached right now. Try again later.",
            "reason.limitReached": "The bridge's limit for this token is reached for now. Try a smaller amount or try later.",
            "reason.liquidityShort": "The bridge doesn't hold enough of this token right now."
        ],
        "ja": [
            "Submitted": "送信済み", "Waiting for confirmations": "ブロック確認を待っています",
            "Waiting for signers": "署名者を待っています", "Ready to claim": "受け取り可能", "Claiming": "受け取り処理中",
            "Claimed": "受け取り完了", "Already claimed": "すでに受け取り済み", "Approving": "承認中",
            "Waiting for you": "あなたの操作待ち", "Received on SORA": "SORAで受け取り済み",
            "Reset to 0 first": "まず 0 にリセット", "Paused by the bridge": "ブリッジにより一時停止中",
            "Needs bridge operators": "ブリッジ運営者の対応が必要", "Failed": "失敗",
            "SORA network fee": "SORAネットワーク手数料", "Ethereum gas": "Ethereumガス代", "Recipient": "受取人",
            "Token allowance": "トークンの承認額", "Allowance for": "許可する相手", "Not sent (watched)": "未送信（確認中）",
            "reason.signersUnverified": "ブリッジ運営者は、署名者が稼働していることをまだ確認していません。",
            "reason.guardianHalt": "ブリッジのガーディアンが署名者を停止しています。",
            "reason.wrongNetwork": "Ethereumの接続先が別のネットワークです。何も送信されていません。",
            "reason.ethereumUnreachable": "今はEthereumに接続できません。後でもう一度お試しください。",
            "reason.limitReached": "現在、このトークンはブリッジの上限に達しています。金額を減らすか、後でお試しください。",
            "reason.liquidityShort": "ブリッジに現在このトークンが十分にありません。"
        ]
    ]

    private func text(_ key: String) -> String { Self.texts[language]?[key] ?? key }

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SORA_HASHI_SCREENS"] == "1" else { throw XCTSkip("Runs on a disposable simulator only (SORA_HASHI_SCREENS=1)") }
        continueAfterFailure = true
        language = env["SORA_HASHI_LANG"] ?? "en"
        largeText = env["SORA_HASHI_TEXT"] == "ax"
        tag = (env["SORA_HASHI_TAG"] ?? (language + (largeText ? "-ax" : ""))) + "-" + String(name.split(separator: " ").last ?? "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "]"))
        controlFile = URL(fileURLWithPath: env["SORA_HASHI_SCENARIO_FILE"] ?? NSTemporaryDirectory().appending("hashi-control.txt"))
        control("")
        app = XCUIApplication(bundleIdentifier: env["SORA_SIMULATOR_APP_BUNDLE"] ?? "co.jp.soramitsu.sora.dev")
        if app.responds(to: NSSelectorFromString("setIdleAnimationWaitEnabled:")) {
            app.setValue(false, forKey: "idleAnimationWaitEnabled")
        }
    }

    // MARK: From Home

    /// The Bridge button on Home opens the bridge itself, with a token chosen and open for transfers while the
    /// signers are only seen on SORA (no operator report, as on mainnet), then turns round and takes an amount.
    func testHomeBridgeButtonOpensAWorkingBridge() throws {
        control("bridge=seenOnChain")
        try launch(reset: true, funded: true)
        control("bridge=seenOnChain")
        let button = app.buttons[language == "ja" ? "ブリッジ" : "Bridge"]
        XCTAssertTrue(button.waitForExistence(timeout: 60), app.debugDescription)
        shot("home")
        button.tap()
        XCTAssertTrue(element("hashi.amount").waitForExistence(timeout: 30), "The bridge opens, not a sheet")
        XCTAssertFalse(element("hashi.banner").waitForExistence(timeout: 5), "The bridge is open")
        type("12.5", into: "hashi.amount")
        waitEnabled("hashi.continue")
        shot("home-bridge-outgoing")
        audit("home-bridge")
        chooseEthereumToSora()
        shot("home-bridge-incoming")
    }

    /// Open the picker before the registry answers. A retry in that sheet must recover both the list
    /// and the bridge status so the chosen token can be quoted without leaving the form.
    func testHomeTokenPickerRecoversAfterRegistryFailure() throws {
        try launch(reset: true, funded: true)
        control("hold=registry bridge=unavailable")
        defer { control("") }
        let button = app.buttons[language == "ja" ? "ブリッジ" : "Bridge"]
        XCTAssertTrue(button.waitForExistence(timeout: 60), app.debugDescription)
        button.tap()
        tap("hashi.token")
        XCTAssertTrue(element("hashi.tokens.loading").waitForExistence(timeout: 20))
        shot("token-picker-loading")

        control("bridge=unavailable")
        XCTAssertTrue(element("hashi.tokens.retry").waitForExistence(timeout: 20))
        shot("token-picker-failure")

        control("")
        tap("hashi.tokens.retry")
        let option = element("hashi.token.USDT")
        guard option.waitForExistence(timeout: 30) else { return XCTFail("Retry did not populate the open picker") }
        shot("token-picker-recovered")
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        search.tap()
        search.typeText("USDT")
        XCTAssertTrue(option.waitForExistence(timeout: 10))
        choose(option)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'USDT'"), object: element("hashi.token"))
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 10), .completed)
        type("10", into: "hashi.amount")
        waitEnabled("hashi.continue")
        let state = chainState()
        XCTAssertEqual(state["soraSubmissions"] as? Int, 0)
        XCTAssertEqual(state["ethereumBroadcasts"] as? Int, 0)
    }

    // MARK: SORA → Ethereum

    /// Form, confirm sheet (the fee in XOR, the recipient in full), PIN, submitted, waiting for signers, ready
    /// to claim, the claim sheet with its ETH gas cost, PIN, claiming, claimed. A payout already made is
    /// shown as already claimed.
    func testSoraToEthereum() throws {
        try launch(reset: true)
        control("hold=inclusion")
        openBridge(token: "XOR")
        shot("bridge-open")
        audit("bridge-form")
        type("12.5", into: "hashi.amount")
        waitEnabled("hashi.continue")
        shot("outgoing-quote")
        tap("hashi.continue")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        XCTAssertTrue(row(text("SORA network fee"), valueContaining: " XOR").exists, "The SORA fee is shown in XOR")
        XCTAssertTrue(row(text("Recipient"), valueEqualTo: Self.ownEthereumAccount).exists, "The recipient is shown in full")
        shot("outgoing-confirm")
        audit("outgoing-confirm")
        tap("hashi.confirm")
        enterPIN(prompt: true)
        // The node took the extrinsic and it waits for its block ("Submitted" is the moment before the node answers:
        // sample 1 of testEveryStateAndSheet).
        expectStatus("Waiting for confirmations")
        shot("outgoing-submitted")
        audit("progress")
        XCTAssertEqual(chainState()["soraSubmissions"] as? Int, 1)

        control("hold=signers")
        expectStatus("Waiting for signers", timeout: 60)
        shot("outgoing-waiting-for-signers")
        control("hold=mining")
        expectStatus("Ready to claim", timeout: 60)
        XCTAssertTrue(element("hashi.progress.action").waitForExistence(timeout: 30))
        shot("outgoing-ready-to-claim")

        tap("hashi.progress.action")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        XCTAssertTrue(row(text("Ethereum gas"), valueContaining: " ETH").exists, "The claim's gas cost is shown in ETH before the PIN")
        shot("outgoing-claim-gas-cost")
        audit("claim-sheet")
        tap("hashi.confirm")
        enterPIN(prompt: true)
        expectStatus("Claiming", timeout: 60)
        shot("outgoing-claiming")
        control("")
        expectStatus("Claimed", timeout: 60)
        shot("outgoing-claimed")
        XCTAssertEqual(chainState()["ethereumTransactions"] as? Int, 1, "One claim")

        // A payout someone else already made: found by looking, nothing is signed.
        back()
        control("used=1")
        type("3", into: "hashi.amount")
        waitEnabled("hashi.continue")
        tap("hashi.continue")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        tap("hashi.confirm")
        enterPIN(prompt: true)
        expectStatus("Already claimed", timeout: 90)
        shot("outgoing-already-claimed")
        XCTAssertEqual(chainState()["ethereumTransactions"] as? Int, 1, "Nothing more was sent to Ethereum")
        control("")
    }

    // MARK: Ethereum → SORA

    /// USDT carries a too-small allowance: approve(0), approve and the deposit are listed on one sheet with
    /// the summed maximum gas shown once, one PIN signs them, then confirmations, SORA, done.
    func testEthereumToSora() throws {
        try launch(reset: true)
        openBridge(token: "USDT")
        chooseEthereumToSora()
        type("10", into: "hashi.amount")
        waitEnabled("hashi.continue")
        shot("incoming-quote")
        tap("hashi.continue")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        XCTAssertTrue(row(text("Token allowance"), valueEqualTo: text("Reset to 0 first")).exists, "approve(0) is on the sheet")
        XCTAssertTrue(row(text("Token allowance"), valueContaining: "10 USDT").exists, "approve(amount) is on the sheet")
        XCTAssertTrue(row(text("Allowance for"), valueEqualTo: Self.bridgeContract).exists, "The contract it is for, in full")
        let gasRows = element("hashi.confirm.sheet").descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", text("Ethereum gas")))
        XCTAssertEqual(gasRows.count, 1, "The summed maximum gas is shown once")
        XCTAssertTrue(row(text("Ethereum gas"), valueContaining: "≤ ").exists, "As a maximum")
        shot("incoming-confirm")
        audit("incoming-confirm")
        control("hold=mining")
        tap("hashi.confirm")
        enterPIN(prompt: true)
        expectStatus("Approving", timeout: 60)
        shot("incoming-approving")
        control("hold=confirmations")
        expectStatus("Waiting for confirmations", timeout: 180)
        shot("incoming-confirmations")
        XCTAssertFalse(app.buttons["1"].exists, "One PIN for the whole sequence")
        control("hold=done")
        expectStatus("Waiting for signers", timeout: 120)
        shot("incoming-waiting-for-sora")
        control("")
        expectStatus("Received on SORA", timeout: 90)
        shot("incoming-received")
        let state = chainState()
        XCTAssertEqual(state["ethereumTransactions"] as? Int, 3, "approve(0), approve, deposit")
        XCTAssertEqual(Set(state["nonces"] as? [Int] ?? []).count, 3, "Three nonces, none used twice")
    }

    // MARK: Interrupted and recovered

    /// The app is killed right after the SORA extrinsic, right after the Ethereum deposit, and mid-claim. Each
    /// time the relaunched app shows the transfer with its true status, follows it on, offers the claim, and
    /// the chain proves nothing was sent twice.
    func testInterruptedRequestsAreRecovered() throws {
        // 1. Killed right after the SORA extrinsic.
        try launch(reset: true)
        control("hold=inclusion")
        openBridge(token: "PSWAP")
        type("40", into: "hashi.amount")
        waitEnabled("hashi.continue")
        tap("hashi.continue")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        tap("hashi.confirm")
        enterPIN(prompt: true)
        expectStatus("Waiting for confirmations")
        app.terminate()
        try launch(reset: false)
        openBridge(token: "PSWAP")
        openFirstHistoryRow()
        expectStatus("Waiting for confirmations")
        shot("recovered-after-extrinsic")
        control("hold=mining")
        expectStatus("Ready to claim", timeout: 90)
        XCTAssertTrue(element("hashi.progress.action").waitForExistence(timeout: 30), "The claim is offered")
        XCTAssertEqual(chainState()["soraSubmissions"] as? Int, 1, "The SORA transfer went out once")

        // 2. Killed mid-claim: signed, broadcast, not mined.
        tap("hashi.progress.action")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        tap("hashi.confirm")
        enterPIN(prompt: true)
        expectStatus("Claiming", timeout: 60)
        app.terminate()
        try launch(reset: false)
        openBridge(token: "PSWAP")
        openFirstHistoryRow()
        expectStatus("Claiming")
        shot("recovered-mid-claim")
        control("")
        expectStatus("Claimed", timeout: 90)
        var state = chainState()
        XCTAssertEqual(state["ethereumTransactions"] as? Int, 1, "One claim transaction (repeats of its bytes are the same one)")

        // 3. Killed right after an Ethereum broadcast (DAI's approval), then right after the deposit.
        back()
        chooseEthereumToSora()
        select(token: "DAI")
        type("25", into: "hashi.amount")
        waitEnabled("hashi.continue")
        tap("hashi.continue")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        control("hold=mining")
        tap("hashi.confirm")
        enterPIN(prompt: true)
        XCTAssertTrue(waitForChain { ($0["ethereumTransactions"] as? Int ?? 0) >= 2 }, "The approval is broadcast")
        app.terminate()
        try launch(reset: false)
        openBridge(token: "DAI")
        openFirstHistoryRow()
        expectStatus("Approving")
        shot("recovered-after-approval-broadcast")
        // The approval is mined; the killed sequence does not go on by itself: the deposit waits for its owner.
        control("")
        expectStatus("Waiting for you", timeout: 90)
        XCTAssertTrue(element("hashi.progress.action").waitForExistence(timeout: 30), "The deposit is offered")
        shot("recovered-waiting-for-you")
        XCTAssertEqual(chainState()["ethereumTransactions"] as? Int, 2, "Nothing was deposited without the owner")
        control("hold=mining")
        tap("hashi.progress.action")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        tap("hashi.confirm")
        enterPIN(prompt: true)
        XCTAssertTrue(waitForChain { ($0["ethereumTransactions"] as? Int ?? 0) >= 3 }, "The deposit is broadcast")
        app.terminate()
        try launch(reset: false)
        openBridge(token: "DAI")
        openFirstHistoryRow()
        expectStatus("Submitted")
        shot("recovered-after-deposit")
        control("")
        expectStatus("Received on SORA", timeout: 180)
        state = chainState()
        XCTAssertEqual(state["ethereumTransactions"] as? Int, 3, "claim, approval, deposit: each once")
        XCTAssertEqual(Set(state["nonces"] as? [Int] ?? []).count, 3)
    }

    // MARK: Refused and paused

    /// A refused claim is shown and watched, then let go once its nonce stays free, and the claim goes out
    /// once. Each reason the bridge is off disables new transfers with its reason, while a claim stays possible.
    func testRefusedAndPaused() throws {
        try launch(reset: true, samples: true)
        openBridge(token: "XOR")
        control("refuse=1")
        openHistoryRow(sample: 6)
        expectStatus("Ready to claim")
        tap("hashi.progress.action")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        tap("hashi.confirm")
        enterPIN(prompt: true)
        XCTAssertTrue(element("hashi.progress.message").waitForExistence(timeout: 30), "The refusal is shown")
        expectStatus("Claiming", timeout: 30)
        shot("refused-watched")
        expectStatus("Ready to claim", timeout: 90)
        shot("refused-let-go")
        control("")
        tap("hashi.progress.action")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        tap("hashi.confirm")
        enterPIN(prompt: true)
        expectStatus("Claimed", timeout: 90)
        let state = chainState()
        XCTAssertGreaterThanOrEqual(state["ethereumRefusals"] as? Int ?? 0, 1)
        XCTAssertEqual(state["ethereumTransactions"] as? Int, 1, "The claim went out once")
        back()

        // The bridge off for each reason, on a chain of its own: the samples hold a transfer the app signed and
        // did not send, which holds every new transfer back with a reason of its own and would hide these. One
        // transfer is first taken to "Ready to claim" through the form; its claim must stay possible.
        try launch(reset: true)
        openBridge(token: "XOR")
        type("4", into: "hashi.amount")
        waitEnabled("hashi.continue")
        tap("hashi.continue")
        XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30))
        tap("hashi.confirm")
        enterPIN(prompt: true)
        expectStatus("Ready to claim", timeout: 120)
        back()

        let reasons: [(word: String, name: String, token: String, text: String, claimStays: Bool)] = [
            ("bridge=noReport", "no-signer-report", "XOR", "reason.signersUnverified", true),
            ("bridge=staleReport", "stale-report", "XOR", "reason.signersUnverified", true),
            ("bridge=guardian", "guardian-halt", "XOR", "reason.guardianHalt", true),
            ("eth=wrongChain", "wrong-chain", "XOR", "reason.wrongNetwork", false),
            ("eth=down", "ethereum-unreachable", "XOR", "reason.ethereumUnreachable", false),
            ("limit=reached", "limit-reached", "XOR", "reason.limitReached", true),
            ("liquidity=short", "liquidity-short", "DAI", "reason.liquidityShort", true)
        ]
        for reason in reasons {
            control(reason.word)
            reopenBridge(token: reason.token)
            type("5", into: "hashi.amount")
            sleep(3)
            dismissKeyboard()
            XCTAssertFalse(element("hashi.continue").isEnabled, "\(reason.name): no new transfer")
            // Its own reason, read on screen in the picture (the banner at the top, or the line above Continue).
            let shown = app.staticTexts[text(reason.text)]
            XCTAssertTrue(shown.waitForExistence(timeout: 30), "\(reason.name): its reason is on screen")
            XCTAssertTrue(reveal(shown), "\(reason.name): its reason can be read")
            shot("off-" + reason.name)
            audit("off-" + reason.name)
            if reason.claimStays {
                openFirstHistoryRow()
                XCTAssertTrue(element("hashi.progress.action").waitForExistence(timeout: 20), "\(reason.name): the claim is offered")
                tap("hashi.progress.action")
                XCTAssertTrue(element("hashi.confirm").waitForExistence(timeout: 30), "\(reason.name): a claim stays possible")
                dismissSheet()
                back()
            }
        }
        control("")
        XCTAssertEqual(chainState()["ethereumTransactions"] as? Int, 0, "Nothing was sent to Ethereum while the bridge was off")
    }

    // MARK: Every state, every sheet, read by VoiceOver

    /// One sample transfer in every state: its status screen and the owner's step's cost, each audited.
    func testEveryStateAndSheet() throws {
        try launch(reset: true, samples: true)
        openBridge(token: "XOR")
        reveal(element("hashi.history"))
        shot("history")
        let names = [1: "submitted", 2: "waiting-confirmations", 3: "waiting-signers", 4: "paused-by-bridge",
                     5: "needs-operators", 6: "ready-to-claim", 7: "claiming", 8: "claiming-speed-up", 9: "claimed",
                     10: "already-claimed", 11: "failed-recovery-halted", 12: "failed-not-included", 13: "failed-bridge",
                     14: "claim-reverted", 15: "ready-to-claim-paid-elsewhere", 16: "approving", 17: "waiting-for-you",
                     18: "deposit-submitted", 19: "deposit-confirmations", 20: "waiting-for-bridge", 21: "received-on-sora",
                     22: "failed-deposit", 23: "failed-approval", 24: "waiting-for-you-no-eth",
                     25: "not-sent-watched"]
        let statuses = [1: "Submitted", 2: "Waiting for confirmations", 3: "Waiting for signers", 4: "Paused by the bridge",
                        5: "Needs bridge operators", 6: "Ready to claim", 7: "Claiming", 8: "Claiming", 9: "Claimed",
                        10: "Already claimed", 11: "Failed", 12: "Failed", 13: "Failed", 14: "Ready to claim",
                        15: "Already claimed", 16: "Approving", 17: "Waiting for you", 18: "Submitted",
                        19: "Waiting for confirmations", 20: "Waiting for signers", 21: "Received on SORA", 22: "Failed",
                        23: "Failed", 24: "Waiting for you", 25: "Not sent (watched)"]
        for index in 1 ... 25 {
            let name = names[index] ?? ""
            guard openHistoryRow(sample: index) else {
                XCTFail("Sample \(index) (\(name)) is not in the history")
                continue
            }
            let status = element("hashi.progress.status")
            // Sample 15 was paid outside the app: it is found to be already claimed when it is looked at.
            expectStatus(statuses[index] ?? "", timeout: index == 15 ? 30 : 10)
            XCTAssertFalse(status.label.isEmpty, "\(name): the status is read out")
            let amount = element("hashi.progress.amount")
            XCTAssertFalse(amount.label.contains("\u{2066}"), "\(name): the amount is read as words, not marks")
            shot(String(format: "sample-%02d-%@", index, name))
            audit(String(format: "sample-%02d", index))
            if [6, 8, 14, 17, 24].contains(index) {
                XCTAssertTrue(element("hashi.progress.action").waitForExistence(timeout: 20), "\(name): the owner's step is offered")
                tap("hashi.progress.action")
                if element("hashi.confirm").waitForExistence(timeout: 20) {
                    shot(String(format: "sample-%02d-%@-cost", index, name))
                    audit(String(format: "sample-%02d-sheet", index))
                    dismissSheet()
                } else {
                    XCTFail("\(name): the step's cost sheet did not open")
                }
            }
            back()
        }
    }

    // MARK: Launch and navigation

    /// `funded`: Home shows the debug sample balances. A wallet with nothing at all has one Receive button there
    /// instead of the four actions, as soon as its balances are read.
    private func launch(reset: Bool, samples: Bool = false, funded: Bool = false) throws {
        let region = language == "ja" ? "ja_JP" : "en_US"
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", region, "-selectedLocalization", language,
                               "-HashiBridgeFixture", "1", "-HashiBridgeFixtureFile", controlFile.path,
                               "-HashiBridgeFixtureReset", reset ? "1" : "0", "-HashiBridgeFixtureSamples", samples ? "1" : "0"]
        if funded { app.launchArguments += ["-PortfolioSample", "full"] }
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        try openWallet(phrase: ProcessInfo.processInfo.environment["SORA_SIMULATOR_PUBLIC_PHRASE"])
    }

    /// The More tab's HASHI row opens the bridge with the token picker.
    private func openBridge(token: String) {
        let tabs = app.tabBars.buttons
        let more = tabs.element(boundBy: max(0, tabs.count - 1))
        XCTAssertTrue(more.waitForExistence(timeout: 60), app.debugDescription)
        more.tap()
        let rowText = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'HASHI'")).firstMatch
        XCTAssertTrue(rowText.waitForExistence(timeout: 30), app.debugDescription)
        for _ in 0 ..< 6 where !rowText.isHittable { app.swipeUp() }
        rowText.tap()
        let option = element("hashi.token." + token)
        guard option.waitForExistence(timeout: 30) else { return XCTFail("The picker did not show \(token)") }
        shotOnce("token-picker")
        auditOnce("token-picker")
        choose(option)
        XCTAssertTrue(element("hashi.amount").waitForExistence(timeout: 30))
        sleep(2)
    }

    /// Picks a token in the picker, which closes on the choice. At the largest text sizes the token is below the
    /// fold: it is brought into view with a slow drag first (XCTest's own scroll-to-visible flings the list, and a
    /// tap on a list still moving only stops it). The picker must close.
    private func choose(_ option: XCUIElement) {
        reveal(option)
        option.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: option)
        if XCTWaiter.wait(for: [gone], timeout: 5) != .completed, option.exists {
            XCTContext.runActivity(named: "The first tap did not close the token picker (the list was moving): tap again") { _ in }
            if option.isHittable { option.tap() }
        }
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: option)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 20), .completed, "The token picker closes on a choice")
    }

    /// The round button between the two cards turns the form to "Ethereum → SORA" (the same in every
    /// language); it then has no Ethereum recipient field.
    private func chooseEthereumToSora() {
        let control = element("hashi.direction")
        XCTAssertTrue(control.waitForExistence(timeout: 20))
        // Back from a status screen the form may be scrolled down (at the largest text sizes far down).
        XCTAssertTrue(reveal(control), "The direction control can be reached")
        control.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element("hashi.recipient"))
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "The Ethereum → SORA form is shown")
        XCTAssertTrue(control.label.hasPrefix("Ethereum"), "The button says Ethereum → SORA")
    }

    private func select(token: String) {
        tap("hashi.token")
        let option = element("hashi.token." + token)
        if option.waitForExistence(timeout: 20) { choose(option) }
        sleep(2)
    }

    private func reopenBridge(token: String) {
        for _ in 0 ..< 4 where element("hashi.amount").exists || element("hashi.progress.status").exists { back() }
        openBridge(token: token)
    }

    @discardableResult
    private func openHistoryRow(sample index: Int) -> Bool {
        let row = element(String(format: "hashi.history.00000000-0000-4000-8000-%012d", index))
        guard row.waitForExistence(timeout: 20), reveal(row) else { return false }
        row.tap()
        return element("hashi.progress.status").waitForExistence(timeout: 30)
    }

    private func openFirstHistoryRow() {
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'hashi.history.'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30), "The transfer is in the history after the relaunch")
        XCTAssertTrue(reveal(row), "The transfer's row can be reached")
        row.tap()
        XCTAssertTrue(element("hashi.progress.status").waitForExistence(timeout: 30))
    }

    private func back() {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.exists, button.isHittable { button.tap() }
        sleep(1)
    }

    private func dismissSheet() {
        let sheet = element("hashi.confirm.sheet")
        if sheet.exists { sheet.swipeDown(velocity: .fast) }
        sleep(1)
        if element("hashi.confirm").exists { app.swipeDown(velocity: .fast) }
        sleep(1)
    }

    // MARK: Elements and waits

    private func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier]
    }

    /// A row of the open confirm sheet (never of the form behind it): its title is the element's label, its value
    /// the element's value.
    private func row(_ title: String, valueContaining value: String) -> XCUIElement {
        element("hashi.confirm.sheet").descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND value CONTAINS %@", title, value)).firstMatch
    }

    private func row(_ title: String, valueEqualTo value: String) -> XCUIElement {
        element("hashi.confirm.sheet").descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ AND value == %@", title, value)).firstMatch
    }

    private func tap(_ identifier: String) {
        let target = element(identifier)
        guard target.waitForExistence(timeout: 20) else { return XCTFail("No \(identifier)") }
        XCTAssertTrue(reveal(target), "\(identifier) can be reached")
        target.tap()
    }

    private func type(_ text: String, into identifier: String) {
        let field = element(identifier)
        guard field.waitForExistence(timeout: 20) else { return XCTFail("No \(identifier)") }
        field.tap()
        if let value = field.value as? String, !value.isEmpty, value != "0" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(text)
    }

    private func waitEnabled(_ identifier: String, timeout: TimeInterval = 30) {
        let target = element(identifier)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: target)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: timeout), .completed, "\(identifier) enabled")
        dismissKeyboard()
    }

    /// Closes the keyboard the way its owner does (the decimal pad has no key for it): the page is dragged
    /// down into the keyboard. If it stays up, the page still scrolls Continue into view above it.
    private func dismissKeyboard() {
        guard app.keyboards.firstMatch.exists else { return }
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .fast, thenHoldForDuration: 0)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        _ = XCTWaiter.wait(for: [gone], timeout: 3)
        sleep(1)
    }

    /// Scrolls the page a third of the screen at a time (a slow drag, no fling past the target) until `element`
    /// can be tapped. Its frame is looked at first: a row the screen is replacing has none for a moment, and
    /// asking whether such an element can be hit fails the test outright.
    @discardableResult
    private func reveal(_ element: XCUIElement, attempts: Int = 40) -> Bool {
        for _ in 0 ..< attempts {
            guard element.exists else { sleep(1); continue }
            let frame = element.frame
            guard !frame.isNull, !frame.isInfinite, !frame.isEmpty else { sleep(1); continue }
            let window = app.windows.firstMatch.frame
            if window.contains(CGPoint(x: frame.midX, y: frame.midY)), element.isHittable {
                // Only once the page has come to rest: a tap on a page still moving lands on whatever passes by.
                usleep(400_000)
                if element.frame == frame { return true }
                continue
            }
            let upward = frame.midY > window.midY
            // Far away (at the largest text sizes the bridge page is many screens long): a flick; near: a slow drag.
            if upward, frame.minY > window.maxY + window.height {
                app.swipeUp(velocity: .fast)
                sleep(2)
                continue
            }
            if !upward, frame.maxY < window.minY - window.height {
                app.swipeDown(velocity: .fast)
                sleep(2)
                continue
            }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: upward ? 0.55 : 0.25))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: upward ? 0.25 : 0.55))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        return element.exists && element.isHittable
    }

    private func waitHittable(_ identifier: String, timeout: TimeInterval = 30) -> Bool {
        let target = element(identifier)
        let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND isHittable == true"), object: target)
        return XCTWaiter.wait(for: [shown], timeout: timeout) == .completed
    }

    /// Waits for the status screen to read `key` (in the test's language).
    private func expectStatus(_ key: String, timeout: TimeInterval = 45, file: StaticString = #filePath, line: UInt = #line) {
        let status = element("hashi.progress.status")
        let wanted = text(key)
        let reads = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", wanted), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [reads], timeout: timeout), .completed,
                       "Status \(wanted), saw \(status.exists ? status.label : "no status")", file: file, line: line)
    }

    // MARK: The chain

    private func control(_ words: String) {
        try? words.write(to: controlFile, atomically: true, encoding: .utf8)
    }

    private func chainState() -> [String: Any] {
        let url = URL(fileURLWithPath: controlFile.path + ".state.json")
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func waitForChain(timeout: TimeInterval = 120, _ condition: ([String: Any]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(chainState()) { return true }
            sleep(1)
        }
        return false
    }

    // MARK: Wallet

    private func openWallet(phrase: String?) throws {
        let create = app.buttons["Create account"]
        let pinPad = app.otherElements["MainViewAccessibilityId"]
        // Under a heavily loaded Mac a relaunch can take minutes before the app answers accessibility queries; a
        // direct `exists` then fails the test ("kAXErrorServerNotFound"), while waiting for existence retries.
        _ = app.wait(for: .runningForeground, timeout: 240)
        let deadline = Date().addingTimeInterval(300)
        var appeared = false
        while !appeared, Date() < deadline {
            appeared = pinPad.waitForExistence(timeout: 5) || create.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(appeared, "The wallet's PIN or welcome screen appears")
        if create.exists {
            let phrase = try XCTUnwrap(phrase)
            app.buttons["Import account"].tap()
            let source = app.buttons["Passphrase"]
            XCTAssertTrue(source.waitForExistence(timeout: 30))
            source.tap()
            let text = app.textViews.firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 30))
            text.tap()
            text.typeText(phrase)
            let next = app.buttons["Continue"]
            if !next.isHittable { app.swipeUp() }
            next.tap()
            let name = app.textFields["Account name"]
            XCTAssertTrue(name.waitForExistence(timeout: 30))
            name.tap()
            name.typeText("Bridge screens")
            if !next.isHittable { app.swipeUp() }
            next.tap()
            XCTAssertTrue(pinPad.waitForExistence(timeout: 120), app.debugDescription)
            enterPIN()
            sleep(2)
            enterPIN()
        } else {
            enterPIN()
        }
        // Any prompt the system or the app puts up after the PIN, found with one query (nine separate waits cost
        // about 40 s per launch).
        let titles = ["Not now", "Don’t Allow", "Don't Allow", "Skip", "Cancel", "後で", "許可しない", "スキップ", "キャンセル"]
        let prompt = app.buttons.matching(NSPredicate(format: "label IN %@", titles)).firstMatch
        for _ in 0 ..< 3 where prompt.waitForExistence(timeout: 2) {
            prompt.tap()
            sleep(1)
        }
    }

    /// The PIN pad's digits; `prompt` waits for the pad a bridge step asks for.
    private func enterPIN(prompt: Bool = false) {
        if prompt {
            guard app.buttons["1"].waitForExistence(timeout: 30) || app.staticTexts["1"].waitForExistence(timeout: 5) else {
                return XCTFail("The PIN was not asked for")
            }
            shotOnce("pin-prompt")
        }
        for digit in "123456" {
            let button = app.buttons[String(digit)]
            if button.exists { button.tap() } else { app.staticTexts[String(digit)].firstMatch.tap() }
        }
    }

    // MARK: Pictures and audits

    private func shotOnce(_ name: String) {
        guard !taken.contains(name) else { return }
        taken.insert(name)
        shot(name)
    }

    private func shot(_ name: String) {
        counter += 1
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = String(format: "%@-%03d-%@", tag, counter, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func auditOnce(_ name: String) {
        guard !taken.contains("audit-" + name) else { return }
        taken.insert("audit-" + name)
        audit(name)
    }

    /// The system accessibility audit of what is on screen. Every issue is attached for review; an issue
    /// on a bridge element (identifier `hashi…`) fails the test.
    private func audit(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        guard #available(iOS 17.0, *) else { return }
        var notes: [String] = []
        do {
            try app.performAccessibilityAudit { issue in
                let identifier = issue.element?.identifier ?? ""
                notes.append("\(identifier.isEmpty ? "-" : identifier): \(issue.compactDescription)")
                return !identifier.hasPrefix("hashi")
            }
        } catch {
            XCTFail("\(name): accessibility audit: \(error)", file: file, line: line)
        }
        guard !notes.isEmpty else { return }
        let attachment = XCTAttachment(string: notes.joined(separator: "\n"))
        attachment.name = String(format: "%@-audit-%@", tag, name)
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
