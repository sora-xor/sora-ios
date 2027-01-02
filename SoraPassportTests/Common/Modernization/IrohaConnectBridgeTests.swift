// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation
import NexusTransferCodec
import SoraFoundation
import XCTest
@testable import SoraPassport

/// The wallet's network has no SCCP yet, so these tests turn it on for the link that they open.
@MainActor
@available(iOS 26, macOS 26, *)
final class IrohaConnectBridgeTests: XCTestCase {
    private var language = "en"
    private var fixtures: [ConnectScreenFixture] = []
    private var vector: [String: Any] = [:]
    private var orders: [String: Any] = [:]

    override func setUpWithError() throws {
        language = LocalizationManager.shared.selectedLocalization
        LocalizationManager.shared.selectedLocalization = "en"
        // Written by the encoder of the TONSWAP website. The codec's own tests read the same file.
        let root = (0 ..< 4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let directory = root.appendingPathComponent("VendorPackages/NexusTransferCodec/Tests/NexusTransferCodecTests")
        func read(_ name: String) throws -> [String: Any] {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: directory.appendingPathComponent(name))) as? [String: Any])
        }
        vector = try read("bridge-transfer.json")
        orders = try read("uranai-orders.json")
    }

    override func tearDown() {
        fixtures.forEach { $0.screen.applicationDidEnterBackground(); $0.window.isHidden = true }
        fixtures.removeAll()
        LocalizationManager.shared.selectedLocalization = language
        super.tearDown()
    }

    private func make(version: Int = 2, bridge: Bool = true) throws -> ConnectScreenFixture {
        let f = try ConnectScreenFixture(age: 0, version: version, hasBridge: bridge)
        fixtures.append(f)
        f.screen.loadViewIfNeeded()
        f.screen.viewDidAppear(false)
        return f
    }

    /// What the SCCP page asks for.
    private let permissions = IrohaConnectPermissions(methods: ["sign_transaction"], events: [], resources: nil)

    /// An order of the test wallet on the network of its session.
    private func order(_ name: String, for f: ConnectScreenFixture) throws -> Data {
        var payload = try XCTUnwrap(Data(base64Encoded: XCTUnwrap(orders[name] as? String)))
        payload.replaceSubrange(6 ..< 38, with: f.launch.network.bytes)
        return payload
    }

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

    func testALinkNamesTheNetworkAndTheAddressOfTheWalletAndNothingElse() throws {
        let otherId = "hash:" + String(repeating: "1", count: 64) + "#4667" // No network has it.
        for version in 1 ... 2 {
            for bridge in [false, true] {
                let launch = try make(version: version, bridge: bridge).launch
                XCTAssertEqual(launch.hasBridge, bridge)
                XCTAssertEqual(launch.networkId, .taira)
                XCTAssertEqual(launch.node, TairaClient.origin)
                for (id, node) in [
                    (otherId, TairaClient.origin.absoluteString), (TairaClient.networkLiteral, "https://taira.sora.org:9444"),
                    (TairaClient.networkLiteral, "https://minamoto.sora.org"),
                    (TairaClient.networkLiteral, TairaClient.origin.absoluteString + "0"),
                ] {
                    XCTAssertThrowsError(try ConnectScreenFixture(age: 0, version: version, networkId: id, node: node, hasBridge: bridge), node)
                }
            }
            // Without a word from a test, the constant beside the id decides.
            XCTAssertEqual(try IrohaConnectLaunch.parse(make(version: version).link).hasBridge, TairaClient.hasBridge)
        }
        // No SCCP runs on the network with this id.
        if TairaClient.networkLiteral.hasPrefix("hash:2536F59628AD") { XCTAssertFalse(TairaClient.hasBridge) }
    }

    func testEveryRouteIsReviewedAndSignedAfterPairingFromBothLinks() throws {
        for version in 1 ... 2 {
            let f = try make(version: version)
            try f.open(permissions: permissions)
            XCTAssertTrue(f.visibleText.contains("Uranai buy and sell approvals; Request approval for SCCP transfers"))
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
                XCTAssertTrue(f.visibleText.contains("Review SCCP transfer"))
                XCTAssertTrue(f.visibleText.contains("Amount: \(amount)\nTo network: \(network)\nRecipient: \(recipient)\nMaximum fee: 0.25 XOR"), f.visibleText)
                XCTAssertFalse(f.visibleText.contains("Transfer limit"))
                XCTAssertTrue(f.text.contains("SCCP route revision: 3"))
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
            XCTAssertTrue(f.visibleText.contains("not a supported Uranai order or SCCP transfer"))
            XCTAssertFalse(try f.button("Cannot sign this request").isEnabled)
            try f.button("Decline signature").sendActions(for: .touchUpInside)
            guard case .signError = try f.lastPayload() else { return XCTFail("Expected an error") }
        }
        XCTAssertEqual(f.signatures.count, 1) // The approval of the connection
    }

    /// Signs the request on the screen and checks the signature against the bytes that the app sent.
    private func sign(_ payload: Data, title: String, on f: ConnectScreenFixture) throws {
        try f.send(.signRequest(.transaction(bytes: payload)))
        let titles = ["Review Uranai buy", "Review Uranai sale", "Review SCCP transfer"].filter { f.visibleText.contains($0) }
        XCTAssertEqual(titles, [title])
        try f.button("Sign transaction").sendActions(for: .touchUpInside)
        f.auth.finish(.success(()))
        guard case let .signResult(signature) = try f.lastPayload() else { return XCTFail("Missing signature: \(title)") }
        var digest = Blake2b.hash256(payload)
        digest[31] |= 1
        XCTAssertTrue(f.signingKey.publicKey.isValidSignature(signature, for: digest), title)
    }

    private func refuse(_ payload: Data, reason: String, on f: ConnectScreenFixture) throws {
        let count = f.signatures.count
        try f.send(.signRequest(.transaction(bytes: payload)))
        XCTAssertTrue(f.visibleText.contains("Cannot review request"))
        XCTAssertTrue(f.visibleText.contains(reason), f.visibleText)
        XCTAssertFalse(try f.button("Cannot sign this request").isEnabled)
        try f.button("Decline signature").sendActions(for: .touchUpInside)
        guard case .signError = try f.lastPayload() else { return XCTFail("Expected an error") }
        XCTAssertEqual(f.signatures.count, count)
    }

    func testOneNetworkSignsOrdersAndBridgeTransfersAndTheTitleSaysWhichOneItIs() throws {
        // What Uranai asks for. The SCCP page asks for transactions only.
        let all = IrohaConnectPermissions(methods: ["sign_transaction", "sign_raw"], events: [], resources: [IrohaConnectPermissions.torii])
        for permissions in [permissions, all] {
            let f = try make()
            try f.approve(permissions: permissions)
            try sign(order("buy", for: f), title: "Review Uranai buy", on: f)
            try sign(transfer("payload", for: f), title: "Review SCCP transfer", on: f)
            try sign(order("sell", for: f), title: "Review Uranai sale", on: f)
            try sign(transfer("payload", of: "solana", for: f), title: "Review SCCP transfer", on: f)
        }
    }

    /// The codec's own tests try every mixture. This one shows that the screen offers no signature for it.
    func testAMixtureOfAnOrderAndABridgeTransferCannotBeSigned() throws {
        func field(_ bytes: Data) -> Data {
            (bytes.count < 128 ? Data([UInt8(bytes.count)]) : Data([UInt8(bytes.count & 127 | 128), UInt8(bytes.count >> 7)])) + bytes
        }
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        /// The executable is the fourth field, after the network, the account and the creation time.
        func executable(_ payload: Data) -> Range<Int> {
            let start = 1 + 37 + 1 + 58 + 1 + 8
            return start + 2 ..< start + 2 + Int(payload[start] & 127) + Int(payload[start + 1]) << 7
        }
        let f = try make()
        try f.approve(permissions: permissions)
        let buy = try order("buy", for: f), bridge = try transfer("payload", for: f)
        func replaced(_ value: Data) -> Data { buy[..<106] + field(value) + buy[executable(buy).upperBound...] }
        XCTAssertEqual(replaced(buy[executable(buy)]), buy)
        // A batch: its tag, its length in two bytes, the number of its items and the items.
        let items = buy[executable(buy)].dropFirst(4 + 2 + 8)
        // A list: its tag, its length in two bytes, the number of its instructions and the one instruction.
        let record = field(little(UInt32(0)) + Data(bridge[executable(bridge)].dropFirst(4 + 2 + 8)))
        for mixture in [record + items, Data(items) + record] {
            try refuse(replaced(little(UInt32(4)) + field(little(UInt64(3)) + mixture)), reason: "not a supported Uranai order or SCCP transfer", on: f)
        }
        try refuse(replaced(bridge[executable(bridge)]), reason: "not a supported Uranai order or SCCP transfer", on: f)
        try sign(buy, title: "Review Uranai buy", on: f)
        try sign(bridge, title: "Review SCCP transfer", on: f)
    }

    func testNothingIsSignedForAnEmptyNetworkIdOrOneThatTairaHadBefore() throws {
        let f = try make()
        try f.approve(permissions: permissions)
        let earlier = try [
            "hash:82531CE8EAE8BFF6BEECA4698BFD13A3BC8BEC5F0EE0D23D428C97FC17AB0F3B#3E94",
            "hash:4978D0BD15FC32B834672B27BBD8A03653B1DF060A1EEE7E9374D29AF3886D91#6774",
        ].map { try IrohaConnectNetworkLiteral($0).bytes }.filter { $0 != f.launch.network.bytes }
        for (own, title) in [(try transfer("payload", for: f), "Review SCCP transfer"), (try transfer("kusd", for: f), "Review SCCP transfer"),
                             (try order("buy", for: f), "Review Uranai buy"), (try order("sell", for: f), "Review Uranai sale")] {
            for id in [Data(repeating: 0, count: 32), Data(repeating: 0, count: 31) + Data([1])] + earlier {
                var payload = own
                payload.replaceSubrange(6 ..< 38, with: id)
                try refuse(payload, reason: "not a supported Uranai order or SCCP transfer", on: f)
            }
            // The same bytes with the id of the wallet's network are signed.
            try sign(own, title: title, on: f)
        }
    }

    func testNoBridgeTransferIsSignedOnANetworkWithoutTheBridge() throws {
        let f = try make(bridge: false)
        try f.open(permissions: permissions)
        XCTAssertTrue(f.visibleText.contains("Uranai buy and sell approvals"))
        XCTAssertFalse(f.visibleText.contains("SCCP"))
        let g = try make(bridge: false)
        try g.approve(permissions: permissions)
        for name in ["payload", "kusd"] {
            try refuse(transfer(name, for: g), reason: "outside the supported Uranai buy and sell flows", on: g)
        }
        try sign(order("buy", for: g), title: "Review Uranai buy", on: g)
    }

    func testTheNewTextsAreInEveryLanguageOfTheApp() throws {
        let limit = "This is more than 1,000 %@. SCCP starts with that limit for one transfer and refuses more until the SORA Parliament raises it."
        let keys = ["Request approval for SCCP transfers", "Review SCCP transfer", "Approve this SCCP transfer?", "To network",
                    "Amount", "Recipient", "Maximum fee", "Transfer limit", limit, "SCCP route revision",
                    "Verify the amount, destination network, recipient and fee before signing.",
                    "This transaction is expired, invalid or not a supported Uranai order or SCCP transfer. Nothing has been signed.",
                    "This account has no Connect signing key on Taira yet, so nothing was signed.",
                    "This wallet cannot register the Connect signing key on Taira."]
        let languages = Bundle.main.localizations.filter { $0 != "Base" }
        XCTAssertGreaterThanOrEqual(languages.count, 28)
        // The word for bridge in the languages of the app. The app calls it SCCP.
        let word = #"bridge|brücke|puente|köprü|körpü|jembatan|jambatan|silta|ブリッジ|桥|橋|جسر|גשר|ब्रिज|(?<!yêu )cầu"#
            + #"|(?<!\p{L})(мост|híd|(bro(en|ruten)?|brug|ponte?|mostu?|پل)(?!\p{L}))"#
        for language in languages {
            for key in keys {
                let text = WalletUX.text(key, language: language)
                // The app shows English text in Akkadian and Egyptian wherever they have none.
                XCTAssertEqual(text == key, ["en", "akk", "egy-Egyp"].contains(language), "\(language): \(key)")
                XCTAssertEqual(text.components(separatedBy: "%@").count, key.components(separatedBy: "%@").count, "\(language): \(key)")
                XCTAssertEqual(text.contains("SCCP"), key.contains("SCCP"), "\(language): \(text)")
                XCTAssertNil(text.range(of: word, options: [.regularExpression, .caseInsensitive]), "\(language): \(text)")
            }
        }
    }
}
