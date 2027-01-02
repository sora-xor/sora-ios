// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import NexusTransferCodec
import SSFUtils
import XCTest
@testable import SoraPassport

@available(iOS 26, macOS 26, *)
final class IrohaConnectTests: XCTestCase {
    func testSigningReviewRequiresCompleteReadableText() {
        let complete = "Authorize a request\nDomain: example.app\nAmount: 12 XOR"
        XCTAssertEqual(IrohaConnectSigningReview(request: .raw(domain: "example.app", bytes: Data(complete.utf8))).readableMessage, complete)
        XCTAssertTrue(IrohaConnectSigningReview(request: .raw(domain: "example.app", bytes: Data(repeating: 65, count: 4096))).canSign)
        let unreadable = [Data(), Data([0xFF]), Data("   ".utf8), Data("pay\u{202E}123".utf8),
                          Data("pay\u{200B}123".utf8), Data("pay\0more".utf8), Data(repeating: 65, count: 4097),
                          // Decoding drops this byte-order mark: the text shown would not be the bytes signed.
                          Data([0xEF, 0xBB, 0xBF, 0x41])]
        for bytes in unreadable {
            XCTAssertFalse(IrohaConnectSigningReview(request: .raw(domain: "example.app", bytes: bytes)).canSign)
        }
        XCTAssertFalse(IrohaConnectSigningReview(request: .transaction(bytes: Data(complete.utf8))).canSign,
                       "Readable-looking bytes are not a decoded transaction")
    }

    /// Approvals use the app's own authorization (PIN, or biometrics bound to
    /// the enrollment approved with it), never the iPhone passcode alone.
    func testApprovalsUseTheAppAuthorizationInsteadOfTheDevicePasscode() {
        XCTAssertTrue((IrohaConnectAuthenticator() as AnyObject) is AuthorizationPresentable)
    }

    /// Iroha signs transactions and queries over a 32-byte digest. A raw
    /// message of that length is refused even when it reads as text, because
    /// its signature could approve a transaction the user never saw.
    func testRawMessagesAsLongAsATransactionDigestAreRefused() {
        let digestLike = Data("Verify: 8f3a91c2d4e5f60718293a4b".utf8)
        XCTAssertEqual(digestLike.count, IrohaConnectSigningReview.transactionDigestBytes)
        let review = IrohaConnectSigningReview(request: .raw(domain: "example.app", bytes: digestLike))
        XCTAssertNil(review.readableMessage); XCTAssertFalse(review.canSign)
        XCTAssertTrue(review.unavailableReason.contains("transaction fingerprint"))
        for count in [31, 33] {
            XCTAssertTrue(IrohaConnectSigningReview(request: .raw(domain: "example.app",
                bytes: Data(repeating: 65, count: count))).canSign, "Only the digest length is refused")
        }
        XCTAssertFalse(IrohaConnectSigningReview(request: .transaction(bytes: digestLike)).isTransactionDigestLength)
    }

