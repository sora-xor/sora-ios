import Foundation
import Starscream

extension WebSocketEngine: WebSocketDelegate {
    public func didReceive(event: WebSocketEvent, client: WebSocketClient) {
        mutex.lock()

        defer {
            mutex.unlock()
        }

        // A socket that was replaced while its event waited for the lock.
        guard client === connection else { return }

        switch event {
        case .binary, .text, .ping, .pong:
            unansweredPings = 0
        default:
            break
        }

        switch event {
        case let .binary(data):
            handleBinaryEvent(data: data)
        case let .text(string):
            handleTextEvent(string: string)
        case .connected:
            handleConnectedEvent()
        case let .disconnected(reason, code):
            handleDisconnectedEvent(reason: reason, code: code)
        case let .error(error):
            handleErrorEvent(error)
        case .cancelled:
            handleCancelled()
        case let .waiting(error):
            handleDisconnectedEvent(reason: error.localizedDescription, code: 1)
        case .timeout:
            // This was not handled: after lost packets the engine stayed in
            // `connecting` and never tried again.
            handleDisconnectedEvent(reason: "Connection timed out", code: 1)
        default:
            logger?.warning("Unhandled event \(event)")
        }
    }

    private func handleCancelled() {
        logger?.warning("Remote cancelled")

        switch state {
        case let .connecting(attempt):
            connection.disconnect()
            scheduleReconnectionOrDisconnect(attempt + 1)
        case .connected:
            let cancelledRequests = resetInProgress()

            pingScheduler.cancel()

            connection.disconnect()
            scheduleReconnectionOrDisconnect(1)

            notify(
                requests: cancelledRequests,
                error: JSONRPCEngineError.clientCancelled
            )
        default:
            break
        }
    }

    private func handleErrorEvent(_ error: Error?) {
        if let error = error {
            logger?.error("Did receive error: \(error)")
        } else {
            logger?.error("Did receive unknown error")
        }

        switch state {
        case .connected:
            let cancelledRequests = resetInProgress()

            pingScheduler.cancel()

            connection.disconnect()
            startConnecting(0)

            notify(
                requests: cancelledRequests,
                error: JSONRPCEngineError.clientCancelled
            )
        case let .connecting(attempt):
            connection.disconnect()

            scheduleReconnectionOrDisconnect(attempt + 1)
        default:
            break
        }
    }

    private func handleBinaryEvent(data: Data) {
        if let decodedString = String(data: data, encoding: .utf8) {
            logger?.debug("Did receive data: \(decodedString.prefix(1024))")
        }

        process(data: data)
    }

    private func handleTextEvent(string: String) {
        logger?.debug("Did receive text: \(string.prefix(1024))")
        if let data = string.data(using: .utf8) {
            process(data: data)
        } else {
            // Like a response that fails to parse: the size at warning
            // level, the text at debug level only.
            logger?.warning("Unsupported text event of \(string.utf8.count) bytes")
            logger?.debug("Unsupported text event: \(string)")
        }
    }

    private func handleConnectedEvent() {
        logger?.debug("connection established")

        attemptScheduler.cancel()
        unansweredPings = 0
        changeState(.connected)
        sendAllPendingRequests()

        schedulePingIfNeeded()
    }

    private func handleDisconnectedEvent(reason: String, code: UInt16) {
        logger?.warning("Disconnected with code \(code): \(reason)")

        switch state {
        case let .connecting(attempt):
            scheduleReconnectionOrDisconnect(attempt + 1)
        case .connected:
            let cancelledRequests = resetInProgress()

            pingScheduler.cancel()

            scheduleReconnectionOrDisconnect(1)

            notify(
                requests: cancelledRequests,
                error: JSONRPCEngineError.remoteCancelled
            )
        default:
            break
        }
    }
}

extension WebSocketEngine: ReachabilityListenerDelegate {
    public func didChangeReachability(by manager: ReachabilityManagerProtocol) {
        mutex.lock()

        if manager.isReachable {
            switch state {
            case .notReachable, .waitingReconnection:
                logger?.debug("Network became reachable, retrying connection")

                reconnectionScheduler.cancel()
                startConnecting(0)
            default:
                break
            }
        }

        mutex.unlock()
    }
}

extension WebSocketEngine: SchedulerDelegate {
    public func didTrigger(scheduler: SchedulerProtocol) {
        mutex.lock()

        if scheduler === pingScheduler {
            handlePing(scheduler: scheduler)
        } else if scheduler === attemptScheduler {
            handleAttemptTimeout()
        } else {
            handleReconnection(scheduler: scheduler)
        }

        mutex.unlock()
    }

    private func handleReconnection(scheduler _: SchedulerProtocol) {
        logger?.debug("Did trigger reconnection scheduler")

        if case let .waitingReconnection(attempt) = state {
            startConnecting(attempt)
        }
    }

    private func handlePing(scheduler _: SchedulerProtocol) {
        guard case .connected = state else { return }

        // The connection is open and the node has gone silent. No event ever
        // reports that, so the engine stayed `connected` and got no answers.
        if unansweredPings >= Self.maxUnansweredPings {
            connection.forceDisconnect()
            handleDisconnectedEvent(reason: "The node stopped answering", code: 1)
            return
        }

        unansweredPings += 1
        schedulePingIfNeeded()

        connection.callbackQueue.async {
            self.sendPing()
        }
    }
}
