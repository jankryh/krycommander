import Foundation

public struct OperationProgress: Sendable, Equatable {
    public var doneItems: Int, totalItems: Int, doneBytes: Int64, totalBytes: Int64
    public var current: URL?
    public let started: Date
    /// Seconds spent paused so far; excluded from rate and ETA.
    public var paused: TimeInterval = 0
    public init(doneItems: Int = 0, totalItems: Int, doneBytes: Int64 = 0, totalBytes: Int64,
                current: URL? = nil, started: Date) {
        self.doneItems = doneItems; self.totalItems = totalItems; self.doneBytes = doneBytes
        self.totalBytes = totalBytes; self.current = current; self.started = started
    }

    /// Remaining time from the observed rate (bytes when known, else items); nil until measurable.
    public func bytesPerSecond(now: Date) -> Double? {
        let elapsed = now.timeIntervalSince(started) - paused
        return elapsed > 0 && doneBytes > 0 ? Double(doneBytes) / elapsed : nil
    }

    public func eta(now: Date) -> TimeInterval? {
        let elapsed = now.timeIntervalSince(started) - paused
        guard elapsed > 0 else { return nil }
        if doneBytes > 0 { return Double(max(totalBytes - doneBytes, 0)) * elapsed / Double(doneBytes) }
        if doneItems > 0 { return Double(max(totalItems - doneItems, 0)) * elapsed / Double(doneItems) }
        return nil
    }
}
