import Foundation

/// Times a talk. It can be paused, and it can have a limit to count down to.
///
/// It keeps dates and doesn't count ticks, so it stays right while the phone is locked. Save
/// ``rawValue`` to keep it running after the app quits.
public struct PresentationTimer: Sendable, Hashable, RawRepresentable {
    /// How close the end of the talk is.
    public enum Phase: Int, Sendable, Comparable {
        case normal, lastFiveMinutes, lastMinute, over

        public static func < (lhs: Phase, rhs: Phase) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// When it was last started, or `nil` while it is stopped.
    private var startedAt: Date?
    /// The seconds it ran before it was last started.
    private var earlier: TimeInterval = 0
    /// The length of the talk in seconds, or `nil` to only count up.
    public var limit: TimeInterval?

    /// Creates a timer that is stopped at zero.
    public init(limit: TimeInterval? = nil) {
        self.limit = limit
    }

    public var isRunning: Bool { startedAt != nil }

    /// Whether it is stopped at zero.
    public var isReset: Bool { startedAt == nil && earlier == 0 }

    /// The date that a clock counts down to, or up from without a limit. It is `nil` while the timer is
    /// stopped. A view that the app can't update, such as a Live Activity, can show the time with this.
    public var clockDate: Date? {
        startedAt?.addingTimeInterval((limit ?? 0) - earlier)
    }

    /// The seconds it has run.
    public func elapsed(at now: Date) -> TimeInterval {
        // The clock can be set back while the timer runs.
        earlier + max(0, startedAt.map(now.timeIntervalSince) ?? 0)
    }

    /// The seconds until the limit, which are negative after it, or `nil` without a limit.
    public func remaining(at now: Date) -> TimeInterval? {
        limit.map { $0 - elapsed(at: now) }
    }

    public func phase(at now: Date) -> Phase {
        guard let limit, let remaining = remaining(at: now) else { return .normal }
        if remaining <= 0 { return .over }
        // A short talk would otherwise start in its last minutes.
        if remaining <= 60, limit > 60 { return .lastMinute }
        if remaining <= 300, limit > 300 { return .lastFiveMinutes }
        return .normal
    }

    /// Starts it, or carries on after a pause.
    public mutating func start(at now: Date) {
        if startedAt == nil { startedAt = now }
    }

    public mutating func pause(at now: Date) {
        earlier = elapsed(at: now)
        startedAt = nil
    }

    /// Stops it and sets it back to zero. Keeps the limit.
    public mutating func reset() {
        self = PresentationTimer(limit: limit)
    }

    /// What to show: the time left if there is a limit, and otherwise the time it has run. Time over the
    /// limit starts with a plus sign.
    public func text(at now: Date) -> String {
        guard let remaining = remaining(at: now) else { return Self.clock(elapsed(at: now)) }
        // Rounding up shows the whole limit for the first second, and zero when the time is up.
        return remaining > 0 ? Self.clock(remaining.rounded(.up)) : "+" + Self.clock(-remaining)
    }

    /// Minutes and seconds, such as 5:09, with hours if there are any.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let end = String(format: "%02d", total % 60)
        return total < 3600
            ? "\(total / 60):\(end)"
            : "\(total / 3600):\(String(format: "%02d", total / 60 % 60)):\(end)"
    }

    // MARK: Saving

    /// The timer as text, for saving with `@AppStorage`.
    public var rawValue: String {
        [startedAt?.timeIntervalSinceReferenceDate, earlier, limit]
            .map { $0.map { "\($0)" } ?? "" }
            .joined(separator: " ")
    }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: " ", omittingEmptySubsequences: false).map { Double($0) }
        guard parts.count == 3, let earlier = parts[1], parts.allSatisfy({ $0?.isFinite ?? true }) else { return nil }
        startedAt = parts[0].map(Date.init(timeIntervalSinceReferenceDate:))
        self.earlier = earlier
        limit = parts[2]
    }
}
