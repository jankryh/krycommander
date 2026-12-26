import Foundation
@testable import KryCommanderCore

/// Runs an `Expansion` through the real shells the machine has, the way `UserCommand.argv` does (`<shell> -c|-lc script zsh values…`).
enum ShellRun {
    /// sh, dash, bash and zsh that exist (a symlink to a shell already listed, like Ubuntu's /bin/sh → dash, is skipped).
    static let shells: [String] = {
        var seen = Set<String>(), out: [String] = []
        for p in ["/bin/sh", "/bin/dash", "/usr/bin/dash", "/bin/bash", "/usr/bin/bash", "/bin/zsh", "/usr/bin/zsh"]
        where FileManager.default.isExecutableFile(atPath: p) {
            if seen.insert(URL(fileURLWithPath: p).resolvingSymlinksInPath().path).inserted { out.append(p) }
        }
        return out
    }()

    /// An empty HOME so that a login shell reads no profile of the developer.
    static let home: String = {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("kc-home-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u.path
    }()

    /// `-c`, plus `-lc` where the login shell works at all: a container's /etc/profile can break dash (its profile.d is not POSIX).
    static func flags(_ shell: String) -> [String] {
        let probe = Expansion(script: "printf ok", values: [])
        let ok = (try? run(shell, "-lc", probe, cwd: URL(fileURLWithPath: "/")))?.out == Data("ok".utf8)
        return ok ? ["-c", "-lc"] : ["-c"]
    }

    static func run(_ shell: String, _ flag: String, _ e: Expansion, cwd: URL) throws -> (out: Data, status: Int32) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: shell); p.arguments = [flag, e.script, "zsh"] + e.values
        var env = ProcessInfo.processInfo.environment; env["ENV"] = nil; env["HOME"] = home
        p.environment = env; p.currentDirectoryURL = cwd
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        try p.run()
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { kill(pid, SIGKILL) }   // a hung template must not hang the suite
        let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (d, p.terminationStatus)
    }

    /// The NUL-separated words `printf '%s\0' …` printed.
    static func words(_ d: Data) -> [String] {
        d.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) }
    }
}
