import Foundation

// sourcery: AutoMockable
public protocol ReconnectionStrategyProtocol {
    func reconnectAfter(attempt: Int) -> TimeInterval?
}

public struct ExponentialReconnection: ReconnectionStrategyProtocol {
    let multiplier: Double
    /// The longest wait. Without it the waits went on growing (44 s, 2 min,
    /// 5 min, 15 min), so a wallet stayed offline long after its node was back.
    let maximumDelay: TimeInterval

    public init(multiplier: Double = 0.3, maximumDelay: TimeInterval = 15) {
        self.multiplier = multiplier
        self.maximumDelay = maximumDelay
    }

    public func reconnectAfter(attempt: Int) -> TimeInterval? {
        min(multiplier * exp(Double(attempt)), maximumDelay)
    }
}
