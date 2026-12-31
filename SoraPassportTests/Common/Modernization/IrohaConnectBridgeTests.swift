// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import NexusTransferCodec
import SoraFoundation
import XCTest
@testable import SoraPassport

/// The bridge's network is not founded, so these tests give it an id that no network has.
@MainActor
@available(iOS 26, macOS 26, *)
final class IrohaConnectBridgeTests: XCTestCase {
    private let testId = "hash:" + String(repeating: "1", count: 64) + "#4667"
    private var language = "en"
    private var fixtures: [ConnectScreenFixture] = []
    private var vector: [String: Any] = [:]

    override func setUpWithError() throws {
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        // Written by the encoder of the TONSWAP website. The codec's own tests read the same file.
        let root = (0 ..< 4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let file = root.appendingPathComponent("VendorPackages/NexusTransferCodec/Tests/NexusTransferCodecTests/bridge-transfer.json")
        vector = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    override func tearDown() {
        fixtures.forEach { $0.screen.applicationDidEnterBackground(); $0.window.isHidden = true }
        fixtures.removeAll()
        LocalizationManager.shared.selectedLocalization = language
        super.tearDown()
    }

    private func make(version: Int = 2, bridge: Bool = true) throws -> ConnectScreenFixture {
        let f = bridge
            ? try ConnectScreenFixture(age: 0, version: version, networkId: testId,
                                       node: IrohaConnectBridgeLedger.node, bridgeNetworkId: testId)
            : try ConnectScreenFixture(age: 0, version: version, bridgeNetworkId: testId)
        fixtures.append(f)
        f.screen.loadViewIfNeeded()
        f.screen.viewDidAppear(false)
        return f
    }

    /// What the bridge page asks for.
    private let permissions = IrohaConnectPermissions(methods: ["sign_transaction"], events: [], resources: nil)

    /// A transfer of the fixture file, from the account of the test wallet and on the network of its session.
    private func transfer(_ name: String, of route: String? = nil, for f: ConnectScreenFixture) throws -> Data {
        let source = try route.map { try XCTUnwrap(vector[$0] as? [String: Any]) } ?? vector
        var payload = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(source[name] as? String)))
        let author = try ConnectIdentity.controller(XCTUnwrap(Data(base64Encoded: XCTUnwrap(vector["publicKey"] as? String))))
        XCTAssertEqual(payload[47 ..< 97], author)
        payload.replaceSubrange(47 ..< 97, with: try ConnectIdentity.controller(f.account.publicKey))
        payload.replaceSubrange(6 ..< 38, with: f.launch.network.bytes)
        return payload
    }

    func testLinksForTheBridgeNetworkAreRefusedUntilItsIdIsSet() throws {
        XCTAssertNil(IrohaConnectBridgeLedger.networkId)
        for version in 1 ... 2 {
            let launch = try make(version: version).launch
            XCTAssertTrue(launch.isBridge)
            XCTAssertEqual(launch.networkId, .taira)
            XCTAssertEqual(launch.webSocketURL.absoluteString,
                           "wss://taira.sora.org:9445/v1/connect/ws?sid=\(launch.sidText)&role=wallet")
            // The released wallet has no id for it, so it refuses the same link.
            XCTAssertThrowsError(try IrohaConnectLaunch.parse(launch.originalURL)) {
                XCTAssertEqual($0 as? IrohaConnectError, .unsupportedNetwork)
            }
            // Neither network answers at the address of the other one, or at the address of the first bridge.
            for (id, node) in [
                (testId, "https://taira.sora.org"), (testId, "https://taira.sora.org:9444"),
                (IrohaConnectLaunch.tairaNetworkId, IrohaConnectBridgeLedger.node),
            ] {
                XCTAssertThrowsError(try ConnectScreenFixture(age: 0, version: version, networkId: id, node: node, bridgeNetworkId: testId), node)
                XCTAssertThrowsError(try ConnectScreenFixture(age: 0, version: version, networkId: id, node: node), node)
            }
            XCTAssertFalse(try make(version: version, bridge: false).launch.isBridge)
        }
    }

    func testEveryRouteIsReviewedAndSignedAfterPairingFromBothLinks() throws {
        for version in 1 ... 2 {
            let f = try make(version: version)
            XCTAssertTrue(f.text.contains("SORA Taira Testnet · https://taira.sora.org:9445"))
            try f.open(permissions: permissions)
            XCTAssertTrue(f.visibleText.contains("Request approval for bridge transfers"))
            XCTAssertFalse(f.visibleText.contains("Uranai"))
            f.socket.sent.removeAll()
            try f.button("Authenticate & connect").sendActions(for: .touchUpInside)
            f.auth.finish(.success(()))
            guard case let .control(.approve(walletKey, account, _, _, _)) = try IrohaConnectWire.decodeFrame(XCTUnwrap(f.socket.sent.first)).kind
            else { return XCTFail("Expected approval proof") }
            XCTAssertEqual(account, f.account.connectID)
            f.keys = IrohaConnectCrypto.directionKeys(sessionKey: try f.appPrivate.decapsulate(walletKey), sid: f.launch.sid)

            let ton = try XCTUnwrap(vector["recipient"] as? String)
            for (route, name, amount, network) in [
                (nil, "payload", "12.375 XOR", "TON Testnet"), (nil, "kusd", "12.375 KUSD", "TON Testnet"),
                ("solana", "payload", "12.375 XOR", "Solana Testnet"), ("ethereum", "payload", "12.375 XOR", "Ethereum Sepolia Testnet"),
            ] as [(String?, String, String, String)] {
                let payload = try transfer(name, of: route, for: f)
                let recipient = route.flatMap { (vector[$0] as? [String: Any])?["recipient"] as? String } ?? ton
                try f.send(.signRequest(.transaction(bytes: payload)))
                XCTAssertTrue(f.visibleText.contains("Review bridge transfer"))
                XCTAssertTrue(f.visibleText.contains("Amount: \(amount)\nTo network: \(network)\nRecipient: \(recipient)\nMaximum fee: 0.25 XOR"), f.visibleText)
                XCTAssertFalse(f.visibleText.contains("Transfer limit"))
                XCTAssertTrue(f.text.contains("Bridge route revision: 3"))
                let count = f.signatures.count
                try f.button("Sign transaction").sendActions(for: .touchUpInside)
                XCTAssertEqual(f.signatures.count, count)
                f.auth.finish(.success(()))
                guard case let .signResult(signature) = try f.lastPayload() else { return XCTFail("Missing signature for \(network)") }
                var digest = Blake2b.hash256(payload)
                digest[31] |= 1
                XCTAssertEqual(f.signatures.last, digest)
                XCTAssertTrue(f.signingKey.publicKey.isValidSignature(signature, for: digest))
            }
        }
    }