    func testUninterpretableRequestsNeverInvokeSigner() throws {
        let requests: [IrohaConnectSigningRequest] = [
            .transaction(bytes: Data("Transfer 1 XOR".utf8)),
            .raw(domain: "uranai.contract-call.v1", bytes: Data("Hidden\u{202E}text".utf8)),
            .raw(domain: "uranai.contract-call.v1", bytes: Data("Verify: 8f3a91c2d4e5f60718293a4b".utf8))
        ]
        for request in requests {
            let fixture = try makeFixture()
            let launch = try IrohaConnectLaunch.parse(fixture.url, receivedAt: fixture.receivedAt)
            let engine = IrohaConnectSessionEngine(launch: launch)
            let permissions: IrohaConnectPermissions
            switch request {
            case .transaction:
                permissions = IrohaConnectPermissions(methods: ["sign_transaction"], events: [], resources: nil)
            case let .raw(domain, _):
                permissions = IrohaConnectPermissions(methods: ["sign_raw"], events: [], resources: [domain])
            }
            _ = try engine.receive(IrohaConnectWire.encodeOpenForTesting(sid: launch.sid, appPublicKey: fixture.appKey,
                network: launch.network, metadata: nil, permissions: permissions), now: fixture.receivedAt)
            let signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0x42, count: 32))
            let account = IrohaConnectWalletContext(walletId: "wallet-fixture", networkId: .taira,
                accountId: "fixture-account-i105", publicKey: signingKey.publicKey.rawRepresentation)
            let approval = try engine.approve(account: account,
                signer: { try signingKey.signature(for: $0) }, now: fixture.receivedAt)
            guard case let .control(.approve(ct, _, _, _, _)) = try IrohaConnectWire.decodeFrame(approval).kind
            else { return XCTFail("Missing approval") }
            var keys = IrohaConnectCrypto.directionKeys(sessionKey: try fixture.appPrivate.decapsulate(ct), sid: launch.sid)
            defer { keys.wipe() }
            let envelope = try IrohaConnectWire.encodeEnvelope(sequence: 2, payload: .signRequest(request))
            let encrypted = try IrohaConnectCrypto.encrypt(envelope: envelope, key: keys.appToWallet,
                sid: launch.sid, direction: 0, sequence: 2)
            _ = try engine.receive(IrohaConnectWire.encodeCiphertext(sid: launch.sid, direction: 0, sequence: 2, bytes: encrypted), now: fixture.receivedAt)
            XCTAssertEqual(engine.pendingRequestSequence, 2)
            let result = try engine.approvePendingSignature(sequence: 2, account: account, signer: { _ in
                XCTFail("An uninterpretable request must not reach private-key signing")
                return Data()
            }, now: fixture.receivedAt)
            XCTAssertEqual(result.outcome, .unreadable)
            XCTAssertNil(engine.pendingRequestSequence)
            let frame = try IrohaConnectWire.decodeFrame(result.frame)
            guard case let .ciphertext(_, ciphertext) = frame.kind else { return XCTFail("Expected encrypted rejection") }
            let plain = try IrohaConnectCrypto.decrypt(ciphertext: ciphertext, key: keys.walletToApp,
                sid: launch.sid, direction: 1, sequence: 2)
            let (_, payload) = try IrohaConnectWire.decodeEnvelope(plain)
            guard case let .signError(code, _) = payload else { return XCTFail("Expected readable-review rejection") }
            XCTAssertEqual(code, "UNREADABLE_REQUEST")
            XCTAssertNil(engine.pendingRequest)
            XCTAssertFalse(engine.isClosed)
        }
    }

    func testCurrentV1RejectsLegacyAndBindsCanonicalTairaURI() throws {
        let fixture = try makeFixture()
        let launch = try IrohaConnectLaunch.parse(
            fixture.url,
            receivedAt: fixture.receivedAt
        )
        XCTAssertEqual(launch.sid, fixture.sid)
        XCTAssertTrue(launch.binds(appPublicKey: fixture.appKey))
        XCTAssertEqual(
            launch.network.literal,
            IrohaConnectLaunch.tairaNetworkId
        )
        XCTAssertEqual(launch.node, TairaClient.origin)
        XCTAssertEqual(launch.networkId, .taira)
        XCTAssertEqual(
            launch.webSocketURL.absoluteString,
            TairaClient.origin.absoluteString.replacingOccurrences(of: "https:", with: "wss:") +
                "/v1/connect/ws?sid=\(fixture.sid.base64URL)&role=wallet"
        )
        XCTAssertTrue(
            launch.webSocketProtocol.hasPrefix("iroha-connect.token.v1.")
        )

        var legacy = try XCTUnwrap(
            URLComponents(url: fixture.url, resolvingAgainstBaseURL: false)
        )
        legacy.queryItems = legacy.queryItems?.map {
            $0.name == "network_id"
                ? URLQueryItem(name: "chain_id", value: $0.value)
                : $0
        }
        XCTAssertThrowsError(
            try IrohaConnectLaunch.parse(try XCTUnwrap(legacy.url))
        )

        var duplicate = try XCTUnwrap(
            URLComponents(url: fixture.url, resolvingAgainstBaseURL: false)
        )
        duplicate.queryItems?.append(
            URLQueryItem(name: "sid", value: fixture.sid.base64URL)
        )
        XCTAssertThrowsError(
            try IrohaConnectLaunch.parse(try XCTUnwrap(duplicate.url))
        )

        var appRole = try XCTUnwrap(
            URLComponents(url: fixture.url, resolvingAgainstBaseURL: false)
        )
        appRole.queryItems = appRole.queryItems?.map {
            $0.name == "role"
                ? URLQueryItem(name: "role", value: "app")
                : $0
        }
        XCTAssertThrowsError(
            try IrohaConnectLaunch.parse(try XCTUnwrap(appRole.url))
        )
    }

    func testNoritoHandshakeCryptoPermissionAndReplayBoundary() throws {
        try checkHandshake(version: 1)
    }

    /// The link of a QR code has no application key: the wallet takes it from the Open frame.
    func testTheShortLinkOfAQRCodePairsAndSignsLikeTheFullLink() throws {
        try checkHandshake(version: 2)
    }

    func testAVersionOneLinkCarriesTheApplicationKeyAndAVersionTwoLinkThePairingSecret() throws {
        let full = try makeFixture(), short = try makeFixture(version: 2)
        XCTAssertFalse(short.url.absoluteString.contains("app_pk"))
        XCTAssertLessThan(short.url.absoluteString.count, 425)
        XCTAssertNil(try IrohaConnectLaunch.parse(full.url).pairingSecret)
        XCTAssertEqual(try IrohaConnectLaunch.parse(short.url).pairingSecret, Self.pairingSecret)
        let other = try MLKEM768.PrivateKey.generate().publicKey.rawRepresentation
        for fixture in [full, short] {
            let launch = try IrohaConnectLaunch.parse(fixture.url, receivedAt: fixture.receivedAt)
            XCTAssertEqual(launch.sid, fixture.sid)
            XCTAssertTrue(launch.binds(appPublicKey: fixture.appKey))
            XCTAssertFalse(launch.binds(appPublicKey: other))
            XCTAssertFalse(launch.binds(appPublicKey: Data(fixture.appKey.dropLast())))
        }
        func changing(_ url: URL, _ change: (inout [URLQueryItem]) -> Void) throws -> URL {
            var parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
            var items = try XCTUnwrap(parts.queryItems)
            change(&items)
            parts.queryItems = items
            return try XCTUnwrap(parts.url)
        }
        let key = URLQueryItem(name: "app_pk", value: short.appKey.base64URL)
        XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(full.url) { $0.removeAll { $0.name == "app_pk" } }))
        XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(short.url) { $0.append(key) }))
        let secret = URLQueryItem(name: "s", value: Self.pairingSecret.base64URL)
        XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(short.url) { $0.append(secret) }))
        XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(short.url) { $0[$0.count - 1] = key }))
        for value in [secret.value, ""] {
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(full.url) { $0.append(URLQueryItem(name: "s", value: value)) }))
        }
        let encoded = Self.pairingSecret.base64URL
        let short21 = String(encoded.dropLast())
        var wrong: [String?] = [nil, "", " ", "A", short21, encoded + "A", short21 + "x", short21 + "+", encoded + "=="]
        wrong += [15, 17, 32].map { Data(repeating: 1, count: $0).base64URL }
        wrong.append(Self.pairingSecret.hexString)
        for value in wrong {
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(short.url) {
                $0 = $0.map { $0.name == "s" ? URLQueryItem(name: "s", value: value) : $0 }
            }), value ?? "no value")
        }
        for version in ["0", "3", "02", "2.0"] {
            for url in [full.url, short.url] {
                XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(url) {
                    $0 = $0.map { $0.name == "v" ? URLQueryItem(name: "v", value: version) : $0 }
                }))
            }
        }
        for name in ["sid", "network_id", "nonce", "node", "v", "role", "token", "relay", "s"] {
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(changing(short.url) { $0.removeAll { $0.name == name } }), name)
        }
    }

    /// A relay sees the link's sid but cannot find another key with the same hash.
    func testAnotherKeyOrNetworkInOpenIsRefusedBeforeAnyApprovalWithBothLinks() throws {
        let earlier = try IrohaConnectNetworkLiteral("hash:5C3E66C94E079079FF4FC46F59810B9C4EC7B2646DD45CE937831C0FDCE20C9B#44D9")
        for version in 1 ... 2 {
            let fixture = try makeFixture(version: version)
            let launch = try IrohaConnectLaunch.parse(fixture.url, receivedAt: fixture.receivedAt)
            var almost = fixture.appKey
            almost[almost.index(before: almost.endIndex)] ^= 1
            let refused: [(Data, IrohaConnectNetworkLiteral)] = [
                (try MLKEM768.PrivateKey.generate().publicKey.rawRepresentation, launch.network),
                (almost, launch.network), (Data(repeating: 0, count: 1184), launch.network), (fixture.appKey, earlier),
            ]
            for (key, network) in refused {
                let engine = IrohaConnectSessionEngine(launch: launch)
                XCTAssertThrowsError(try engine.receive(IrohaConnectWire.encodeOpenForTesting(sid: launch.sid, appPublicKey: key,
                    network: network, metadata: nil, permissions: nil), now: fixture.receivedAt)) {
                    XCTAssertEqual($0 as? IrohaConnectError, .protocolViolation("first frame is not the bound Open request"))
                }
                XCTAssertTrue(engine.isClosed)
                let account = IrohaConnectWalletContext(walletId: "wallet-fixture", networkId: .taira,
                    accountId: "fixture-account-i105", publicKey: fixturePublicKey)
                XCTAssertThrowsError(try engine.approve(account: account, signer: { _ in
                    XCTFail("A refused session must not reach the signer")
                    return Data()
                }, now: fixture.receivedAt))
                XCTAssertNil(try engine.rejectPairing())
            }
        }
    }

    /// The short link cannot show the key, so a key that protects nothing is refused when it arrives.
    func testAnAllZeroKeyIsRefusedEvenWhenTheShortLinkIsMadeForIt() throws {
        let zero = Data(repeating: 0, count: 1184)
        let fixture = try makeFixture(version: 2, boundKey: zero)
        let launch = try IrohaConnectLaunch.parse(fixture.url, receivedAt: fixture.receivedAt)
        XCTAssertThrowsError(try IrohaConnectSessionEngine(launch: launch).receive(IrohaConnectWire.encodeOpenForTesting(
            sid: launch.sid, appPublicKey: zero, network: launch.network, metadata: nil, permissions: nil), now: fixture.receivedAt))
    }

    private func checkHandshake(version: Int) throws {
        let fixture = try makeFixture(version: version)
        let launch = try IrohaConnectLaunch.parse(
            fixture.url,
            receivedAt: fixture.receivedAt
        )
        let permissions = IrohaConnectPermissions(
            methods: ["sign_raw"],
            events: [],
            resources: ["uranai.contract-call.v1"]
        )
        let metadata = IrohaConnectAppMetadata(
            name: "Uranai",
            url: "https://uranai.example",
            iconHash: nil
        )
        let openBytes = IrohaConnectWire.encodeOpenForTesting(
            sid: launch.sid,
            appPublicKey: fixture.appKey,
            network: launch.network,
            metadata: metadata,
            permissions: permissions
        )
        let decodedOpen = try IrohaConnectWire.decodeFrame(openBytes)
        XCTAssertEqual(decodedOpen.direction, 0)
        XCTAssertEqual(decodedOpen.sequence, 1)
        XCTAssertEqual(
            decodedOpen.kind,
            .control(.open(
                appPublicKey: fixture.appKey,
                metadata: metadata,
                network: launch.network,
                permissions: permissions
            ))
        )

        let engine = IrohaConnectSessionEngine(launch: launch)
        let serverEvent = IrohaConnectWire.encodeServerEventForTesting(
            sid: launch.sid,
            sequence: 1,
            height: 42,
            entryHash: "fixture-entry",
            proofsJSON: "[]"
        )
        XCTAssertEqual(
            try engine.receive(serverEvent, now: fixture.receivedAt),
            IrohaConnectSessionResult(event: .none, outbound: [])
        )
        XCTAssertEqual(
            try engine.receive(openBytes, now: fixture.receivedAt).event,
            .open(metadata: metadata, permissions: permissions)
        )

        let signingPrivate = try Curve25519.Signing.PrivateKey(
            rawRepresentation: Data(repeating: 0x42, count: 32)
        )
        let account = IrohaConnectWalletContext(
            walletId: "wallet-fixture",
            networkId: .taira,
            accountId: "fixture-account-i105",
            publicKey: signingPrivate.publicKey.rawRepresentation
        )
        let approval = try engine.approve(
            account: account,
            signer: { try signingPrivate.signature(for: $0) },
            now: fixture.receivedAt
        )
        let decodedApproval = try IrohaConnectWire.decodeFrame(approval)
        guard case let .control(
            .approve(walletPublicKey, accountId, granted, proof, signature)
        ) = decodedApproval.kind else {
            return XCTFail("Expected a canonical approval frame")
        }
        XCTAssertEqual(decodedApproval.direction, 1)
        XCTAssertEqual(decodedApproval.sequence, 1)
        XCTAssertEqual(accountId, account.connectID)
        XCTAssertEqual(granted, permissions)
        func preimage(_ proof: IrohaConnectSignInProof?) throws -> Data {
            try IrohaConnectWire.approvalPreimage(
                launch: launch, appPublicKey: fixture.appKey,
                walletKey: walletPublicKey, accountPublicKey: account.publicKey,
                accountId: account.connectID,
                permissions: permissions, proof: proof
            )
        }
        // The approval of a version 2 link proves that the wallet read the link, and the signature covers the proof.
        let expected = try IrohaConnectWire.pairingProof(secret: Self.pairingSecret, unprovenPreimage: preimage(nil))
        XCTAssertEqual(proof, version == 1 ? nil : expected)
        XCTAssertTrue(
            signingPrivate.publicKey.isValidSignature(signature, for: try preimage(proof))
        )
        if version == 2 {
            XCTAssertFalse(signingPrivate.publicKey.isValidSignature(signature, for: try preimage(nil)))
        }

        XCTAssertEqual(walletPublicKey.count, 1088)
        var keys = IrohaConnectCrypto.directionKeys(
            sessionKey: try fixture.appPrivate.decapsulate(walletPublicKey), sid: launch.sid)
        defer { keys.wipe() }
        var vectorKeys = IrohaConnectCrypto.directionKeys(
            sessionKey: SymmetricKey(data: Data(repeating: 7, count: 32)), sid: Data(repeating: 3, count: 32))
        defer { vectorKeys.wipe() }
        XCTAssertEqual(vectorKeys.appToWallet.hexString, "f0a8601e6344e8582de8d5df7031069d2b459502fad9b2d9a6db9a575552ba7e")
        XCTAssertEqual(vectorKeys.walletToApp.hexString, "c7aa2faf809bb1de82a81e0c72a4fddd7bf21c955ef81cd3431ed1ab7b07f4aa")
        let requestBytes = Data("fortune request".utf8)
        let requestEnvelope = try IrohaConnectWire.encodeEnvelope(
            sequence: 2,
            payload: .signRequest(.raw(
                domain: "uranai.contract-call.v1",
                bytes: requestBytes
            ))
        )
        let appCiphertext = try IrohaConnectCrypto.encrypt(
            envelope: requestEnvelope,
            key: keys.appToWallet,
            sid: launch.sid,
            direction: 0,
            sequence: 2
        )
        let requestFrame = IrohaConnectWire.encodeCiphertext(
            sid: launch.sid,
            direction: 0,
            sequence: 2,
            bytes: appCiphertext
        )
        XCTAssertEqual(
            try engine.receive(requestFrame, now: fixture.receivedAt).event,
            .signingRequest(.raw(
                domain: "uranai.contract-call.v1",
                bytes: requestBytes
            ))
        )

        let rawKey = Curve25519.Signing.PrivateKey()
        let registered = IrohaConnectRegistration(publicKey: rawKey.publicKey.rawRepresentation, generation: 4)
        let resultFrame = try engine.approvePendingSignature(
            sequence: 2,
            account: account,
            registration: registered,
            signer: { try rawKey.signature(for: $0) },
            now: fixture.receivedAt
        )
        XCTAssertEqual(resultFrame.outcome, .signed)
        XCTAssertNil(engine.pendingRequestSequence)
        let decodedResultFrame = try IrohaConnectWire.decodeFrame(resultFrame.frame)
        guard case let .ciphertext(direction, resultCiphertext) =
            decodedResultFrame.kind else {
            return XCTFail("Expected an encrypted signature result")
        }
        XCTAssertEqual(direction, 1)
        XCTAssertEqual(decodedResultFrame.sequence, 2)
        let resultPlaintext = try IrohaConnectCrypto.decrypt(
            ciphertext: resultCiphertext,
            key: keys.walletToApp,
            sid: launch.sid,
            direction: 1,
            sequence: 2
        )
        let (resultSequence, resultPayload) = try
            IrohaConnectWire.decodeEnvelope(resultPlaintext)
        XCTAssertEqual(resultSequence, 2)
        guard case let .signResult(resultSignature) = resultPayload else {
            return XCTFail("Expected an Ed25519 signature result")
        }
        XCTAssertTrue(
            rawKey.publicKey.isValidSignature(
                resultSignature,
                for: try registered.signingInput(network: launch.network.bytes, controller: account.publicKey,
                    domain: "uranai.contract-call.v1", bytes: requestBytes)
            )
        )

        let expiredBytes = Data("expired fortune request".utf8)
        let expiredEnvelope = try IrohaConnectWire.encodeEnvelope(
            sequence: 3,
            payload: .signRequest(.raw(
                domain: "uranai.contract-call.v1",
                bytes: expiredBytes
            ))
        )
        let expiredCiphertext = try IrohaConnectCrypto.encrypt(
            envelope: expiredEnvelope,
            key: keys.appToWallet,
            sid: launch.sid,
            direction: 0,
            sequence: 3
        )
        let expiredRequestFrame = IrohaConnectWire.encodeCiphertext(
            sid: launch.sid,
            direction: 0,
            sequence: 3,
            bytes: expiredCiphertext
        )
        XCTAssertEqual(
            try engine.receive(
                expiredRequestFrame,
                now: fixture.receivedAt.addingTimeInterval(121)
            ).event,
            .signingRequest(.raw(
                domain: "uranai.contract-call.v1",
                bytes: expiredBytes
            ))
        )
        let expiredResultFrame = try engine.approvePendingSignature(
            sequence: 3,
            account: account,
            signer: { _ in
                XCTFail("An expired request must never invoke the signer")
                return Data()
            },
            now: fixture.receivedAt.addingTimeInterval(241)
        )
        XCTAssertEqual(expiredResultFrame.outcome, .expired)
        XCTAssertNil(engine.pendingRequestSequence)
        let decodedExpiredResult = try
            IrohaConnectWire.decodeFrame(expiredResultFrame.frame)
        guard case let .ciphertext(_, expiredResultCiphertext) =
            decodedExpiredResult.kind else {
            return XCTFail("Expected an encrypted expiration result")
        }
        let expiredResultPlaintext = try IrohaConnectCrypto.decrypt(
            ciphertext: expiredResultCiphertext,
            key: keys.walletToApp,
            sid: launch.sid,
            direction: 1,
            sequence: 3
        )
        let (expiredResultSequence, expiredResultPayload) = try
            IrohaConnectWire.decodeEnvelope(expiredResultPlaintext)
        XCTAssertEqual(expiredResultSequence, 3)
        guard case let .signError(code, _) = expiredResultPayload else {
            return XCTFail("Expected an expiration error")
        }
        XCTAssertEqual(code, "REQUEST_EXPIRED")
        XCTAssertThrowsError(
            try engine.receive(
                requestFrame,
                now: fixture.receivedAt.addingTimeInterval(241)
            )
        )
        XCTAssertTrue(engine.isClosed)
    }

    func testEnvelopeFailsClosedOnTamperExpiryAndWrongDomain() throws {
        let fixture = try makeFixture()
        let launch = try IrohaConnectLaunch.parse(
            fixture.url,
            receivedAt: fixture.receivedAt
        )
        var keys = try IrohaConnectCrypto.encapsulate(appPublicKey: fixture.appKey, sid: launch.sid).1
        defer { keys.wipe() }
        let envelope = try IrohaConnectWire.encodeEnvelope(
            sequence: 7,
            payload: .display(title: "Review", body: "Exact payload")
        )
        let ciphertext = try IrohaConnectCrypto.encrypt(
            envelope: envelope,
            key: keys.appToWallet,
            sid: launch.sid,
            direction: 0,
            sequence: 7
        )
        XCTAssertEqual(
            try IrohaConnectCrypto.decrypt(
                ciphertext: ciphertext,
                key: keys.appToWallet,
                sid: launch.sid,
                direction: 0,
                sequence: 7
            ),
            envelope
        )
        var tampered = ciphertext
        tampered[tampered.index(before: tampered.endIndex)] ^= 1
        XCTAssertThrowsError(
            try IrohaConnectCrypto.decrypt(
                ciphertext: tampered,
                key: keys.appToWallet,
                sid: launch.sid,
                direction: 0,
                sequence: 7
            )
        )

        let expiredEngine = IrohaConnectSessionEngine(launch: launch)
        XCTAssertThrowsError(
            try expiredEngine.receive(
                Data(),
                now: fixture.receivedAt.addingTimeInterval(121)
            )
        ) { error in
            XCTAssertEqual(error as? IrohaConnectError, .expired)
        }

        let raw = IrohaConnectSigningRequest.raw(
            domain: "uranai.contract-call.v1",
            bytes: Data([1])
        )
        XCTAssertFalse(
            IrohaConnectPermissions(
                methods: ["sign_raw"],
                events: [],
                resources: ["different.domain"]
            ).permits(raw)
        )
    }

    /// The network a connection is opened for is the one transfers are signed for. A second copy of the
    /// literal kept a genesis from before the last testnet resets, and every link of today's Taira was refused.
    func testLaunchAcceptsTheGenesisTransfersAreSignedForAndNoEarlierOne() throws {
        let current = try makeFixture(networkId: TairaClient.networkLiteral)
        XCTAssertEqual(try IrohaConnectLaunch.parse(current.url, receivedAt: current.receivedAt).networkId, .taira)
        let earlier = try makeFixture(networkId: "hash:5C3E66C94E079079FF4FC46F59810B9C4EC7B2646DD45CE937831C0FDCE20C9B#44D9")
        XCTAssertThrowsError(try IrohaConnectLaunch.parse(earlier.url, receivedAt: earlier.receivedAt))
    }

    /// The file comes from Iroha, which writes it with its own encoder.
    func testTheApprovalOfAVersionTwoLinkIsTheOneOfTheIrohaFile() throws {
        let root = (0 ..< 4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let file = try Data(contentsOf: root.appendingPathComponent("Fixtures/Modernization/pairing_vectors.json"))
        let vector = try XCTUnwrap(JSONSerialization.jsonObject(with: file) as? [String: Any])
        func text(_ name: String) throws -> String { try XCTUnwrap(vector[name] as? String, name) }
        func bytes(_ name: String) throws -> Data { try Data(hexStringSSF: text(name)) }
        /// Each field is its name with a length of two bytes and its value with a length of eight.
        func fields(_ preimage: Data) -> [(name: String, value: Data)] {
            var rest = preimage[...], result: [(String, Data)] = []
            func take(_ count: Int) -> Data { defer { rest = rest.dropFirst(count) }; return Data(rest.prefix(count)) }
            func length(_ count: Int) -> Int { take(count).reversed().reduce(0) { $0 << 8 | Int($1) } }
            while !rest.isEmpty {
                let name = String(decoding: take(length(2)), as: UTF8.self)
                result.append((name, take(length(8))))
            }
            return result
        }
        let secret = try bytes("pairing_secret_hex"), unproven = try bytes("unproven_preimage_hex")
        XCTAssertEqual(secret.base64URL, try text("pairing_secret_base64url"))
        let session = Dictionary(uniqueKeysWithValues: fields(unproven).map { ($0.name, $0.value) })
        let sid = try XCTUnwrap(session["sid"]), walletKey = try XCTUnwrap(session["wallet_ct"])
        let accountKey = try bytes("account_public_key_hex")
        let launch = IrohaConnectLaunch(
            sid: sid, sidText: sid.base64URL, network: try IrohaConnectNetworkLiteral(bytes: XCTUnwrap(session["network_id"])),
            nonce: Data(repeating: 2, count: 16), node: TairaClient.origin, networkId: .taira,
            token: "wallet-token-vector", relayToken: "relay-token-vector", receivedAt: Date(), pairingSecret: secret
        )
        func preimage(_ proof: IrohaConnectSignInProof?) throws -> Data {
            try IrohaConnectWire.approvalPreimage(
                launch: launch, appPublicKey: XCTUnwrap(session["app_pk"]), walletKey: walletKey, accountPublicKey: accountKey,
                accountId: text("account_id"), permissions: nil, proof: proof
            )
        }
        XCTAssertEqual(try preimage(nil), unproven)
        let proof = try IrohaConnectWire.pairingProof(secret: secret, unprovenPreimage: unproven)
        XCTAssertEqual(proof.nonce, try bytes("tag_hex").base64URL)
        XCTAssertEqual([proof.domain, proof.uri, proof.statement, proof.issuedAt, proof.nonce],
                       try ["domain", "uri", "statement", "issued_at", "nonce"].map { try XCTUnwrap((vector["proof"] as? [String: String])?[$0]) })
        XCTAssertEqual(IrohaConnectWire.encodeProof(proof), try bytes("proof_norito_hex"))
        let signed = try preimage(proof)
        XCTAssertEqual(signed, try bytes("approve_preimage_hex"))
        XCTAssertEqual(fields(signed).suffix(3).map(\.name), ["account_public_key", "proof", "relay_auth"])
        XCTAssertEqual(fields(signed).first { $0.name == "proof" }?.value, try bytes("proof_hash_hex"))
        // The signature covers the proof: it is not valid for the approval without one, nor the other way round.
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: accountKey)
        let signature = try bytes("signature_hex"), unprovenSignature = try bytes("unproven_signature_hex")
        XCTAssertTrue(key.isValidSignature(signature, for: signed))
        XCTAssertFalse(key.isValidSignature(signature, for: unproven))
        XCTAssertTrue(key.isValidSignature(unprovenSignature, for: unproven))
        XCTAssertFalse(key.isValidSignature(unprovenSignature, for: signed))
        let frame = try IrohaConnectWire.encodeApprove(
            sid: sid, sequence: 1, walletKey: walletKey, accountPublicKey: accountKey, accountId: text("account_id"),
            permissions: nil, proof: proof, signature: signature
        )
        XCTAssertEqual(frame, try bytes("approve_frame_hex"))
        // The proof depends on every byte of the secret, and only 16 bytes are one.
        for index in secret.indices {
            var other = secret
            other[index] ^= 1
            XCTAssertNotEqual(try IrohaConnectWire.pairingProof(secret: other, unprovenPreimage: unproven), proof)
        }
        for count in [0, 15, 17, 32] {
            XCTAssertThrowsError(try IrohaConnectWire.pairingProof(secret: Data(repeating: 1, count: count), unprovenPreimage: unproven))
        }
    }

    /// An empty id, one that no network has and the ones that Taira had before.
    func testALinkWithAnEmptyOrAnEarlierNetworkIdIsRefused() throws {
        let smallest = "hash:" + String(repeating: "0", count: 63) + "1#C50E"
        let earlier = [
            smallest, "hash:82531CE8EAE8BFF6BEECA4698BFD13A3BC8BEC5F0EE0D23D428C97FC17AB0F3B#3E94",
            "hash:4978D0BD15FC32B834672B27BBD8A03653B1DF060A1EEE7E9374D29AF3886D91#6774",
        ].filter { $0 != TairaClient.networkLiteral }
        for version in 1 ... 2 {
            for hasBridge in [false, true] {
                let current = try makeFixture(version: version)
                XCTAssertNoThrow(try IrohaConnectLaunch.parse(current.url, hasBridge: hasBridge))
                for id in earlier {
                    let fixture = try makeFixture(networkId: id, version: version)
                    XCTAssertThrowsError(try IrohaConnectLaunch.parse(fixture.url, hasBridge: hasBridge), id)
                }
                let zero = "hash:" + String(repeating: "0", count: 64) + "#D52F", cut = String(TairaClient.networkLiteral.dropLast())
                let malformed: [String?] = [nil, "", " ", "hash:", "hash:#", zero, cut]
                for id in malformed {
                    var parts = try XCTUnwrap(URLComponents(url: current.url, resolvingAgainstBaseURL: false))
                    parts.queryItems = parts.queryItems?.map { $0.name == "network_id" ? URLQueryItem(name: $0.name, value: id) : $0 }
                    XCTAssertThrowsError(try IrohaConnectLaunch.parse(XCTUnwrap(parts.url), hasBridge: hasBridge), id ?? "no value")
                }
            }
        }
    }

    func testNoTextAboutAVersionTwoLinkShowsItsPairingSecret() throws {
        let fixture = try makeFixture(version: 2), link = fixture.url.absoluteString
        let encoded = Self.pairingSecret.base64URL
        let shown = [encoded, String(encoded.prefix(12)), Self.pairingSecret.base64EncodedString(), Self.pairingSecret.hexString,
                     Self.pairingSecret.prefix(4).map(String.init).joined(separator: ", ")]
        func check(_ text: String) { for value in shown { XCTAssertFalse(text.lowercased().contains(value.lowercased()), text) } }
        let launch = try IrohaConnectLaunch.parse(fixture.url, receivedAt: fixture.receivedAt)
        var dumped = ""
        dump(launch, to: &dumped)
        for text in ["\(launch)", String(reflecting: launch), String(describing: [launch]), String(reflecting: Optional(launch)), dumped] { check(text) }
        for broken in [
            link + "&s=\(encoded)", link + "&\(encoded)=1", link + "&\(encoded)", link + "&app_pk=1", link + "#\(encoded)", link + "==",
            link.replacingOccurrences(of: "&s=", with: "&s=A"), link.replacingOccurrences(of: "&v=2", with: "&v=1"),
            link.replacingOccurrences(of: "&v=2", with: "&v=\(encoded)"), link.replacingOccurrences(of: "sid=", with: "sid=A"),
            link.replacingOccurrences(of: "://connect", with: "://\(encoded)"), link.replacingOccurrences(of: "&node=", with: "&node=\(encoded)"),
        ] {
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(XCTUnwrap(URL(string: broken))), broken) {
                check("\($0)")
                check(String(reflecting: $0))
                check($0.localizedDescription)
            }
        }
    }

    private static let pairingSecret = Data((0xA0 ..< 0xB0).map { UInt8($0) })

    private func makeFixture(
        networkId: String = IrohaConnectLaunch.tairaNetworkId,
        version: Int = 1,
        boundKey: Data? = nil
    ) throws -> (
        url: URL,
        sid: Data,
        appPrivate: MLKEM768.PrivateKey,
        appKey: Data,
        receivedAt: Date
    ) {
        let network = try IrohaConnectNetworkLiteral(networkId)
        let appPrivate = try MLKEM768.PrivateKey.generate()
        let appKey = appPrivate.publicKey.rawRepresentation
        let nonce = Data((0 ..< 16).map { UInt8($0) })
        var sidInput = Data("iroha-connect|sid|ml-kem-768|".utf8)
        sidInput.append(network.bytes)
        sidInput.append(boundKey ?? appKey)
        sidInput.append(nonce)
        let sid = try sidInput.blake2b32()
        var components = URLComponents()
        components.scheme = "irohaconnect"
        components.host = "connect"
        components.queryItems = [
            URLQueryItem(name: "sid", value: sid.base64URL),
            URLQueryItem(name: "network_id", value: network.literal),
            URLQueryItem(name: "app_pk", value: appKey.base64URL),
            URLQueryItem(name: "nonce", value: nonce.base64URL),
            URLQueryItem(name: "node", value: TairaClient.origin.absoluteString),
            URLQueryItem(name: "v", value: String(version)),
            URLQueryItem(name: "role", value: "wallet"),
            URLQueryItem(
                name: "token",
                value: Data(repeating: 0xA1, count: 32).base64URL
            ),
            URLQueryItem(
                name: "relay",
                value: Data(repeating: 0xB2, count: 32).base64URL
            ),
            URLQueryItem(name: "s", value: Self.pairingSecret.base64URL),
        ].filter { $0.name != (version == 1 ? "s" : "app_pk") }
        return (
            try XCTUnwrap(components.url),
            sid,
            appPrivate,
            appKey,
            Date(timeIntervalSince1970: 1_800_000_000)
        )
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}

