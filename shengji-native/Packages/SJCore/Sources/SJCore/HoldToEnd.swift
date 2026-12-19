import Foundation

/// 上课页录音条“轻点暂停/继续、按住转满松手确认下课”的纯状态机
public struct HoldToEnd: Equatable {
    public enum Event: Equatable {
        case tap
        case ringStarted
        case filled
        case confirmEnd
        case cancel
    }

    public static let tapMax: TimeInterval = 0.15
    public static let fillTime: TimeInterval = 1.2
    public static let slop: Double = 20

    public var enabled: Bool {
        didSet {
            if !enabled {
                reset()
            }
        }
    }

    private var downAt: TimeInterval?
    private var ringStarted = false
    private var filled = false

    public init(enabled: Bool = true) {
        self.enabled = enabled
    }

    private mutating func reset() {
        downAt = nil
        ringStarted = false
        filled = false
    }

    private func elapsed(from start: TimeInterval, to t: TimeInterval) -> TimeInterval {
        max(0, t - start)
    }

    public mutating func down(at t: TimeInterval) -> [Event] {
        guard enabled else {
            reset()
            return []
        }
        let events: [Event] = (downAt != nil && ringStarted) ? [.cancel] : []
        downAt = t
        ringStarted = false
        filled = false
        return events
    }

    public mutating func tick(at t: TimeInterval) -> [Event] {
        guard enabled, let start = downAt else {
            if !enabled { reset() }
            return []
        }
        let e = elapsed(from: start, to: t)
        var events: [Event] = []
        if !ringStarted && e >= Self.tapMax {
            ringStarted = true
            events.append(.ringStarted)
        }
        if !filled && e >= Self.tapMax + Self.fillTime {
            filled = true
            events.append(.filled)
        }
        return events
    }

    public mutating func moved(dx: Double, dy: Double, at t: TimeInterval) -> [Event] {
        _ = t
        guard enabled, downAt != nil else {
            if !enabled { reset() }
            return []
        }
        if hypot(dx, dy) > Self.slop {
            reset()
            return [.cancel]
        }
        return []
    }

    public mutating func up(at t: TimeInterval) -> [Event] {
        guard enabled, let start = downAt else {
            if !enabled { reset() }
            return []
        }
        let e = elapsed(from: start, to: t)
        let wasRing = ringStarted
        let wasFilled = filled
        reset()

        if e < Self.tapMax {
            return [.tap]
        }
        var events: [Event] = []
        if e < Self.tapMax + Self.fillTime {
            if !wasRing {
                events.append(.ringStarted)
            }
            events.append(.cancel)
            return events
        }
        if !wasRing {
            events.append(.ringStarted)
        }
        if !wasFilled {
            events.append(.filled)
        }
        events.append(.confirmEnd)
        return events
    }

    public func progress(at t: TimeInterval) -> Double {
        guard enabled, let start = downAt else { return 0 }
        let e = elapsed(from: start, to: t)
        guard e > Self.tapMax else { return 0 }
        return min(1, (e - Self.tapMax) / Self.fillTime)
    }
}
