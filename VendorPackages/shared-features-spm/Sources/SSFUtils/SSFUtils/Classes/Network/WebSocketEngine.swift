import Foundation
import SSFModels
import Starscream

public protocol WebSocketConnectionProtocol: WebSocketClient {
    var callbackQueue: DispatchQueue { get }
    var delegate: WebSocketDelegate? { get set }

    func forceDisconnect()
}

extension WebSocket: WebSocketConnectionProtocol {}

public protocol WebSocketEngineDelegate: AnyObject {
    func webSocketDidChangeState(
        engine: WebSocketEngine,
        from oldState: WebSocketEngine.State,
        to newState: WebSocketEngine.State
    ) async
}

public final class WebSocketEngine {
    public static let sharedProcessingQueue =
        DispatchQueue(label: "jp.co.soramitsu.fearless.ws.processing")

    public enum State {
        case notConnected
        case connecting(attempt: Int)
        case waitingReconnection(attempt: Int)
        case connected
        case notReachable
    }

    public var connection: WebSocketConnectionProtocol
    public let version: String
    public let logger: SDKLoggerProtocol?
    public let reachabilityManager: ReachabilityManagerProtocol?
    public let completionQueue: DispatchQueue
    public let pingInterval: TimeInterval

    public private(set) var state: State = .notConnected {
        didSet {
            let previousState = oldValue
            let currentState = state
            Task { [weak self] in
                guard
                    let self = self,
                    let delegate = self.delegate
                else {
                    return
                }
                await delegate.webSocketDidChangeState(
                    engine: self,
                    from: previousState,
                    to: currentState
                )
            }
        }
    }

    let mutex = NSLock()

    private let jsonEncoder = JSONEncoder()
    private let jsonDecoder = JSONDecoder()
    private let reconnectionStrategy: ReconnectionStrategyProtocol?

    private(set) lazy var reconnectionScheduler: SchedulerProtocol = {
        let scheduler = Scheduler(with: self, callbackQueue: connection.callbackQueue)
        return scheduler
    }()

    private(set) lazy var pingScheduler: SchedulerProtocol = {
        let scheduler = Scheduler(with: self, callbackQueue: connection.callbackQueue)
        return scheduler
    }()

    /// Ends a connection attempt that gets neither an answer nor an error.
    private(set) lazy var attemptScheduler: SchedulerProtocol = {
        let scheduler = Scheduler(with: self, callbackQueue: connection.callbackQueue)
        return scheduler
    }()

    private let connectionTimeout: TimeInterval
    /// TCP, TLS and the WebSocket upgrade together. `connectionTimeout` covers
    /// TCP only, so a node that accepted the connection and then said nothing
    /// kept the engine in `connecting` for good.
    private var attemptTimeout: TimeInterval { connectionTimeout * 1.5 }
    private var attemptDeadline: TimeInterval = 0
    /// Whether `connect()` was already called on the current socket.
    private var isSocketUsed = false

    /// Pings sent since the node was last heard.
    var unansweredPings = 0
    static let maxUnansweredPings = 2

    private(set) var pendingRequests: [JSONRPCRequest] = []
    private(set) var inProgressRequests: [UInt16: JSONRPCRequest] = [:]
    private(set) var subscriptions: [UInt16: JSONRPCSubscribing] = [:]
    private(set) var unknownResponsesByRemoteId: [String: [Data]] = [:]

    public weak var delegate: WebSocketEngineDelegate?
    public var url: URL?
    public var connectionName: String?

