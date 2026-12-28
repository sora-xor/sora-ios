// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import NexusTransferCodec
import SoraFoundation
import SoraKeystore
import UIKit
import XCTest

@testable import SoraPassport

@MainActor
final class TairaFaucetScreenTests: XCTestCase {
  private var previousWindow: UIWindow?
  private var previousLanguage = "en"
  private var window: UIWindow!
  private var navigation: UINavigationController!
  private var previousAccount: AccountItem?
  private var oldNexus = false
  private var oldTaira = false
  private var oldAnimations = true
  private var reader: FaucetScreenReader!
  private var selected: AccountItem!
  private var faucet: FaucetScreenService!

  override func setUp() {
    super.setUp()
    previousLanguage = LocalizationManager.shared.selectedLocalization
    LocalizationManager.shared.selectedLocalization = "en"
    previousAccount = SelectedWalletSettings.shared.currentAccount
    oldNexus = SettingsManager.shared.nexusEnabled
    oldTaira = SettingsManager.shared.isTairaEnabled
    oldAnimations = UIView.areAnimationsEnabled
    UIView.setAnimationsEnabled(false)
    SettingsManager.shared.nexusEnabled = true
    SettingsManager.shared.isTairaEnabled = true
    selected = AccountItem(
      address: "network-screen-fixture", cryptoType: .sr25519, networkType: 69,
      username: "Network screen fixture", publicKeyData: Data(repeating: 1, count: 32),
      settings: AccountSettings(visibleAssetIds: [], orderedAssetIds: []), order: 0,
      isSelected: true)
    SelectedWalletSettings.shared.commitInternalValue(selected)
    reader = FaucetScreenReader()
    faucet = FaucetScreenService()
    navigation = UINavigationController(rootViewController: UIViewController())
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    previousWindow = scene?.windows.first { $0.isKeyWindow }
    window = scene.map(UIWindow.init(windowScene:)) ?? UIWindow(frame: UIScreen.main.bounds)
    window.frame = scene?.coordinateSpace.bounds ?? UIScreen.main.bounds
    window.rootViewController = navigation
    window.makeKeyAndVisible()
  }
  override func tearDown() {
    faucet.releaseAll()
    navigation.popToRootViewController(animated: false)
    window.isHidden = true
    window.rootViewController = nil
    window = nil
    navigation = nil
    SelectedWalletSettings.shared.commitInternalValue(previousAccount)
    SettingsManager.shared.nexusEnabled = oldNexus
    SettingsManager.shared.isTairaEnabled = oldTaira
    UIView.setAnimationsEnabled(oldAnimations)
    previousWindow?.makeKeyAndVisible()
    LocalizationManager.shared.selectedLocalization = previousLanguage
    super.tearDown()
  }
  private func account(_ configuration: NexusNetworkConfiguration) throws -> NetworkAccount {
    NetworkAccount(
      walletId: selected.address, networkId: configuration.networkId, derivationVersion: 1,
      publicKey: Data(repeating: 3, count: 32),
      address: try IrohaAddressCodec.encode(
        publicKeyHex: String(repeating: "03", count: 32),
        chainDiscriminant: configuration.i105Discriminant))
  }
  private func openRaw(_ configuration: NexusNetworkConfiguration? = nil) throws
    -> NexusNetworkDetailViewController
  {
    let configuration = try configuration ?? XCTUnwrap(NexusNetworkConfiguration.taira)
    let account = try account(configuration)
    reader.account = account.address
    let controller = NexusNetworkDetailViewController(
      account: account, configuration: configuration,
      coordinator: nil, readClient: reader,
      mutationUnavailableReason: "Fixture journal unavailable", faucetService: faucet)
    navigation.pushViewController(controller, animated: false)
    controller.loadViewIfNeeded()
    window.layoutIfNeeded()
    return controller
  }
  private func waitUntil(
    _ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async {
    for _ in 0..<600 {
      if condition() { return }
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
    XCTFail("Fixture screen did not settle", file: file, line: line)
  }
  private func views<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
  }

  private func open() async throws -> NexusNetworkDetailViewController {
    let screen = try openRaw()
    await waitUntil { self.faucet.pendingReads > 0 }
    // hasPending returns synchronously in this fixture; allow the UI task's defer to complete.
    await Task.yield()
    return screen
  }
  /// The faucet action of the balance card, as the card shows it.
  private struct FaucetAction {
    let state: NexusFaucetState
    var title: String { state.title }
    var isEnabled: Bool { state.enabled && !state.busy }
    var busy: Bool { state.busy }
  }
  private struct FaucetStatus {
    let text: String?
  }
  private func button(_ screen: NexusNetworkDetailViewController) throws -> FaucetAction {
    FaucetAction(state: try XCTUnwrap(screen.balanceItem?.faucet))
  }
  private func status(_ screen: NexusNetworkDetailViewController) throws -> FaucetStatus {
    FaucetStatus(text: try XCTUnwrap(screen.balanceItem?.faucet).message)
  }
  private func tap(_ screen: NexusNetworkDetailViewController) throws {
    try XCTUnwrap(screen.balanceItem?.actionHandler)(.faucet)
  }
  private func settled(_ screen: NexusNetworkDetailViewController) async throws {
    await waitUntil {
      self.faucet.requests > 0 && screen.balanceItem?.faucet?.busy == false
    }
  }

  func testInitialScreenUsesPublicReceiveAccountForPendingLookup() async throws {
    let screen = try await open()
    XCTAssertEqual(faucet.pendingAccounts, [reader.account])
    XCTAssertEqual(try status(screen).text, WalletUX.text("Free XOR for testing on Taira."))
    XCTAssertEqual(try button(screen).title, "Get test XOR")
  }
  func testSavedPendingRequestOffersStatusCheck() async throws {
    faucet.pending = true
    let screen = try await open()
    XCTAssertEqual(try button(screen).title, "Check faucet request")
    XCTAssertTrue(try status(screen).text?.contains("still processing") == true)
  }
  func testUnreadableSavedRequestDisablesNewClaim() async throws {
    faucet.pendingFailure = true
    let screen = try await open()
    await waitUntil { (try? self.button(screen).isEnabled) == false }
    XCTAssertTrue(try status(screen).text?.contains("could not be read") == true)
    XCTAssertEqual(faucet.requests, 0)
  }
  func testAppliedClaimShowsExactAmountAndReloadsBalance() async throws {
    let screen = try await open()
    await waitUntil { self.reader.balanceReads == 1 }
    try tap(screen)
    try await settled(screen)
    XCTAssertEqual(try status(screen).text, "Received 25000 test XOR.")
    await waitUntil { self.reader.balanceReads == 2 }
    XCTAssertEqual(faucet.requestedAccounts.map(\.address), [reader.account])
    XCTAssertEqual(faucet.requestedNetworks, [.taira])
  }
  func testRejectedClaimOffersNewAttemptWithoutReloadingBalance() async throws {
    faucet.resultKind = "Rejected"
    let screen = try await open()
    await waitUntil { self.reader.balanceReads == 1 }
    try tap(screen)
    try await settled(screen)
    XCTAssertTrue(try status(screen).text?.contains("not completed") == true)
    XCTAssertEqual(try button(screen).title, "Get test XOR")
    XCTAssertEqual(reader.balanceReads, 1)
  }
  func testAClaimThatNeverEnteredABlockOffersANewOne() async throws {
    faucet.pending = true
    faucet.resultKind = "Expired"
    let screen = try await open()
    XCTAssertEqual(try button(screen).title, "Check faucet request")
    try tap(screen)
    await waitUntil { self.faucet.completedRequests == 1 && screen.balanceItem?.faucet?.busy == false }
    XCTAssertEqual(try button(screen).title, "Get test XOR")
    XCTAssertEqual(try status(screen).text, "The faucet request was not completed. Please try again.")
  }
  func testPendingClaimOffersReadOnlyStatusCheck() async throws {
    faucet.resultKind = "Queued"
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    XCTAssertEqual(try button(screen).title, "Check faucet request")
    XCTAssertTrue(try status(screen).text?.contains("still processing") == true)
  }
  func testSuccessfulCheckClearsPreviouslyPendingButtonTitle() async throws {
    faucet.pending = true
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    XCTAssertEqual(try button(screen).title, "Get test XOR")
    XCTAssertEqual(try status(screen).text, "Received 25000 test XOR.")
  }
  func testPreparingProgressIsVisibleWhileClaimIsBusy() async throws {
    try await assertProgress(.preparing, "Preparing your test XOR…")
  }
  func testSubmittingProgressIsVisibleWhileClaimIsBusy() async throws {
    try await assertProgress(.submitting, "Requesting test XOR…")
  }
  func testCheckingProgressIsVisibleWhileClaimIsBusy() async throws {
    try await assertProgress(.checking, "Checking your faucet request…")
  }
  private func assertProgress(_ phase: TairaFaucetService.Phase, _ text: String) async throws {
    faucet.phase = phase
    faucet.holdRequest = true
    let screen = try await open()
    try tap(screen)
    await waitUntil { (try? self.status(screen).text)?.hasPrefix(text) == true }
    XCTAssertFalse(try button(screen).isEnabled)
    XCTAssertTrue(try button(screen).busy)
    faucet.releaseAll()
    try await settled(screen)
  }
  private func clock(_ time: String) -> String {
    "Preparing your test XOR… \(time)\nThis can take a few minutes."
  }
  func testClockChangesOnlyTheStatusText() async throws {
    faucet.holdRequest = true
    let screen = try await open()
    try tap(screen)
    await waitUntil { self.faucet.requests == 1 }
    window.layoutIfNeeded()
    // The card that was replaced when the claim began can still be fading out, so ask the table.
    let table = try XCTUnwrap(views(UITableView.self, in: screen.view).first)
    let label = try XCTUnwrap(table.visibleCells.compactMap { $0 as? NexusBalanceCell }.first?.faucetStatusLabel)
    // Replacing the card would fade the whole page once a second.
    let card = try XCTUnwrap(screen.balanceItem)
    for (seconds, time) in [(3, "0:03"), (59, "0:59"), (83, "1:23"), (754, "12:34"), (3600, "60:00")] {
      screen.showFaucetClock(seconds: seconds)
      XCTAssertTrue(screen.balanceItem === card)
      XCTAssertEqual(try status(screen).text, clock(time))
      XCTAssertEqual(label.sora.text, clock(time))
      XCTAssertFalse(label.isHidden)
      XCTAssertTrue(try button(screen).busy)
      XCTAssertFalse(try button(screen).isEnabled)
    }
    faucet.releaseAll()
    try await settled(screen)
  }
  func testClockStartsByItselfWhilePreparingAndStopsWithThePhase() async throws {
    faucet.holdRequest = true
    faucet.nextPhase = .submitting
    let screen = try await open()
    try tap(screen)
    // Real time: the clock appears after a few seconds.
    var waited = 0
    while (try? status(screen).text)?.contains("\n") != true, waited < 600 {
      waited += 1
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    let shown = try XCTUnwrap(status(screen).text)
    XCTAssertTrue(shown.hasPrefix("Preparing your test XOR… "), shown)
    XCTAssertTrue(shown.hasSuffix("\nThis can take a few minutes."), shown)
    XCTAssertTrue(try button(screen).busy)
    await waitUntil { self.faucet.isRequestHeld }
    faucet.releaseAll(keepingNextHold: true)
    await waitUntil { (try? self.status(screen).text) == "Requesting test XOR…" }
    // A tick that came after the phase changed would overwrite this text.
    try await Task.sleep(nanoseconds: 2_500_000_000)
    XCTAssertEqual(try status(screen).text, "Requesting test XOR…")
    faucet.releaseAll()
    try await settled(screen)
    XCTAssertEqual(try status(screen).text, "Received 25000 test XOR.")
  }
  func testNoClockWhenAClaimEndsWhilePreparing() async throws {
    faucet.failure = TairaFaucetClient.Failure.resourceLimit
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    let failed = try status(screen).text
    try await Task.sleep(nanoseconds: 4_500_000_000)
    XCTAssertEqual(try status(screen).text, failed)
  }
  /// One flag for the whole app. It clears a moment after the clock is told to stop, hence the waits.
  private var screenStaysOn: Bool { UIApplication.shared.isIdleTimerDisabled }
  func testScreenStaysOnWhilePreparingAndNotForTheStepsAfterIt() async throws {
    faucet.holdRequest = true
    faucet.nextPhase = .submitting
    let screen = try await open()
    XCTAssertFalse(screenStaysOn)
    try tap(screen)
    await waitUntil { self.screenStaysOn && self.faucet.isRequestHeld }
    try await Task.sleep(nanoseconds: 2_500_000_000)
    XCTAssertTrue(screenStaysOn)
    faucet.releaseAll(keepingNextHold: true)
    await waitUntil { (try? self.status(screen).text) == "Requesting test XOR…" }
    await waitUntil { !self.screenStaysOn }
    // A tick that came after the phase changed would turn it back on.
    try await Task.sleep(nanoseconds: 1_500_000_000)
    XCTAssertFalse(screenStaysOn)
    faucet.releaseAll()
    try await settled(screen)
    XCTAssertEqual(try status(screen).text, "Received 25000 test XOR.")
    XCTAssertFalse(screenStaysOn)
  }
  func testScreenCanSleepAgainHoweverAClaimEndsWhilePreparing() async throws {
    let failures: [Error] = [
      TairaFaucetClient.Failure.resourceLimit, URLError(.notConnectedToInternet),
      TairaFaucetClient.Failure.rejectedHTTP(400),
      TairaFaucetClient.Failure.rateLimited(retryAfterSeconds: 60),
    ]
    faucet.holdRequest = true
    let screen = try await open()
    for (index, failure) in failures.enumerated() {
      faucet.failure = failure
      try tap(screen)
      // Progress can update the screen before the fixture installs its continuation.
      await waitUntil { self.screenStaysOn && self.faucet.isRequestHeld }
      faucet.releaseAll(keepingNextHold: true)
      await waitUntil {
        self.faucet.completedRequests == index + 1 && screen.balanceItem?.faucet?.busy == false
      }
      await waitUntil { !self.screenStaysOn }
    }
  }
  func testClosingThePageLetsTheScreenSleepEvenIfTheRequestIsSlowToStop() async throws {
    faucet.holdRequest = true
    let screen = try await open()
    try tap(screen)
    await waitUntil { self.screenStaysOn }
    navigation.popViewController(animated: false)
    // The held request does not answer to cancelling, so the claim has not ended here.
    await waitUntil { !self.screenStaysOn }
    try await Task.sleep(nanoseconds: 1_500_000_000)
    XCTAssertFalse(screenStaysOn)
    XCTAssertEqual(faucet.completedRequests, 0)
    faucet.releaseAll()
    await waitUntil { self.faucet.completedRequests == 1 }
    XCTAssertFalse(screenStaysOn)
    withExtendedLifetime(screen) {}
  }
  func testWalletChangeWhilePreparingLetsTheScreenSleep() async throws {
    faucet.holdRequest = true
    let screen = try await open()
    try tap(screen)
    await waitUntil { self.screenStaysOn }
    SelectedWalletSettings.shared.commitInternalValue(nil)
    screen.refreshControl.sendActions(for: .valueChanged)
    await waitUntil { !self.screenStaysOn }
    XCTAssertEqual(faucet.completedRequests, 0)
    faucet.releaseAll()
    await waitUntil { self.faucet.completedRequests == 1 }
    XCTAssertFalse(screenStaysOn)
  }
  func testScreenStaysOnEvenIfSomethingClearsTheFlagMeanwhile() async throws {
    faucet.holdRequest = true
    let screen = try await open()
    try tap(screen)
    await waitUntil { self.screenStaysOn }
    UIApplication.shared.isIdleTimerDisabled = false
    await waitUntil { self.screenStaysOn }
    faucet.releaseAll()
    try await settled(screen)
    await waitUntil { !self.screenStaysOn }
  }
  func testSolveThatRanOutSaysSoInsteadOfBlamingTheConnection() async throws {
    faucet.failure = TairaFaucetClient.Failure.resourceLimit
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    XCTAssertEqual(try status(screen).text, "Your test XOR could not be prepared on this device. Please try again later.")
    XCTAssertEqual(try button(screen).title, "Get test XOR")
    XCTAssertTrue(try button(screen).isEnabled)
  }
  func testRefusedRequestDoesNotBlameTheConnection() async throws {
    faucet.failure = TairaFaucetClient.Failure.rejectedHTTP(400)
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    XCTAssertEqual(try status(screen).text, "The faucet request was not completed. Please try again.")
    XCTAssertEqual(try button(screen).title, "Get test XOR")
  }
  func testSolveMessagesFollowTheLanguageOrFallBackToEnglish() {
    let progress = "Preparing your test XOR… %@\nThis can take a few minutes."
    let failure = "Your test XOR could not be prepared on this device. Please try again later."
    XCTAssertEqual(WalletUX.text(progress, language: "ja"), "テスト用XORを準備しています… %@\n数分かかることがあります。")
    XCTAssertEqual(WalletUX.text(failure, language: "de-DE"), "Dein Test-XOR konnte auf diesem Gerät nicht vorbereitet werden. Bitte versuche es später noch einmal.")
    for language in ["akk", "egy-Egyp"] {
      XCTAssertEqual(WalletUX.text(progress, language: language), progress)
      XCTAssertEqual(WalletUX.text(failure, language: language), failure)
    }
  }
  func testRepeatedTapWhileRequestIsHeldStartsOnlyOneClaim() async throws {
    faucet.holdRequest = true
    let screen = try await open()
    try tap(screen)
    await waitUntil { self.faucet.requests == 1 }
    try tap(screen)
    await Task.yield()
    XCTAssertEqual(faucet.requests, 1)
    faucet.releaseAll()
    try await settled(screen)
  }
  func testOfflineFailureWithoutPendingRequestOffersRetry() async throws {
    faucet.failure = URLError(.notConnectedToInternet)
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    XCTAssertTrue(try status(screen).text?.contains("Check your connection") == true)
    XCTAssertEqual(try button(screen).title, "Get test XOR")
  }
  func testOfflineFailureWithPendingRequestPreservesCheckAction() async throws {
    faucet.failure = URLError(.networkConnectionLost)
    faucet.pending = true
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    XCTAssertTrue(try status(screen).text?.contains("still processing") == true)
    XCTAssertEqual(try button(screen).title, "Check faucet request")
  }
  func testUnreadablePendingAfterRequestFailureDoesNotOfferDuplicateClaim() async throws {
    faucet.failure = URLError(.networkConnectionLost)
    let screen = try await open()
    faucet.pendingFailure = true
    try tap(screen)
    try await settled(screen)
    XCTAssertEqual(try button(screen).title, "Check faucet request")
  }
  func testRateLimitUsesServerCooldownAndDoesNotRepeatClaim() async throws {
    try await assertCooldown(120, minimum: 118, maximum: 120)
  }
  func testMissingRateLimitUsesOneMinuteCooldown() async throws {
    try await assertCooldown(nil, minimum: 58, maximum: 60)
  }
  func testExcessiveRateLimitIsCappedAtOneDay() async throws {
    try await assertCooldown(999999, minimum: 86398, maximum: 86400)
  }
  func testNegativeRateLimitIsBoundedAboveZero() async throws {
    try await assertCooldown(-10, minimum: 1, maximum: 1)
  }
  private func assertCooldown(_ seconds: TimeInterval?, minimum: Int, maximum: Int) async throws {
    faucet.failure = TairaFaucetClient.Failure.rateLimited(retryAfterSeconds: seconds)
    let screen = try await open()
    try tap(screen)
    try await settled(screen)
    XCTAssertTrue(try status(screen).text?.contains("limit has been reached") == true)
    try tap(screen)
    let text = try XCTUnwrap(status(screen).text)
    let value = try XCTUnwrap(text.split(separator: " ").compactMap { Int($0) }.first)
    XCTAssertTrue((minimum...maximum).contains(value), text)
    XCTAssertEqual(faucet.requests, 1)
    XCTAssertTrue(try button(screen).isEnabled)
  }
  func testWalletChangeBeforeTapPreventsAnyFaucetCall() async throws {
    let screen = try await open()
    SelectedWalletSettings.shared.commitInternalValue(nil)
    try tap(screen)
    XCTAssertEqual(faucet.requests, 0)
    XCTAssertFalse(try button(screen).isEnabled)
  }
  func testDisabledNetworkBeforeTapPreventsAnyFaucetCall() async throws {
    let screen = try await open()
    SettingsManager.shared.isTairaEnabled = false
    try tap(screen)
    XCTAssertEqual(faucet.requests, 0)
    XCTAssertFalse(try button(screen).isEnabled)
  }
  func testWalletChangeDuringClaimCannotReenableStaleButton() async throws {
    faucet.holdRequest = true
    let screen = try await open()
    try tap(screen)
    await waitUntil { self.faucet.requests == 1 }
    SelectedWalletSettings.shared.commitInternalValue(nil)
    faucet.releaseAll()
    await waitUntil { self.faucet.completedRequests == 1 }
    for _ in 0..<5 { await Task.yield() }
    XCTAssertFalse(try button(screen).isEnabled)
    XCTAssertNotEqual(try status(screen).text, "Received 25000 test XOR.")
  }
  func testWalletChangeDuringErrorPendingLookupIgnoresLateMessage() async throws {
    faucet.failure = URLError(.networkConnectionLost)
    let screen = try await open()
    faucet.holdPending = true
    try tap(screen)
    await waitUntil { self.faucet.pendingReads == 2 }
    let oldText = try status(screen).text
    SelectedWalletSettings.shared.commitInternalValue(nil)
    faucet.releaseAll()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(try status(screen).text, oldText)
    XCTAssertFalse(try button(screen).isEnabled)
  }
}

@MainActor
private final class FaucetScreenService: TairaFaucetServing {
  var pending = false
  var pendingFailure = false
  var holdPending = false
  var holdRequest = false
  var resultKind = "Applied"
  var failure: Error?
  var phase: TairaFaucetService.Phase = .preparing
  var nextPhase: TairaFaucetService.Phase?
  private(set) var pendingReads = 0
  private(set) var pendingAccounts: [String] = []
  private(set) var requestedAccounts: [NetworkAccount] = []
  private(set) var requestedNetworks: [NetworkId] = []
  private(set) var requests = 0
  private(set) var completedRequests = 0
  private var requestWaiter: CheckedContinuation<Void, Never>?
  var isRequestHeld: Bool { requestWaiter != nil }
  private var pendingWaiter: CheckedContinuation<Void, Never>?
  func releaseAll(keepingNextHold: Bool = false) {
    holdPending = false
    holdRequest = keepingNextHold
    requestWaiter?.resume()
    requestWaiter = nil
    pendingWaiter?.resume()
    pendingWaiter = nil
  }
  func hasPending(account: String) async throws -> Bool {
    pendingReads += 1
    pendingAccounts.append(account)
    if holdPending { await withCheckedContinuation { pendingWaiter = $0 } }
    if pendingFailure { throw TairaFaucetService.Failure.unreadableRequest }
    return pending
  }
  func request(
    account: NetworkAccount, configuration: NexusNetworkConfiguration,
    contextIsCurrent: @escaping @Sendable () async -> Bool,
    progress: @escaping @Sendable (TairaFaucetService.Phase) async -> Void
  ) async throws -> TairaFaucetClient.Outcome {
    requests += 1
    requestedAccounts.append(account)
    requestedNetworks.append(configuration.networkId)
    defer { completedRequests += 1 }
    guard await contextIsCurrent() else { throw TairaFaucetService.Failure.wrongAccount }
    await progress(phase)
    if holdRequest { await withCheckedContinuation { requestWaiter = $0 } }
    if let nextPhase {
      await progress(nextPhase)
      if holdRequest { await withCheckedContinuation { requestWaiter = $0 } }
    }
    if let failure { throw failure }
    // Parse an independently specified wire response with the real codec; no signing or remote request.
    let hash = String(repeating: "ab", count: 32)
    let body = try JSONSerialization.data(withJSONObject: [
      "hash": hash, "scope": "global", "resolved_from": "state",
      "status": ["kind": resultKind, "block_height": 75],
    ])
    let client = TairaFaucetClient(
      scrypt: { _, _, _, _, _ in Data() }, transport: { _, _ in .init(data: body) })
    // An expired claim is given up only on repeated answers.
    let isExpired = resultKind == "Expired"
    return try await client.resume(
      transactionHash: hash, expiresAt: isExpired ? 0 : nil, timeout: isExpired ? 2.1 : 0)
  }
}

@MainActor
private final class FaucetScreenReader: NexusToriiReading {
  var account = ""
  var balanceFailure = false
  var historyFailures = 0
  var paged = false
  var repeatsSourceID = false
  private(set) var balanceReads = 0
  private(set) var historyCursors: [String?] = []
  func xorAssetDefinition(configuration: NexusNetworkConfiguration) async throws
    -> NexusAssetDefinition
  {
    if balanceFailure { throw NexusToriiError.invalidResponse }
    return NexusAssetDefinition(id: NexusAssetDefinitionIdentity.tairaXorDefinitionID)
  }
  func accountAssets(
    account: String, configuration: NexusNetworkConfiguration, asset: String, limit: Int,
    offset: Int
  ) async throws -> NexusAccountAssetList {
    balanceReads += 1
    let data = try JSONSerialization.data(withJSONObject: [
      "items": [
        [
          "account_id": account, "asset": asset,
          "asset_name": "xor", "asset_alias": "xor#universal", "quantity": "12.500000001",
          "scope": "global",
        ]
      ],
      "has_more": false, "count_mode": "exact", "total": 1,
    ])
    return try JSONDecoder().decode(NexusAccountAssetList.self, from: data)
  }
  func transferHistoryPage(
    account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String,
    cursor: String?
  ) async throws -> NexusCursorHistoryPage {
    historyCursors.append(cursor)
    if historyFailures > 0 {
      historyFailures -= 1
      throw NexusToriiError.invalidResponse
    }
    let first = NexusTransferHistoryItem(
      transactionHash: "first-transaction", timestampMilliseconds: 1_700_000_000_000,
      amount: try PIQuantity("1.25"), sender: account, receiver: "recipient")
    let second = NexusTransferHistoryItem(
      transactionHash: "second-transaction", timestampMilliseconds: 1_700_000_100_000,
      amount: try PIQuantity("2.5"), sender: "sender", receiver: account)
    if !paged {
      return NexusCursorHistoryPage(
        items: [first, second], sourceItemIDs: ["first", "second"], nextCursor: nil)
    }
    if cursor == nil {
      return NexusCursorHistoryPage(
        items: [first], sourceItemIDs: ["first"], nextCursor: "next-page")
    }
    return NexusCursorHistoryPage(
      items: [second], sourceItemIDs: [repeatsSourceID ? "first" : "second"], nextCursor: nil)
  }
  func status(hash: String, configuration: NexusNetworkConfiguration) async throws
    -> NexusPipelineStatus
  { throw NexusToriiError.invalidResponse }
  func hasAuthoritativeCommittedTransaction(
    account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String,
    transactionHash: String
  ) async throws -> Bool { false }
  func committedXorTransfers(
    account: String, configuration: NexusNetworkConfiguration, assetDefinitionID: String,
    transactionHash: String
  ) async throws -> [NexusTransferHistoryItem] { [] }
}