@available(iOS 26, macOS 26, *)
extension IrohaConnectTests {
    private func proof(_ values: [String] = ["example.app", "https://example.app/sign-in", "Sign in to the public fixture", "2026-10-28T00:00:00Z", "public-nonce"]) -> IrohaConnectSignInProof {
        .init(domain: values[0], uri: values[1], statement: values[2], issuedAt: values[3], nonce: values[4])
    }
    private var fixturePublicKey: Data { Data(repeating: 7, count: 32) }
    private var fixtureAddress: String { try! ConnectIdentity.taira(ConnectIdentity.controller(fixturePublicKey)) }

    func testApprovalRoundTripPreservesTheEntireSignInProofAndSignature() throws {
        let fixture = try makeFixture(), key = Data(repeating: 2, count: 1088), signature = Data(repeating: 3, count: 64)
        let permissions = IrohaConnectPermissions(methods: ["sign_raw"], events: [], resources: ["example.app"])
        let bytes = try IrohaConnectWire.encodeApprove(sid: fixture.sid, sequence: 2, walletKey: key, accountPublicKey: fixturePublicKey,
            accountId: fixtureAddress, permissions: permissions, proof: proof(), signature: signature)
        let decoded = try IrohaConnectWire.decodeFrame(bytes)
        XCTAssertEqual(decoded.sid, fixture.sid); XCTAssertEqual(decoded.sequence, 2); XCTAssertEqual(decoded.direction, 1)
        XCTAssertEqual(decoded.kind, .control(.approve(walletPublicKey: key, accountId: fixtureAddress,
            permissions: permissions, proof: proof(), signature: signature)))
    }
    func testApprovalSignaturePreimageBindsEverySignInProofField() throws {
        let fixture = try makeFixture(), launch = try IrohaConnectLaunch.parse(fixture.url, receivedAt: fixture.receivedAt)
        let original = ["example.app", "https://example.app/sign-in", "Sign in to the public fixture", "2026-10-28T00:00:00Z", "public-nonce"]
        func preimage(_ proof: IrohaConnectSignInProof?) throws -> Data {
            try IrohaConnectWire.approvalPreimage(launch: launch, appPublicKey: fixture.appKey, walletKey: Data(repeating: 2, count: 1088), accountPublicKey: fixturePublicKey,
                accountId: fixtureAddress, permissions: nil, proof: proof)
        }
        let expected = try preimage(proof(original)); XCTAssertNotEqual(expected, try preimage(nil))
        for index in original.indices {
            var changed = original; changed[index] += "-changed"
            XCTAssertNotEqual(expected, try preimage(proof(changed)), "Proof field \(index) must be signed")
        }
    }
    func testApprovalRejectsAnOversizedProofFieldDuringDecode() throws {
        let fixture = try makeFixture()
        for (index, limit) in [(0, 512), (1, 4096), (2, 8192), (3, 256), (4, 512)] {
            var fields = ["example.app", "https://example.app/sign-in", "Statement", "2026-10-28", "nonce"]
            fields[index] = String(repeating: "x", count: limit + 1)
            let bytes = try IrohaConnectWire.encodeApprove(sid: fixture.sid, sequence: 1,
                walletKey: Data(repeating: 2, count: 1088), accountPublicKey: fixturePublicKey, accountId: fixtureAddress, permissions: nil,
                proof: proof(fields), signature: Data(repeating: 3, count: 64))
            XCTAssertThrowsError(try IrohaConnectWire.decodeFrame(bytes))
        }
    }
    func testCloseFramePreservesReasonRoleCodeAndRetryPolicy() throws {
        let fixture = try makeFixture()
        for retryable in [false, true] {
            let decoded = try IrohaConnectWire.decodeFrame(IrohaConnectWire.encodeClose(sid: fixture.sid,
                sequence: 42, code: 409, reason: "Public fixture closed", retryable: retryable))
            XCTAssertEqual(decoded.sequence, 42); XCTAssertEqual(decoded.direction, 1)
            XCTAssertEqual(decoded.kind, .control(.close(who: 1, code: 409, reason: "Public fixture closed", retryable: retryable)))
        }
    }
    func testCloseFrameRejectsAnOversizedReasonAndTruncatedPayload() throws {
        let fixture = try makeFixture()
        let large = IrohaConnectWire.encodeClose(sid: fixture.sid, sequence: 2, code: 400,
            reason: String(repeating: "x", count: 4097), retryable: false)
        XCTAssertThrowsError(try IrohaConnectWire.decodeFrame(large))
        let valid = IrohaConnectWire.encodeClose(sid: fixture.sid, sequence: 2, code: 400, reason: "Closed", retryable: false)
        XCTAssertThrowsError(try IrohaConnectWire.decodeFrame(Data(valid.dropLast())))
    }
    func testPongPreservesTheMaximumNonceWithoutNarrowing() throws {
        let fixture = try makeFixture()
        let decoded = try IrohaConnectWire.decodeFrame(IrohaConnectWire.encodePong(sid: fixture.sid, sequence: 3, nonce: UInt64.max))
        XCTAssertEqual(decoded.kind, .control(.pong(UInt64.max))); XCTAssertEqual(decoded.sequence, 3)
    }
    func testWireRejectsFramesAboveTheProtocolSizeLimit() {
        XCTAssertThrowsError(try IrohaConnectWire.decodeFrame(Data(repeating: 0, count: IrohaConnectFrame.maximumBytes + 1)))
    }
    func testNetworkLiteralRejectsInvalidLengthMarkerAndChecksum() throws {
        for length in [0, 1, 31, 33] {
            XCTAssertThrowsError(try IrohaConnectNetworkLiteral(bytes: Data(repeating: 1, count: length)))
        }
        XCTAssertThrowsError(try IrohaConnectNetworkLiteral(bytes: Data(repeating: 2, count: 32)))
        XCTAssertThrowsError(try IrohaConnectNetworkLiteral(IrohaConnectLaunch.tairaNetworkId.lowercased()))
        XCTAssertThrowsError(try IrohaConnectNetworkLiteral(String(IrohaConnectLaunch.tairaNetworkId.dropLast()) + "0"))
        let literal = try IrohaConnectNetworkLiteral(bytes: Data(repeating: 1, count: 32))
        XCTAssertEqual(try IrohaConnectNetworkLiteral(literal.literal), literal)
    }
    private func changingQuery(_ name: String, value: String?) throws -> URL {
        var parts = URLComponents(url: try makeFixture().url, resolvingAgainstBaseURL: false)!
        parts.queryItems = parts.queryItems?.map { $0.name == name ? URLQueryItem(name: name, value: value) : $0 }
        return try XCTUnwrap(parts.url)
    }
    func testLaunchRejectsEmptyMissingAndWhitespaceQueryValues() throws {
        for value in [nil, "", " wallet", "wallet "] as [String?] {
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(changingQuery("role", value: value)))
        }
        var parts = URLComponents(url: try makeFixture().url, resolvingAgainstBaseURL: false)!
        parts.queryItems?.removeAll { $0.name == "relay" }
        XCTAssertThrowsError(try IrohaConnectLaunch.parse(XCTUnwrap(parts.url)))
    }
    func testLaunchRejectsAllZeroAgreementKeysAndNonces() throws {
        for (name, length) in [("app_pk", 1184), ("app_pk", 32), ("nonce", 16)] {
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(changingQuery(name, value: Data(repeating: 0, count: length).base64URL)))
        }
    }
    func testLaunchRejectsPaddedOrShortTokensBeforeAnyConnection() throws {
        for name in ["token", "relay"] {
            for value in [Data(repeating: 1, count: 32).base64EncodedString(), Data(repeating: 1, count: 31).base64URL, "a+b/"] {
                XCTAssertThrowsError(try IrohaConnectLaunch.parse(changingQuery(name, value: value)))
            }
        }
    }
    func testLaunchRequiresAnExactTrustedHttpsOrigin() throws {
        for node in ["https://reset.sorafs.taira.sora.org", "http://taira.sora.org", "https://taira.sora.org/path", "https://user@taira.sora.org", "https://taira.sora.org?x=1", "https://taira.sora.org#fragment", "https://untrusted.invalid"] {
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(changingQuery("node", value: node)))
        }
    }
    func testLaunchRejectsUnpinnedMinamotoBuildConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.unpinned.connect"], format: .xml, options: 0)
        try plist.write(to: directory.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: directory))
        XCTAssertThrowsError(try IrohaConnectLaunch.parse(changingQuery("node", value: "https://minamoto.sora.org"), bundle: bundle)) {
            XCTAssertEqual($0 as? IrohaConnectError, .unsupportedNetwork)
        }
    }
    func testOnlyTairaItselfCanSayThatTheSigningKeyIsMissing() throws {
        let controller = Data(repeating: 1, count: 32), key = String(repeating: "AB", count: 32)
        func read(_ status: Int, _ body: String) throws -> IrohaConnectRegistration {
            try IrohaConnectRegistration.decode(status: status, body: Data(body.utf8), controller: controller)
        }
        let missing = #"{"code":"account_signing_key_not_found","message":"the account has no active off-chain signing key"}"#
        XCTAssertThrowsError(try read(404, missing)) { XCTAssertEqual($0 as? IrohaConnectError, .signingKeyMissing) }
        for (status, body) in [(404, "{}"), (404, "not found"), (503, missing), (302, ""), (200, missing)] {
            XCTAssertThrowsError(try read(status, body)) { XCTAssertNotEqual($0 as? IrohaConnectError, .signingKeyMissing) }
        }
        let found = try read(200, #"{"public_key":"ed0120\#(key)","generation":3}"#)
        XCTAssertEqual(found.publicKey, Data(repeating: 0xab, count: 32))
        XCTAssertEqual(found.generation, 3)
    }

    func testScopedBuyAndToriiGrant() throws {
        let grant = IrohaConnectPermissions(methods: ["sign_transaction", "sign_raw"], events: [],
                                            resources: [IrohaConnectPermissions.torii])
        try grant.validate()
        XCTAssertTrue(grant.permits(.transaction(bytes: Data())))
        XCTAssertTrue(grant.permits(.raw(domain: IrohaConnectPermissions.torii, bytes: Data())))
        XCTAssertFalse(grant.permits(.raw(domain: "other", bytes: Data())))
        for methods in [["sign_raw"], ["sign_raw", "sign_transaction"]] {
            let incomplete = IrohaConnectPermissions(methods: methods, events: [], resources: grant.resources)
            XCTAssertThrowsError(try incomplete.validate())
            XCTAssertFalse(incomplete.permits(.raw(domain: IrohaConnectPermissions.torii, bytes: Data())))
            XCTAssertFalse(incomplete.permits(.transaction(bytes: Data())))
        }
        for resources in [[], ["*"], [IrohaConnectPermissions.torii, "other"]] {
            XCTAssertThrowsError(try IrohaConnectPermissions(methods: grant.methods, events: [], resources: resources).validate())
        }
    }

    func testPermissionsRejectEventsAndInvalidResourceScopes() {
        let bad = [IrohaConnectPermissions(methods: [], events: ["transfer"], resources: nil),
            .init(methods: ["sign_raw"], events: [], resources: nil),
            .init(methods: ["sign_raw"], events: [], resources: []),
            .init(methods: ["sign_transaction"], events: [], resources: ["example.app"])]
        for permissions in bad { XCTAssertThrowsError(try permissions.validate()) }
        for resources in [[""], [" domain"], ["domain\n"], ["same", "same"], [String(repeating: "a", count: 257)], (0...32).map { "domain-\($0)" }] {
            XCTAssertThrowsError(try IrohaConnectPermissions(methods: ["sign_raw"], events: [], resources: resources).validate())
        }
    }
}
