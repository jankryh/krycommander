import Foundation

public enum GitStatusResult: Sendable, Equatable {
    /// Not a repository, no git, a network volume, or any failure: the column is simply not there.
    case off
    case timedOut
    case status(GitStatus, prefix: String)
}

/// Cached git status per folder. Runs at most once per `minInterval` per folder, never twice at once, gives up after `timeout`.
/// Events (`invalidate`) only mark entries stale; the next `state(for:)` after the interval re-runs.
public actor GitStatusCache {
    public static let minInterval: TimeInterval = 2, timeout: TimeInterval = 5
    private struct Entry { var result: GitStatusResult; var at: Date; var stale: Bool }
    private var entries: [String: Entry] = [:]
    private var running: [String: Task<GitStatusResult, Never>] = [:]
    private let git: String?, runner: any SSHProcessRunner, clock: any Clock, facts: any GitFacts
    private let isNetworkVolume: @Sendable (URL) -> Bool

    public init(git: String?, runner: any SSHProcessRunner, clock: any Clock = SystemClock(), facts: any GitFacts = SystemGitFacts(),
                isNetworkVolume: @escaping @Sendable (URL) -> Bool = { _ in false }) {
        self.git = git; self.runner = runner; self.clock = clock; self.facts = facts; self.isNetworkVolume = isNetworkVolume
    }

    public func state(for folder: URL) async -> GitStatusResult {
        guard let git, !isNetworkVolume(folder), GitRepo.find(from: folder, facts: facts) != nil else { return .off }
        let key = folder.standardizedFileURL.path
        if let e = entries[key], !e.stale || clock.now().timeIntervalSince(e.at) < Self.minInterval { return e.result }
        if let t = running[key] { return await t.value }
        let runner = runner
        let t = Task { await Self.run(folder, git: git, runner: runner) }
        running[key] = t
        let r = await t.value
        running[key] = nil
        entries[key] = Entry(result: r, at: clock.now(), stale: false)
        return r
    }

    /// True while an invalidated answer is still served (inside the interval): the caller asks again after `minInterval`.
    public func isStale(folder: URL) -> Bool { entries[folder.standardizedFileURL.path]?.stale ?? false }

    public func invalidate(folder: URL) { entries[folder.standardizedFileURL.path]?.stale = true }

    public func invalidate(repo root: String) {
        for k in entries.keys where k == root || k.hasPrefix(root == "/" ? "/" : root + "/") { entries[k]?.stale = true }
    }

    private static func run(_ folder: URL, git: String, runner: any SSHProcessRunner) async -> GitStatusResult {
        do {
            let f = try await runner.run(GitCommand.filters(folder: folder, git: git), timeout: timeout)
            if f.timedOut { return .timedOut }
            guard f.status == 0 || f.status == 1 else { return .off }
            let s = try await runner.run(GitCommand.status(folder: folder, git: git, filters: GitCommand.parseFilters(f.stdout)), timeout: timeout)
            if s.timedOut { return .timedOut }
            guard s.status == 0 else { return .off }
            let p = try await runner.run(GitCommand.prefix(folder: folder, git: git), timeout: timeout)
            if p.timedOut { return .timedOut }
            guard p.status == 0 else { return .off }
            return .status(try GitStatus.parse(s.stdout), prefix: p.stdout.trimmingCharacters(in: .newlines))
        } catch { return .off }      // a failure never becomes a message: the column stays empty
    }
}
