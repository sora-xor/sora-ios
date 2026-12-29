import Foundation
import RobinHood

enum JSONRPCOperationError: Error {
    case timeout
}

// The worker reads the synchronized parameters once. Only the request handoff
// crosses between the engine callback, cancellation and the worker.
public class JSONRPCOperation<P: Codable, T: Decodable>: BaseOperation<T>, @unchecked Sendable {
    public let engine: JSONRPCEngine
    private let pending = OperationRequest<UInt16, Result<T, Error>>()
    public let method: String
    @OperationSlot public var parameters: P?
    public let timeout: Int

    public init(engine: JSONRPCEngine, method: String, parameters: P? = nil, timeout: Int = 10) {
        self.engine = engine
        self.method = method
        self.parameters = parameters
        self.timeout = timeout

        super.init()
    }

    override public func main() {
        super.main()

        guard !isCancelled, result == nil else { return }

        do {
            var options = JSONRPCOptions()
            options.operationID = ObjectIdentifier(pending)
            let identifier = try engine.callMethod(
                method, params: parameters, options: options, completion: pending.complete
            )
            guard pending.register(identifier) else {
                cancelRequest(identifier)
                return
            }

            switch pending.wait(until: .now() + .seconds(timeout)) {
            case .cancelled: return
            case let .timedOut(active):
                cancelRequest(active)
                if !isCancelled { result = .failure(JSONRPCOperationError.timeout) }
            case let .reply(response):
                if case .failure(JSONRPCEngineError.clientCancelled) = response { return }
                if !isCancelled { result = response }
            }
        } catch {
            if !isCancelled { result = .failure(error) }
        }
    }

    private func cancelRequest(_ identifier: UInt16) {
        if let socket = engine as? WebSocketEngine {
            socket.cancelOperation(identifier, owner: ObjectIdentifier(pending))
        } else {
            engine.cancelForIdentifier(identifier)
        }
    }

    override public func cancel() {
        super.cancel()
        if let identifier = pending.cancel() {
            cancelRequest(identifier)
        }
    }
}

public final class JSONRPCListOperation<T: Decodable>: JSONRPCOperation<[String], T>, @unchecked Sendable {}

public extension JSONRPCOperation {
    static func failureOperation(_ error: Error) -> JSONRPCOperation<P, T> {
        let mockEngine = WebSocketEngine(
            connectionName: nil,
            url: URL(string: "https://wiki.fearlesswallet.io")!,
            autoconnect: false
        )
        let operation = JSONRPCOperation<P, T>(engine: mockEngine, method: "")
        operation.result = .failure(error)
        return operation
    }
}
