import Foundation

/// What went wrong with an ssh / sftp call, from the exit status and the `LC_ALL=C` stderr (ADR 0009).
public enum SSHError: Sendable, Equatable {
    public enum Phase: Sendable { case connect, operation }
    case hostKeyUnknown, hostKeyChanged, hostKeyViaProxy, authFailed, passwordOnly, timedOut, refused, hostNotFound, noSuchFile, permissionDenied
    case other(String)

    /// nil = success (status 0). The `other` text is capped at 500 characters.
    public static func classify(phase: Phase, status: Int32, stderr: String) -> SSHError? {
        if status == 0 { return nil }
        let e = String(stderr.prefix(64 * 1024)), l = e.lowercased()
        // Order matters: the changed-key banner also says "Host key verification failed".
        if l.contains("remote host identification has changed") || l.contains("host key for") && l.contains("has changed") { return .hostKeyChanged }
        if l.contains("host key verification failed") { return .hostKeyUnknown }
        if l.contains("could not resolve hostname") || l.contains("name or service not known") || l.contains("nodename nor servname") { return .hostNotFound }
        if l.contains("connection refused") { return .refused }
        if l.contains("timed out") || l.contains("timeout") { return .timedOut }
        if l.contains("permission denied") && (l.contains("(password") || l.contains("keyboard-interactive")) && !l.contains("publickey") { return .passwordOnly }
        if l.contains("permission denied") { return phase == .connect ? .authFailed : .permissionDenied }
        if l.contains("no such file") || l.contains("not found") && phase == .operation { return .noSuchFile }
        return .other(String(e.prefix(500)))
    }

    public var localizationKey: String {
        switch self {
        case .hostKeyUnknown: "sftp.error.hostKeyUnknown"
        case .hostKeyChanged: "sftp.error.hostKeyChanged"
        case .hostKeyViaProxy: "sftp.error.hostKeyViaProxy"
        case .authFailed: "sftp.error.authFailed"
        case .passwordOnly: "sftp.error.passwordOnly"
        case .timedOut: "sftp.error.timedOut"
        case .refused: "sftp.error.refused"
        case .hostNotFound: "sftp.error.hostNotFound"
        case .noSuchFile: "sftp.error.noSuchFile"
        case .permissionDenied: "sftp.error.permissionDenied"
        case .other: "sftp.error.other"
        }
    }
    public static let allLocalizationKeys = ["hostKeyUnknown", "hostKeyChanged", "hostKeyViaProxy", "authFailed", "passwordOnly", "timedOut", "refused",
                                             "hostNotFound", "noSuchFile", "permissionDenied", "other"].map { "sftp.error." + $0 }
    /// The ssh message to show next to the text (only `other` carries one).
    public var detail: String? { if case .other(let s) = self { s } else { nil } }
}

/// Unknown host keys: scan, show the fingerprints, and only after the user agrees write exactly the scanned lines to the
/// app's own `known_hosts`. `~/.ssh/known_hosts` is never written (ADR 0009).
public enum HostKeyTrust {
    public struct Key: Sendable, Equatable { public let line: String, type: String }

    /// Where ssh really connects (`ssh -G`): `ssh-keyscan` does not read ssh_config, so an alias must be resolved first.
    public struct Target: Sendable, Equatable {
        public let host: String, port: Int, hostKeyAlias: String?
        public init(host: String, port: Int, hostKeyAlias: String? = nil) { self.host = host; self.port = port; self.hostKeyAlias = hostKeyAlias }
    }
    public enum Resolved: Sendable, Equatable { case target(Target), viaProxy, invalid }

    /// `ssh -G`: prints the effective options (a probe's `-F` / `-i` are prepended by the runner).
    public static func resolveCommand(_ s: RemoteServer) -> LaunchSpec {
        LaunchSpec(executable: SSHCommand.ssh, arguments: ["-G"] + (s.port.map { ["-p", String($0)] } ?? []) + ["--", s.destination], environment: SSHCommand.environment)
    }
    /// Reads `hostname`, `port`, `hostkeyalias`, `proxyjump`, `proxycommand` of `ssh -G`. A proxy cannot be scanned; unusable fields are `invalid`.
    public static func parseResolved(_ out: String) -> Resolved {
        var f: [String: String] = [:]
        for l in out.split(separator: "\n") {
            let p = l.split(separator: " ", maxSplits: 1)
            if p.count == 2, f[String(p[0])] == nil { f[String(p[0])] = String(p[1]) }
        }
        func isSet(_ k: String) -> Bool { f[k].map { $0 != "none" } ?? false }
        if isSet("proxyjump") || isSet("proxycommand") { return .viaProxy }
        func clean(_ v: String?) -> String? { v.flatMap { !$0.isEmpty && !$0.hasPrefix("-") && !$0.unicodeScalars.contains { $0.value <= 0x20 || $0.value == 0x7F } ? $0 : nil } }
        guard let host = clean(f["hostname"]), let port = f["port"].flatMap({ Int($0) }), (1...65535).contains(port) else { return .invalid }
        if isSet("hostkeyalias") { guard let a = clean(f["hostkeyalias"]) else { return .invalid }; return .target(Target(host: host, port: port, hostKeyAlias: a)) }
        return .target(Target(host: host, port: port))
    }

