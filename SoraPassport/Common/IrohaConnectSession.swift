// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation
import IrohaCrypto
import LocalAuthentication
import NexusTransferCodec
import SoraKeystore

struct IrohaConnectWalletContext: Equatable {
    let walletId: String
    let networkId: NetworkId
    let accountId: String
    let publicKey: Data

    // accountId is the saved address, which signing checks against the derived key.
    // Connect names the account that this key itself commits to.
    var connectID: String {
        (try? ConnectIdentity.taira(ConnectIdentity.controller(publicKey))) ?? ""
    }
}

final class IrohaConnectWalletProvider {
    private let keystore: KeystoreProtocol
    private let store: WalletNetworkStore
    private let selectedAccount: () -> AccountItem?

    init(
        keystore: KeystoreProtocol = Keychain(),
        store: WalletNetworkStore? = nil,
        selectedAccount: @escaping () -> AccountItem? = {
            SelectedWalletSettings.shared.currentAccount
        }
    ) throws {
        self.keystore = keystore
        self.store = try store ?? WalletNetworkStore()
        self.selectedAccount = selectedAccount
    }

    // The Connect handshake still only admits Ed25519. The shared scoped
    // sign method below also serves authenticated Taira transactions.
    func context(for launch: IrohaConnectLaunch) throws -> IrohaConnectWalletContext {
        guard
            let selected = selectedAccount(),
            let snapshot = try store.load(),
            snapshot.selectedWalletId == selected.address,
            snapshot.wallets.filter({ $0.id == selected.address }).count == 1,
            let wallet = snapshot.wallets.first(where: { $0.id == selected.address }),
            wallet.existingSoraAddress == selected.address,
            wallet.secretSource.supportsNexusDerivation
        else {
            throw IrohaConnectError.walletUnavailable
        }
        let matches = snapshot.accounts.filter {
            $0.walletId == selected.address && $0.networkId == launch.networkId
        }
        if matches.count == 1, let algorithm = matches.first?.nexusAlgorithm, algorithm != .ed25519 {
            throw IrohaConnectError.requiresEd25519
        }
        guard
            matches.count == 1,
            let account = matches.first,
            account.derivationVersion == 1,
            account.publicKey.count == 32,
            let configuration = NexusNetworkConfiguration.configuration(for: launch.networkId),
            configuration.satisfiesCurrentTairaContract
        else {
            throw IrohaConnectError.walletUnavailable
        }
        do {
            try configuration.validate(address: account.address)
        } catch {
            throw IrohaConnectError.walletUnavailable
        }
        return IrohaConnectWalletContext(
            walletId: selected.address,
            networkId: launch.networkId,
            accountId: account.address,
            publicKey: account.publicKey
        )
    }

    func sign(_ message: Data, context expected: IrohaConnectWalletContext) throws -> Data {
        guard !message.isEmpty else {
            throw IrohaConnectError.protocolViolation("empty signing message")
        }
        return try withAccount(expected) { algorithm, seed in
            try algorithm.sign(message, seed: seed, publicKey: expected.publicKey)
        }
    }

    func offchain(_ message: Data?, context expected: IrohaConnectWalletContext,
                  network: Data, registered: Data? = nil) throws -> Data {
        try withAccount(expected) { algorithm, seed in
            guard algorithm == .ed25519 else { throw IrohaConnectError.requiresEd25519 }
            let key = try IrohaConnectRegistration.derive(seed: seed, network: network)
            let publicKey = key.publicKey.rawRepresentation
            guard let message else { return publicKey }
            guard publicKey == registered, publicKey != expected.publicKey else {
                throw IrohaConnectError.protocolViolation("The registered signing key does not match this wallet.")
            }
            return try key.signature(for: message)
        }
    }

