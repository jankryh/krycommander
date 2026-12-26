import Foundation

/// What the app starts: absolute tool path, argv, extra environment and an optional stdin text. Never a shell string (ADR 0009).
public struct LaunchSpec: Sendable, Equatable {
    public let executable: String
    public let arguments: [String]
    /// Added to the app's own environment (so `SSH_AUTH_SOCK` from launchd reaches ssh).
    public let environment: [String: String]
    public let stdin: String?
    public init(executable: String, arguments: [String], environment: [String: String] = [:], stdin: String? = nil) {
        self.executable = executable; self.arguments = arguments; self.environment = environment; self.stdin = stdin
    }
}

/// Where an SSH connection goes. Built from a validated `sftp://` `ServerURL`; host and user never start with `-`.
public struct RemoteServer: Sendable, Equatable, Hashable {
    public let user: String?, host: String
    public let port: Int?
    public init(user: String?, host: String, port: Int?) { self.user = user; self.host = host; self.port = port }
    public init(_ url: ServerURL) { self.init(user: url.user, host: url.host, port: url.port) }
    /// `user@host` or the host / `Host` alias alone.
    public var destination: String { (user.map { $0 + "@" } ?? "") + host }
    /// Display text for the pane header.
    public var display: String { destination + (port.map { ":\($0)" } ?? "") }
}

/// Exact argv + environment for the system OpenSSH tools. Pure: the app runs the result with `Process`.
public enum SSHCommand {
    public static let ssh = "/usr/bin/ssh", sftp = "/usr/bin/sftp", keyscan = "/usr/bin/ssh-keyscan", keygen = "/usr/bin/ssh-keygen"
    /// App wall clock for the master start (ssh itself gives up after `ConnectTimeout`).
    public static let connectWallClock: TimeInterval = 20

    /// Fixed security options on every call; command-line options win over `~/.ssh/config` (ADR 0009).
    public static func options(socketDir: String) -> [String] {
        let known = socketDir.contains(where: { $0 == " " || $0 == "\"" }) ? "\"" + socketDir.replacingOccurrences(of: "\"", with: "") + "/known_hosts\"" : socketDir + "/known_hosts"
        return ["BatchMode=yes", "ConnectTimeout=10", "ServerAliveInterval=15", "ServerAliveCountMax=2",
                "StrictHostKeyChecking=yes", "UserKnownHostsFile=~/.ssh/known_hosts " + known,
                "PasswordAuthentication=no", "KbdInteractiveAuthentication=no", "ForwardAgent=no", "ClearAllForwardings=yes",
                "PermitLocalCommand=no", "ControlPath=" + socketDir + "/%C"].flatMap { ["-o", $0] }
    }

    /// The app's environment plus `LC_ALL=C` (stable messages and listing format).
    public static let environment = ["LC_ALL": "C"]

    /// `ssh -f -N` starts the control master in the background (`ControlPersist=60`).
    public static func master(_ s: RemoteServer, socketDir: String) -> LaunchSpec {
        LaunchSpec(executable: ssh, arguments: ["-f", "-N", "-o", "ControlMaster=auto", "-o", "ControlPersist=60"] + options(socketDir: socketDir) + port("-p", s) + ["--", s.destination], environment: environment)
    }
    /// `ssh -O check`: exit 0 while the master runs.
    public static func check(_ s: RemoteServer, socketDir: String) -> LaunchSpec { control("check", s, socketDir) }
    /// `ssh -O exit`: stops the master (Disconnect, last tab closed, quit).
    public static func exit(_ s: RemoteServer, socketDir: String) -> LaunchSpec { control("exit", s, socketDir) }
    private static func control(_ op: String, _ s: RemoteServer, _ dir: String) -> LaunchSpec {
        LaunchSpec(executable: ssh, arguments: ["-O", op] + options(socketDir: dir) + port("-p", s) + ["--", s.destination], environment: environment)
    }

    /// One short `sftp -b -` over the existing master (`ControlMaster=no`); the batch text goes to stdin.
    public static func sftpBatch(_ s: RemoteServer, socketDir: String, batch: String) -> LaunchSpec {
        LaunchSpec(executable: sftp, arguments: ["-b", "-", "-o", "ControlMaster=no"] + options(socketDir: socketDir) + port("-P", s) + ["--", s.destination],
                   environment: environment, stdin: batch)
    }

    private static func port(_ flag: String, _ s: RemoteServer) -> [String] { s.port.map { [flag, String($0)] } ?? [] }
}

/// What the app can tell about one folder (injected; tests use a fake).
public struct DirFacts: Sendable, Equatable {
    public var isDirectory: Bool, isSymlink: Bool, owner: UInt32, mode: UInt16
    public init(isDirectory: Bool = true, isSymlink: Bool = false, owner: UInt32, mode: UInt16) {
        self.isDirectory = isDirectory; self.isSymlink = isSymlink; self.owner = owner; self.mode = mode
    }
}
public protocol SocketDirFS: Sendable {
    /// `lstat` semantics: a symlink is reported as a symlink; nil = missing.
    func facts(_ path: String) -> DirFacts?
    func create(_ path: String, mode: UInt16) throws
    func chmod(_ path: String, mode: UInt16) throws
}

/// The control-socket folder (ADR 0009, decision Q1): `~/.ssh/kc`, or `/tmp/kc-<uid>` when the socket path would not fit.
public enum ControlPathPolicy {
    /// macOS limit 104 bytes incl. NUL; ssh appends a 17-character temporary suffix to the 40-character `%C`.
    public static let maxDirBytes = 103 - 1 - 40 - 17

    public struct Directory: Sendable, Equatable { public let path: String; public var knownHosts: String { path + "/known_hosts" } }

    public static func directory(home: String, uid: UInt32, facts fs: any SocketDirFS) throws(CoreError) -> Directory {
        var dir = home + "/.ssh/kc"
        if dir.utf8.count > maxDirBytes { dir = "/tmp/kc-\(uid)" }
        if dir.hasPrefix(home + "/.ssh/"), fs.facts(home + "/.ssh") == nil {
            do { try fs.create(home + "/.ssh", mode: 0o700) } catch { throw .unsafeSocketDir(home + "/.ssh") }
        }
        guard let f = fs.facts(dir) else {
            do { try fs.create(dir, mode: 0o700) } catch { throw .unsafeSocketDir(dir) }
            // re-read: a folder somebody else created in between must pass the same checks
            guard let g = fs.facts(dir), g.isDirectory, !g.isSymlink, g.owner == uid, g.mode & 0o777 == 0o700 else { throw .unsafeSocketDir(dir) }
            return Directory(path: dir)
        }
        guard f.isDirectory, !f.isSymlink, f.owner == uid else { throw .unsafeSocketDir(dir) }
        if f.mode & 0o777 != 0o700 {
            do { try fs.chmod(dir, mode: 0o700) } catch { throw .unsafeSocketDir(dir) }
            guard let g = fs.facts(dir), g.mode & 0o777 == 0o700 else { throw .unsafeSocketDir(dir) }
        }
        return Directory(path: dir)
    }
}