    public static func scanCommand(_ t: Target) -> LaunchSpec {
        LaunchSpec(executable: SSHCommand.keyscan, arguments: ["-T", "10"] + (t.port == 22 ? [] : ["-p", String(t.port)]) + ["--", t.host], environment: SSHCommand.environment)
    }
    /// `ssh-keygen -l -f -`: reads the scanned lines on stdin and prints one fingerprint per line.
    public static func fingerprintCommand(_ keys: [Key]) -> LaunchSpec {
        LaunchSpec(executable: SSHCommand.keygen, arguments: ["-l", "-f", "-"], environment: SSHCommand.environment, stdin: keys.map(\.line).joined(separator: "\n") + "\n")
    }

    /// Key lines of `ssh-keyscan` output (comments `# …` and blank lines ignored; a line must look like `host type base64`).
    public static func parseScan(_ out: String) -> [Key] {
        out.split(separator: "\n").compactMap { raw in
            let l = String(raw).trimmingCharacters(in: .whitespaces)
            guard !l.isEmpty, !l.hasPrefix("#") else { return nil }
            let f = l.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 3, f[1].hasPrefix("ssh-") || f[1].hasPrefix("ecdsa-") || f[1].hasPrefix("sk-"), Data(base64Encoded: String(f[2])) != nil else { return nil }
            return Key(line: f.prefix(3).joined(separator: " "), type: String(f[1]))
        }
    }

    /// `256 SHA256:abc… host (ED25519)` → `ED25519 SHA256:abc…`.
    public static func parseFingerprints(_ out: String) -> [String] {
        out.split(separator: "\n").compactMap { l in
            let f = l.split(separator: " ")
            guard f.count >= 4, f[1].hasPrefix("SHA256:"), let t = f.last, t.hasPrefix("("), t.hasSuffix(")") else { return nil }
            return "\(t.dropFirst().dropLast()) \(f[1])"
        }
    }

    /// The lines to store: the scanned host field is replaced by the form ssh looks up (`[host]:port` for a port other than 22).
    public static func trustLines(_ keys: [Key], target t: Target) -> [String] {
        let field = t.hostKeyAlias ?? (t.port == 22 ? t.host : "[\(t.host)]:\(t.port)")
        return keys.map { k in field + " " + k.line.split(separator: " ").dropFirst().joined(separator: " ") }
    }

    /// Appends the lines that are not in the file yet; creates it `0600`. Only ever called with the app's own file.
    public static func append(_ lines: [String], to file: URL) throws(CoreError) {
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let have = Set(existing.split(separator: "\n").map(String.init))
        let new = lines.filter { !have.contains($0) && !$0.contains("\n") }
        guard !new.isEmpty else { return }
        let text = (existing.isEmpty || existing.hasSuffix("\n") ? existing : existing + "\n") + new.joined(separator: "\n") + "\n"
        try fs(file.path) {
            try Data(text.utf8).write(to: file, options: .atomic)
            try FileManager().setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}

/// `Host` aliases of `~/.ssh/config` for ⌘K completion. No full ssh_config semantics (ADR 0009).
public enum SSHConfigHosts {
    /// `include(pattern)` returns the text of each file matching a path or `*` glob relative to `~/.ssh` (one level deep only).
    public static func parse(_ text: String, include: (String) -> [String]) -> [String] {
        var hosts = Set<String>()
        func scan(_ t: String, followIncludes: Bool) {
            for raw in t.split(whereSeparator: \.isNewline) {
                let l = raw.trimmingCharacters(in: .whitespaces)
                guard !l.isEmpty, !l.hasPrefix("#") else { continue }
                let (key, rest) = split(l)
                if key == "host" {
                    for w in words(rest) where !w.isEmpty && !w.contains(where: { "*?!".contains($0) }) && !w.hasPrefix("-") && !w.contains("/") { hosts.insert(w) }
                } else if key == "include", followIncludes {
                    for p in words(rest) { for f in include(p) { scan(f, followIncludes: false) } }
                }
                // `Match` blocks are ignored: their own lines are not `Host`.
            }
        }
        scan(text, followIncludes: true)
        return hosts.sorted()
    }

    private static func split(_ l: String) -> (String, String) {
        guard let i = l.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { return (l.lowercased(), "") }
        var rest = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("=") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
        return (String(l[..<i]).lowercased(), rest)
    }
    /// Words separated by blanks; double quotes group, `#` starts a comment.
    private static func words(_ s: String) -> [String] {
        var out: [String] = [], cur = "", quoted = false, any = false
        for c in s {
            if c == "\"" { quoted.toggle(); any = true }
            else if c == "#" && !quoted { break }
            else if (c == " " || c == "\t") && !quoted { if any || !cur.isEmpty { out.append(cur) }; cur = ""; any = false }
            else { cur.append(c) }
        }
        if any || !cur.isEmpty { out.append(cur) }
        return out
    }
}
