// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraFoundation
@testable import SoraPassport
import SoraUIKit
import UIKit
import XCTest

/// The swap screen in Japanese, worked as a finger works it, on the fixture wallet of `SwapFixtureChain`
/// (0.468 CERES, 0.899 XOR): the production screen, view model, market and slippage screens and review screen,
/// with an invented chain behind them that can neither sign nor send. In the app the screen stands in a window;
/// where there is no app (the direct runner, when no simulator can start) it is laid out off screen at a
/// phone's size and safe area, without a keyboard.
@MainActor
final class SwapScreenFlowTests: XCTestCase {
    private var window: UIWindow?
    /// The screen's root when it is laid out off screen.
    private var offscreen: UIViewController?

    /// The app, when there is one: read without UIKit's `shared`, which traps where there is none.
    private static var app: UIApplication? {
        (UIApplication.self as AnyObject).perform(NSSelectorFromString("sharedApplication"))?
            .takeUnretainedValue() as? UIApplication
    }

    /// What the screen's frames are measured in: its window, or its root off screen.
    private var rootView: UIView? { window ?? offscreen?.view }
    private var language: String?
    private var theme: SoramitsuThemeMode?
    private var previousWindow: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        language = LocalizationManager.shared.selectedLocalization
        theme = SoramitsuUI.shared.themeMode
        previousWindow = Self.app?.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first { $0.isKeyWindow }
        LocalizationManager.shared.selectedLocalization = "ja"
        SoramitsuUI.shared.themeMode = .manual(.light)
    }

    override func tearDown() async throws {
        if let window {
            UIView.performWithoutAnimation { _ = window.endEditing(true) }
            window.isHidden = true
            window.rootViewController = nil
        }
        window = nil
        if let offscreen {
            offscreen.beginAppearanceTransition(false, animated: false)
            offscreen.endAppearanceTransition()
        }
        offscreen = nil
        if let language { LocalizationManager.shared.selectedLocalization = language }
        if let theme { SoramitsuUI.shared.themeMode = theme }
        previousWindow?.makeKeyAndVisible()
        try await super.tearDown()
    }

    // MARK: The flow

    func testAmountsDirectionMarketSlippageAndReview() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let model = screen.model

        // Nothing typed: Review is off and says to enter an amount; the cards say what each amount is for.
        XCTAssertFalse(parts.review.isEnabled)
        XCTAssertEqual(parts.hint.text, "金額を入力")
        XCTAssertEqual(parts.review.accessibilityHint, "金額を入力")
        XCTAssertEqual(parts.cards.firstAsset.titleLabel.text, "支払う")
        XCTAssertEqual(parts.cards.secondAsset.titleLabel.text, "受け取る")
        XCTAssertTrue(parts.cards.firstAsset.fullFiatAmountLabel.text?.hasPrefix("残高 0.468") ?? false,
                      parts.cards.firstAsset.fullFiatAmountLabel.text ?? "no balance")
        XCTAssertTrue(parts.cards.secondAsset.fullFiatAmountLabel.text?.hasPrefix("残高 0.899") ?? false)
        XCTAssertFalse(parts.cards.firstAsset.maxButton.isHidden, "the amount paid can be all of the balance")
        XCTAssertTrue(parts.cards.firstAsset.maxButton.isEnabled)
        // All of what is held means nothing on the side received: its Max keeps its room, unseen and off.
        XCTAssertFalse(parts.cards.secondAsset.maxButton.isEnabled)
        XCTAssertEqual(parts.cards.secondAsset.maxButton.alpha, 0)
        XCTAssertEqual(parts.cards.firstAsset.bounds.height, parts.cards.secondAsset.bounds.height, accuracy: 0.5,
                       "the two cards are the same height")
        XCTAssertEqual(parts.switchButton.accessibilityLabel, "支払うトークンと受け取るトークンを入れ替えます")

        // Typed: a quote, and Review on with nothing under it.
        let first = parts.cards.firstAsset.textField
        let second = parts.cards.secondAsset.textField
        SwapScreenProbe.type(decimal("0.2"), into: first)
        try await until("a quote for 0.2 CERES on screen") {
            chain.interactor.quotes.last?.amount == "200000000000000000" && model.isReviewEnabled && parts.isReady
                && !(second.text ?? "").isEmpty
        }
        XCTAssertNil(parts.review.accessibilityHint)
        var asked = try XCTUnwrap(chain.interactor.quotes.last)
        XCTAssertEqual(asked.fromAssetId, SwapFixtureChain.ceres)
        XCTAssertEqual(asked.toAssetId, SwapFixtureChain.xor)
        XCTAssertEqual(asked.swapVariant, .desiredInput)
        XCTAssertEqual(asked.amount, "200000000000000000")

        // A new block asks again: the amount received stays on screen meanwhile, and Review comes back.
        let received = second.text ?? ""
        var blanks = 0
        model.processNewBlockAppeared(event: NewBlockEvent())
        for _ in 0..<60 {
            if (second.text ?? "").isEmpty { blanks += 1 }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(blanks, 0, "the amount received blinked out on a new block")
        try await until("the renewed quote on screen") { model.isReviewEnabled && parts.isReady }
        XCTAssertEqual(second.text, received)

        // A trailing zero changes nothing: Review stays usable.
        SwapScreenProbe.type("0", into: first)
        try await until("Review back on after 0.20, the 0.2 already quoted") { model.isReviewEnabled && parts.isReady }
        SwapScreenProbe.backspace(1, in: first)

        // Edited: the new amount is quoted.
        SwapScreenProbe.type("5", into: first)
        try await until("a quote for 0.25 CERES on screen") {
            chain.interactor.quotes.last?.amount == "250000000000000000" && model.isReviewEnabled && parts.isReady
        }
        XCTAssertEqual(model.inputedFirstAmount, Decimal(string: "0.25"))

        // Deleted: back to asking for an amount, and nothing received.
        SwapScreenProbe.backspace(4, in: first)
        try await until("the empty amount's reason") {
            !parts.review.isEnabled && parts.hint.text == "金額を入力" && (second.text ?? "").isEmpty
        }

        // More than is held: Review says which token is short, in the error colour.
        SwapScreenProbe.type("1", into: first)
        try await until("the shortfall") { parts.hint.text == "CERES 残高不足" }
        XCTAssertFalse(parts.review.isEnabled)
        XCTAssertEqual(Self.color(of: parts.hint), SoramitsuUI.shared.theme.palette.color(.statusError))
        SwapScreenProbe.clear(first)
        SwapScreenProbe.type(decimal("0.2"), into: first)
        try await until("ready again") {
            chain.interactor.quotes.last?.amount == "200000000000000000" && model.isReviewEnabled && parts.isReady
        }

        // Turned over: the tokens trade places, 0.2 is now what is received, and XOR pays for it.
        XCTAssertTrue(parts.switchButton.isEnabled, "the switch works when the screen opens with both tokens")
        SwapScreenProbe.fire(parts.switchButton, .touchUpInside)
        try await until("the turned pair") {
            model.firstAssetId == SwapFixtureChain.xor && model.secondAssetId == SwapFixtureChain.ceres
        }
        try await until("a quote for receiving 0.2 CERES on screen") {
            chain.interactor.quotes.last?.fromAssetId == SwapFixtureChain.xor
                && chain.interactor.quotes.last?.swapVariant == .desiredOutput
                && model.isReviewEnabled && parts.isReady && !(first.text ?? "").isEmpty
        }
        asked = try XCTUnwrap(chain.interactor.quotes.last)
        XCTAssertEqual(asked.fromAssetId, SwapFixtureChain.xor)
        XCTAssertEqual(asked.toAssetId, SwapFixtureChain.ceres)
        XCTAssertEqual(asked.swapVariant, .desiredOutput)
        XCTAssertEqual(asked.amount, "200000000000000000")
        XCTAssertEqual(model.inputedSecondAmount, Decimal(string: "0.2"))
        XCTAssertEqual(second.text, decimal("0.2"), "0.2 is now what is received")
        try await until("XOR's balance on the paying card") {
            parts.cards.firstAsset.fullFiatAmountLabel.text?.hasPrefix("残高 0.899") ?? false
        }

        // And back.
        SwapScreenProbe.fire(parts.switchButton, .touchUpInside)
        try await until("the pair as it was") {
            model.firstAssetId == SwapFixtureChain.ceres && model.secondAssetId == SwapFixtureChain.xor
        }
        try await until("ready on the first pair") {
            chain.interactor.quotes.last?.fromAssetId == SwapFixtureChain.ceres
                && chain.interactor.quotes.last?.swapVariant == .desiredInput && model.isReviewEnabled && parts.isReady
        }

        // The market: TBC chosen on its screen is quoted on TBC alone.
        tap(row: parts.market, value: parts.options.marketButton)
        let markets = try await find(ChoiceMarketViewController.self, in: screen.navigation)
        let tbc = try XCTUnwrap(SwapScreenProbe.all(MarketView.self, in: markets.view).first { $0.type == .tbc })
        SwapScreenProbe.fire(tbc, .touchUpInside)
        try await until("TBC chosen") { model.selectedMarket == .tbc }
        screen.navigation.popToRootViewController(animated: false)
        try await until("a TBC quote") {
            let last = chain.interactor.quotes.last
            return last?.filterMode == .allowSelected && last?.liquiditySources == [LiquiditySourceType.tbc.rawValue]
                && model.isReviewEnabled && parts.isReady
                && parts.market.accessibilityValue == LiquiditySourceType.tbc.titleForLocale(.current)
        }
        XCTAssertEqual(parts.market.accessibilityLabel, "市場")

        // Slippage: 1 % set on its screen.
        tap(row: parts.slippage, value: parts.options.slipageButton)
        let slippageScreen = try await find(SlippageToleranceViewController.self, in: screen.navigation)
        let editor = try XCTUnwrap(SwapScreenProbe.all(SlippageToleranceView.self, in: slippageScreen.view).first)
        editor.field.textField.text = "1"
        SwapScreenProbe.fire(editor.field.textField, .editingChanged)
        SwapScreenProbe.fire(editor.slipageButton, .touchUpInside)
        try await until("1 % slippage") { model.slippageTolerance.basisPoints == 100 }
        screen.navigation.popToRootViewController(animated: false)
        try await until("ready at 1 %") {
            model.isReviewEnabled && parts.isReady && parts.slippage.accessibilityValue == model.slippageTolerance.displayValue
        }
        XCTAssertEqual(parts.slippage.accessibilityLabel, "スリッページ")

        // Review opens the confirmation with this swap; nothing is signed or sent.
        SwapScreenProbe.fire(parts.review, .touchUpInside)
        let confirm = try await find(ConfirmViewController.self, in: screen.navigation)
        XCTAssertNotNil(confirm)
        XCTAssertEqual(chain.routes.reviewRequests, 1)
        XCTAssertEqual(chain.routes.review?.firstAssetId, SwapFixtureChain.ceres)
        XCTAssertEqual(chain.routes.review?.secondAssetId, SwapFixtureChain.xor)
        XCTAssertTrue(chain.wallet.transfers.isEmpty)
        XCTAssertEqual(chain.wallet.submissions, 0)
    }

    /// A pair the node quotes nothing for says so under Review, and a new block does not take the reason away.
    func testAPairWithNoPoolSaysSoThroughNewBlocks() async throws {
        let chain = SwapFixtureChain()
        chain.interactor.dry = [SwapFixtureInteractor.pair(SwapFixtureChain.ceres, SwapFixtureChain.xor)]
        let screen = try await open(chain)
        let parts = try Parts(screen)
        SwapScreenProbe.type(decimal("0.2"), into: parts.cards.firstAsset.textField)
        try await until("the no-pool reason") { parts.hint.text == "このペアのプールはありません" }
        XCTAssertEqual(parts.review.sora.title, "確認", "Review keeps its name; the reason is the line under it")
        var seen: Set<String> = []
        let asked = chain.interactor.quotes.count
        for _ in 0..<3 {
            screen.model.processNewBlockAppeared(event: NewBlockEvent())
            seen.insert(parts.hint.text ?? "")
        }
        // From the blocks until well after their quotes are answered (the debounce is 0.8 s).
        for _ in 0..<100 {
            seen.insert(parts.hint.text ?? "")
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertGreaterThan(chain.interactor.quotes.count, asked, "the blocks asked again")
        XCTAssertEqual(seen, ["このペアのプールはありません"])
    }

    /// While a quote is on its way the line says so, and VoiceOver is not told it again and again.
    func testAQuoteOnItsWayIsSaidQuietly() async throws {
        let chain = SwapFixtureChain()
        chain.interactor.holdsQuotes = true
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let asked = chain.interactor.quotes.count
        SwapScreenProbe.type(decimal("0.2"), into: parts.cards.firstAsset.textField)
        try await until("a quote asked and held") { chain.interactor.quotes.count > asked }
        try await until("the waiting line") { parts.hint.text == "見積もりを取得中…" }
        XCTAssertEqual(Self.color(of: parts.hint), SoramitsuUI.shared.theme.palette.color(.fgSecondary))
        XCTAssertFalse(parts.review.isEnabled)
        chain.interactor.release()
        try await until("ready") { screen.model.isReviewEnabled && parts.isReady }
    }

    // MARK: Which amount is fixed

    /// A tap on the amount received while the quote on screen is being renewed asks at once for that amount,
    /// as its field shows it, and both amounts stay on screen meanwhile.
    func testTappingTheOtherAmountDuringARenewalAsksForItAtOnce() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let model = screen.model
        let first = parts.cards.firstAsset.textField
        let second = parts.cards.secondAsset.textField
        SwapScreenProbe.type(decimal("0.2"), into: first)
        try await until("a quote for 0.2 CERES on screen") {
            model.isReviewEnabled && parts.isReady && !(second.text ?? "").isEmpty
        }
        let received = try XCTUnwrap(second.text)

        // A new block: the quote is asked for again, and the node takes its time.
        chain.interactor.holdsQuotes = true
        var asked = chain.interactor.quotes.count
        model.processNewBlockAppeared(event: NewBlockEvent())
        try await until("the renewal asked") { chain.interactor.quotes.count > asked }
        asked = chain.interactor.quotes.count

        SwapScreenProbe.fire(second, .editingDidBegin)
        try await until("the amount received asked for at once", timeout: 5) { chain.interactor.quotes.count > asked }
        let wanted = try XCTUnwrap(chain.interactor.quotes.last)
        XCTAssertEqual(wanted.swapVariant, .desiredOutput)
        XCTAssertEqual(wanted.fromAssetId, SwapFixtureChain.ceres)
        XCTAssertEqual(wanted.toAssetId, SwapFixtureChain.xor)
        // Changing the fixed side must keep every digit of the quote.
        let shown = try XCTUnwrap(Decimal.parseLocalizedAmount(received, locale: Locale.current))
        XCTAssertEqual(wanted.amount, shown.toSubstrateAmount(precision: 18).map { String($0) })
        XCTAssertEqual(first.text, decimal("0.2"), "the amount paid stays on screen")
        XCTAssertEqual(second.text, received, "the amount received stays on screen")

        // The renewal's answer (for the amount paid, asked before the tap) comes first, alone: it lights nothing.
        try await until("both answers kept back") { chain.interactor.heldCount >= 2 }
        chain.interactor.releaseOldest()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(model.isReviewEnabled, "an answer to the request before the tap does not light Review")
        XCTAssertFalse(parts.review.isEnabled)
        XCTAssertEqual(second.text, received, "nor does it change the amount received")

        chain.interactor.release()
        try await until("the quote for the amount received") { model.isReviewEnabled && parts.isReady }
        XCTAssertEqual(model.swapVariant, .desiredOutput)
        XCTAssertEqual(model.inputedSecondAmount, shown)
        XCTAssertFalse((first.text ?? "").isEmpty, "what is paid for it is filled in")
    }

    /// A tap on the empty amount received, while the amount paid still waits for its quote, takes nothing away:
    /// the amount typed stays through a new block, and its quote fills in the other amount.
    func testTappingTheEmptyAmountKeepsTheOneStillBeingQuoted() async throws {
        let chain = SwapFixtureChain()
        chain.interactor.holdsQuotes = true
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let model = screen.model
        let first = parts.cards.firstAsset.textField
        let second = parts.cards.secondAsset.textField
        let asked = chain.interactor.quotes.count
        SwapScreenProbe.type(decimal("0.2"), into: first)
        try await until("a quote asked and held") { chain.interactor.quotes.count > asked }

        SwapScreenProbe.fire(second, .editingDidBegin)
        XCTAssertEqual(model.swapVariant, .desiredInput, "a tap alone leaves the swap as it was asked for")
        let beforeBlock = chain.interactor.quotes.count
        model.processNewBlockAppeared(event: NewBlockEvent())
        // Until well after the block's own request (the debounce is 0.8 s).
        var seen: Set<String> = []
        for _ in 0..<70 {
            seen.insert(first.text ?? "")
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertEqual(seen, [decimal("0.2")], "the amount typed is never taken away")
        XCTAssertEqual(model.inputedFirstAmount, Decimal(string: "0.2"))
        // The block asked again, for the amount typed and in the direction it was asked.
        try await until("the block asked for a quote") { chain.interactor.quotes.count > beforeBlock }
        let precision = try XCTUnwrap(chain.assets.assetInfo(for: SwapFixtureChain.ceres).flatMap { Int16(exactly: $0.precision) })
        XCTAssertEqual(chain.interactor.quotes.last?.swapVariant, .desiredInput)
        XCTAssertEqual(chain.interactor.quotes.last?.amount,
                       Decimal(string: "0.2")!.toSubstrateAmount(precision: precision).map { String($0) })

        chain.interactor.release()
        try await until("its quote on screen") {
            model.isReviewEnabled && parts.isReady && !(second.text ?? "").isEmpty
        }
        XCTAssertEqual(chain.interactor.quotes.last?.swapVariant, .desiredInput)
        XCTAssertEqual(first.text, decimal("0.2"))
    }

    /// An amount typed in the field tapped is the one quoted from then on, and the other is worked out afresh.
    func testTypingInTheFieldTappedMakesItsAmountTheOneQuoted() async throws {
        let chain = SwapFixtureChain()
        chain.interactor.holdsQuotes = true
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let model = screen.model
        let first = parts.cards.firstAsset.textField
        let second = parts.cards.secondAsset.textField
        let asked = chain.interactor.quotes.count
        SwapScreenProbe.type(decimal("0.2"), into: first)
        try await until("a quote asked and held") { chain.interactor.quotes.count > asked }

        SwapScreenProbe.type(decimal("0.1"), into: second)
        try await until("0.1 XOR to receive asked for") {
            chain.interactor.quotes.last?.swapVariant == .desiredOutput
                && chain.interactor.quotes.last?.amount == "100000000000000000"
        }
        XCTAssertEqual(first.text ?? "", "", "what is paid is worked out afresh")
        chain.interactor.release()
        try await until("the quote for 0.1 XOR") {
            model.isReviewEnabled && parts.isReady && !(first.text ?? "").isEmpty
        }
        XCTAssertEqual(model.swapVariant, .desiredOutput)
        XCTAssertEqual(model.inputedSecondAmount, Decimal(string: "0.1"))
        XCTAssertEqual(second.text, decimal("0.1"))
    }

    /// Tapping back into the field preserves the amount originally entered.
    func testTappingBackOnATypedAmountAsksForItAsTyped() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let model = screen.model
        let first = parts.cards.firstAsset.textField
        let second = parts.cards.secondAsset.textField
        // Within the 0.468 CERES held; a formatter working in doubles writes it "0.4".
        let typed = decimal("0.399999999999999999")
        SwapScreenProbe.type(typed, into: first)
        try await until("a quote on screen") { model.isReviewEnabled && parts.isReady && !(second.text ?? "").isEmpty }

        chain.interactor.holdsQuotes = true
        SwapScreenProbe.fire(second, .editingDidBegin)
        try await until("the amount received asked for") { chain.interactor.quotes.last?.swapVariant == .desiredOutput }
        let asked = chain.interactor.quotes.count
        SwapScreenProbe.fire(first, .editingDidBegin)
        try await until("the amount paid asked for again", timeout: 5) { chain.interactor.quotes.count > asked }
        let wanted = try XCTUnwrap(chain.interactor.quotes.last)
        XCTAssertEqual(wanted.swapVariant, .desiredInput)
        XCTAssertEqual(wanted.amount, "399999999999999999", "as typed, not as a formatter rounds it")
        XCTAssertEqual(model.inputedFirstAmount, Decimal(string: "0.399999999999999999"))
        XCTAssertEqual(first.text, typed)
        chain.interactor.release()
    }

    func testUnavailableBalancesRemoveMaxWithoutChangingTheDraft() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let source = parts.cards.firstAsset
        let target = parts.cards.secondAsset
        let model = screen.model
        let oldMax = try XCTUnwrap(source.sora.balanceTapHandler)
        SwapScreenProbe.type(decimal("0.2"), into: source.textField)
        try await until("review ready") { model.isReviewEnabled }

        // A failure can leave a previously cached value in the provider.
        chain.balances.unavailable = [SwapFixtureChain.ceres]
        chain.balances.unread = [SwapFixtureChain.xor]
        model.processBalance(data: [])
        try await until("each notice appears once") {
            source.fullFiatAmountLabel.text == WalletUX.balanceUnavailableText &&
                target.fullFiatAmountLabel.text == WalletUX.balanceUnavailableText
        }
        XCTAssertFalse(model.isReviewEnabled)
        XCTAssertFalse(model.firstAssetBalanceKnown)
        XCTAssertFalse(model.secondAssetBalanceKnown)
        XCTAssertFalse(source.maxButton.isEnabled)
        XCTAssertFalse(source.maxButton.isAccessibilityElement)
        XCTAssertNil(source.sora.balanceTapHandler)
        oldMax()
        model.didSelect(variant: Decimal(string: "0.5")!)
        XCTAssertEqual(model.inputedFirstAmount, Decimal(string: "0.2"))

        chain.balances.unavailable = []
        chain.balances.unread = []
        chain.balances.isAwaitingFirstRead = true
        model.processBalance(data: [])
        try await until("the loading balance replaces the failure") { source.fullFiatAmountLabel.text?.contains("…") == true }
        XCTAssertFalse(source.maxButton.isEnabled)
        chain.balances.isAwaitingFirstRead = false
        model.processBalance(data: [])
        try await until("the same quote becomes payable again") { source.maxButton.isEnabled && model.isReviewEnabled }
        XCTAssertEqual(model.inputedFirstAmount, Decimal(string: "0.2"))
        XCTAssertTrue(source.fullFiatAmountLabel.text?.hasPrefix("残高 0.468") == true)
        XCTAssertFalse(target.maxButton.isEnabled)
    }

    func testLongBalanceWrapsWithoutShrinkingOrBlockingMaxOnSmallPhones() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain, size: CGSize(width: 375, height: 667))
        let parts = try Parts(screen)
        let source = parts.cards.firstAsset
        let label = source.fullFiatAmountLabel
        let initialHeight = source.bounds.height
        chain.balances.set(Decimal(string: "123456789.123456"), for: SwapFixtureChain.ceres)
        try await until("long balance") { label.text?.contains("123,456,789") == true }
        try await settle()
        let fit = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
        XCTAssertGreaterThan(fit.height, label.font.lineHeight + 1)
        XCTAssertLessThanOrEqual(fit.height, label.bounds.height + 1)
        XCTAssertFalse(label.adjustsFontSizeToFitWidth)
        XCTAssertGreaterThan(source.bounds.height, initialHeight)
        XCTAssertEqual(source.bounds.height, parts.cards.secondAsset.bounds.height, accuracy: 0.5)
        let max = source.maxButton
        let center = max.convert(CGPoint(x: max.bounds.midX, y: max.bounds.midY), to: source)
        XCTAssertTrue(source.hitTest(center, with: nil) === max)
        chain.balances.set(1, for: SwapFixtureChain.ceres)
        try await settle()
        XCTAssertEqual(source.bounds.height, initialHeight, accuracy: 0.5)
    }

    /// Max pressed on the token that pays the fee while the fee is not known yet: once it is, the amount leaves it,
    /// and Review comes on without another tap.
    func testMaxPressedBeforeTheFeeIsKnownLeavesTheFeeWhenItArrives() async throws {
        let chain = SwapFixtureChain()
        let fee = chain.fees.value
        chain.fees.value = 0
        let screen = try await open(chain, from: SwapFixtureChain.xor, to: SwapFixtureChain.val)
        let parts = try Parts(screen)
        try await until("Max offered beside the balance") { parts.cards.firstAsset.sora.balanceTapHandler != nil }
        chain.fees.value = fee
        try XCTUnwrap(parts.cards.firstAsset.sora.balanceTapHandler)()
        try await until("Max without the fee, ready to review") {
            screen.model.inputedFirstAmount == Decimal(string: "0.899")! - fee && screen.model.isReviewEnabled
        }
    }

    /// Max beside a balance of nothing enters nothing, and takes nothing away: the amount received that was typed
    /// stays, and the swap is still quoted on it.
    func testMaxWithNothingToSpendLeavesTheAmountsAlone() async throws {
        let chain = SwapFixtureChain()
        chain.balances.values[SwapFixtureChain.ceres] = 0
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let model = screen.model
        let second = parts.cards.secondAsset.textField
        chain.interactor.holdsQuotes = true
        let asked = chain.interactor.quotes.count
        SwapScreenProbe.type(decimal("0.1"), into: second)
        try await until("0.1 XOR to receive asked for") {
            chain.interactor.quotes.count > asked && chain.interactor.quotes.last?.swapVariant == .desiredOutput
        }
        try await until("Max offered beside the balance") { parts.cards.firstAsset.sora.balanceTapHandler != nil }
        let useAll = try XCTUnwrap(parts.cards.firstAsset.sora.balanceTapHandler)
        let before = chain.interactor.quotes.count
        useAll()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(model.swapVariant, .desiredOutput, "the swap is still quoted on the amount received")
        XCTAssertEqual(model.inputedSecondAmount, Decimal(string: "0.1"))
        XCTAssertEqual(second.text, decimal("0.1"))
        XCTAssertFalse(chain.interactor.quotes.dropFirst(before).contains { $0.swapVariant == .desiredInput },
                       "nothing was asked for an empty amount paid")
        chain.interactor.release()

        // Also once the quote has filled in the amount paid: Max does not make it the fixed amount.
        let first = parts.cards.firstAsset.textField
        try await until("the amount paid filled in") { !(first.text ?? "").isEmpty }
        let paid = first.text
        let afterFill = chain.interactor.quotes.count
        useAll()
        try await Task.sleep(nanoseconds: 1_200_000_000)
        XCTAssertEqual(model.swapVariant, .desiredOutput)
        XCTAssertEqual(second.text, decimal("0.1"))
        XCTAssertEqual(first.text, paid)
        XCTAssertFalse(chain.interactor.quotes.dropFirst(afterFill).contains { $0.swapVariant == .desiredInput },
                       "the amount paid was not asked for")
    }

    /// An amount written with thousands separators (as a quote or Max writes one) is edited as the number it shows.
    func testEditingAnAmountWithThousandsSeparatorsKeepsItsValue() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let second = parts.cards.secondAsset.textField
        let written = try XCTUnwrap(NumberFormatter.inputedAmoutFormatter(with: 18).stringFromDecimal(Decimal(string: "1234.5")!))
        guard let grouping = Locale.current.groupingSeparator, written.contains(grouping) else {
            throw XCTSkip("This locale writes no thousands separator")
        }
        second.text = written
        SwapScreenProbe.type("6", into: second)
        XCTAssertEqual(screen.model.inputedSecondAmount, Decimal(string: "1234.56"))
        XCTAssertEqual(screen.model.swapVariant, .desiredOutput)
    }

    /// Amounts are read with thousands separators only where those stand between thousands, in each language.
    func testAmountsAreReadWithThousandsSeparatorsOnlyBetweenThousands() {
        let read = PolkaswapViewController.amount(from:locale:)
        let en = Locale(identifier: "en_US"), de = Locale(identifier: "de_DE"), fr = Locale(identifier: "fr_FR")
        XCTAssertEqual(read("1,234.56", en), Decimal(string: "1234.56"))
        XCTAssertEqual(read("1234.56", en), Decimal(string: "1234.56"))
        XCTAssertEqual(read("12,34", en), 0, "a comma that does not stand between thousands is no amount")
        XCTAssertEqual(read("0,123", en), 0)
        XCTAssertEqual(read("1.234,5", de), Decimal(string: "1234.5"))
        XCTAssertEqual(read("0,25", de), Decimal(string: "0.25"))
        XCTAssertEqual(read("0.25", de), 0, "a pasted 0.25 is not read as 25 where a point groups thousands")
        let space = fr.groupingSeparator ?? "\u{202F}"
        XCTAssertEqual(read("1\(space)234,5", fr), Decimal(string: "1234.5"))
        XCTAssertEqual(read("1\(space)234\(space)567", fr), 1_234_567)

        // Review 2026-11-27 (Fable I-12): pasted text may come from another notation. "1.234" pasted where "."
        // groups thousands could be 1.234 written the English way: with no decimal separator to settle it, it is
        // no amount (it was read as 1234). Typed or screen-written text reads as above.
        let pasted: (String, Locale) -> Decimal = { PolkaswapViewController.amount(from: $0, locale: $1, pasted: true) }
        XCTAssertEqual(pasted("1.234", de), 0)
        XCTAssertEqual(pasted("12.500", de), 0)
        XCTAssertEqual(pasted("1,234", en), 0)
        XCTAssertEqual(read("1.234", de), 1234, "As the screen itself writes 1234 in German")
        XCTAssertEqual(pasted("1.234,5", de), Decimal(string: "1234.5"), "The decimal comma settles it")
        XCTAssertEqual(pasted("1,234.56", en), Decimal(string: "1234.56"))
        XCTAssertEqual(pasted("0,25", de), Decimal(string: "0.25"))
        XCTAssertEqual(pasted("1234.5", en), Decimal(string: "1234.5"))
        XCTAssertEqual(pasted("1\(space)234", fr), 1234, "A space is no decimal point in any notation")

        // A lone zero is shown as an empty field in any language's digits (Fable I-15).
        XCTAssertTrue(PolkaswapViewController.isZeroText("0"))
        XCTAssertTrue(PolkaswapViewController.isZeroText("\u{0660}"))
        XCTAssertFalse(PolkaswapViewController.isZeroText("5"))
        XCTAssertFalse(PolkaswapViewController.isZeroText("10"))
        XCTAssertFalse(PolkaswapViewController.isZeroText(""))
    }

    // MARK: Balances

    /// A balance that changes while a quote is on screen is checked against it at once: Review goes off with
    /// its reason and comes back when the balance does, without waiting for a new block.
    func testABalanceChangeIsCheckedAgainstTheQuoteOnScreenAtOnce() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain)
        let parts = try Parts(screen)
        let model = screen.model
        SwapScreenProbe.type(decimal("0.2"), into: parts.cards.firstAsset.textField)
        try await until("a quote for 0.2 CERES on screen") { model.isReviewEnabled && parts.isReady }
        let asked = chain.interactor.quotes.count

        chain.balances.set(Decimal(string: "0.1"), for: SwapFixtureChain.ceres)
        try await until("the shortfall", timeout: 5) { !parts.review.isEnabled && parts.hint.text == "CERES 残高不足" }
        chain.balances.set(Decimal(string: "0.468"), for: SwapFixtureChain.ceres)
        try await until("Review back with the balance", timeout: 5) { model.isReviewEnabled && parts.isReady }
        XCTAssertEqual(chain.interactor.quotes.count, asked, "no new quote was needed")
    }

    /// A balance too small for the digits the card writes reads "<0.001" and its value "<$0.01": a card never
    /// says that nothing is held while something is.
    func testABalanceBelowTheSmallestStepIsNotWrittenAsZero() async throws {
        let chain = SwapFixtureChain()
        chain.balances.values[SwapFixtureChain.ceres] = Decimal(string: "0.0004")!
        let screen = try await open(chain)
        let parts = try Parts(screen)
        try await until("the balance with its value") {
            parts.cards.firstAsset.fullFiatAmountLabel.text?.contains("$") ?? false
        }
        XCTAssertEqual(parts.cards.firstAsset.fullFiatAmountLabel.text,
                       "残高 " + AmountThreshold.written(step: "0.001") + " (<$0.01)")
        XCTAssertTrue(parts.cards.secondAsset.fullFiatAmountLabel.text?.hasPrefix("残高 0.899") ?? false,
                      parts.cards.secondAsset.fullFiatAmountLabel.text ?? "no balance")
    }

    // MARK: Room on the screen

    func testQuoteReturnsBelowSettingsAfterTheKeyboardCloses() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain, size: CGSize(width: 402, height: 874))
        let parts = try Parts(screen)
        let root = try XCTUnwrap(rootView)
        SwapScreenProbe.type(decimal("0.2"), into: parts.cards.firstAsset.textField)
        try await until("the swap quote") { parts.isReady && screen.model.isReviewEnabled }
        try await settle()
        let summary = try XCTUnwrap(SwapScreenProbe.all(UIStackView.self, in: root).first {
            $0.accessibilityIdentifier == "swap.quote-summary"
        })

        // Also exercise the transition on simulators with a hardware keyboard.
        let keyboard = CGRect(x: 0, y: 510, width: root.bounds.width, height: root.bounds.height - 510)
        let screenFrame = window.map { $0.convert(keyboard, to: $0.screen.coordinateSpace) } ?? keyboard
        NotificationCenter.default.post(name: UIResponder.keyboardWillChangeFrameNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: screenFrame),
            UIResponder.keyboardAnimationDurationUserInfoKey: 0.0
        ])
        try await until("the quote pinned above Review") { summary.superview?.accessibilityIdentifier == "swap.action-bar" }
        try await settle()
        // The limit and the fee. The price impact stands in the page, so the amount received is not covered.
        XCTAssertEqual(SwapScreenProbe.all(DetailView.self, in: summary).count, 2)
        let received = parts.cards.secondAsset.textField
        XCTAssertLessThanOrEqual(received.convert(received.bounds, to: root).maxY,
                                 summary.convert(summary.bounds, to: root).minY, "the amount received is in view")
        if let window { UIView.performWithoutAnimation { _ = window.endEditing(true) } }
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: .zero),
            UIResponder.keyboardAnimationDurationUserInfoKey: 0.0
        ])
        try await until("the quote back in the form") { summary.superview === parts.options.superview }
        try await settle()
        XCTAssertGreaterThan(summary.frame.height, 0)
        XCTAssertGreaterThanOrEqual(summary.frame.minY, parts.options.frame.maxY)
        let details = try XCTUnwrap(SwapScreenProbe.all(SwapQuoteDetailsView.self, in: root).first)
        XCTAssertLessThanOrEqual(summary.frame.maxY, details.frame.minY)
        let title = WalletUX.text("Price impact")
        XCTAssertTrue(screen.model.details.contains { $0.title == title })
        let impact = try XCTUnwrap(SwapScreenProbe.all(DetailView.self, in: root).first {
            $0.superview === summary.superview
        }, "the price impact in the page")
        XCTAssertLessThanOrEqual(summary.frame.maxY, impact.frame.minY)
        XCTAssertLessThanOrEqual(impact.frame.maxY, details.frame.minY)
    }

    /// Review stands above the keyboard, and the card being typed in is in view above Review.
    func testReviewStaysAboveTheKeyboard() async throws {
        let chain = SwapFixtureChain()
        let screen = try await open(chain, size: CGSize(width: 375, height: 667))
        let parts = try Parts(screen)
        let root = try XCTUnwrap(rootView)
        let atRest = parts.review.convert(parts.review.bounds, to: root)
        XCTAssertGreaterThan(atRest.minY, root.bounds.height * 0.75, "Review stands at the bottom, not under the cards")

        let typed = parts.cards.secondAsset.textField
        if window != nil { typed.becomeFirstResponder() }
        try await settle()
        // The simulator's own keyboard, or one this test puts up when there is none (a hardware keyboard, or no
        // window at all).
        if screen.swap.keyboardCover < 200 {
            let keyboard = CGRect(x: 0, y: root.bounds.height - 300, width: root.bounds.width, height: 300)
            let screenFrame = window.map { $0.convert(keyboard, to: $0.screen.coordinateSpace) } ?? keyboard
            NotificationCenter.default.post(name: UIResponder.keyboardWillShowNotification, object: nil, userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: screenFrame),
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.0
            ])
            try await settle()
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        try await settle()
        let cover = screen.swap.keyboardCover
        XCTAssertGreaterThanOrEqual(cover, 200)
        let lifted = parts.review.convert(parts.review.bounds, to: root)
        XCTAssertLessThanOrEqual(lifted.maxY, root.bounds.height - cover + 0.5, "Review above the keyboard")
        if window != nil {
            // The amount being typed (not the whole card) is scrolled into the room above Review.
            let scroll = try XCTUnwrap(SwapScreenProbe.all(UIScrollView.self, in: screen.swap.view).first { !($0 is UITableView) })
            let visible = scroll.convert(scroll.bounds, to: root)
            let field = typed.convert(typed.bounds, to: root)
            XCTAssertGreaterThanOrEqual(field.minY, visible.minY - 0.5, "the amount typed is in view")
            XCTAssertLessThanOrEqual(field.maxY, min(visible.maxY, lifted.minY) + 0.5, "the amount typed is above Review")
        }

        if let window { UIView.performWithoutAnimation { _ = window.endEditing(true) } }
        NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: .zero),
            UIResponder.keyboardAnimationDurationUserInfoKey: 0.0
        ])
        try await Task.sleep(nanoseconds: 400_000_000)
        try await settle()
        XCTAssertEqual(parts.review.convert(parts.review.bounds, to: root).minY, atRest.minY, accuracy: 0.5)
    }

    /// At the largest text sizes on the smallest phone nothing is cut: the token, the amounts, the titles and
    /// the settings each get the room they need, the page scrolls, and Review stays whole on the screen.
    func testLargestTextOnTheSmallestPhone() async throws {
        guard #available(iOS 17.0, *) else { throw XCTSkip("Text size overrides need iOS 17") }
        for size in [UIContentSizeCategory.accessibilityExtraLarge, .accessibilityExtraExtraLarge,
                     .accessibilityExtraExtraExtraLarge] {
            let chain = SwapFixtureChain()
            let screen = try await open(chain, size: CGSize(width: 375, height: 667), textSize: size)
            let parts = try Parts(screen)
            SwapScreenProbe.type(decimal("0.2"), into: parts.cards.firstAsset.textField)
            try await until("a quote at \(size.rawValue)") { screen.model.isReviewEnabled && parts.isReady }
            screen.swap.view.endEditing(true)
            try await settle()
            let root = try XCTUnwrap(rootView)
            XCTAssertEqual(parts.cards.firstAsset.bounds.height, parts.cards.secondAsset.bounds.height, accuracy: 0.5,
                           "the two cards are the same height at \(size.rawValue)")
            XCTAssertEqual(screen.swap.view.traitCollection.preferredContentSizeCategory, size,
                           "the screen is laid out at \(size.rawValue)")
            XCTAssertGreaterThan(parts.cards.firstAsset.titleLabel.font.pointSize, 14, "the card title grew")
            for label in SwapScreenProbe.all(UILabel.self, in: screen.swap.view) where Self.isShown(label)
                && !Self.isInsideTextField(label) {
                guard let text = label.text, !text.isEmpty else { continue }
                XCTAssertGreaterThan(label.bounds.width, 0, "\"\(text)\" has no room at \(size.rawValue)")
                let needed = label.textRect(forBounds: CGRect(x: 0, y: 0, width: 10_000, height: 10_000),
                                            limitedToNumberOfLines: 1).width
                if label.numberOfLines == 1 {
                    let shrinks = label.adjustsFontSizeToFitWidth
                        && needed * label.minimumScaleFactor <= label.bounds.width + 1
                    XCTAssertTrue(needed <= label.bounds.width + 1 || shrinks, "\"\(text)\" is cut at \(size.rawValue)")
                } else {
                    let fits = label.sizeThatFits(CGSize(width: label.bounds.width, height: .greatestFiniteMagnitude))
                    XCTAssertLessThanOrEqual(fits.height, label.bounds.height + 1, "\"\(text)\" is cut at \(size.rawValue)")
                }
            }
            for field in [parts.cards.firstAsset.textField, parts.cards.secondAsset.textField] {
                XCTAssertGreaterThanOrEqual(field.bounds.width, LayoutCanvas.minimumFieldWidth - 0.5)
            }
            let review = parts.review.convert(parts.review.bounds, to: root)
            XCTAssertGreaterThanOrEqual(review.minY, 0)
            XCTAssertLessThanOrEqual(review.maxY, root.bounds.height - screen.swap.view.safeAreaInsets.bottom + 0.5)
            let scroll = try XCTUnwrap(SwapScreenProbe.all(UIScrollView.self, in: screen.swap.view).first { !($0 is UITableView) })
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height,
                                 "the cards, settings and details scroll at \(size.rawValue)")
            close()
        }
    }

    // MARK: Helpers

    private struct Parts {
        let cards: InputAssetsView
        let review: SoramitsuButton
        let hint: UILabel
        let switchButton: UIControl
        let market: UIControl
        let slippage: UIControl
        let options: OptionsView

        /// Review can be pressed, as the screen shows it, with nothing said under it.
        @MainActor var isReady: Bool { review.isEnabled && (hint.text ?? "").isEmpty }

        @MainActor
        init(_ screen: SwapFixtureChain.Screen) throws {
            let root = screen.swap.view!
            cards = try XCTUnwrap(SwapScreenProbe.all(InputAssetsView.self, in: root).first)
            review = try XCTUnwrap(SwapScreenProbe.all(SoramitsuButton.self, in: root).first { $0.accessibilityIdentifier == "swap.review" })
            hint = try XCTUnwrap(SwapScreenProbe.all(UILabel.self, in: root).first { $0.accessibilityIdentifier == "swap.review.hint" })
            switchButton = try XCTUnwrap(SwapScreenProbe.all(UIControl.self, in: root).first { $0.accessibilityIdentifier == "swap.switch" })
            market = try XCTUnwrap(SwapScreenProbe.all(UIControl.self, in: root).first { $0.accessibilityIdentifier == "swap.market" })
            slippage = try XCTUnwrap(SwapScreenProbe.all(UIControl.self, in: root).first { $0.accessibilityIdentifier == "swap.slippage" })
            options = try XCTUnwrap(SwapScreenProbe.all(OptionsView.self, in: root).first)
        }
    }

    private static func isInsideTextField(_ view: UIView) -> Bool {
        var current = view.superview
        while let each = current {
            if each is UITextField { return true }
            current = each.superview
        }
        return false
    }

    /// The colour a SORA label draws its text in: its attributed text's.
    private static func color(of label: UILabel) -> UIColor? {
        guard let text = label.attributedText, text.length > 0 else { return label.textColor }
        return text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
    }

    private static func isShown(_ view: UIView) -> Bool {
        var current: UIView? = view
        while let each = current {
            if each.isHidden || each.alpha < 0.01 { return false }
            current = each.superview
        }
        return true
    }

    /// A tap on a settings row. The row passes it on to its value with `sendActions`, which with no app sends
    /// nothing; there the value is tapped as the row would.
    private func tap(row: UIControl, value: UIControl) {
        SwapScreenProbe.fire(row, .touchUpInside)
        if Self.app == nil { SwapScreenProbe.fire(value, .touchUpInside) }
    }

    private func decimal(_ text: String) -> String {
        text.replacingOccurrences(of: ".", with: Locale.current.decimalSeparator ?? ".")
    }

    private func open(_ chain: SwapFixtureChain, from: String = SwapFixtureChain.ceres, to: String = SwapFixtureChain.xor,
                      size: CGSize? = nil, textSize: UIContentSizeCategory? = nil) async throws -> SwapFixtureChain.Screen {
        let screen = chain.makeSwap(from: from, to: to)
        if let textSize, #available(iOS 17.0, *) { screen.container.traitOverrides.preferredContentSizeCategory = textSize }
        if let app = Self.app {
            let window: UIWindow
            if let scene = app.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
                window = UIWindow(windowScene: scene)
            } else {
                window = UIWindow(frame: UIScreen.main.bounds)
            }
            if let size { window.frame = CGRect(origin: .zero, size: size) }
            window.overrideUserInterfaceStyle = .light
            window.rootViewController = screen.container
            window.makeKeyAndVisible()
            self.window = window
        } else {
            // No app: the screen at a phone's size and safe area (an iPhone 17 Pro unless told), off screen.
            let root = screen.container
            let phone = size ?? CGSize(width: 402, height: 874)
            if #available(iOS 17.0, *) { root.traitOverrides.userInterfaceStyle = .light }
            if let textSize {
                // Off screen a root's trait overrides reach nothing below it; a parent's override for its child does.
                root.setOverrideTraitCollection(UITraitCollection(preferredContentSizeCategory: textSize),
                                                forChild: screen.navigation)
            }
            root.additionalSafeAreaInsets = phone.height > 700
                ? UIEdgeInsets(top: 62, left: 0, bottom: 34, right: 0) : UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)
            root.view.frame = CGRect(origin: .zero, size: phone)
            root.beginAppearanceTransition(true, animated: false)
            root.endAppearanceTransition()
            screen.swap.loadViewIfNeeded()
            offscreen = root
        }
        try await until("the pair's markets") { screen.model.marketSourcer?.isLoaded() == true }
        try await settle()
        return screen
    }

    private func find<T: UIViewController>(_ type: T.Type, in navigation: UINavigationController) async throws -> T {
        var found: T?
        try await until("\(T.self) on screen") {
            found = navigation.viewControllers.compactMap { $0 as? T }.last
                ?? SwapScreenProbe.controller(T.self, in: navigation.presentedViewController)
            return found != nil
        }
        let controller = try XCTUnwrap(found)
        controller.loadViewIfNeeded()
        try await settle()
        return controller
    }

    private func layout() {
        if let window {
            window.layoutIfNeeded()
        } else if let root = offscreen?.view {
            root.setNeedsLayout()
            root.layoutIfNeeded()
        }
    }

    private func settle() async throws {
        layout()
        try await Task.sleep(nanoseconds: 150_000_000)
        layout()
    }

    private func close() {
        if let window {
            window.isHidden = true
            window.rootViewController = nil
        }
        window = nil
        if let offscreen {
            offscreen.beginAppearanceTransition(false, animated: false)
            offscreen.endAppearanceTransition()
        }
        offscreen = nil
    }

    private struct Timeout: Error { let what: String }

    private func until(_ what: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(what)")
                throw Timeout(what: what)
            }
            layout()
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        layout()
    }
}