    public init(
        connectionName: String?,
        url: URL,
        reachabilityManager: ReachabilityManagerProtocol? = ReachabilityManager.shared,
        reconnectionStrategy: ReconnectionStrategyProtocol? = ExponentialReconnection(),
        version: String = "2.0",
        processingQueue: DispatchQueue? = nil,
        autoconnect: Bool = true,
        connectionTimeout: TimeInterval = 10.0,
        pingInterval: TimeInterval = 30,
        logger: SDKLoggerProtocol? = nil
    ) {
        self.connectionName = connectionName
        self.url = url
        self.version = version
        self.logger = logger
        self.reconnectionStrategy = reconnectionStrategy
        self.reachabilityManager = reachabilityManager
        completionQueue = processingQueue ?? Self.sharedProcessingQueue
        self.pingInterval = pingInterval
        self.connectionTimeout = connectionTimeout

        let request = URLRequest(url: url, timeoutInterval: connectionTimeout)

        let engine = WSEngine(transport: TCPTransport(), certPinner: FoundationSecurity())

        let connection = WebSocket(request: request, engine: engine)
        self.connection = connection

        connection.delegate = self

        connection.callbackQueue = processingQueue ?? Self.sharedProcessingQueue

        subscribeToReachabilityStatus()

        if autoconnect {
            connectIfNeeded()
        }
    }

    deinit {
        clearReachabilitySubscription()

        disconnectIfNeeded()
    }

    public func connectIfNeeded() {
        mutex.lock()

        switch state {
        case .notConnected:
            startConnecting(0)

            logger?.debug("Did start connecting to socket")
        case .waitingReconnection:
            reconnectionScheduler.cancel()

            startConnecting(0)

            logger?.debug("Waiting for connection but decided to connect anyway")
        default:
            logger?.debug("Already connecting to socket")
        }

        mutex.unlock()
    }

    public func disconnectIfNeeded() {
        mutex.lock()

        switch state {
        case .connected:
            state = .notConnected

            let cancelledRequests = resetInProgress()

            connection.disconnect(closeCode: CloseCode.goingAway.rawValue)

            notify(
                requests: cancelledRequests,
                error: JSONRPCEngineError.clientCancelled
            )

            pingScheduler.cancel()

            logger?.debug("Did start disconnect from socket")
        case .connecting:
            state = .notConnected

            attemptScheduler.cancel()
            // A polite `disconnect` does nothing before the upgrade: the
            // socket stayed open and could still report that it connected.
            connection.forceDisconnect()

            logger?.debug("Cancel socket connection")

        case .waitingReconnection:
            logger?.debug("Cancel reconnection scheduler due to disconnection")
            reconnectionScheduler.cancel()
        default:
            logger?.debug("Already disconnected from socket")
        }

        mutex.unlock()
    }

    public func unsubsribe(_ identifier: UInt16) throws {
        mutex.lock()

        try processUnsubscription(identifier)

        mutex.unlock()
    }
}

// MARK: Internal

extension WebSocketEngine {
    func changeState(_ newState: State) {
        state = newState
    }

    func subscribeToReachabilityStatus() {
        do {
            try reachabilityManager?.add(listener: self)
        } catch {
            logger?.warning("Failed to subscribe to reachability changes")
        }
    }

    func clearReachabilitySubscription() {
        reachabilityManager?.remove(listener: self)
    }

    func updateConnectionForRequest(_ request: JSONRPCRequest) {
        switch state {
        case .connected:
            send(request: request)
        case .connecting:
            pendingRequests.append(request)
        case .notConnected:
            pendingRequests.append(request)

            startConnecting(0)
        case .waitingReconnection:
            logger?.debug("Don't wait for reconnection for incoming request")

            pendingRequests.append(request)

            reconnectionScheduler.cancel()

            startConnecting(0)
        case .notReachable:
            pendingRequests.append(request)
        }
    }

    func send(request: JSONRPCRequest) {
        inProgressRequests[request.requestId] = request

        connection.write(stringData: request.data, completion: nil)
    }

    func sendAllPendingRequests() {
        let currentPendings = pendingRequests
        pendingRequests = []

        for pending in currentPendings {
            logger?.debug("Sending request with id: \(pending.requestId)")
            logger?.debug("\(String(data: pending.data, encoding: .utf8)!)")
            send(request: pending)
        }
    }

    func resetInProgress() -> [JSONRPCRequest] {
        let idempotentRequests: [JSONRPCRequest] = inProgressRequests.compactMap {
            $1.options.resendOnReconnect ? $1 : nil
        }

        let notifiableRequests = inProgressRequests.compactMap {
            !$1.options.resendOnReconnect && $1.responseHandler != nil ? $1 : nil
        }

        pendingRequests.append(contentsOf: idempotentRequests)
        inProgressRequests = [:]

        rescheduleActiveSubscriptions()

        return notifiableRequests
    }

