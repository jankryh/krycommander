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
        var process: Process?, cancelled = false, timedOut = false
        func flags() -> (Bool, Bool) { lock.withLock { (cancelled, timedOut) } }
        func stop(timeout: Bool) {
            lock.lock(); defer { lock.unlock() }
            if timeout { timedOut = true } else { cancelled = true }
            guard let p = process, p.isRunning else { return }
            p.terminate()
            let pid = p.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(pid, SIGKILL) } }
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

        let p = Process()
        p.executableURL = URL(fileURLWithPath: spec.executable)
        let isSSH = spec.executable == SSHCommand.ssh || spec.executable == SSHCommand.sftp
        p.arguments = (isSSH ? leadingArguments : []) + spec.arguments
        p.environment = Self.environment(inherited: ProcessInfo.processInfo.environment, spec: spec)
        if let text = spec.stdin {
            FileManager.default.createFile(atPath: inURL.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
            p.standardInput = try FileHandle(forReadingFrom: inURL)
        } else { p.standardInput = FileHandle.nullDevice }
        let outH = try FileHandle(forWritingTo: outURL), errH = try FileHandle(forWritingTo: errURL)
        p.standardOutput = outH; p.standardError = errH
        defer { try? outH.close(); try? errH.close() }

        let box = Running()
        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, any Error>) in
                p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
                box.lock.lock()
                if box.cancelled { box.lock.unlock(); c.resume(throwing: CancellationError()); return }
                do { try p.run() } catch { box.lock.unlock(); c.resume(throwing: CoreError.io(path: spec.executable, message: error.localizedDescription)); return }
                box.process = p
                box.lock.unlock()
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