    private func withAccount(_ expected: IrohaConnectWalletContext,
                             perform: (NexusKeyAlgorithm, Data) throws -> Data) throws -> Data {
        guard
            let selected = selectedAccount(),
            selected.address == expected.walletId,
            let snapshot = try store.load(),
            snapshot.selectedWalletId == expected.walletId,
            let account = snapshot.accounts.first(where: {
                $0.walletId == expected.walletId && $0.networkId == expected.networkId
            }),
            let algorithm = account.nexusAlgorithm,
            account.publicKey == expected.publicKey, account.address == expected.accountId,
            let configuration = NexusNetworkConfiguration.configuration(for: expected.networkId),
            configuration.satisfiesCurrentTairaContract
        else {
            throw IrohaConnectError.walletUnavailable
        }

        guard var entropy = try keystore.fetchEntropyForAddress(expected.walletId) else {
            throw IrohaConnectError.walletUnavailable
        }
        defer { entropy.resetBytes(in: entropy.startIndex ..< entropy.endIndex) }
        var mnemonic = try IRMnemonicCreator(language: .english)
            .mnemonic(fromEntropy: entropy)
            .toString()
        defer { mnemonic.removeAll(keepingCapacity: false) }
        var derived = try NexusKeyDerivation.derive(
            mnemonic: mnemonic,
            configuration: configuration, algorithm: algorithm
        )
        defer { derived.wipe() }
        guard
            derived.derivationPath == algorithm.path(in: configuration.derivationProfile),
            derived.publicKey == expected.publicKey,
            derived.address == expected.accountId
        else {
            throw IrohaConnectError.walletUnavailable
        }
        return try perform(algorithm, derived.privateKey)
    }
}

enum IrohaConnectSessionEvent: Equatable {
    case none
    case open(metadata: IrohaConnectAppMetadata?, permissions: IrohaConnectPermissions?)
    case signingRequest(IrohaConnectSigningRequest)
    case display(title: String, body: String)
    case closed(reason: String)
}

struct IrohaConnectSessionResult: Equatable {
    let event: IrohaConnectSessionEvent
    let outbound: [Data]
}

struct IrohaConnectSignatureResponse {
    enum Outcome { case signed, expired, unreadable, declined }

    let frame: Data
    let outcome: Outcome
}

final class IrohaConnectSessionEngine {
    private struct PendingSignature {
        let sequence: UInt64
        let request: IrohaConnectSigningRequest
        let receivedAt: Date

        func isFresh(at now: Date) -> Bool {
            let age = now.timeIntervalSince(receivedAt)
            return age >= 0 && age < IrohaConnectSessionEngine.requestLifetime
        }
    }

    private enum State {
        case awaitingOpen
        /// The application key comes from the Open frame, after the launch has accepted it.
        case awaitingApproval(appPublicKey: Data, IrohaConnectAppMetadata?, IrohaConnectPermissions?)
        case connected(IrohaConnectAppMetadata?, IrohaConnectPermissions?)
        case closed
    }

    static let approvalLifetime: TimeInterval = 120
    static let requestLifetime: TimeInterval = 120

    let launch: IrohaConnectLaunch
    private var state: State = .awaitingOpen
    private var expectedAppSequence: UInt64 = 1
    private var expectedServerSequence: UInt64 = 1
    private var nextWalletSequence: UInt64 = 1
    private var directionKeys: IrohaConnectDirectionKeys?
    private var pendingSignature: PendingSignature?
    var pendingRequest: IrohaConnectSigningRequest? { pendingSignature?.request }
    var pendingRequestSequence: UInt64? { pendingSignature?.sequence }
    private(set) var approvedAccount: IrohaConnectWalletContext?

    init(launch: IrohaConnectLaunch) {
        self.launch = launch
    }

    deinit { wipe() }

    var isClosed: Bool {
        if case .closed = state { return true }
        return false
    }

    func receive(_ data: Data, now: Date = Date()) throws -> IrohaConnectSessionResult {
        do {
            return try receiveValidated(data, now: now)
        } catch {
            if !isClosed {
                wipe()
                state = .closed
            }
            throw error
        }
    }