    func rescheduleActiveSubscriptions() {
        let activeSubscriptions = subscriptions.compactMap {
            $1.remoteId != nil ? $1 : nil
        }

        for subscription in activeSubscriptions {
            subscription.remoteId = nil
        }

        let subscriptionRequests: [JSONRPCRequest] = activeSubscriptions.enumerated().map {
            JSONRPCRequest(
                requestId: $1.requestId,
                data: $1.requestData,
                options: $1.requestOptions,
                responseHandler: nil
            )
        }

        pendingRequests.append(contentsOf: subscriptionRequests)
    }

    func process(data: Data) {
        do {
            let response = try jsonDecoder.decode(JSONRPCBasicData.self, from: data)

            if let identifier = response.identifier {
                if let error = response.error {
                    completeRequestForRemoteId(
                        identifier,
                        error: error
                    )
                } else {
                    completeRequestForRemoteId(
                        identifier,
                        data: data
                    )
                }
            } else {
                try processSubscriptionUpdate(data)
            }
        } catch {
            // Node responses carry addresses, balances and other account
            // data, and release builds keep warnings and errors. Those
            // levels get the size only; the text stays at debug level.
            logger?.error("Can't parse data of \(data.count) bytes")
            if let stringData = String(data: data, encoding: .utf8) {
                logger?.debug("Can't parse data: \(stringData)")
            }
        }
    }

    public func addSubscription(_ subscription: JSONRPCSubscribing) {
        subscriptions[subscription.requestId] = subscription
    }

    func prepareRequest<P: Codable, T: Decodable>(
        method: String,
        params: P?,
        options: JSONRPCOptions,
        completion closure: ((Result<T, Error>) -> Void)?
    )
        throws -> JSONRPCRequest
    {
        let data: Data

        let requestId = generateRequestId()

        if let params = params {
            let info = JSONRPCInfo(
                identifier: requestId,
                jsonrpc: version,
                method: method,
                params: params
            )

            data = try jsonEncoder.encode(info)
        } else {
            let info = JSONRPCInfo(
                identifier: requestId,
                jsonrpc: version,
                method: method,
                params: [String]()
            )

            data = try jsonEncoder.encode(info)
        }

        let handler: JSONRPCResponseHandling?

        if let completionClosure = closure {
            handler = JSONRPCResponseHandler(completionClosure: completionClosure)
        } else {
            handler = nil
        }

        let request = JSONRPCRequest(
            requestId: requestId,
            data: data,
            options: options,
            responseHandler: handler
        )

        return request
    }

    public func generateRequestId() -> UInt16 {
        let items = pendingRequests.map(\.requestId) + inProgressRequests.map(\.key)
        let existingIds: Set<UInt16> = Set(items)

        let targetId = (1 ... UInt16.max).randomElement() ?? 1

        if existingIds.contains(targetId) {
            return generateRequestId()
        }

        return targetId
    }

    /// The response may already be queued for decoding and its short id
    /// reused. Only retire the original operation while holding the mutex.
    func cancelOperation(_ identifier: UInt16, owner: ObjectIdentifier) {
        mutex.lock()
        defer { mutex.unlock() }
        if let index = pendingRequests.firstIndex(where: {
            $0.requestId == identifier && $0.options.operationID == owner
        }) {
            pendingRequests.remove(at: index)
        } else if let active = inProgressRequests[identifier], active.options.operationID == owner {
            // A sent message cannot be recalled. Reserve its id until the
            // reply or disconnect, without retaining or replaying the payload.
            inProgressRequests[identifier] = JSONRPCRequest(
                requestId: identifier, data: Data(),
                options: JSONRPCOptions(resendOnReconnect: false), responseHandler: nil
            )
        }
    }

