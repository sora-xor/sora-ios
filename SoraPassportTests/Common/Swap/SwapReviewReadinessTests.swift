// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import SoraFoundation
@testable import SoraPassport
import XCTest

/// Why Review on the swap screen cannot be pressed yet: one reason at a time, the first that applies, said in
/// the app's language. The funds rule is the one Review has always used, now in one place.
final class SwapReviewReadinessTests: XCTestCase {
    func testImpactUsesRateDirectionAndAnOptionalReferenceFromTheSameResponse() throws {
        func decode(_ fields: String) throws -> SwapValues {
            try JSONDecoder().decode(SwapValues.self, from: Data(("{\"amount\":\"90\",\"route\":[]" + fields + "}").utf8))
        }
        XCTAssertEqual(try decode(",\"amountWithoutImpact\":\"100\"").priceImpactPercent(.desiredInput), -10)
        XCTAssertEqual(try decode(",\"amount_without_impact\":\"81\"").priceImpactPercent(.desiredOutput), -10)
        for fields in ["", ",\"amountWithoutImpact\":false", ",\"amountWithoutImpact\":\"0\"", ",\"amountWithoutImpact\":\"1e3\""] {
            let response = try decode(fields)
            XCTAssertNil(response.priceImpactPercent(.desiredInput))
            XCTAssertEqual(response.amount, "90")
        }
    }

    private var language: String?

    override func setUp() {
        super.setUp()
        language = LocalizationManager.shared.selectedLocalization
    }

    override func tearDown() {
        if let language { LocalizationManager.shared.selectedLocalization = language }
        super.tearDown()
    }

    private static let xor = WalletAssetId.xor.rawValue
    private static let val = WalletAssetId.val.rawValue
    private static let ceres = "0x008bcfd2387d3fc453333557eecb0efe59fcba128769b2feefdd306e98e66440"

    /// CERES sold for XOR, 0.2 of 0.468 held, the fee 0.0007 XOR paid from what the swap brings in.
    private func funds(direction: SwapVariant = .desiredInput, sold: Decimal = 0.2, received: Decimal = 0.36,
                       limit: Decimal = 0.358, fee: Decimal = 0.0007, sourceBalance: Decimal = 0.468,
                       targetBalance: Decimal = 0.899, source: String = ceres, target: String = xor,
                       feeAssetBalance: Decimal? = 0.899) -> SwapFunds {
        SwapFunds(direction: direction, sold: sold, received: received, limit: limit, fee: fee,
                  sourceBalance: sourceBalance, targetBalance: targetBalance,
                  tokens: .init(sourceId: source, targetId: target, feeAssetId: Self.xor,
                                sourceIsFeeAsset: source == Self.xor, targetIsFeeAsset: target == Self.xor),
                  feeAssetBalance: feeAssetBalance)
    }

    private func facts(source: String = ceres, target: String = xor, unroutable: Bool = false,
                       entered: Decimal = 0.2, representable: Bool = true, quoteFailed: Bool = false,
                       hasQuote: Bool = true, funds: SwapFunds? = nil) -> SwapReviewBlocker.Facts {
        SwapReviewBlocker.Facts(sourceId: source, targetId: target, sourceSymbol: "CERES", feeSymbol: "XOR",
                                isUnroutable: unroutable, enteredAmount: entered,
                                isEnteredAmountRepresentable: representable, quoteFailed: quoteFailed,
                                hasQuote: hasQuote, funds: funds ?? self.funds())
    }

    // MARK: The funds

    func testFundsThatCoverTheSwapHaveNoShortfall() {
        XCTAssertNil(funds().shortfall)
    }