    private func receiveValidated(
        _ data: Data,
        now: Date
    ) throws -> IrohaConnectSessionResult {
        try requireActive(now)
        let frame = try IrohaConnectWire.decodeFrame(data)
        guard frame.sid == launch.sid, frame.direction == 0 else {
            throw closeWithViolation("session or direction mismatch")
        }
        if case .control(.serverEvent) = frame.kind {
            guard frame.sequence == expectedServerSequence else {
                throw closeWithViolation("out-of-order or replayed server event")
            }
            expectedServerSequence = try incrementSequence(
                expectedServerSequence,
                label: "server event"
            )
            return IrohaConnectSessionResult(event: .none, outbound: [])
        }
        guard frame.sequence == expectedAppSequence else {
            throw closeWithViolation("out-of-order or replayed app frame")
        }

        switch state {
        case .awaitingOpen:
            guard
                frame.sequence == 1,
                case let .control(.open(appPublicKey, metadata, network, permissions)) = frame.kind,
                network == launch.network,
                launch.binds(appPublicKey: appPublicKey)
            else {
                throw closeWithViolation("first frame is not the bound Open request")
            }
            try permissions?.validate()
            if let metadata {
                try validate(metadata: metadata)
            }
            expectedAppSequence = 2
            state = .awaitingApproval(appPublicKey: appPublicKey, metadata, permissions)
            return IrohaConnectSessionResult(
                event: .open(metadata: metadata, permissions: permissions),
                outbound: []
            )

        case let .connected(_, permissions):
            expectedAppSequence = try incrementSequence(
                expectedAppSequence,
                label: "application"
            )
            switch frame.kind {
            case let .control(.ping(nonce)):
                let response = IrohaConnectWire.encodePong(
                    sid: launch.sid,
                    sequence: try takeWalletSequence(),
                    nonce: nonce
                )
                return IrohaConnectSessionResult(event: .none, outbound: [response])
            case let .control(.close(_, _, reason, _)):
                wipe()
                state = .closed
                return IrohaConnectSessionResult(event: .closed(reason: reason), outbound: [])
            case let .ciphertext(direction, ciphertext):
                guard direction == 0, let keys = directionKeys else {
                    throw closeWithViolation("encrypted frame arrived before approval")
                }
                var plaintext = try IrohaConnectCrypto.decrypt(
                    ciphertext: ciphertext,
                    key: keys.appToWallet,
                    sid: launch.sid,
                    direction: 0,
                    sequence: frame.sequence
                )
                defer {
                    plaintext.resetBytes(
                        in: plaintext.startIndex ..< plaintext.endIndex
                    )
                }
                let (envelopeSequence, payload) = try IrohaConnectWire.decodeEnvelope(plaintext)
                guard envelopeSequence == frame.sequence else {
                    throw closeWithViolation("frame and envelope sequence mismatch")
                }
                return try handle(payload, sequence: frame.sequence, permissions: permissions, now: now)
            default:
                throw closeWithViolation("unexpected control frame after approval")
            }

        case .awaitingApproval:
            throw closeWithViolation("app sent data before wallet approval")
        case .closed:
            throw IrohaConnectError.protocolViolation("session is already closed")
        }
    }

    func approve(
        account: IrohaConnectWalletContext,
        signer: (Data) throws -> Data,
        now: Date = Date()
    ) throws -> Data {
        try requireActive(now)
        guard case let .awaitingApproval(appPublicKey, metadata, permissions) = state else {
            throw closeWithViolation("session is not awaiting approval")
        }
        guard account.networkId == launch.networkId, account.publicKey.count == 32 else {
            throw closeWithViolation("wallet account does not match this network")
        }
        let (walletPublicKey, negotiated) = try IrohaConnectCrypto.encapsulate(
            appPublicKey: appPublicKey, sid: launch.sid
        )
        var keys = negotiated
        do {
            func approvalPreimage(_ proof: IrohaConnectSignInProof?) throws -> Data {
                try IrohaConnectWire.approvalPreimage(
                    launch: launch,
                    appPublicKey: appPublicKey,
                    walletKey: walletPublicKey,
                    accountPublicKey: account.publicKey,
                    accountId: account.connectID,
                    permissions: permissions,
                    proof: proof
                )
            }
            let proof = try launch.pairingSecret.map {
                try IrohaConnectWire.pairingProof(secret: $0, unprovenPreimage: approvalPreimage(nil))
            }
            let preimage = try approvalPreimage(proof)
            let signature = try signer(preimage)
            guard
                signature.count == 64,
                let signingKey = try? Curve25519.Signing.PublicKey(
                    rawRepresentation: account.publicKey
                ),
                signingKey.isValidSignature(signature, for: preimage)
            else {
                throw IrohaConnectError.protocolViolation(
                    "approval signature does not match the selected Ed25519 account"
                )
            }
            let response = try IrohaConnectWire.encodeApprove(
                sid: launch.sid,
                sequence: try takeWalletSequence(),
                walletKey: walletPublicKey,
                accountPublicKey: account.publicKey,
                accountId: account.connectID,
                permissions: permissions,
                proof: proof,
                signature: signature
            )
            directionKeys = keys
            approvedAccount = account
            state = .connected(metadata, permissions)
            return response
        } catch {
            keys.wipe()
            throw error
        }
    }

