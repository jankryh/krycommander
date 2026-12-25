import Foundation

/// What a finished process left behind. `timedOut`: the runner stopped it (SIGTERM, SIGKILL after 2 s) at the wall clock.
public struct ProcessResult: Sendable, Equatable {
    public var status: Int32, stdout: String, stderr: String, timedOut: Bool
    public init(status: Int32, stdout: String = "", stderr: String = "", timedOut: Bool = false) {
        self.status = status; self.stdout = stdout; self.stderr = stderr; self.timedOut = timedOut
    }
}

/// Runs one spec off the main thread (the app: `Process`, no shell). Task cancellation terminates the process and throws
/// `CancellationError`. `timeout` nil = no wall clock.
public protocol SSHProcessRunner: Sendable {
    func run(_ spec: LaunchSpec, timeout: TimeInterval?) async throws -> ProcessResult
}

public struct HostKey: Sendable, Equatable {
    public let key: HostKeyTrust.Key, fingerprint: String
    public init(key: HostKeyTrust.Key, fingerprint: String) { self.key = key; self.fingerprint = fingerprint }
}

public enum SFTPState: Sendable, Equatable {
    case disconnected, connecting, connected
    case needsHostKey([HostKey])
    case failed(SSHError)
    case cancelled
}

/// One server connection: a control master plus short `sftp -b -` batches over it (ADR 0009). No `Process` here, the runner is injected.
/// A result that arrives after Cancel, Disconnect or a newer connect is ignored (like `MountAttempt`).
public actor SFTPSession: RemoteTransport {
    public static let listTimeout: TimeInterval = 30
    public let server: RemoteServer
    public private(set) var state = SFTPState.disconnected
    private let runner: any SSHProcessRunner, dir: ControlPathPolicy.Directory
    private let now: @Sendable () -> Date
    private var generation = 0, scanned: [HostKeyTrust.Key] = [], target: HostKeyTrust.Target?
    public private(set) var login: RemotePath?

    public init(server: RemoteServer, directory: ControlPathPolicy.Directory, runner: any SSHProcessRunner, now: @escaping @Sendable () -> Date = { Date() }) {
        self.server = server; self.dir = directory; self.runner = runner; self.now = now
    }

    // MARK: connect

    /// Starts the master (or finds it running) and resolves the login folder. Returns the new state.
    @discardableResult public func connect() async -> SFTPState {
        generation += 1; let mine = generation
        state = .connecting
        do {
            let r = try await runner.run(SSHCommand.master(server, socketDir: dir.path), timeout: SSHCommand.connectWallClock)
            guard mine == generation else { return .cancelled }                         // a late result is never used
            if r.timedOut { return set(.failed(.timedOut), mine) }
            if let e = SSHError.classify(phase: .connect, status: r.status, stderr: r.stderr) {
                if e == .hostKeyUnknown { return await offerHostKey(mine) }
                return set(.failed(e), mine)
            }
            let pwd = try await runner.run(SSHCommand.sftpBatch(server, socketDir: dir.path, batch: try SFTPBatch.command(.pwd) + "\n"), timeout: Self.listTimeout)
            guard mine == generation else { return .cancelled }
            if pwd.timedOut { return set(.failed(.timedOut), mine) }
            if let e = SSHError.classify(phase: .operation, status: pwd.status, stderr: pwd.stderr) { return set(.failed(e), mine) }
            guard let l = Self.parseLogin(pwd.stdout) else { return set(.failed(.other("pwd")), mine) }
            login = l
            return set(.connected, mine)
        } catch is CancellationError { return set(.cancelled, mine) }
        catch { return set(.failed(.other(error.localizedDescription)), mine) }
    }

    /// `Remote working directory: /home/jan` → `/home/jan`.
    static func parseLogin(_ out: String) -> RemotePath? {
        guard let l = out.split(separator: "\n").last(where: { $0.hasPrefix("Remote working directory: ") }) else { return nil }
        return try? RemotePath(String(l.dropFirst("Remote working directory: ".count)))
    }

    private func offerHostKey(_ mine: Int) async -> SFTPState {
        do {
            let g = try await runner.run(HostKeyTrust.resolveCommand(server), timeout: 10)
            guard mine == generation else { return .cancelled }
            if g.timedOut { return set(.failed(.timedOut), mine) }
            // a broken ssh config: show what ssh said, not a host-key question
            if let e = SSHError.classify(phase: .connect, status: g.status, stderr: g.stderr) { return set(.failed(e), mine) }
            let t: HostKeyTrust.Target
            switch HostKeyTrust.parseResolved(g.stdout) {
            case .viaProxy: return set(.failed(.hostKeyViaProxy), mine)
            case .invalid: return set(.failed(.hostKeyUnknown), mine)
            case .target(let x): t = x
            }
            let scan = try await runner.run(HostKeyTrust.scanCommand(t), timeout: 15)
            guard mine == generation else { return .cancelled }
            let keys = HostKeyTrust.parseScan(scan.stdout)
            guard !keys.isEmpty else { return set(.failed(.hostKeyUnknown), mine) }
            let fp = try await runner.run(HostKeyTrust.fingerprintCommand(keys), timeout: 10)
            guard mine == generation else { return .cancelled }
            let prints = HostKeyTrust.parseFingerprints(fp.stdout)
            guard prints.count == keys.count else { return set(.failed(.hostKeyUnknown), mine) }
            scanned = keys; target = t
            return set(.needsHostKey(zip(keys, prints).map { HostKey(key: $0, fingerprint: $1) }), mine)
        } catch is CancellationError { return set(.cancelled, mine) }
        catch { return set(.failed(.hostKeyUnknown), mine) }
    }

    /// The user saw the fingerprints and agreed: exactly the scanned lines go to the app's own file, then the same strict connect runs again.
    @discardableResult public func trustAndConnect() async -> SFTPState {
        guard case .needsHostKey = state, let target else { return state }
        do { try HostKeyTrust.append(HostKeyTrust.trustLines(scanned, target: target), to: URL(fileURLWithPath: dir.knownHosts)) }
        catch { return set(.failed(.other("known_hosts")), generation) }
        return await connect()
    }

    /// Cancel a connect in progress (the app also cancels the task, which kills the process).
    public func cancel() { if state == .connecting { generation += 1; state = .cancelled } }

    public func disconnect() async {
        generation += 1
        state = .disconnected
        _ = try? await runner.run(SSHCommand.exit(server, socketDir: dir.path), timeout: 5)
    }

    private func set(_ s: SFTPState, _ mine: Int) -> SFTPState { if mine == generation { state = s }; return s }

    // MARK: jobs

    /// Before every job: `ssh -O check`; a master that expired (60 s idle) or died is started again.
    func ensureMaster() async throws {
        let c = try await runner.run(SSHCommand.check(server, socketDir: dir.path), timeout: 10)
        if c.status == 0 { return }
        guard case .connected = await connect() else {
            if case .failed(let e) = state { throw SSHFailure(e) }
            throw CancellationError()
        }
    }

    public func list(_ path: RemotePath) async throws -> SFTPListing.Result {
        try await ensureMaster()
        let gen = generation
        let r = try await runner.run(SSHCommand.sftpBatch(server, socketDir: dir.path, batch: try SFTPBatch.command(.ls(path.path)) + "\n"), timeout: Self.listTimeout)
        if gen != generation { throw CancellationError() }
        if r.timedOut { throw SSHFailure(.timedOut, path: path.path) }
        if let e = SSHError.classify(phase: .operation, status: r.status, stderr: r.stderr) { throw SSHFailure(e, path: path.path) }
        let year = Calendar(identifier: .gregorian).component(.year, from: now())
        return try SFTPListing.parse(r.stdout, referenceYear: year, today: now(), directory: path)
    }

    /// One batch; sftp stops at the first failing command (`-b`). No wall clock: a dead link ends it through ServerAlive.
    public func run(_ commands: [SFTPCommand]) async throws {
        try await ensureMaster()
        let gen = generation
        let r = try await runner.run(SSHCommand.sftpBatch(server, socketDir: dir.path, batch: try SFTPBatch.script(commands)), timeout: nil)
        if gen != generation { throw CancellationError() }
        if let e = SSHError.classify(phase: .operation, status: r.status, stderr: r.stderr) { throw SSHFailure(e, path: Self.firstPath(commands)) }
    }

    private static func firstPath(_ c: [SFTPCommand]) -> String {
        switch c.first {
        case .get(let r, _)?: r
        case .put(_, let r)?: r
        case .rename(let a, _)?: a
        case .ls(let p)?, .mkdir(let p)?, .rm(let p)?, .rmdir(let p)?: p
        default: ""
        }
    }
}
