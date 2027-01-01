// This file is part of the SORA network and Polkaswap app.
// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import UIKit

final class IrohaConnectCoordinator: AuthorizationAccessible {
    static let shared = IrohaConnectCoordinator()

    private let isWalletPage: (UIViewController) -> Bool
    private weak var activeController: IrohaConnectViewController?
    private weak var waitingWindow: UIWindow?
    private var waiting: Timer?

    /// A request opens above the wallet's main page. Without SORA2 that is the page with the other networks.
    init(isWalletPage: @escaping (UIViewController) -> Bool = {
        $0 is MainTabBarViewController || $0.children.contains { $0 is NexusPortfolioViewController }
    }) {
        self.isWalletPage = isWalletPage
    }

    func canHandle(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        return ["iroha", "irohaconnect"].contains(components.scheme?.lowercased() ?? "") &&
            components.host == "connect"
    }

    @discardableResult
    func handle(_ url: URL, in window: UIWindow?) -> Bool {
        guard canHandle(url) else { return false }
        let receivedAt = Date()
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            self.open(url, receivedAt: receivedAt, in: window)
        }
        return true
    }

    func open(_ url: URL, receivedAt: Date, in window: UIWindow) {
        stopWaiting()
        if let activeController, !activeController.isTerminal {
            activeController.showTransientMessage(
                "Finish or close the current IrohaConnect request before opening another."
            )
            return
        }
        guard !isOccupied(window) else {
            // The link waits. It opens when the wallet is done, unless a newer one or its own end comes first.
            if Date().timeIntervalSince(receivedAt) < IrohaConnectSessionEngine.approvalLifetime {
                wait(in: window) { $0.open(url, receivedAt: receivedAt, in: $1) }
            } else {
                reportMissedLink(in: window)
            }
            return
        }
        do {
            let launch = try IrohaConnectLaunch.parse(url, receivedAt: receivedAt)
            guard let root = window.rootViewController, isWalletPage(root) else {
                throw IrohaConnectError.walletUnavailable
            }
            let provider = try IrohaConnectWalletProvider()
            let account = try provider.context(for: launch)
            let controller = IrohaConnectViewController(
                launch: launch,
                account: account,
                walletProvider: provider
            )
            present(controller, in: window)
        } catch {
            presentError(error, in: window)
        }
    }

    func present(_ controller: IrohaConnectViewController, in window: UIWindow) {
        controller.onFinish = { [weak self] in self?.activeController = nil }
        controller.modalPresentationStyle = .fullScreen
        activeController = controller
        topController(from: window.rootViewController)?.present(controller, animated: true)
    }

    private func wait(in window: UIWindow, then next: @escaping (IrohaConnectCoordinator, UIWindow) -> Void) {
        waitingWindow = window
        waiting = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self, weak window] _ in
            guard let self, let window else { return }
            next(self, window)
        }
    }

    private func stopWaiting() {
        waiting?.invalidate()
        waiting = nil
    }

    /// The link is no longer kept. The wallet says so as soon as it is in front and free.
    private func reportMissedLink(in window: UIWindow) {
        stopWaiting()
        guard UIApplication.shared.applicationState != .background, !isOccupied(window) else {
            return wait(in: window) { $0.reportMissedLink(in: $1) }
        }
        let alert = UIAlertController(
            title: nil,
            message: WalletUX.text("Your connection link was not opened in time, so please open it again."),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: WalletUX.text("OK"), style: .default))
        topController(from: window.rootViewController)?.present(alert, animated: true)
    }

    /// The welcome and recovery pages have no open wallet, and none comes by itself. A link is refused there at once.
    private func isWithoutWallet(_ root: UIViewController) -> Bool {
        root is WelcomeBackgroundViewController || root.children.contains {
            $0 is WalletWelcomeBackViewController || $0 is WalletRecoveryViewController
        }
    }

    /// Whether the wallet is starting, asks for the PIN, sends something, still shows a connection, changes its page or
    /// works on one that must stay open.
    func isOccupied(_ window: UIWindow) -> Bool {
        guard let root = window.rootViewController, isWalletPage(root) || isWithoutWallet(root) else { return true }
        func mustStay(_ page: UIViewController) -> Bool {
            page.isModalInPresentation || page.children.contains(where: mustStay)
        }
        let isSending = window.windowScene?.windows.contains {
            !$0.isHidden && $0.rootViewController is ActivityIndicatorViewController
        } == true
        if isAuthorizing || isSending || activeController != nil { return true }
        var page: UIViewController? = root
        while let current = page {
            if current.isBeingPresented || current.isBeingDismissed || mustStay(current) { return true }
            page = current.presentedViewController
        }
        return false
    }

    func applicationDidEnterBackground() {
        if waiting != nil {
            stopWaiting()
            if let waitingWindow { wait(in: waitingWindow) { $0.reportMissedLink(in: $1) } }
        }
        activeController?.applicationDidEnterBackground()
    }

    private func presentError(_ error: Error, in window: UIWindow) {
        let alert = UIAlertController(
            title: WalletUX.text("IrohaConnect request blocked"),
            message: error.localizedDescription,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: WalletUX.text("OK"), style: .default))
        topController(from: window.rootViewController)?.present(alert, animated: true)
    }

    private func topController(from root: UIViewController?) -> UIViewController? {
        if let presented = root?.presentedViewController {
            return topController(from: presented)
        }
        if let navigation = root as? UINavigationController {
            return topController(from: navigation.visibleViewController)
        }
        if let tab = root as? UITabBarController {
            return topController(from: tab.selectedViewController)
        }
        return root
    }
}