    func rejectPairing(reason: String = "User declined the connection") throws -> Data? {
        guard case .awaitingApproval = state else {
            wipe()
            state = .closed
            return nil
        }
        let response = IrohaConnectWire.encodeReject(
            sid: launch.sid,
            sequence: try takeWalletSequence(),
            code: 4001,
            codeId: "user_rejected",
            reason: String(reason.prefix(512))
        )
        wipe()
        state = .closed
        return response
    }

    func approvePendingSignature(
        sequence: UInt64,
        account: IrohaConnectWalletContext,
        registration: IrohaConnectRegistration? = nil,
        signer: (Data) throws -> Data,
        now: Date = Date()
    ) throws -> IrohaConnectSignatureResponse {
        try requireActive(now)
        guard let pending = pendingSignature, pending.sequence == sequence, account == approvedAccount else {
            throw closeWithViolation("no matching signature request is pending")
        }
        // Consume the exact reviewed slot before invoking the signing provider.
        pendingSignature = nil
        guard pending.isFresh(at: now) else { return try expiredSignature() }

        let request = pending.request
        let review = IrohaConnectSigningReview(request: request, launch: launch, key: account.publicKey, now: now)
        guard review.canSign else {
            return try IrohaConnectSignatureResponse(
                frame: encryptedOutbound(.signError(code: "UNREADABLE_REQUEST", message: review.unavailableReason)),
                outcome: .unreadable
            )
        }
        let input: Data, verificationKey: Data
        switch request {
        case .transaction:
            guard let digest = review.transactionDigest, registration == nil else { throw closeWithViolation("invalid order") }
            input = digest
            verificationKey = account.publicKey
        case let .raw(domain, bytes):
            guard let registration else { throw closeWithViolation("missing registered signing key") }
            input = try registration.signingInput(network: launch.network.bytes, controller: account.publicKey,
                                                  domain: domain, bytes: bytes)
            verificationKey = registration.publicKey
        }
        let signature = try signer(input)
        guard
            signature.count == 64,
            let signingKey = try? Curve25519.Signing.PublicKey(rawRepresentation: verificationKey),
            signingKey.isValidSignature(signature, for: input)
        else {
            throw closeWithViolation(
                "signature does not match the approved Ed25519 account"
            )
        }
        return try IrohaConnectSignatureResponse(
            frame: encryptedOutbound(.signResult(signature: signature)),
            outcome: .signed
        )
    }

    func rejectPendingSignature(
        sequence: UInt64,
        now: Date = Date(),
        timerFired: Bool = false
    ) throws -> IrohaConnectSignatureResponse {
        try requireActive(now)
        guard let pending = pendingSignature, pending.sequence == sequence else {
            throw closeWithViolation("no matching signature request is pending")
        }
        pendingSignature = nil
        guard !timerFired, pending.isFresh(at: now) else { return try expiredSignature() }
        return try IrohaConnectSignatureResponse(
            frame: encryptedOutbound(.signError(code: "USER_REJECTED", message: "Rejected by user.")),
            outcome: .declined
        )
    }

    private func expiredSignature() throws -> IrohaConnectSignatureResponse {
        try IrohaConnectSignatureResponse(
            frame: encryptedOutbound(.signError(
                code: "REQUEST_EXPIRED",
                message: "IrohaConnect request approval token has expired."
            )),
            outcome: .expired
        )
    }

    func close(reason: String = "Wallet closed the connection") -> Data? {
        guard !isClosed else { return nil }
        defer {
            wipe()
            state = .closed
        }
        if directionKeys != nil {
            return try? encryptedOutbound(
                .close(who: 1, code: 1000, reason: String(reason.prefix(512)), retryable: false)
            )
        }
        return nil
    }