    func testAnAmountAboveTheFirstLimitIsExplainedAndCanBeSigned() throws {
        let f = try make()
        try f.approve(permissions: permissions)
        try f.send(.signRequest(.transaction(bytes: transfer("aboveLimit", for: f))))
        XCTAssertTrue(f.visibleText.contains("Transfer limit: This is more than 1,000 XOR."))
        XCTAssertTrue(try f.button("Sign transaction").isEnabled)
    }

    func testAChangedTransferIsRefusedWithoutASignature() throws {
        let f = try make()
        try f.approve(permissions: permissions)
        let good = try transfer("payload", for: f)
        var changed = good
        changed[250] ^= 1
        for payload in [changed, Data(good.dropLast()), good + Data([0]), try transfer("otherRoute", for: f), try transfer("masterchain", for: f)] {
            try f.send(.signRequest(.transaction(bytes: payload)))
            XCTAssertTrue(f.visibleText.contains("not a supported bridge transfer"))
            XCTAssertFalse(try f.button("Cannot sign this request").isEnabled)
            try f.button("Decline signature").sendActions(for: .touchUpInside)
            guard case .signError = try f.lastPayload() else { return XCTFail("Expected an error") }
        }
        XCTAssertEqual(f.signatures.count, 1) // The approval of the connection
    }

    func testEachNetworkSignsOnlyItsOwnKindOfRequest() throws {
        // A bridge transfer on the present Taira, also when it names that network.
        let taira = try make(bridge: false)
        try taira.approve(permissions: permissions)
        let bridge = try make()
        for payload in [try transfer("payload", for: taira), try transfer("payload", for: bridge)] {
            try taira.send(.signRequest(.transaction(bytes: payload)))
            XCTAssertTrue(taira.visibleText.contains("outside the supported Uranai buy and sell flows"))
            XCTAssertFalse(try taira.button("Cannot sign this request").isEnabled)
            try taira.button("Decline signature").sendActions(for: .touchUpInside)
        }
        XCTAssertEqual(taira.signatures.count, 1)

        // Orders and messages are never read on the bridge's network.
        let network = bridge.launch.network.bytes
        let message = Data("iroha.app.request.network.v1\0".utf8) + network +
            Data("POST\n/v1/fees/quote\n\n\(String(repeating: "ac", count: 32))\n1800000000000\nnonce".utf8)
        for request in [IrohaConnectSigningRequest.raw(domain: IrohaConnectPermissions.torii, bytes: message),
                        .raw(domain: "example.app", bytes: Data("Review me".utf8))] {
            XCTAssertTrue(IrohaConnectSigningReview(request: request, key: bridge.account.publicKey, network: network, now: bridge.now).canSign)
            XCTAssertFalse(IrohaConnectSigningReview(request: request, launch: bridge.launch, key: bridge.account.publicKey, now: bridge.now).canSign)
        }
        try bridge.open(permissions: .init(methods: ["sign_transaction", "sign_raw"], events: [], resources: [IrohaConnectPermissions.torii]))
        XCTAssertTrue(bridge.text.contains("Request blocked"))
        XCTAssertTrue(bridge.signatures.isEmpty)
    }

    func testTheNewTextsAreInEveryLanguageOfTheApp() throws {
        let limit = "This is more than 1,000 %@. The bridge starts with that limit for one transfer and refuses more until the SORA Parliament raises it."
        let keys = ["Request approval for bridge transfers", "Review bridge transfer", "Approve this bridge transfer?", "To network",
                    "Amount", "Recipient", "Maximum fee", "Transfer limit", limit, "Bridge route revision",
                    "Verify the amount, destination network, recipient and fee before signing.",
                    "This transaction is expired, invalid or not a supported bridge transfer. Nothing has been signed."]
        let languages = Bundle.main.localizations.filter { $0 != "Base" }
        XCTAssertGreaterThanOrEqual(languages.count, 28)
        for language in languages {
            for key in keys {
                let text = WalletUX.text(key, language: language)
                // The app shows English text in Akkadian and Egyptian wherever they have none.
                XCTAssertEqual(text == key, ["en", "akk", "egy-Egyp"].contains(language), "\(language): \(key)")
                XCTAssertEqual(text.components(separatedBy: "%@").count, key.components(separatedBy: "%@").count, "\(language): \(key)")
            }
        }
    }
}
