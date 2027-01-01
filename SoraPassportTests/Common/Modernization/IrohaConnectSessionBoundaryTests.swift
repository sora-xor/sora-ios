// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import NexusTransferCodec
import SSFUtils
import XCTest

@testable import SoraPassport

@available(iOS 26, macOS 26, *)
final class IrohaConnectSessionBoundaryTests: XCTestCase {
  private func make(
    open: Bool = true, connected: Bool = false, metadata: IrohaConnectAppMetadata? = nil,
    permissions: IrohaConnectPermissions? = .init(
      methods: ["sign_raw"], events: [], resources: ["fixture.example"])
  ) throws -> ConnectBoundaryFixture {
    let f = try ConnectBoundaryFixture()
    if open { _ = try f.open(metadata: metadata, permissions: permissions) }
    if connected { try f.approve() }
    return f
  }
  private func errorCode(_ data: Data, _ f: ConnectBoundaryFixture) throws -> String {
    let payload = try f.outbound(data)
    guard case .signError(let code, _) = payload else {
      XCTFail("Expected encrypted error")
      return ""
    }
    return code
  }
  func testApprovalBeforeOpenClosesWithoutCallingSigner() throws {
    let f = try make(open: false)
    var n = 0
    XCTAssertThrowsError(
      try f.engine.approve(
        account: f.account,
        signer: { _ in
          n += 1
          return Data()
        }, now: f.now))
    XCTAssertEqual(n, 0)
    XCTAssertTrue(f.engine.isClosed)
  }
  func testWrongApprovalNetworkIsRejectedBeforeSigning() throws {
    let f = try make()
    let a = IrohaConnectWalletContext(
      walletId: "fixture", networkId: .sora2, accountId: f.account.accountId,
      publicKey: f.account.publicKey)
    XCTAssertThrowsError(
      try f.engine.approve(
        account: a,
        signer: { _ in
          XCTFail("No signature allowed")
          return Data()
        }, now: f.now))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testWrongApprovalPublicKeyLengthCannotSign() throws {
    let f = try make()
    let a = IrohaConnectWalletContext(
      walletId: "fixture", networkId: .taira, accountId: f.account.accountId, publicKey: Data([1]))
    XCTAssertThrowsError(
      try f.engine.approve(
        account: a,
        signer: { _ in
          XCTFail("No signature allowed")
          return Data()
        }, now: f.now))
  }
  func testInvalidApprovalSignatureDoesNotEstablishAccountOrKeys() throws {
    let f = try make()
    XCTAssertThrowsError(
      try f.engine.approve(
        account: f.account,
        signer: { _ in Data(repeating: 0, count: 64) }, now: f.now))
    XCTAssertNil(f.engine.approvedAccount)
    XCTAssertNil(f.engine.pendingRequest)
  }
  func testApprovalSignerFailureCanBeRetriedWithoutChangingAccount() throws {
    let f = try make()
    XCTAssertThrowsError(
      try f.engine.approve(
        account: f.account, signer: { _ in throw ConnectBoundaryError.offline }, now: f.now))
    try f.approve()
    XCTAssertEqual(f.engine.approvedAccount, f.account)
  }
  func testRejectBeforeOpenClosesWithoutProducingAnInvalidFrame() throws {
    let f = try make(open: false)
    XCTAssertNil(try f.engine.rejectPairing())
    XCTAssertTrue(f.engine.isClosed)
  }
  func testRejectingAPairingCreatesAReasonedControlFrameAndClearsState() throws {
    let f = try make()
    let bytes = try XCTUnwrap(f.engine.rejectPairing(reason: "No consent"))
    let frame = try IrohaConnectWire.decodeFrame(bytes)
    guard case .control(.reject(_, let id, let reason)) = frame.kind else {
      return XCTFail("Expected rejection")
    }
    XCTAssertEqual(id, "user_rejected")
    XCTAssertEqual(reason, "No consent")
    XCTAssertTrue(f.engine.isClosed)
    XCTAssertNil(f.engine.approvedAccount)
  }
  func testPairingRejectionBoundsAnOversizedReason() throws {
    let f = try make()
    let bytes = try XCTUnwrap(f.engine.rejectPairing(reason: String(repeating: "x", count: 600)))
    let frame = try IrohaConnectWire.decodeFrame(bytes)
    guard case .control(.reject(_, _, let reason)) = frame.kind else { return XCTFail() }
    XCTAssertEqual(reason.count, 512)
  }
  func testSecondOpenBeforeConsentClosesTheSession() throws {
    let f = try make()
    XCTAssertThrowsError(try f.open())
    XCTAssertTrue(f.engine.isClosed)
  }
  func testAnOpenFrameAfterConnectionCannotRenegotiatePermissions() throws {
    let f = try make(connected: true)
    XCTAssertThrowsError(try f.open())
    XCTAssertNil(f.engine.approvedAccount)
    XCTAssertTrue(f.engine.isClosed)
  }
  func testApprovalAtLifetimeBoundaryExpiresBeforeSigning() throws {
    let f = try make()
    XCTAssertThrowsError(
      try f.engine.approve(
        account: f.account,
        signer: { _ in
          XCTFail()
          return Data()
        }, now: f.now.addingTimeInterval(120))
    ) { XCTAssertEqual($0 as? IrohaConnectError, .expired) }
    XCTAssertTrue(f.engine.isClosed)
  }
  func testBackwardsClockBeforeOpenIsNotAccepted() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(try f.open(now: f.now.addingTimeInterval(-1)))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testLeadingWhitespaceInApplicationNameIsRejected() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(try f.open(metadata: .init(name: " Fixture", url: nil, iconHash: nil)))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testControlCharacterInApplicationNameIsRejected() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(try f.open(metadata: .init(name: "Fixture\napp", url: nil, iconHash: nil)))
  }
  func testOversizedApplicationNameIsRejected() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(
      try f.open(metadata: .init(name: String(repeating: "a", count: 129), url: nil, iconHash: nil))
    )
  }
  func testMetadataUrlCannotContainCredentials() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(
      try f.open(
        metadata: .init(name: "Fixture", url: "https://user:password@example.com", iconHash: nil)))
  }
  func testMetadataUrlCannotContainAFragment() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(
      try f.open(
        metadata: .init(name: "Fixture", url: "https://example.com/#hidden", iconHash: nil)))
  }
  func testMetadataRequiresHttps() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(
      try f.open(metadata: .init(name: "Fixture", url: "http://example.com", iconHash: nil)))
  }
  func testMalformedIconHashIsRejected() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(
      try f.open(metadata: .init(name: "Fixture", url: nil, iconHash: "not-hex")))
  }
  func testCanonicalMetadataIsDeliveredForUserReviewUnchanged() throws {
    let f = try make(open: false)
    let m = IrohaConnectAppMetadata(
      name: "Fixture", url: "https://example.com", iconHash: String(repeating: "ab", count: 32))
    let r = try f.open(metadata: m)
    guard case .open(let actual, _) = r.event else { return XCTFail() }
    XCTAssertEqual(actual, m)
    XCTAssertTrue(r.outbound.isEmpty)
  }
  func testUnsupportedPermissionCannotReachTheConsentScreen() throws {
    let f = try make(open: false)
    XCTAssertThrowsError(
      try f.open(permissions: .init(methods: ["delete_wallet"], events: [], resources: nil)))
  }
  func testSecondSignatureRequestClosesAndErasesTheFirst() throws {
    let f = try make(connected: true)
    _ = try f.request()
    XCTAssertThrowsError(try f.request(sequence: 3))
    XCTAssertTrue(f.engine.isClosed)
    XCTAssertNil(f.engine.pendingRequest)
    XCTAssertNil(f.engine.approvedAccount)
  }
  func testDisplayCannotReplaceAnActiveSigningReview() throws {
    let f = try make(connected: true)
    _ = try f.request()
    XCTAssertThrowsError(try f.receive(.display(title: "replacement", body: "hidden"), sequence: 3))
    XCTAssertNil(f.engine.pendingRequest)
  }
  func testDisplayPayloadPreservesTitleAndBodyWithoutRequestingSignature() throws {
    let f = try make(connected: true)
    let r = try f.receive(.display(title: "Information", body: "Read only"))
    XCTAssertEqual(r.event, .display(title: "Information", body: "Read only"))
    XCTAssertNil(f.engine.pendingRequest)
    XCTAssertTrue(r.outbound.isEmpty)
  }
  func testDisplayTitleLimitIsMeasuredInUtf8Bytes() throws {
    let f = try make(connected: true)
    XCTAssertThrowsError(
      try f.receive(.display(title: String(repeating: "界", count: 171), body: "body")))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testDisplayBodyCannotExceedItsBound() throws {
    let f = try make(connected: true)
    XCTAssertThrowsError(
      try f.receive(.display(title: "Title", body: String(repeating: "x", count: 8193))))
  }
  func testAppCannotSendAWalletOnlySignatureResult() throws {
    let f = try make(connected: true)
    XCTAssertThrowsError(try f.receive(.signResult(signature: Data(repeating: 1, count: 64))))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testAppCannotSendAWalletOnlySignatureError() throws {
    let f = try make(connected: true)
    XCTAssertThrowsError(try f.receive(.signError(code: "error", message: "wrong direction")))
  }
  func testEncryptedAppCloseErasesTheApprovedIdentity() throws {
    let f = try make(connected: true)
    let r = try f.receive(.close(who: 0, code: 1000, reason: "App closed", retryable: false))
    XCTAssertEqual(r.event, .closed(reason: "App closed"))
    XCTAssertTrue(f.engine.isClosed)
    XCTAssertNil(f.engine.approvedAccount)
  }
  func testEncryptedAppRejectionClosesWithItsReason() throws {
    let f = try make(connected: true)
    let r = try f.receive(.reject(code: 4001, codeId: "cancel", reason: "App cancelled"))
    XCTAssertEqual(r.event, .closed(reason: "App cancelled"))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testDecliningSignatureReturnsEncryptedUserRejectionAndClearsRequest() throws {
    let f = try make(connected: true)
    _ = try f.request()
    let result = try f.engine.rejectPendingSignature(sequence: 2, now: f.now)
    XCTAssertEqual(result.outcome, .declined)
    XCTAssertEqual(try errorCode(result.frame, f), "USER_REJECTED")
    XCTAssertNil(f.engine.pendingRequestSequence)
    XCTAssertNil(f.engine.pendingRequest)
    XCTAssertFalse(f.engine.isClosed)
  }
  func testRejectingSignatureAtItsLifetimeBoundaryReturnsExpired() throws {
    let f = try make(connected: true)
    _ = try f.request()
    let result = try f.engine.rejectPendingSignature(sequence: 2, now: f.now.addingTimeInterval(120))
    XCTAssertEqual(result.outcome, .expired)
    XCTAssertEqual(try errorCode(result.frame, f), "REQUEST_EXPIRED")
    XCTAssertNil(f.engine.pendingRequestSequence)
    XCTAssertNil(f.engine.pendingRequest)
  }
  func testBackwardsRequestClockReturnsExpiredWithoutSigning() throws {
    let f = try make(connected: true)
    _ = try f.request()
    let b = try f.engine.approvePendingSignature(
      sequence: 2,
      account: f.account,
      signer: { _ in
        XCTFail()
        return Data()
      }, now: f.now.addingTimeInterval(-1))
    XCTAssertEqual(b.outcome, .expired)
    XCTAssertEqual(try errorCode(b.frame, f), "REQUEST_EXPIRED")
    XCTAssertNil(f.engine.pendingRequestSequence)
  }
  func testEarlierSequenceCannotApproveOrDeclineAnIdenticalNewRequest() throws {
    for approve in [true, false] {
      let f = try make(connected: true)
      _ = try f.request()
      let first = try XCTUnwrap(f.engine.pendingRequestSequence)
      XCTAssertEqual(first, 2)
      let request = try XCTUnwrap(f.engine.pendingRequest)
      let expired = try f.engine.rejectPendingSignature(sequence: first, now: f.now, timerFired: true)
      XCTAssertEqual(expired.outcome, .expired)
      XCTAssertEqual(try errorCode(expired.frame, f), "REQUEST_EXPIRED")
      _ = try f.request(sequence: 3)
      XCTAssertEqual(f.engine.pendingRequest, request)
      XCTAssertEqual(f.engine.pendingRequestSequence, 3)
      if approve {
        XCTAssertThrowsError(try f.engine.approvePendingSignature(
          sequence: first, account: f.account, signer: { _ in
            XCTFail("Stale approval reached the signer")
            return Data()
          }, now: f.now))
      } else {
        XCTAssertThrowsError(try f.engine.rejectPendingSignature(sequence: first, now: f.now))
      }
      XCTAssertTrue(f.engine.isClosed)
      XCTAssertNil(f.engine.pendingRequestSequence)
      XCTAssertNil(f.engine.pendingRequest)
    }
  }
  func testThrowingSignerConsumesConsentBeforeItsFirstInvocation() throws {
    let f = try make(connected: true)
    _ = try f.request()
    var calls = 0
    let sign: (Data) throws -> Data = { _ in
      calls += 1
      XCTAssertNil(f.engine.pendingRequestSequence)
      XCTAssertNil(f.engine.pendingRequest)
      throw ConnectBoundaryError.offline
    }
    XCTAssertThrowsError(try f.engine.approvePendingSignature(
      sequence: 2, account: f.account, registration: .init(publicKey: Data(repeating: 6, count: 32), generation: 1), signer: sign, now: f.now)) { error in
      XCTAssertTrue(error is ConnectBoundaryError)
    }
    XCTAssertThrowsError(try f.engine.approvePendingSignature(
      sequence: 2, account: f.account, registration: .init(publicKey: Data(repeating: 6, count: 32), generation: 1), signer: sign, now: f.now))
    XCTAssertEqual(calls, 1)
    XCTAssertTrue(f.engine.isClosed)
  }
  func testSignatureApprovalMustUseTheApprovedWalletIdentity() throws {
    let f = try make(connected: true)
    _ = try f.request()
    let a = IrohaConnectWalletContext(
      walletId: "other", networkId: .taira, accountId: f.account.accountId,
      publicKey: f.account.publicKey)
    XCTAssertThrowsError(
      try f.engine.approvePendingSignature(
        sequence: 2,
        account: a,
        signer: { _ in
          XCTFail()
          return Data()
        }, now: f.now))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testRejectWithoutPendingRequestFailsClosed() throws {
    let f = try make(connected: true)
    XCTAssertThrowsError(try f.engine.rejectPendingSignature(sequence: 2, now: f.now))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testInvalidSigningResultClosesAndErasesPendingConsent() throws {
    let f = try make(connected: true)
    _ = try f.request()
    XCTAssertThrowsError(
      try f.engine.approvePendingSignature(
        sequence: 2, account: f.account, registration: .init(publicKey: Data(repeating: 6, count: 32), generation: 1), signer: { _ in Data(repeating: 0, count: 64) }, now: f.now))
    XCTAssertTrue(f.engine.isClosed)
    XCTAssertNil(f.engine.pendingRequest)
  }
  func testTransportEnvelopeSequenceMustEqualItsOuterFrameSequence() throws {
    let f = try make(connected: true)
    XCTAssertThrowsError(try f.receive(.display(title: "Title", body: "Body"), innerSequence: 3))
    XCTAssertTrue(f.engine.isClosed)
  }
  func testClosingTwiceEmitsOnlyOneEncryptedClose() throws {
    let f = try make(connected: true)
    let b = try XCTUnwrap(f.engine.close(reason: "Done"))
    guard case .close(_, _, let reason, _) = try f.outbound(b) else { return XCTFail() }
    XCTAssertEqual(reason, "Done")
    XCTAssertNil(f.engine.close())
    XCTAssertNil(f.engine.approvedAccount)
  }
}
private enum ConnectBoundaryError: Error { case offline }
@available(iOS 26, macOS 26, *)
private final class ConnectBoundaryFixture {
  let now = Date(timeIntervalSince1970: 1_800_000_000), launch: IrohaConnectLaunch,
    engine: IrohaConnectSessionEngine, signingKey: Curve25519.Signing.PrivateKey,
    account: IrohaConnectWalletContext, app: MLKEM768.PrivateKey
  var keys: IrohaConnectDirectionKeys?
  init() throws {
    let network = try IrohaConnectNetworkLiteral(IrohaConnectLaunch.tairaNetworkId)
    app = try MLKEM768.PrivateKey.generate()
    let nonce = Data((0..<16).map(UInt8.init))
    let sid = try
      (Data("iroha-connect|sid|ml-kem-768|".utf8) + network.bytes + app.publicKey.rawRepresentation + nonce)
      .blake2b32()
    var u = URLComponents()
    u.scheme = "irohaconnect"
    u.host = "connect"
    u.queryItems = [
      URLQueryItem(name: "sid", value: sid.boundaryBase64),
      URLQueryItem(name: "network_id", value: network.literal),
      URLQueryItem(name: "app_pk", value: app.publicKey.rawRepresentation.boundaryBase64),
      URLQueryItem(name: "nonce", value: nonce.boundaryBase64),
      URLQueryItem(name: "node", value: TairaClient.origin.absoluteString),
      URLQueryItem(name: "v", value: "1"), URLQueryItem(name: "role", value: "wallet"),
      URLQueryItem(name: "token", value: Data(repeating: 0xa1, count: 32).boundaryBase64),
      URLQueryItem(name: "relay", value: Data(repeating: 0xb2, count: 32).boundaryBase64),
    ]
    launch = try IrohaConnectLaunch.parse(XCTUnwrap(u.url), receivedAt: now)
    engine = IrohaConnectSessionEngine(launch: launch)
    signingKey = try Curve25519.Signing.PrivateKey(
      rawRepresentation: Data(repeating: 0x42, count: 32))
    account = .init(
      walletId: "fixture-wallet", networkId: .taira, accountId: "fixture-account",
      publicKey: signingKey.publicKey.rawRepresentation)
  }
  deinit { keys?.wipe() }
  func open(
    metadata: IrohaConnectAppMetadata? = nil,
    permissions: IrohaConnectPermissions? = .init(
      methods: ["sign_raw"], events: [], resources: ["fixture.example"]), now: Date? = nil
  ) throws -> IrohaConnectSessionResult {
    try engine.receive(
      IrohaConnectWire.encodeOpenForTesting(
        sid: launch.sid, appPublicKey: app.publicKey.rawRepresentation, network: launch.network,
        metadata: metadata, permissions: permissions), now: now ?? self.now)
  }
  func approve() throws {
    let frame = try engine.approve(
      account: account,
      signer: { try self.signingKey.signature(for: $0) }, now: now)
    guard case let .control(.approve(ciphertext, _, _, _, _)) = try IrohaConnectWire.decodeFrame(frame).kind
    else { return XCTFail("Expected approval") }
    keys = IrohaConnectCrypto.directionKeys(sessionKey: try app.decapsulate(ciphertext), sid: launch.sid)
  }
  func request(sequence: UInt64 = 2) throws -> IrohaConnectSessionResult {
    try receive(
      .signRequest(.raw(domain: "fixture.example", bytes: Data("Public review message".utf8))),
      sequence: sequence)
  }
  func receive(
    _ payload: IrohaConnectEnvelopePayload, sequence: UInt64 = 2, innerSequence: UInt64? = nil
  ) throws -> IrohaConnectSessionResult {
    let e = try IrohaConnectWire.encodeEnvelope(
      sequence: innerSequence ?? sequence, payload: payload)
    let encrypted = try IrohaConnectCrypto.encrypt(
      envelope: e, key: XCTUnwrap(keys).appToWallet, sid: launch.sid, direction: 0,
      sequence: sequence)
    return try engine.receive(
      IrohaConnectWire.encodeCiphertext(
        sid: launch.sid, direction: 0, sequence: sequence, bytes: encrypted), now: now)
  }
  func outbound(_ bytes: Data) throws -> IrohaConnectEnvelopePayload {
    let frame = try IrohaConnectWire.decodeFrame(bytes)
    guard case .ciphertext(_, let ciphertext) = frame.kind else {
      throw ConnectBoundaryError.offline
    }
    let plain = try IrohaConnectCrypto.decrypt(
      ciphertext: ciphertext, key: XCTUnwrap(keys).walletToApp, sid: launch.sid, direction: 1,
      sequence: frame.sequence)
    return try IrohaConnectWire.decodeEnvelope(plain).1
  }
}
extension Data {
  fileprivate var boundaryBase64: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }
}

@MainActor
final class IrohaConnectTransportBoundaryTests: XCTestCase {
    private let relay = URL(string: "wss://relay.invalid/connect")!
    private func fixture() -> (IrohaConnectWebSocket, URLSession, URLSessionWebSocketTask) {
        let session = URLSession(configuration: .ephemeral)
        return (IrohaConnectWebSocket(url: relay, protocol: "iroha.fixture"), session, session.webSocketTask(with: relay))
    }
    func testSendingBeforeConnectionReportsOneFailureWithoutStartingTransport() {
        let (socket, session, _) = fixture(); defer { socket.cancel(); session.invalidateAndCancel() }
        var errors = [IrohaConnectError]()
        socket.onFailure = { if let error = $0 as? IrohaConnectError { errors.append(error) } }
        socket.send(Data([1])); socket.send(Data([2]))
        XCTAssertEqual(errors, [.connectionFailed])
    }
    func testOversizedFrameIsRejectedBeforeAnyConnectionExists() {
        let (socket, session, _) = fixture(); defer { socket.cancel(); session.invalidateAndCancel() }
        var failed = false; socket.onFailure = { _ in failed = true }
        socket.send(Data(repeating: 1, count: IrohaConnectFrame.maximumBytes + 1))
        XCTAssertTrue(failed)
    }
    func testLocalCancellationSuppressesSubsequentTransportFailuresAndCloseCallbacks() {
        let (socket, session, task) = fixture(); defer { session.invalidateAndCancel() }
        socket.onFailure = { _ in XCTFail("Cancelled transport must not report an error") }
        socket.onClosed = { _ in XCTFail("Local cancellation is not a relay close") }
        socket.cancel(); socket.cancel(); socket.send(Data([1]))
        socket.urlSession(session, task: task, didCompleteWithError: URLError(.cancelled))
        socket.urlSession(session, webSocketTask: task, didCloseWith: .goingAway, reason: nil)
    }
    func testNegotiatedAuthenticationProtocolIsRequiredBeforeOpenCallback() {
        for negotiated: String? in [nil, "wrong.protocol"] {
            let (socket, session, task) = fixture(); defer { socket.cancel(); session.invalidateAndCancel() }
            var errors = [IrohaConnectError](); socket.onOpen = { XCTFail("Unauthenticated relay must not open") }
            socket.onFailure = { if let e = $0 as? IrohaConnectError { errors.append(e) } }
            socket.urlSession(session, webSocketTask: task, didOpenWithProtocol: negotiated)
            XCTAssertEqual(errors, [.protocolViolation("relay did not negotiate token authentication")])
        }
    }
    func testMatchingNegotiatedProtocolInvokesOpenCallback() {
        let (socket, session, task) = fixture(); defer { socket.cancel(); session.invalidateAndCancel() }
        var count = 0; socket.onOpen = { count += 1 }
        socket.onFailure = { _ in XCTFail("Matching protocol must be admitted") }
        socket.urlSession(session, webSocketTask: task, didOpenWithProtocol: "iroha.fixture")
        XCTAssertEqual(count, 1)
    }
    func testTaskCompletionReportsItsUnderlyingFailureOnlyOnce() {
        let (socket, session, task) = fixture(); defer { socket.cancel(); session.invalidateAndCancel() }
        var codes = [Int](); socket.onFailure = { codes.append(($0 as NSError).code) }
        socket.urlSession(session, task: task, didCompleteWithError: nil)
        XCTAssertTrue(codes.isEmpty)
        socket.urlSession(session, task: task, didCompleteWithError: URLError(.timedOut))
        socket.urlSession(session, task: task, didCompleteWithError: URLError(.networkConnectionLost))
        XCTAssertEqual(codes, [URLError.timedOut.rawValue])
    }
    func testRelayCloseReasonIsLimitedTo512Characters() {
        let (socket, session, task) = fixture(); defer { socket.cancel(); session.invalidateAndCancel() }
        var reasons = [String](); socket.onClosed = { reasons.append($0) }
        socket.urlSession(session, webSocketTask: task, didCloseWith: .normalClosure, reason: Data(String(repeating: "界", count: 600).utf8))
        XCTAssertEqual(reasons, [String(repeating: "界", count: 512)])
    }
    func testMissingOrNonUtf8RelayCloseReasonUsesReadableFallback() {
        for reason: Data? in [nil, Data([0xff, 0xfe])] {
            let (socket, session, task) = fixture(); defer { socket.cancel(); session.invalidateAndCancel() }
            var value: String?; socket.onClosed = { value = $0 }
            socket.urlSession(session, webSocketTask: task, didCloseWith: .normalClosure, reason: reason)
            XCTAssertEqual(value, "The relay closed the connection.")
        }
    }
}

@available(iOS 26, macOS 26, *)
extension IrohaConnectSessionBoundaryTests {
    func testServerEventSequenceRejectsReplayAndGapsIndependentlyOfAppFrames() throws {
        for sequence: UInt64 in [0, 2, UInt64.max] {
            let f = try make(connected: true)
            let bytes = IrohaConnectWire.encodeServerEventForTesting(sid: f.launch.sid, sequence: sequence, height: 7, entryHash: "entry", proofsJSON: "{}")
            XCTAssertThrowsError(try f.engine.receive(bytes, now: f.now))
            XCTAssertTrue(f.engine.isClosed); XCTAssertNil(f.engine.approvedAccount)
        }
        let f = try make(connected: true)
        let bytes = IrohaConnectWire.encodeServerEventForTesting(sid: f.launch.sid, sequence: 1, height: 7, entryHash: "entry", proofsJSON: "{}")
        XCTAssertEqual(try f.engine.receive(bytes, now: f.now).event, .none)
        XCTAssertThrowsError(try f.engine.receive(bytes, now: f.now))
    }
    func testWrongSessionOrDirectionCannotEnterTheApprovedSession() throws {
        for wrongDirection in [false, true] {
            let f = try make(connected: true)
            let bytes = IrohaConnectWire.encodeCiphertext(sid: wrongDirection ? f.launch.sid : Data(repeating: 0, count: 32), direction: wrongDirection ? 1 : 0, sequence: 2, bytes: Data(repeating: 1, count: 32))
            XCTAssertThrowsError(try f.engine.receive(bytes, now: f.now))
            XCTAssertTrue(f.engine.isClosed); XCTAssertNil(f.engine.pendingRequest)
        }
    }
    func testFirstApplicationFrameMustBeTheBoundOpenRequest() throws {
        let f = try make(open: false)
        let bytes = IrohaConnectWire.encodeCiphertext(sid: f.launch.sid, direction: 0, sequence: 1, bytes: Data(repeating: 1, count: 32))
        XCTAssertThrowsError(try f.engine.receive(bytes, now: f.now)); XCTAssertTrue(f.engine.isClosed)
    }
    func testApplicationCannotSendEncryptedDataWhileConsentIsPending() throws {
        let f = try make()
        let bytes = IrohaConnectWire.encodeCiphertext(sid: f.launch.sid, direction: 0, sequence: 2, bytes: Data(repeating: 1, count: 32))
        XCTAssertThrowsError(try f.engine.receive(bytes, now: f.now)); XCTAssertTrue(f.engine.isClosed)
    }
    func testSignatureOutsideGrantedResourceOrWithoutPermissionsClosesSession() throws {
        for permission: IrohaConnectPermissions? in [nil, .init(methods: ["sign_raw"], events: [], resources: ["another.example"])] {
            let f = try make(connected: true, permissions: permission)
            XCTAssertThrowsError(try f.request()); XCTAssertTrue(f.engine.isClosed)
            XCTAssertNil(f.engine.pendingRequest); XCTAssertNil(f.engine.approvedAccount)
        }
    }
    func testEmptySigningMessageNeverCreatesAConsentRequest() throws {
        let f = try make(connected: true)
        XCTAssertThrowsError(try f.receive(.signRequest(.raw(domain: "fixture.example", bytes: Data()))))
        XCTAssertTrue(f.engine.isClosed); XCTAssertNil(f.engine.pendingRequest)
    }
    func testClosedSessionRejectsFurtherInputWithoutReopening() throws {
        let f = try make(connected: true); _ = f.engine.close()
        XCTAssertThrowsError(try f.open()); XCTAssertTrue(f.engine.isClosed)
        XCTAssertThrowsError(try f.engine.rejectPendingSignature(sequence: 2, now: f.now)); XCTAssertNil(f.engine.approvedAccount)
    }
}