    private func handle(
        _ payload: IrohaConnectEnvelopePayload,
        sequence: UInt64,
        permissions: IrohaConnectPermissions?,
        now: Date
    ) throws -> IrohaConnectSessionResult {
        switch payload {
        case let .signRequest(request):
            guard pendingRequest == nil else {
                throw closeWithViolation("a second signing request arrived before resolution")
            }
            guard !request.bytes.isEmpty, request.bytes.count <= 524_288,
                  permissions?.permits(request) == true else {
                throw closeWithViolation("signing request exceeds granted permission")
            }
            pendingSignature = PendingSignature(sequence: sequence, request: request, receivedAt: now)
            return IrohaConnectSessionResult(event: .signingRequest(request), outbound: [])
        case let .display(title, body):
            guard pendingRequest == nil else {
                throw closeWithViolation("display request arrived during signature review")
            }
            guard title.utf8.count <= 512, body.utf8.count <= 8_192 else {
                throw closeWithViolation("display request exceeds its limit")
            }
            return IrohaConnectSessionResult(event: .display(title: title, body: body), outbound: [])
        case let .close(_, _, reason, _):
            wipe()
            state = .closed
            return IrohaConnectSessionResult(event: .closed(reason: reason), outbound: [])
        case let .reject(_, _, reason):
            wipe()
            state = .closed
            return IrohaConnectSessionResult(event: .closed(reason: reason), outbound: [])
        case .signResult, .signError:
            throw closeWithViolation("app sent a wallet-only signing result")
        }
    }

    private func encryptedOutbound(_ payload: IrohaConnectEnvelopePayload) throws -> Data {
        guard let keys = directionKeys else {
            throw closeWithViolation("encryption keys are unavailable")
        }
        let sequence = try takeWalletSequence()
        var envelope = try IrohaConnectWire.encodeEnvelope(
            sequence: sequence,
            payload: payload
        )
        defer {
            envelope.resetBytes(in: envelope.startIndex ..< envelope.endIndex)
        }
        let ciphertext = try IrohaConnectCrypto.encrypt(
            envelope: envelope,
            key: keys.walletToApp,
            sid: launch.sid,
            direction: 1,
            sequence: sequence
        )
        return IrohaConnectWire.encodeCiphertext(
            sid: launch.sid,
            sequence: sequence,
            bytes: ciphertext
        )
    }

    private func takeWalletSequence() throws -> UInt64 {
        let current = nextWalletSequence
        nextWalletSequence = try incrementSequence(current, label: "wallet")
        return current
    }

    private func incrementSequence(
        _ sequence: UInt64,
        label: String
    ) throws -> UInt64 {
        guard sequence < UInt64.max else {
            throw closeWithViolation("\(label) sequence space is exhausted")
        }
        return sequence + 1
    }

    private func validate(metadata: IrohaConnectAppMetadata) throws {
        guard
            !metadata.name.isEmpty,
            metadata.name == metadata.name.trimmingCharacters(
                in: .whitespacesAndNewlines
            ),
            metadata.name.utf8.count <= 128,
            !metadata.name.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else {
            throw closeWithViolation("application name is not canonical")
        }
        if let value = metadata.url {
            guard
                value == value.trimmingCharacters(in: .whitespacesAndNewlines),
                let components = URLComponents(string: value),
                components.scheme == "https",
                let host = components.host,
                !host.isEmpty,
                host == host.lowercased(),
                components.user == nil,
                components.password == nil,
                components.fragment == nil,
                components.url?.absoluteString == value
            else {
                throw closeWithViolation(
                    "application URL is not a canonical HTTPS origin"
                )
            }
        }
        if let iconHash = metadata.iconHash,
           iconHash.range(
               of: #"^[0-9a-fA-F]{64}$"#,
               options: .regularExpression
           ) == nil {
            throw closeWithViolation("application icon hash is invalid")
        }
    }

    private func requireActive(_ now: Date) throws {
        guard !isClosed else {
            throw IrohaConnectError.protocolViolation("session is already closed")
        }
        switch state {
        case .awaitingOpen, .awaitingApproval:
            guard now.timeIntervalSince(launch.receivedAt) >= 0,
                  now.timeIntervalSince(launch.receivedAt) < Self.approvalLifetime else {
                wipe()
                state = .closed
                throw IrohaConnectError.expired
            }
        case .connected:
            break
        case .closed:
            throw IrohaConnectError.protocolViolation("session is already closed")
        }
    }

    private func closeWithViolation(_ reason: String) -> IrohaConnectError {
        wipe()
        state = .closed
        return .protocolViolation(reason)
    }