    func cancelRequestForLocalId(_ identifier: UInt16) {
        if let index = pendingRequests.firstIndex(where: { $0.requestId == identifier }) {
            let request = pendingRequests.remove(at: index)

            notify(
                requests: [request],
                error: JSONRPCEngineError.clientCancelled
            )
        } else if let request = inProgressRequests.removeValue(forKey: identifier) {
            notify(
                requests: [request],
                error: JSONRPCEngineError.clientCancelled
            )
        }
    }

    func completeRequestForRemoteId(_ identifier: UInt16, data: Data) {
        if let request = inProgressRequests.removeValue(forKey: identifier) {
            notify(request: request, data: data)
        }

        if subscriptions[identifier] != nil {
            processSubscriptionResponse(identifier, data: data)
        }
    }

    func processSubscriptionResponse(_ identifier: UInt16, data: Data) {
        do {
            let response = try jsonDecoder.decode(JSONRPCData<String>.self, from: data)
            subscriptions[identifier]?.remoteId = response.result

            if let postponed = unknownResponsesByRemoteId[response.result] {
                for data in postponed {
                    try processSubscriptionUpdate(data)
                }

                unknownResponsesByRemoteId[response.result] = nil
            }

            logger?.debug("Did receive subscription id: \(response.result)")
        } catch {
            processSubscriptionError(identifier, error: error, shouldUnsubscribe: true)

            logger?.error("Did fail to parse subscription data for request \(identifier) (\(data.count) bytes)")
            if let responseString = String(data: data, encoding: .utf8) {
                logger?.debug("Did fail to parse subscription data: \(responseString)")
            }
        }
    }

    func processSubscriptionUpdate(_ data: Data) throws {
        let basicResponse = try jsonDecoder.decode(
            JSONRPCSubscriptionBasicUpdate.self,
            from: data
        )
        let remoteId = basicResponse.params.subscription

        if let (_, subscription) = subscriptions
            .first(where: { $1.remoteId == remoteId })
        {
            logger?.debug("Did receive update for subscription: \(remoteId)")

            completionQueue.async {
                try? subscription.handle(data: data)
            }
        } else {
            logger?.warning("No handler for subscription: \(remoteId)")
            if unknownResponsesByRemoteId[remoteId] == nil {
                unknownResponsesByRemoteId[remoteId] = []
            }

            unknownResponsesByRemoteId[remoteId]?.append(data)
        }
    }

    func completeRequestForRemoteId(_ identifier: UInt16, error: Error) {
        if let request = inProgressRequests.removeValue(forKey: identifier) {
            notify(requests: [request], error: error)
        }

        if subscriptions[identifier] != nil {
            processSubscriptionError(identifier, error: error, shouldUnsubscribe: true)
        }
    }

    func processSubscriptionError(_ identifier: UInt16, error: Error, shouldUnsubscribe: Bool) {
        if let subscription = subscriptions[identifier] {
            if shouldUnsubscribe {
                subscriptions.removeValue(forKey: identifier)
            }

            connection.callbackQueue.async {
                subscription.handle(error: error, unsubscribed: shouldUnsubscribe)
            }
        }
    }

    func notify(request: JSONRPCRequest, data: Data) {
        completionQueue.async {
            request.responseHandler?.handle(data: data)
        }
    }

    func notify(requests: [JSONRPCRequest], error: Error) {
        guard !requests.isEmpty else {
            return
        }

        completionQueue.async {
            for request in requests {
                request.responseHandler?.handle(error: error)
            }
        }
    }

    func scheduleReconnectionOrDisconnect(_ attempt: Int, after error: Error? = nil) {
        if reachabilityManager?.isReachable == false {
            state = .notReachable
        } else if let reconnectionStrategy = reconnectionStrategy,
                  let nextDelay = reconnectionStrategy.reconnectAfter(attempt: attempt - 1)
        {
            state = .waitingReconnection(attempt: attempt)

            logger?.debug("Schedule reconnection with attempt \(attempt) and delay \(nextDelay)")

            reconnectionScheduler.notifyAfter(nextDelay)
        } else {
            state = .notConnected

            // notify pendings about error because there is no chance to reconnect

            let requests = pendingRequests
            pendingRequests = []

            let requestError = error ?? JSONRPCEngineError.unknownError
            requests.forEach { $0.responseHandler?.handle(error: requestError) }
        }
    }

