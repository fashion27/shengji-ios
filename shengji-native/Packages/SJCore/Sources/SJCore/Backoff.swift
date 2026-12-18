import Foundation

/// 断线重连退避序列：1 → 2 → 4 → 8 → 15 → 30 秒，之后保持 30 秒持续重试。
public struct Backoff: Equatable {
    private static let schedule: [TimeInterval] = [1, 2, 4, 8, 15, 30]
    public private(set) var attempt: Int = 0

    public init() {}

    public mutating func next() -> TimeInterval {
        let index = min(attempt, Self.schedule.count - 1)
        attempt += 1
        return Self.schedule[index]
    }

    public mutating func reset() {
        attempt = 0
    }
}

public enum ReconnectDecision: Equatable {
    case stop(reason: String)
    case retry(after: TimeInterval)
}

/// 收到致命错误立即停止（绝不重试）；非致命断线按退避继续重连。
public func decide(fatalReason: String?, backoff: inout Backoff) -> ReconnectDecision {
    if let reason = fatalReason {
        return .stop(reason: reason)
    }
    return .retry(after: backoff.next())
}