    private func wipe() {
        directionKeys?.wipe()
        directionKeys = nil
        pendingSignature = nil
        approvedAccount = nil
    }
}

protocol IrohaConnectAuthenticating: AnyObject {
    func authenticate(reason: String, completion: @escaping (Result<Void, Error>) -> Void)
    /// Ends an open question without an approval and calls `done` once its page is gone.
    func cancel(then done: @escaping () -> Void)
}

/// Approves a dApp connection or signature with the app PIN, or with Face ID
/// or Touch ID for the faces or fingers the owner approved with that PIN. The
/// iPhone passcode alone is not enough: whoever has seen it could otherwise
/// approve signatures on a stolen phone.
final class IrohaConnectAuthenticator: IrohaConnectAuthenticating, AuthorizationPresentable {
    private var question: Task<Void, Never>?

    func authenticate(reason: String, completion: @escaping (Result<Void, Error>) -> Void) {
        question = Task { @MainActor in
            guard !Task.isCancelled else { return completion(.failure(IrohaConnectError.authenticationFailed)) }
            self.authorize(animated: true, cancellable: true, inView: nil) { authorized in
                completion(authorized ? .success(()) : .failure(IrohaConnectError.authenticationFailed))
            }
        }
    }

    func cancel(then done: @escaping () -> Void) {
        question?.cancel()
        removeExistingAuthViewIfPresented(completion: done)
    }
}

protocol IrohaConnectTransport: AnyObject {
    var onOpen: (() -> Void)? { get set }
    var onData: ((Data) -> Void)? { get set }
    var onClosed: ((String) -> Void)? { get set }
    var onFailure: ((Error) -> Void)? { get set }
    func connect()
    func send(_ data: Data)
    func cancel()
}

final class IrohaConnectWebSocket: NSObject, URLSessionWebSocketDelegate, IrohaConnectTransport {
    var onOpen: (() -> Void)?
    var onData: ((Data) -> Void)?
    var onClosed: ((String) -> Void)?
    var onFailure: ((Error) -> Void)?

    private let url: URL
    private let expectedProtocol: String
    private var task: URLSessionWebSocketTask?
    private var didReportFailure = false
    private var cancelledLocally = false
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(
            configuration: configuration,
            delegate: self,
            delegateQueue: OperationQueue.main
        )
    }()

    init(url: URL, protocol expectedProtocol: String) {
        self.url = url
        self.expectedProtocol = expectedProtocol
        super.init()
    }

    deinit { cancel() }

    func connect() {
        guard task == nil else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(expectedProtocol, forHTTPHeaderField: "Sec-WebSocket-Protocol")
        let task = session.webSocketTask(with: request)
        task.maximumMessageSize = IrohaConnectFrame.maximumBytes
        self.task = task
        task.resume()
    }

    func send(_ data: Data) {
        guard data.count <= IrohaConnectFrame.maximumBytes, let task else {
            report(IrohaConnectError.connectionFailed)
            return
        }
        task.send(.data(data)) { [weak self] error in
            if let error { DispatchQueue.main.async { self?.report(error) } }
        }
    }

    func cancel() {
        cancelledLocally = true
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session.invalidateAndCancel()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard `protocol` == expectedProtocol else {
            report(IrohaConnectError.protocolViolation("relay did not negotiate token authentication"))
            cancel()
            return
        }
        onOpen?()
        receive()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if let error { report(error) }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        guard !cancelledLocally else { return }
        let message = reason
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { String($0.prefix(512)) }
            ?? "The relay closed the connection."
        onClosed?(message)
    }

    private func receive() {
        task?.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case let .success(.data(data)):
                    guard data.count <= IrohaConnectFrame.maximumBytes else {
                        self.report(IrohaConnectError.protocolViolation("relay frame is too large"))
                        self.cancel()
                        return
                    }
                    self.onData?(data)
                    if self.task != nil { self.receive() }
                case .success(.string):
                    self.report(IrohaConnectError.protocolViolation("text relay frames are not supported"))
                    self.cancel()
                case let .failure(error):
                    self.report(error)
                @unknown default:
                    self.report(IrohaConnectError.connectionFailed)
                }
            }
        }
    }

    private func report(_ error: Error) {
        guard !cancelledLocally, !didReportFailure else { return }
        didReportFailure = true
        onFailure?(error)
    }
}