    func schedulePingIfNeeded() {
        guard pingInterval > 0.0, case .connected = state else {
            return
        }

        logger?.debug("Schedule socket ping")

        pingScheduler.notifyAfter(pingInterval)
    }

    func sendPing() {
        guard case .connected = state else {
            logger?.warning("Tried to send ping but not connected")
            return
        }

        logger?.debug("Sending socket ping")

        do {
            let options = JSONRPCOptions(resendOnReconnect: false)
            _ = try callMethod(
                RPCMethod.helthCheck,
                params: [String](),
                options: options
            ) { [weak self] (result: Result<Health, Error>) in
                self?.handlePing(result: result)
            }
        } catch {
            logger?.error("Did receive ping error: \(error)")
        }
    }

    func handlePing(result: Result<Health, Error>) {
        switch result {
        case let .success(health):
            if health.isSyncing {
                logger?.warning("Node is not healthy")
            }
        case let .failure(error):
            logger?.error("Health check error: \(error)")
        }
    }

    func startConnecting(_ attempt: Int) {
        logger?.debug("Start connecting with attempt: \(attempt)")

        // Every attempt gets a socket of its own. What the socket of a failed
        // attempt still reports was taken for the new one, and one that still
        // counted as upgraded ignored `connect()`.
        if isSocketUsed { replaceSocket() }
        isSocketUsed = true

        if reachabilityManager?.isReachable == true {
            state = .connecting(attempt: attempt)
            attemptDeadline = ProcessInfo.processInfo.systemUptime + attemptTimeout
            attemptScheduler.notifyAfter(attemptTimeout)
        } else {
            state = .notReachable
        }

        connection.connect()
    }

    func handleAttemptTimeout() {
        // The timer may belong to an attempt that has already ended.
        guard case let .connecting(attempt) = state,
              ProcessInfo.processInfo.systemUptime >= attemptDeadline - 0.1 else { return }

        logger?.warning("No connection within \(attemptTimeout) s")

        connection.forceDisconnect()
        scheduleReconnectionOrDisconnect(attempt + 1)
    }

    /// Lets go of the current socket for good, also when it is still
    /// connecting, and makes a new one for `url`.
    func replaceSocket() {
        guard let url = url else { return }

        let previous = connection
        previous.delegate = nil
        previous.forceDisconnect()

        // The Starscream engine keeps one TCP connection, the handshake key
        // and the "upgraded" flag. When it was reused, events of the old
        // connection (a refusal that arrives late, a second answer to the
        // upgrade request) were taken for the new one, and the switch to a
        // working node failed several times over with "accept header doesn't
        // match" or "notAnUpgrade" before it succeeded.
        let engine = WSEngine(transport: TCPTransport(), certPinner: FoundationSecurity())
        let socket = WebSocket(
            request: URLRequest(url: url, timeoutInterval: connectionTimeout),
            engine: engine
        )
        socket.callbackQueue = previous.callbackQueue
        socket.delegate = self
        connection = socket
        isSocketUsed = false
    }

    private func handleNodeNotHealthy() {
        connection.disconnect()
        scheduleReconnectionOrDisconnect(NetworkConstants.websocketReconnectAttemptsLimit + 1)
    }

    private func processUnsubscription(_ identifier: UInt16) throws {
        guard let subscription = subscriptions[identifier] else { return }

        let requestInfo = try jsonDecoder.decode(
            JSONRPCInfo<[[Data]]>.self,
            from: subscription.requestData
        )

        _ = try callMethod(
            RPCMethod.stateUnsubscribe,
            params: requestInfo.params,
            options: JSONRPCOptions(resendOnReconnect: false)
        ) { [weak self] (result: Result<Data, Error>) in
            guard case .success = result else { return }
            self?.subscriptions.removeValue(forKey: identifier)
        }
    }
}
