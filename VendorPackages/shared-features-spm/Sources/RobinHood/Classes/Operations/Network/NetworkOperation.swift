/**
 * Copyright Soramitsu Co., Ltd. All Rights Reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import Foundation

/**
 *  Subclass of ```BaseOperation``` designed to provide implementation
 *  that requests data from http endpoint.
 *
 *  The client can customize internal network session and provide network
 *  activity indicator manager. Moreover there is an opportunity to
 *  to customize request creation logic and response processing logic.
 */

// Configuration is snapshotted on the worker after dependency setup. The
// injected factories are invoked only by that worker, outside the lock.
public final class NetworkOperation<ResultType>: BaseOperation<ResultType>, @unchecked Sendable {
    private struct Configuration {
        var session = URLSession.shared
        var indicator: NetworkIndicatorManagerProtocol = NetworkIndicatorManager.shared
        var modifier: NetworkRequestModifierProtocol?
        var requestFactory: NetworkRequestFactoryProtocol
        var resultFactory: AnyNetworkResultFactory<ResultType>
    }

    private typealias Response = (data: Data?, response: URLResponse?, error: Error?)
    private let pending = OperationRequest<URLSessionDataTask, Response>()
    private let lock = NSLock()
    private var configuration: Configuration

    private subscript<Value>(_ key: WritableKeyPath<Configuration, Value>) -> Value {
        get {
            lock.lock()
            defer { lock.unlock() }
            return configuration[keyPath: key]
        }
        set {
            lock.lock()
            let previous = configuration[keyPath: key]
            configuration[keyPath: key] = newValue
            lock.unlock()
            withExtendedLifetime(previous) {}
        }
    }

    public var networkSession: URLSession {
        get { self[\.session] }
        set { self[\.session] = newValue }
    }

    public var networkIndicatorManager: NetworkIndicatorManagerProtocol {
        get { self[\.indicator] }
        set { self[\.indicator] = newValue }
    }

    public var requestModifier: NetworkRequestModifierProtocol? {
        get { self[\.modifier] }
        set { self[\.modifier] = newValue }
    }

    public var requestFactory: NetworkRequestFactoryProtocol {
        get { self[\.requestFactory] }
        set { self[\.requestFactory] = newValue }
    }

    public var resultFactory: AnyNetworkResultFactory<ResultType> {
        get { self[\.resultFactory] }
        set { self[\.resultFactory] = newValue }
    }

    public init(
        requestFactory: NetworkRequestFactoryProtocol,
        resultFactory: AnyNetworkResultFactory<ResultType>
    ) {
        configuration = Configuration(requestFactory: requestFactory, resultFactory: resultFactory)
        super.init()
    }

    override public func main() {
        super.main()
        guard !isCancelled, result == nil else { return }

        let settings = self[\.self]
        do {
            var request = try settings.requestFactory.createRequest()
            if let modifier = settings.modifier {
                request = try modifier.modify(request: request)
            }
            guard !isCancelled else { return }

            settings.indicator.increment()
            defer { settings.indicator.decrement() }

            let task = settings.session.dataTask(with: request) { [pending] data, response, error in
                pending.complete((data, response, error))
            }
            guard pending.register(task) else {
                task.cancel()
                return
            }
            task.resume()
            guard case let .reply(reply) = pending.wait(), !isCancelled else { return }
            if let error = reply.error, NetworkOperationHelper.isCancellation(error: error) {
                return
            }

            let parsed = settings.resultFactory.createResult(
                data: reply.data, response: reply.response, error: reply.error
            )
            if !isCancelled { result = parsed }
        } catch {
            if !isCancelled { result = .failure(error) }
        }
    }

    override public func cancel() {
        super.cancel()
        pending.cancel()?.cancel()
    }
}
