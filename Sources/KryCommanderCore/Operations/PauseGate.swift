import Foundation

/// Pause switch shared by a job and its executor (ADR 0007). Checkpoints block the calling thread while paused.
// shortcut: blocks one cooperative thread per paused job (one job runs at a time); upgrade to a continuation-based gate if jobs ever run in parallel.
public final class PauseGate: @unchecked Sendable {
    private let cond = NSCondition()
    private let clock: any Clock
    private var paused = false, waiting = false
    private var pausedSince: Date?, total: TimeInterval = 0

    public init(clock: any Clock = SystemClock()) { self.clock = clock }
    public var isPaused: Bool { cond.withLock { paused } }
    /// True while a checkpoint is blocked (lets tests wait for "the job really stopped" without sleeping).
    public var isWaiting: Bool { cond.withLock { waiting } }

    /// Total time spent paused so far, including a pause that is still going on.
    public var pausedTotal: TimeInterval {
        cond.withLock { total + (pausedSince.map { clock.now().timeIntervalSince($0) } ?? 0) }
    }

    public func pause() { cond.withLock { if !paused { paused = true; pausedSince = clock.now() } } }
    public func resume() {
        cond.withLock {
            if let s = pausedSince { total += clock.now().timeIntervalSince(s) }
            pausedSince = nil; paused = false; cond.broadcast()
        }
    }
    public func waitIfPaused() {
        cond.lock(); defer { cond.unlock() }
        while paused { waiting = true; cond.wait() }
        waiting = false
    }
}
