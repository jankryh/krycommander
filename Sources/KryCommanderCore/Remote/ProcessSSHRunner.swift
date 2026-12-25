import Foundation

/// Runs `LaunchSpec`s with `Process`: argv only, never a shell (ADR 0009). stdout, stderr and stdin go through temporary files, so
/// a backgrounded `ssh -f` master that inherits them cannot keep a pipe open and there is no pipe to fill up. Cancellation and the
/// wall clock send SIGTERM, then SIGKILL after 2 s. The app calls it off the main thread (it only awaits).
public struct ProcessSSHRunner: SSHProcessRunner {
    /// Read from stderr at most this much (ADR 0009: 64 KiB).
    public static let stderrCap = 64 * 1024
    /// Extra options for ssh and sftp only (a probe passes `-F <config> -i <key>`); empty in the app.
    public var leadingArguments: [String]
    public init(leadingArguments: [String] = []) { self.leadingArguments = leadingArguments }

    private final class Running: @unchecked Sendable {   // lock-guarded handle shared by the waiter, the timer and the cancel handler
        let lock = NSLock()
        var pid: pid_t = 0, exited = false, cancelled = false, timedOut = false
        func flags() -> (Bool, Bool) { lock.withLock { (cancelled, timedOut) } }
        /// The child leads its own process group, so a stop also reaches a wrapper script's children (`kill(-pgid)`).
        func stop(timeout: Bool) {
            lock.lock(); defer { lock.unlock() }
            if timeout { timedOut = true } else { cancelled = true }
            guard pid > 0, !exited else { return }
            let group = pid
            kill(-group, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                lock.lock(); defer { lock.unlock() }
                kill(-group, SIGKILL)   // also after the leader exited: stragglers of the group; the pgid stays reserved while a member lives
            }
        }
    }

    /// No inherited `GIT_*` reaches a child (`GIT_CONFIG_PARAMETERS`, `GIT_DIR` ... would re-enable repository filters or redirect git); ssh and sftp ignore them anyway. The spec's own values win.
    static func environment(inherited: [String: String], spec: LaunchSpec) -> [String: String] {
        inherited.filter { !$0.key.hasPrefix("GIT_") }.merging(spec.environment) { _, new in new }
    }

    public func run(_ spec: LaunchSpec, timeout: TimeInterval?) async throws -> ProcessResult {
        try Task.checkCancellation()
        let tmp = FileManager.default.temporaryDirectory, tag = UUID().uuidString
        let outURL = tmp.appendingPathComponent("kc-out-" + tag), errURL = tmp.appendingPathComponent("kc-err-" + tag), inURL = tmp.appendingPathComponent("kc-in-" + tag)
        for u in [outURL, errURL] { guard FileManager.default.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CoreError.io(path: u.path, message: "temp file") } }
        defer { for u in [outURL, errURL, inURL] { unlink(u.path) } }

        let isSSH = spec.executable == SSHCommand.ssh || spec.executable == SSHCommand.sftp
        let argv = [spec.executable] + (isSSH ? leadingArguments : []) + spec.arguments
        let envp = Self.environment(inherited: ProcessInfo.processInfo.environment, spec: spec).map { "\($0.key)=\($0.value)" }
        if let text = spec.stdin { _ = FileManager.default.createFile(atPath: inURL.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) }
        let inFD = open(spec.stdin == nil ? "/dev/null" : inURL.path, O_RDONLY), outFD = open(outURL.path, O_WRONLY), errFD = open(errURL.path, O_WRONLY)
        defer { for fd in [inFD, outFD, errFD] where fd >= 0 { close(fd) } }
        guard inFD >= 0, outFD >= 0, errFD >= 0 else { throw CoreError.io(path: spec.executable, message: "temp file") }

        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t? = nil, attr: posix_spawnattr_t? = nil   // opaque pointers on Darwin, structs on glibc
        #else
        var actions = posix_spawn_file_actions_t(), attr = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attr)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attr) }
        posix_spawn_file_actions_adddup2(&actions, inFD, 0); posix_spawn_file_actions_adddup2(&actions, outFD, 1); posix_spawn_file_actions_adddup2(&actions, errFD, 2)
        #if canImport(Darwin)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))   // only 0/1/2 (dup2 above) survive the exec
        #else
        posix_spawn_file_actions_addclosefrom_np(&actions, 3)   // glibc >= 2.34
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        #endif
        posix_spawnattr_setpgroup(&attr, 0)

        let box = Running()
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, any Error>) in
                box.lock.lock()
                if box.cancelled { box.lock.unlock(); c.resume(throwing: CancellationError()); return }
                var pid: pid_t = 0
                let cArgs = argv.map { strdup($0) } + [nil], cEnv = envp.map { strdup($0) } + [nil]
                defer { for x in cArgs + cEnv { free(x) } }
                let rc = posix_spawn(&pid, spec.executable, &actions, &attr, cArgs, cEnv)
                guard rc == 0 else { box.lock.unlock(); c.resume(throwing: CoreError.io(path: spec.executable, message: String(cString: strerror(rc)))); return }
                box.pid = pid
                box.lock.unlock()
                let child = pid
                Thread.detachNewThread {
                    var st: Int32 = 0
                    while waitpid(child, &st, 0) < 0, errno == EINTR {}
                    box.lock.withLock { box.exited = true }
                    c.resume(returning: (st & 0x7f) == 0 ? (st >> 8) & 0xff : st & 0x7f)   // exit code, or the signal number
                }
                if let t = timeout { DispatchQueue.global().asyncAfter(deadline: .now() + t) { box.stop(timeout: true) } }
            }
        } onCancel: { box.stop(timeout: false) }

        let (cancelled, timedOut) = box.flags()
        if cancelled || Task.isCancelled { throw CancellationError() }
        let out = (try? Data(contentsOf: outURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let err = (try? FileHandle(forReadingFrom: errURL)).flatMap { h -> String? in defer { try? h.close() }; return (try? h.read(upToCount: Self.stderrCap)).map { String(decoding: $0, as: UTF8.self) } } ?? ""
        return ProcessResult(status: status, stdout: out, stderr: err, timedOut: timedOut)
    }
}

/// The file system behind `ControlPathPolicy` (lstat, mkdir 0700, chmod). Real calls; the tests use a fake.
public struct LocalSocketFS: SocketDirFS {
    public init() {}
    public func facts(_ path: String) -> DirFacts? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let type = st.st_mode & S_IFMT
        return DirFacts(isDirectory: type == S_IFDIR, isSymlink: type == S_IFLNK, owner: UInt32(st.st_uid), mode: UInt16(st.st_mode & 0o7777))
    }
    public func create(_ path: String, mode: UInt16) throws {
        guard mkdir(path, mode_t(mode)) == 0 else { throw CoreError.io(path: path, message: String(cString: strerror(errno))) }
    }
    public func chmod(_ path: String, mode: UInt16) throws {
        guard Foundation.chmod(path, mode_t(mode)) == 0 else { throw CoreError.io(path: path, message: String(cString: strerror(errno))) }
    }
}