final class IrohaConnectViewController: UIViewController {
    private enum Action {
        case none
        case approve
        case sign
        case done
    }

    var onFinish: (() -> Void)?

    private let launch: IrohaConnectLaunch
    private let account: IrohaConnectWalletContext
    private let walletProvider: IrohaConnectWalletProvider
    private let engine: IrohaConnectSessionEngine
    private let authenticator: IrohaConnectAuthenticating
    private let socketFactory: (URL, String) -> IrohaConnectTransport
    private let readRegistration: (IrohaConnectLaunch, Data) async throws -> IrohaConnectRegistration
    private let offchain: (Data?, Data?) throws -> Data
    private let signMessage: (Data, IrohaConnectWalletContext) throws -> Data
    private let diagnosticView = UITextView()
    private lazy var detailsButton: UIButton = WalletUX.button("Technical details") { [weak self] in
        guard let self else { return }
        self.diagnosticView.isHidden.toggle()
        self.detailsButton.accessibilityValue = self.diagnosticView.isHidden ? WalletUX.text("Collapsed") : WalletUX.text("Expanded")
    }
    private let eyebrow = UILabel()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let detailView = UITextView()
    private let securityLabel = UILabel()
    private let primaryButton = UIButton(type: .system)
    private let secondaryButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private var socket: IrohaConnectTransport?
    // Each prompt is single-use, including retries of the same request.
    private final class AuthenticationAttempt {}
    private var authentication: AuthenticationAttempt?
    private let now: () -> Date
    private var expiryTimer: Timer?
    private let reviewTime: TimeInterval
    private var reviewTimer: Timer?
    private var action: Action = .none
    private var connectedApp: IrohaConnectAppMetadata?
    private var didStart = false
    private var didFinish = false
    /// The connection is over. The page stays until the person leaves it.
    private(set) var isTerminal = false
    // A first-time client may disconnect immediately after account lookup.
    // Keep only the authenticated public registration details until dismissal.
    private var registrationDetails: String?
    private var requestsOffchainKey = false

