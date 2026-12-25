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
    private let candidates: [String], runner: any SSHProcessRunner, clock: any Clock, facts: any GitFacts
    private let isNetworkVolume: @Sendable (URL) -> Bool
    private var probe: Task<String?, Never>?     // one `git version` pass for the actor's lifetime; a nil answer is kept too

    public init(candidates: [String], runner: any SSHProcessRunner, clock: any Clock = SystemClock(), facts: any GitFacts = SystemGitFacts(),
                isNetworkVolume: @escaping @Sendable (URL) -> Bool = { _ in false }) {
        self.candidates = candidates; self.runner = runner; self.clock = clock; self.facts = facts; self.isNetworkVolume = isNetworkVolume
    }

    /// The work tree around `folder`, nil on a network volume. File system walk: callers await this instead of walking on the main thread.
    public func repo(for folder: URL) -> GitRepo? { isNetworkVolume(folder) ? nil : GitRepo.find(from: folder, facts: facts) }

    /// First candidate whose `git version` passes the gate (git older than 2.31 ignores the env blanking, so it is never run for status).
    private func usableGit() async -> String? {
        if let p = probe { return await p.value }
        let (c, runner) = (candidates, runner)
        let p = Task { () -> String? in
            for g in c {
                if let r = try? await runner.run(GitCommand.version(git: g), timeout: Self.timeout), !r.timedOut, r.status == 0, GitCommand.supportsConfigEnv(r.stdout) { return g }
            }
            return nil
        }
        probe = p
        return await p.value
    }

    public func state(for folder: URL) async -> GitStatusResult {
        guard repo(for: folder) != nil, let git = await usableGit() else { return .off }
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
