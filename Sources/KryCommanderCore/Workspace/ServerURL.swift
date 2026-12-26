import Foundation

/// A server address the user may connect to. Only schemes the system can mount; never a password.
public struct ServerURL: Sendable, Equatable, Hashable, Codable {
    public enum Scheme: String, Sendable, Codable, CaseIterable { case smb, nfs, afp, https, sftp }
    public let scheme: Scheme
    public let user: String?
    public let host: String          // IPv6 literal without brackets
    public let port: Int?
    public let path: String          // "" or starts with "/", no trailing "/"
    /// Everything but `sftp` goes to the system mounter; `sftp` is opened by the app as a remote pane (ADR 0009).
    public var isMountable: Bool { scheme != .sftp }

    private var hostText: String { host.contains(":") ? "[\(host)]" : host }
    /// Normalized text: this is what is saved, compared and handed to the mounter.
    public var string: String { "\(scheme.rawValue)://\(user.map { $0 + "@" } ?? "")\(hostText)\(port.map { ":\($0)" } ?? "")\(path)" }
    public var url: URL { URL(string: string)! }   // parse() only builds strings URL accepts (checked there)
    /// Short text for lists: host, port and path without scheme and user.
    public var display: String { hostText + (port.map { ":\($0)" } ?? "") + path }

    /// `nas.local/share` → `smb://nas.local/share`. Refuses other schemes, an empty host and an embedded password
    /// (`user:pw@host`); a user name alone is kept. Spaces and control characters are refused (use `%20`).
    public static func parse(_ raw: String) throws(CoreError) -> ServerURL {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Never echo what may contain a password back into an error.
        let bad = CoreError.invalidServer(s.contains("@") ? "…" : s)
        guard !s.isEmpty, !s.unicodeScalars.contains(where: { $0.value < 0x21 || $0.value == 0x7F || $0.properties.isWhitespace }) else { throw bad }
        if !s.contains("://") { s = "smb://" + s }
        let parts = s.components(separatedBy: "://")
        if parts.count == 2, ["ftp", "ftps"].contains(parts[0].lowercased()) { throw CoreError.ftpUnsupported }   // ADR 0009: no FTP, plain text
        guard parts.count == 2, let scheme = Scheme(rawValue: parts[0].lowercased()) else { throw bad }
        var rest = parts[1]
        if let q = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) { rest = String(rest[..<q]) }   // query and fragment mean nothing to a mount
        let slash = rest.firstIndex(of: "/") ?? rest.endIndex
        var auth = String(rest[..<slash]), path = String(rest[slash...])
        while path.hasSuffix("/") { path.removeLast() }
        var user: String?
        if let at = auth.lastIndex(of: "@") {
            let u = String(auth[..<at]); auth = String(auth[auth.index(after: at)...])
            guard !u.contains(":"), !u.contains("@"), !u.lowercased().contains("%3a") else { throw bad }   // user:password, also encoded
            user = u.isEmpty ? nil : u
        }
        var host = auth, port: Int?
        if auth.hasPrefix("[") {
            guard let close = auth.firstIndex(of: "]") else { throw bad }
            host = String(auth[auth.index(after: auth.startIndex)..<close])
            let tail = auth[auth.index(after: close)...]
            if !tail.isEmpty { guard tail.hasPrefix(":"), let p = portNumber(tail.dropFirst()) else { throw bad }; port = p }
            guard host.contains(":"), host.allSatisfy({ $0.isHexDigit || $0 == ":" || $0 == "." }) else { throw bad }
        } else if let c = auth.lastIndex(of: ":") {
            host = String(auth[..<c])
            guard let p = portNumber(auth[auth.index(after: c)...]) else { throw bad }
            port = p
            guard !host.contains(":") else { throw bad }       // bare IPv6 needs brackets
        }
        guard !host.isEmpty, !host.contains("[") else { throw bad }
        if scheme == .sftp, host.hasPrefix("-") || (user?.hasPrefix("-") ?? false) { throw bad }   // would be read as an ssh option
        let r = ServerURL(scheme: scheme, user: user, host: host.lowercased(), port: port, path: path)
        guard URL(string: r.string) != nil else { throw bad }
        return r
    }

    private static func portNumber(_ t: Substring) -> Int? {
        guard !t.isEmpty, t.allSatisfy(\.isASCII), let p = Int(t), (1...65535).contains(p) else { return nil }
        return p
    }

    /// Does a mounted volume (its remount URL, if the system knows one) belong to this server? Scheme, host, port and
    /// path are compared case-insensitively; the user name and any password are ignored.
    public func matches(remount: URL?) -> Bool {
        guard let r = remount, var c = URLComponents(url: r, resolvingAgainstBaseURL: false) else { return false }
        c.password = nil
        guard let o = try? ServerURL.parse(c.string ?? "") else { return false }
        return o.scheme == scheme && o.host == host && o.port == port && o.path.lowercased() == path.lowercased()
    }

    // Persisted as the normalized string only: a file edited by hand cannot smuggle in a password or another scheme.
    public init(from d: any Decoder) throws {
        let s = try d.singleValueContainer().decode(String.self)
        do { self = try ServerURL.parse(s) } catch { throw DecodingError.dataCorrupted(.init(codingPath: d.codingPath, debugDescription: "server")) }
    }
    public func encode(to e: any Encoder) throws { var c = e.singleValueContainer(); try c.encode(string) }

    private init(scheme: Scheme, user: String?, host: String, port: Int?, path: String) {
        self.scheme = scheme; self.user = user; self.host = host; self.port = port; self.path = path
    }
}