    init(
        launch: IrohaConnectLaunch,
        account: IrohaConnectWalletContext,
        walletProvider: IrohaConnectWalletProvider,
        authenticator: IrohaConnectAuthenticating = IrohaConnectAuthenticator(),
        socketFactory: @escaping (URL, String) -> IrohaConnectTransport = {
            IrohaConnectWebSocket(url: $0, protocol: $1)
        },
        signer: ((Data, IrohaConnectWalletContext) throws -> Data)? = nil,
        registration: @escaping (IrohaConnectLaunch, Data) async throws -> IrohaConnectRegistration = IrohaConnectRegistration.read,
        offchain: ((Data?, Data?) throws -> Data)? = nil,
        now: @escaping () -> Date = Date.init,
        reviewTime: TimeInterval = 1
    ) {
        self.launch = launch
        self.account = account
        self.walletProvider = walletProvider
        self.authenticator = authenticator
        self.now = now
        self.reviewTime = reviewTime
        self.socketFactory = socketFactory
        self.readRegistration = registration
        self.offchain = offchain ?? { try walletProvider.offchain($0, context: account, network: launch.network.bytes, registered: $1) }
        signMessage = signer ?? { try walletProvider.sign($0, context: $1) }
        engine = IrohaConnectSessionEngine(launch: launch)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    deinit {
        expiryTimer?.invalidate()
        reviewTimer?.invalidate()
        socket?.cancel()
    }


    override func viewDidLoad() {
        super.viewDidLoad()
        buildInterface()
        showConnecting()
        for name in [UIApplication.didBecomeActiveNotification, UIWindow.didBecomeKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(cameToFront), name: name, object: nil)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didStart, !isTerminal, !didFinish else { return }
        didStart = true
        startConnection()
    }

    func applicationDidEnterBackground() {
        finish(sendClose: true, reason: "Wallet moved to the background")
    }

    func showTransientMessage(_ message: String) {
        guard !isTerminal, !didFinish else { return }
        statusLabel.text = WalletUX.text(message)
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func buildInterface() {
        view.backgroundColor = WalletUX.page
        view.tintColor = WalletUX.accent
        eyebrow.text = WalletUX.text("SORA Wallet")
        eyebrow.textColor = WalletUX.secondary
        eyebrow.font = WalletUX.font(.subheadline)
        eyebrow.adjustsFontForContentSizeCategory = true
        titleLabel.text = WalletUX.text("Connect an app")
        titleLabel.textColor = WalletUX.foreground
        titleLabel.font = WalletUX.font(.title2)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.accessibilityTraits = .header
        statusLabel.numberOfLines = 0
        statusLabel.textColor = WalletUX.foreground
        statusLabel.font = WalletUX.font(.headline)
        statusLabel.adjustsFontForContentSizeCategory = true
        for textView in [detailView, diagnosticView] {
            textView.backgroundColor = WalletUX.surface
            textView.textColor = WalletUX.foreground
            textView.font = WalletUX.font()
            textView.isEditable = false
            textView.isScrollEnabled = false
            textView.layer.cornerRadius = 16
            textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
            textView.adjustsFontForContentSizeCategory = true
        }
        diagnosticView.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        diagnosticView.isHidden = true
        detailsButton.isHidden = true
        securityLabel.text = WalletUX.text("Review the app, network, and account before continuing. You will approve each signature separately.")
        securityLabel.numberOfLines = 0
        securityLabel.textColor = WalletUX.secondary
        securityLabel.font = WalletUX.font(.subheadline)
        securityLabel.adjustsFontForContentSizeCategory = true
        configurePrimaryButton()
        secondaryButton.setTitle(WalletUX.text("Decline request"), for: .normal)
        secondaryButton.setTitleColor(WalletUX.accent, for: .normal)
        secondaryButton.titleLabel?.font = WalletUX.font(.headline)
        secondaryButton.titleLabel?.numberOfLines = 0
        secondaryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        secondaryButton.addTarget(self, action: #selector(secondaryTapped), for: .touchUpInside)
        secondaryButton.isHidden = true
        closeButton.setImage(UIImage(systemName: "xmark"), for: .normal)
        closeButton.tintColor = WalletUX.foreground
        closeButton.accessibilityLabel = WalletUX.text("Close app connection")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(closeButton)
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let content = UIStackView(arrangedSubviews: [eyebrow, titleLabel, statusLabel, detailView, detailsButton, diagnosticView, securityLabel, primaryButton, secondaryButton])
        content.axis = .vertical
        content.spacing = 20
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(content)
        NSLayoutConstraint.activate([
            closeButton.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            closeButton.widthAnchor.constraint(equalToConstant: 48),
            closeButton.heightAnchor.constraint(equalToConstant: 48),
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: closeButton.bottomAnchor, constant: 8),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -24),
            content.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
            content.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
            content.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -48),
            primaryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 54),
            secondaryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        ])
    }

    private func configurePrimaryButton() {
        var configuration = UIButton.Configuration.filled()
        configuration.baseBackgroundColor = WalletUX.accent
        configuration.baseForegroundColor = WalletUX.surface
        configuration.cornerStyle = .capsule
        configuration.titleAlignment = .center
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = WalletUX.font(.headline)
            return attributes
        }
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20)
        primaryButton.configuration = configuration
        primaryButton.titleLabel?.numberOfLines = 0
        primaryButton.titleLabel?.textAlignment = .center
        primaryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
    }

    private func showConnecting() {
        statusLabel.text = WalletUX.text("Opening a secure relay")
        detailView.text = "\(WalletUX.text("Network")): \(networkName)\n\(WalletUX.text("Account")): \(account.connectID)"
        setAction(.none, title: "Connecting…")
    }

    private func startConnection() {
        let remaining = max(
            0,
            IrohaConnectSessionEngine.approvalLifetime -
                now().timeIntervalSince(launch.receivedAt)
        )
        expiryTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            self?.fail(IrohaConnectError.expired)
        }
        let socket = socketFactory(launch.webSocketURL, launch.webSocketProtocol)
        socket.onOpen = { [weak self] in
            guard let self, !self.isTerminal, !self.didFinish else { return }
            self.statusLabel.text = WalletUX.text("Secure relay ready — waiting for the app")
        }
        socket.onData = { [weak self] data in self?.receive(data) }
        socket.onClosed = { [weak self] reason in self?.showCompletion(reason) }
        socket.onFailure = { [weak self] error in self?.fail(error) }
        self.socket = socket
        socket.connect()
    }

    private func receive(_ data: Data) {
        guard !isTerminal, !didFinish else { return }
        do {
            let result = try engine.receive(data, now: now())
            result.outbound.forEach { socket?.send($0) }
            switch result.event {
            case let .open(metadata, permissions):
                requestsOffchainKey = permissions?.methods.contains("sign_raw") == true
                showPairing(metadata: metadata, permissions: permissions)
            case let .signingRequest(request):
                showSigning(request)
            case let .display(title, body):
                statusLabel.text = String(title.prefix(200))
                detailView.text = String(body.prefix(4_000))
                setAction(.none, title: "Connected")
            case let .closed(reason):
                showCompletion(reason.isEmpty ? "Connection closed" : reason)
            case .none:
                break
            }
        } catch {
            fail(error)
        }
    }

    private func showPairing(
        metadata: IrohaConnectAppMetadata?,
        permissions: IrohaConnectPermissions?
    ) {
        connectedApp = metadata
        let appName = metadata?.name ?? WalletUX.text("Unknown app")
        statusLabel.text = WalletUX.format("Connect %@?", appName)
        var lines = [
            "\(WalletUX.text("App")): \(appName)",
            "\(WalletUX.text("Network")): \(networkName)",
            "\(WalletUX.text("Account")): \(account.connectID)",
        ]
        if let appURL = metadata?.url { lines.append("\(WalletUX.text("Website")): \(appURL)") }
        lines.append("\(WalletUX.text("Requested access")): \(permissionDescription(permissions))")
        lines.append("")
        lines.append(WalletUX.format("Only approve if you initiated this connection in %@.", appName))
        detailView.text = lines.joined(separator: "\n")
        secondaryButton.setTitle(WalletUX.text("Decline connection"), for: .normal)
        secondaryButton.isHidden = false
        setAction(.approve, title: "Authenticate & connect")
        UIAccessibility.post(notification: .screenChanged, argument: statusLabel)
    }

    private func showSigning(_ request: IrohaConnectSigningRequest) {
        guard let sequence = engine.pendingRequestSequence else { return }
        expiryTimer?.invalidate()
        expiryTimer = Timer.scheduledTimer(
            withTimeInterval: IrohaConnectSessionEngine.requestLifetime,
            repeats: false
        ) { [weak self] _ in
            self?.expirePendingSignature(sequence: sequence)
        }
        let review = IrohaConnectSigningReview(request: request, launch: launch, key: account.publicKey, now: now())
        let appDetails = "\(WalletUX.text("App")): \(connectedApp?.name ?? WalletUX.text("Unknown app"))" +
            (connectedApp?.url.map { "\n\(WalletUX.text("Website")): \($0)" } ?? "")
        let accountDetails = "\(appDetails)\n\n\(WalletUX.text("Network")): \(networkName)\n\(WalletUX.text("Account")): \(account.connectID)"
        if let order = review.order {
            titleLabel.text = WalletUX.text(order.side == .buy ? "Review Uranai buy" : "Review Uranai sale")
            statusLabel.text = WalletUX.text(order.side == .buy ? "Approve this transfer and buy?" : "Approve this sale of shares?")
            detailView.text = accountDetails + "\n\n" + order.message
            securityLabel.text = WalletUX.text(order.side == .buy
                ? "Verify the contract, market, outcome index, transfer and fee before signing."
                : "Verify the contract, market, outcome index, shares, minimum proceeds and fee before signing.")
            setAction(.sign, title: WalletUX.text("Sign transaction"))
        } else if let transfer = review.bridgeTransfer {
            titleLabel.text = WalletUX.text("Review bridge transfer")
            statusLabel.text = WalletUX.text("Approve this bridge transfer?")
            detailView.text = accountDetails + "\n\n" + transfer.review
            securityLabel.text = WalletUX.text("Verify the amount, destination network, recipient and fee before signing.")
            setAction(.sign, title: WalletUX.text("Sign transaction"))
        } else if case let .raw(domain, _) = request, let message = review.readableMessage {
            titleLabel.text = WalletUX.text("Review message")
            statusLabel.text = WalletUX.text("Sign this message?")
            detailView.text = "\(accountDetails)\n\n\(WalletUX.text("Domain")): \(domain)\n\n\(WalletUX.text("Message"))\n\(message)"
            securityLabel.text = WalletUX.text("A signature can authorize an action in the requesting app. Sign only if you understand and agree to the complete message above.")
            setAction(.sign, title: WalletUX.text("Sign message"))
        } else {
            titleLabel.text = WalletUX.text("Cannot review request")
            statusLabel.text = WalletUX.text("Signing unavailable")
            detailView.text = "\(accountDetails)\n\n\(WalletUX.text(review.unavailableReason))"
            securityLabel.text = WalletUX.text("Nothing has been signed. Decline this request and return to the app.")
            setAction(.none, title: WalletUX.text("Cannot sign this request"))
        }
        let revision = review.bridgeTransfer.map { ["\(WalletUX.text("Bridge route revision")): \($0.routeRevision)"] } ?? []
        diagnosticView.text = (revision + requestDetails(request.bytes)).joined(separator: "\n")
        diagnosticView.isHidden = true
        detailsButton.isHidden = false
        detailsButton.accessibilityValue = WalletUX.text("Collapsed")
        secondaryButton.setTitle(WalletUX.text("Decline signature"), for: .normal)
        secondaryButton.isHidden = false
        UIAccessibility.post(notification: .screenChanged, argument: statusLabel)
    }

    private func requestDetails(_ bytes: Data) -> [String] {
        let digest = Data(SHA256.hash(data: bytes)).map { String(format: "%02x", $0) }.joined()
        let lines = [
            WalletUX.format("Size: %d bytes", bytes.count),
            "SHA-256   \(digest)",
        ]
        return lines
    }

    @objc private func primaryTapped() {
        guard primaryButton.isEnabled else { return }
        switch action {
        case .approve:
            authenticateAndApprove()
        case .sign:
            authenticateAndSign()
        case .done:
            finish(sendClose: false, reason: "Done")
        case .none:
            break
        }
    }

    @objc private func secondaryTapped() {
        guard !isTerminal, !didFinish, authentication == nil else { return }
        do {
            if let sequence = engine.pendingRequestSequence {
                sendSignatureResponse(try engine.rejectPendingSignature(sequence: sequence, now: now()))
            } else {
                if let response = try engine.rejectPairing() { socket?.send(response) }
                finish(sendClose: false, reason: "Connection declined")
            }
        } catch {
            fail(error)
        }
    }

    @objc private func closeTapped() {
        finish(sendClose: true, reason: "Wallet closed the connection")
    }

    private func authenticateAndApprove() {
        guard let attempt = beginAuthentication(title: "Authenticating…") else { return }
        authenticator.authenticate(
            reason: WalletUX.format("Approve the IrohaConnect connection for %@", networkName)
        ) { [weak self] result in
            guard let self, self.consumeAuthentication(attempt) else { return }
            switch result {
            case .success:
                do {
                    let frame = try self.engine.approve(
                        account: self.account,
                        signer: { try self.signMessage($0, self.account) },
                        now: self.now()
                    )
                    if self.requestsOffchainKey {
                        let registrationKey = try self.offchain(nil, nil)
                        let literal = "ed0120" + registrationKey.map { String(format: "%02X", $0) }.joined()
                        self.registrationDetails = self.account.connectID + "\n\n" +
                            WalletUX.text("Connect signing key (requires registration)") + "\n" + literal + "\n\n" +
                            WalletUX.text("This wallet cannot register the Connect signing key on Taira.")
                    }
                    self.expiryTimer?.invalidate()
                    self.expiryTimer = nil
                    self.statusLabel.text = WalletUX.text("Connected securely")
                    self.detailView.text = (self.registrationDetails ?? self.account.connectID) + "\n\n" + WalletUX.text("The app may now request only the permissions you reviewed. Every signature still requires authentication.")
                    self.secondaryButton.isHidden = true
                    self.setAction(.none, title: "Waiting for a request…")
                    self.socket?.send(frame)
                } catch {
                    self.fail(error)
                }
            case .failure:
                self.showTransientMessage("Authentication was cancelled. Nothing was approved.")
                self.secondaryButton.isHidden = false
                self.setAction(.approve, title: "Authenticate & connect")
            }
        }
    }

    private func authenticateAndSign() {
        guard let sequence = engine.pendingRequestSequence,
              let request = engine.pendingRequest,
              IrohaConnectSigningReview(request: request, launch: launch, key: account.publicKey, now: now()).canSign,
              let attempt = beginAuthentication(title: "Authenticating signature…") else { return }
        authenticator.authenticate(
            reason: WalletUX.text("Sign the reviewed IrohaConnect request with your SORA 3 account")
        ) { [weak self] result in
            guard let self, self.engine.pendingRequestSequence == sequence,
                  self.consumeAuthentication(attempt) else { return }
            switch result {
            case .success:
                switch request {
                case .transaction:
                    self.completeSignature(sequence: sequence, registration: nil)
                case .raw:
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        do {
                            let key = try await self.readRegistration(self.launch, self.account.publicKey)
                            self.completeSignature(sequence: sequence, registration: key)
                        } catch {
                            guard self.engine.pendingRequestSequence == sequence else { return }
                            self.fail(error)
                        }
                    }
                }
            case .failure:
                self.showTransientMessage("Authentication was cancelled. The request remains unsigned.")
                self.secondaryButton.isHidden = false
                self.setAction(.sign, title: "Authenticate & sign")
            }
        }
    }

    private func completeSignature(sequence: UInt64, registration: IrohaConnectRegistration?) {
        guard !didFinish, !isTerminal, engine.pendingRequestSequence == sequence else { return }
        do {
            let response = try engine.approvePendingSignature(
                sequence: sequence, account: account, registration: registration,
                signer: { input in
                    if let registration { return try self.offchain(input, registration.publicKey) }
                    return try self.signMessage(input, self.account)
                },
                now: now()
            )
            sendSignatureResponse(response)
        } catch {
            fail(error)
        }
    }

    private func beginAuthentication(title: String) -> AuthenticationAttempt? {
        guard !isTerminal, !didFinish, authentication == nil else { return nil }
        let attempt = AuthenticationAttempt()
        authentication = attempt
        statusLabel.text = WalletUX.text(title)
        primaryButton.isEnabled = false
        secondaryButton.isEnabled = false
        closeButton.isEnabled = false
        return attempt
    }

    private func consumeAuthentication(_ attempt: AuthenticationAttempt) -> Bool {
        guard !isTerminal, !didFinish, authentication === attempt else { return false }
        authentication = nil
        return true
    }

    func expirePendingSignature(sequence: UInt64) {
        guard !isTerminal, !didFinish, engine.pendingRequestSequence == sequence else { return }
        do {
            sendSignatureResponse(try engine.rejectPendingSignature(
                sequence: sequence, now: now(), timerFired: true
            ))
        } catch {
            fail(error)
        }
    }

    private func sendSignatureResponse(_ response: IrohaConnectSignatureResponse) {
        guard !isTerminal, !didFinish, let socket else { return }
        authentication = nil
        expiryTimer?.invalidate()
        expiryTimer = nil
        switch response.outcome {
        case .signed:
            statusLabel.text = WalletUX.text("Signature returned securely")
            detailView.text = WalletUX.text("The reviewed request was signed. The connection remains open for future requests.")
        case .expired:
            statusLabel.text = WalletUX.text("Signature request expired")
            detailView.text = WalletUX.text("Nothing was signed. The app must send a fresh request for you to review.")
        case .unreadable:
            statusLabel.text = WalletUX.text("Signing unavailable")
            detailView.text = WalletUX.text("Nothing was signed. The app must send a fresh request for you to review.")
        case .declined:
            statusLabel.text = WalletUX.text("Signature declined — connection remains open")
            detailView.text = WalletUX.text("Nothing was signed. The app must send a fresh request for you to review.")
        }
        secondaryButton.isHidden = true
        setAction(.none, title: "Connected")
        socket.send(response.frame)
    }

    private func setAction(_ action: Action, title: String) {
        if action != .sign {
            diagnosticView.text = nil
            diagnosticView.isHidden = true
            detailsButton.isHidden = true
            detailsButton.accessibilityValue = WalletUX.text("Collapsed")
        }
        self.action = action
        primaryButton.configuration?.title = WalletUX.text(title)
        secondaryButton.isEnabled = true
        closeButton.isEnabled = true
        enablePrimaryAfterReview()
    }

    /// An approval is possible once the request has been in front for `reviewTime`.
    private func enablePrimaryAfterReview() {
        reviewTimer?.invalidate()
        let isApproval = action == .approve || action == .sign
        primaryButton.isEnabled = action != .none && (!isApproval || reviewTime <= 0)
        guard isApproval, reviewTime > 0 else { return }
        let timer = Timer(timeInterval: reviewTime, repeats: false) { [weak self] _ in
            guard let self, self.authentication == nil else { return }
            self.primaryButton.isEnabled = true
        }
        RunLoop.main.add(timer, forMode: .common)
        reviewTimer = timer
    }

    /// The time starts again when something else was in front, such as another app or the wallet's own lock.
    @objc private func cameToFront() {
        if primaryButton.isEnabled || reviewTimer?.isValid == true { enablePrimaryAfterReview() }
    }

    private func showCompletion(_ reason: String) {
        guard !isTerminal, !didFinish else { return }
        isTerminal = true
        authentication = nil
        _ = engine.close(reason: reason)
        expiryTimer?.invalidate()
        socket?.cancel()
        statusLabel.text = WalletUX.text("Connection closed")
        detailView.text = [registrationDetails, reason].compactMap { $0 }.joined(separator: "\n\n")
        secondaryButton.isHidden = true
        setAction(.done, title: "Done")
    }

    private func fail(_ error: Error) {
        guard !isTerminal, !didFinish else { return }
        isTerminal = true
        authentication = nil
        _ = engine.close(reason: "Wallet blocked an invalid session").map { socket?.send($0) }
        expiryTimer?.invalidate()
        socket?.cancel()
        statusLabel.text = WalletUX.text("Request blocked")
        detailView.text = [registrationDetails, error.localizedDescription].compactMap { $0 }.joined(separator: "\n\n")
        secondaryButton.isHidden = true
        setAction(.done, title: "Done")
        UIAccessibility.post(notification: .announcement, argument: error.localizedDescription)
    }

    private func finish(sendClose: Bool, reason: String) {
        guard !didFinish else { return }
        didFinish = true
        isTerminal = true
        authentication = nil
        if sendClose, let response = engine.close(reason: reason) { socket?.send(response) }
        expiryTimer?.invalidate()
        socket?.cancel()
        leave()
    }

    /// Closes this page with everything on top of it, such as the PIN page, whose question has to end first.
    private func leave() {
        // UIKit ignores a page that is told to close while it, or one on top of it, is still opening or closing.
        let isMoving = sequence(first: self as UIViewController, next: { $0.presentedViewController })
            .contains { $0.isBeingPresented || $0.isBeingDismissed }
        guard !isMoving else {
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { _ in self.leave() }
            return
        }
        authenticator.cancel {
            (self.presentingViewController ?? self).dismiss(animated: true) { [onFinish = self.onFinish] in onFinish?() }
        }
    }

    private var networkName: String {
        switch launch.networkId {
        case .taira: return "SORA Taira Testnet"
        case .minamoto: return "SORA Minamoto"
        case .sora2: return "Unsupported"
        }
    }

    private func permissionDescription(_ permissions: IrohaConnectPermissions?) -> String {
        guard let permissions else { return WalletUX.text("Connect only (no signing)") }
        var labels: [String] = []
        if permissions.methods.contains("sign_raw") {
            labels.append(WalletUX.format("Message signatures for %@", permissions.resources?.joined(separator: ", ") ?? WalletUX.text("No domains")))
        }
        if permissions.methods.contains("sign_transaction") {
            labels.append(WalletUX.text("Uranai buy and sell approvals"))
            if launch.hasBridge { labels.append(WalletUX.text("Request approval for bridge transfers")) }
        }
        return labels.isEmpty ? WalletUX.text("Connect only (no signing)") : labels.joined(separator: "; ")
    }
}