    /// Review 2026-11-27 (I-O): a balance that could not be read is unknown, not zero. Nothing is called
    /// insufficient on it; Review stays off and says the balance is unavailable.
    func testAnUnknownBalanceIsNotAnInsufficientOne() {
        var unknown = funds(sourceBalance: 0)
        unknown.sourceBalanceKnown = false
        XCTAssertEqual(unknown.shortfall, .sourceUnknown)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(hasQuote: false, funds: unknown)), .fetchingQuote,
                       "Before the quote: not \"insufficient\" for an amount typed against an unread balance")
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(funds: unknown)), .balanceUnavailable)
        XCTAssertTrue(SwapReviewBlocker.balanceUnavailable.isProblem)
        XCTAssertFalse(SwapReviewBlocker.balanceUnavailable.text.isEmpty)
        // The fee paid from the token bought, whose balance is unknown, the swap alone not covering it: unknown too.
        var feeFromTarget = funds(limit: 0.0006, targetBalance: 0)
        feeFromTarget.targetBalanceKnown = false
        XCTAssertEqual(feeFromTarget.shortfall, .feeAssetUnknown)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(funds: feeFromTarget)), .balanceUnavailable)
        // A balance that was read as nothing still is insufficient, at once.
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(hasQuote: false, funds: funds(sourceBalance: 0))),
                       .insufficientBalance(symbol: "CERES"))
    }

    func testSellingMoreThanIsHeldIsASourceShortfall() {
        XCTAssertEqual(funds(sold: 0.5).shortfall, .source)
    }

    func testAnUnknownFeeComesBeforeTheAmount() {
        XCTAssertEqual(funds(sold: 0, fee: 0).shortfall, .fee)
        XCTAssertEqual(funds(sold: 0).shortfall, .amount)
    }

    func testSellingTheFeeAssetLeavesRoomForTheFee() {
        let xorForVal = funds(sold: 0.899, sourceBalance: 0.899, source: Self.xor, target: Self.val)
        XCTAssertEqual(xorForVal.shortfall, .feeAsset)
        XCTAssertNil(funds(sold: 0.898, sourceBalance: 0.899, source: Self.xor, target: Self.val).shortfall)
    }

    func testBuyingTheFeeAssetPaysTheFeeFromTheLeastReceived() {
        // Nothing held of XOR: the least the swap brings in must cover the fee.
        XCTAssertNil(funds(limit: 0.001, targetBalance: 0).shortfall)
        XCTAssertEqual(funds(limit: 0.0006, targetBalance: 0).shortfall, .feeAsset)
        XCTAssertEqual(funds(limit: 0, targetBalance: 0).shortfall, .limit)
    }

    func testAPairWithoutTheFeeAssetNeedsTheFeeAssetHeld() {
        let valForCeres = funds(source: Self.val, target: Self.ceres, feeAssetBalance: 0.0001)
        XCTAssertEqual(valForCeres.shortfall, .feeAsset)
        // A fee-asset balance that could not be read is unknown, not too small (Codex review of the fixes, I-O).
        XCTAssertEqual(funds(source: Self.val, target: Self.ceres, feeAssetBalance: nil).shortfall, .feeAssetUnknown)
        XCTAssertNil(funds(source: Self.val, target: Self.ceres, feeAssetBalance: 0.0007).shortfall)
    }

    func testAFixedOutputSpendsUpToItsLimit() {
        // Receiving a fixed amount may take up to the limit of what is sold, and that is what must be held.
        XCTAssertNil(funds(direction: .desiredOutput, sold: 0.2, limit: 0.4).shortfall)
        XCTAssertEqual(funds(direction: .desiredOutput, sold: 0.2, limit: 0.5).shortfall, .source)
        XCTAssertEqual(funds(direction: .desiredOutput, sold: 0.2, limit: 0).shortfall, .limit)
    }

    func testUnknownTokensAreAShortfall() {
        var unknown = funds()
        unknown.tokens = nil
        XCTAssertEqual(unknown.shortfall, .tokens)
    }

    // MARK: The reason under Review

    func testReadyHasNoReason() {
        XCTAssertNil(SwapReviewBlocker.blocker(for: facts()))
    }

    func testEachReasonInTheOrderItApplies() {
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(target: "", entered: 0, hasQuote: false)), .chooseToken)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(target: Self.ceres, entered: 0)), .sameToken)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(unroutable: true, entered: 0)), .noRoute)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(entered: 0, hasQuote: false)), .enterAmount)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(representable: false, hasQuote: false)), .amountTooSmall)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(quoteFailed: true, hasQuote: false)), .noLiquidity)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(hasQuote: false)), .fetchingQuote)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(funds: funds(sold: 0.5))),
                       .insufficientBalance(symbol: "CERES"))
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(funds: funds(fee: 0))), .feeUnavailable)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(funds: funds(limit: 0, targetBalance: 0))),
                       .amountTooSmall)
        let noFeeAsset = funds(source: Self.val, target: Self.ceres, feeAssetBalance: 0)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(source: Self.val, target: Self.ceres, funds: noFeeAsset)),
                       .insufficientFeeBalance(symbol: "XOR"))
    }

    func testALimitThatRoundsToNothingIsTooSmallEvenWithFunds() {
        // XOR sold for VAL: the fee comes from XOR, the funds are fine, but the least received is nothing.
        let xorForVal = funds(sold: 0.2, limit: 0, sourceBalance: 0.899, source: Self.xor, target: Self.val)
        XCTAssertNil(xorForVal.shortfall)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(source: Self.xor, target: Self.val, funds: xorForVal)),
                       .amountTooSmall)
    }

    func testMoreThanIsHeldIsSaidBeforeAnyQuote() {
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(hasQuote: false, funds: funds(sold: 0.5))),
                       .insufficientBalance(symbol: "CERES"))
        // Receiving a fixed amount: what it costs is not known until the quote is in.
        let fixedOutput = funds(direction: .desiredOutput, sold: 0.5, limit: 0)
        XCTAssertEqual(SwapReviewBlocker.blocker(for: facts(hasQuote: false, funds: fixedOutput)), .fetchingQuote)
    }

    func testOnlyAQuoteOnItsWayIsWaiting() {
        let all: [SwapReviewBlocker] = [.chooseToken, .sameToken, .noRoute, .enterAmount, .amountTooSmall,
                                        .noLiquidity, .fetchingQuote, .feeUnavailable,
                                        .insufficientBalance(symbol: "CERES"), .insufficientFeeBalance(symbol: "XOR")]
        XCTAssertEqual(all.filter(\.isWaiting), [.fetchingQuote])
        XCTAssertEqual(all.filter { !$0.isProblem }, [.chooseToken, .enterAmount, .fetchingQuote])
    }

    func testTheReasonsAreSaidInJapanese() {
        LocalizationManager.shared.selectedLocalization = "ja"
        XCTAssertEqual(SwapReviewBlocker.enterAmount.text, "金額を入力")
        XCTAssertEqual(SwapReviewBlocker.insufficientBalance(symbol: "CERES").text, "CERES 残高不足")
        XCTAssertEqual(SwapReviewBlocker.noLiquidity.text, "このペアのプールはありません")
        XCTAssertEqual(SwapReviewBlocker.chooseToken.text, "トークンの選択")
        XCTAssertEqual(SwapReviewBlocker.sameToken.text, "異なるトークンを2つ選んでください")
        XCTAssertEqual(SwapReviewBlocker.amountTooSmall.text, "金額が小さすぎます")
        XCTAssertEqual(SwapReviewBlocker.fetchingQuote.text, "見積もりを取得中…")
        XCTAssertEqual(SwapReviewBlocker.feeUnavailable.text, "ネットワーク手数料を取得できません")
        XCTAssertEqual(SwapReviewBlocker.insufficientFeeBalance(symbol: "XOR").text,
                       "ネットワーク手数料のための資金が不足しています (XOR)")
    }

    /// The words the swap screen brought with it are in each of the 28 languages the app ships in, not English
    /// standing in for them, and the two cards are titled with what each amount is, in a word or two.
    func testTheSwapScreensWordsAreInEveryShippedLanguage() throws {
        let words = ["Switch", "Switch the token you pay with the token you receive", "Use the whole balance",
                     "Choose two different tokens", "Amount too small", "Getting a quote…", "Network fee unavailable"]
        let known = ["ar", "az", "ca", "cs", "de-DE", "en", "es", "fa", "fi-FI", "fr", "he", "hi-IN", "hu", "id", "it-IT", "ja",
                     "ms-MY", "nl", "no", "pl", "pt", "ru", "sl", "sr", "tr", "vi", "zh-Hans", "zh-Hant-TW"]
        XCTAssertEqual(known.count, 28)
        // And any language the app bundle ships besides them. Old Akkadian is an in-app catalog that falls back to
        // English on purpose (Middle Egyptian is not an .lproj at all).
        let partial: Set<String> = ["Base", "akk"]
        let shipped = Set(known).union(Bundle.main.localizations.filter { !partial.contains($0) }).sorted()
        let english = try XCTUnwrap(R.languageBundle("en", in: .main))
        for language in shipped {
            let bundle = try XCTUnwrap(R.languageBundle(language, in: .main), language)
            for word in words {
                let text = bundle.localizedString(forKey: word, value: "\u{0}", table: "Localizable")
                XCTAssertNotEqual(text, "\u{0}", "\(language) has no \"\(word)\"")
                XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty, "\(language): \(word)")
                XCTAssertFalse(text.contains("\n"), "\(language): \(word)")
                if language != "en" { XCTAssertNotEqual(text, word, "\(language) says \"\(word)\" in English") }
            }
            for title in ["swap.want.from", "swap.want.to"] {
                let text = bundle.localizedString(forKey: title, value: "\u{0}", table: "Localizable")
                XCTAssertNotEqual(text, "\u{0}", "\(language) has no \(title)")
                XCTAssertFalse(text.trimmingCharacters(in: .whitespaces).isEmpty, "\(language): \(title) is empty")
                XCTAssertFalse(text.contains("\n"), "\(language): \(title)")
                XCTAssertLessThanOrEqual(text.count, 16, "\(language): \"\(text)\" is a card's title, beside its balance")
                if language != "en" {
                    XCTAssertNotEqual(text, english.localizedString(forKey: title, value: nil, table: "Localizable"),
                                      "\(language) titles a card in English")
                }
            }
        }
    }

    func testEveryReasonHasWordsInEveryLanguage() {
        let all: [SwapReviewBlocker] = [.chooseToken, .sameToken, .noRoute, .enterAmount, .amountTooSmall,
                                        .noLiquidity, .fetchingQuote, .feeUnavailable,
                                        .insufficientBalance(symbol: "CERES"), .insufficientFeeBalance(symbol: "XOR")]
        for language in ["en", "ja", "ru", "de-DE", "zh-Hans"] {
            LocalizationManager.shared.selectedLocalization = language
            for reason in all {
                XCTAssertFalse(reason.text.trimmingCharacters(in: .whitespaces).isEmpty, "\(reason) in \(language)")
                XCTAssertFalse(reason.text.contains("\n"), "\(reason) in \(language) is one line of words")
            }
        }
    }
}
