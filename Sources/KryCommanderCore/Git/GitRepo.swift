import Foundation

/// File system questions the repository walk asks (tests fake them; no process is involved).
public protocol GitFacts: Sendable {
    func isDirectory(_ path: String) -> Bool
    func isFile(_ path: String) -> Bool
    func read(_ path: String) -> String?
    /// `xcode-select -p`: the developer folder, nil when none is selected.
    var developerDirectory: String? { get }
}

public struct SystemGitFacts: GitFacts {
    public init() {}
    public func isDirectory(_ path: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue }
    public func isFile(_ path: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: path, isDirectory: &d) && !d.boolValue }
    public func read(_ path: String) -> String? {
        guard let h = FileHandle(forReadingAtPath: path), let d = try? h.read(upToCount: 4096) else { return nil }
        try? h.close(); return String(decoding: d, as: UTF8.self)
    }
    /// The app reads this with `xcode-select -p`; nil here keeps Core free of processes.
    public var developerDirectory: String? { nil }
}

/// A work tree found by a file system walk: `.git` as a folder, or a file `gitdir: <path>` (worktrees, submodules).
public struct GitRepo: Sendable, Equatable {
    public let root: String, gitDir: String

    public static func find(from folder: URL, facts: any GitFacts) -> GitRepo? {
        var dir = folder.standardizedFileURL.path
        while true {
            let dot = (dir == "/" ? "" : dir) + "/.git"
            if facts.isDirectory(dot) { return GitRepo(root: dir, gitDir: dot) }
            if facts.isFile(dot), let t = facts.read(dot), t.hasPrefix("gitdir:") {
                let p = t.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
                if !p.isEmpty { return GitRepo(root: dir, gitDir: p.hasPrefix("/") ? p : URL(fileURLWithPath: p, relativeTo: URL(fileURLWithPath: dir)).standardizedFileURL.path) }
            }
            if dir == "/" { return nil }
            dir = (dir as NSString).deletingLastPathComponent
            if dir.isEmpty { dir = "/" }
        }
    }
}

/// The git binaries the app may try, in order. `/usr/bin/git` is never listed (and never run) without developer tools: that shim opens the install dialog (plan, Q11).
/// The cache runs `git version` on each and takes the first that `GitCommand.supportsConfigEnv` accepts.
public enum GitLocator {
    public static let homebrew = ["/opt/homebrew/bin/git", "/usr/local/bin/git"]
    public static func candidates(_ facts: any GitFacts) -> [String] {
        var out = [String]()
        if let dev = facts.developerDirectory, facts.isDirectory(dev) { out += [dev + "/usr/bin/git", dev + "/bin/git"].filter(facts.isFile) }
        return out + homebrew.filter(facts.isFile)
    }
}

/// Read-only git invocations (argv only, never a shell). `LC_ALL=C` keeps the output stable; locks and prompts are off.
public enum GitCommand {
    /// `GIT_ALLOW_PROTOCOL=none` + `GIT_NO_LAZY_FETCH=1`: a partial clone must not fetch a missing object with the repository's own transport (`core.sshCommand`, `ext::`).
    public static let environment = ["LC_ALL": "C", "GIT_OPTIONAL_LOCKS": "0", "GIT_TERMINAL_PROMPT": "0",
                                     "GIT_ALLOW_PROTOCOL": "none", "GIT_NO_LAZY_FETCH": "1", "GIT_CONFIG_NOSYSTEM": "1"]
    /// `GIT_CONFIG_COUNT` blanking (`blank`) is ignored by git older than this, and then a repository filter would run.
    public static let minimumVersion = (2, 31)
    public static func version(git: String) -> LaunchSpec { LaunchSpec(executable: git, arguments: ["version"], environment: environment) }
    /// Strict: only a first line `git version X.Y[.Z][ ...]` with (X, Y) >= minimumVersion; anything else fails closed.
    public static func supportsConfigEnv(_ stdout: String) -> Bool {
        let line = stdout.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard line.hasPrefix("git version ") else { return false }
        let token = line.dropFirst(12).split(separator: " ", maxSplits: 1).first ?? ""
        let nums = token.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard nums.count >= 2, let x = nums[0], let y = nums[1], x >= 0, y >= 0 else { return false }
        return (x, y) >= minimumVersion
    }
    /// Lists the repository's `filter.<x>.clean|smudge|process` keys (exit 1 = none). `status` blanks them: a clean filter from a downloaded repo would run a command.
    public static func filters(folder: URL, git: String) -> LaunchSpec {
        LaunchSpec(executable: git, arguments: ["-C", folder.path, "config", "-z", "--name-only", "--get-regexp", #"^filter\..*\.(clean|smudge|process)$"#], environment: environment)
    }
    public static func parseFilters(_ out: String) -> [String] { out.split(separator: "\0").map(String.init) }
    public static func status(folder: URL, git: String, filters: [String] = []) -> LaunchSpec {
        LaunchSpec(executable: git, arguments: ["-C", folder.path, "--no-optional-locks", "-c", "core.fsmonitor=false"]
                   + ["status", "--porcelain=v2", "-z", "--branch", "--untracked-files=normal", "--ignored=traditional", "--ignore-submodules=dirty", "--", "."],
                   environment: environment.merging(blank(filters)) { _, new in new })
    }
    /// `GIT_CONFIG_*` blanks each key; `-c name=value` splits at the first `=` and a filter name may contain one.
    static func blank(_ keys: [String]) -> [String: String] {
        guard !keys.isEmpty else { return [:] }
        var e = ["GIT_CONFIG_COUNT": String(keys.count)]
        for (i, k) in keys.enumerated() { e["GIT_CONFIG_KEY_\(i)"] = k; e["GIT_CONFIG_VALUE_\(i)"] = "" }
        return e
    }
    public static func prefix(folder: URL, git: String) -> LaunchSpec {
        LaunchSpec(executable: git, arguments: ["-C", folder.path, "rev-parse", "--show-prefix"], environment: environment)
    }
}
