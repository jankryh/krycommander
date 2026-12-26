import Foundation

/// A normalized absolute POSIX path on a server (ADR 0009): no `//`, `.` or `..`, never above `/`.
public struct RemotePath: Sendable, Hashable, Comparable {
    public let path: String
    public static let root = RemotePath(normalized: "/")
    private init(normalized: String) { path = normalized }

    /// `/a//b/./c/../d` → `/a/b/d`. Throws unless absolute; NUL, newline and CR are refused (they cannot be addressed).
    public init(_ raw: String) throws(CoreError) {
        guard raw.hasPrefix("/"), !raw.unicodeScalars.contains(where: { $0 == "\0" || $0 == "\n" || $0 == "\r" }) else { throw .invalidRemotePath(raw) }
        var parts: [Substring] = []
        for p in raw.split(separator: "/", omittingEmptySubsequences: true) {
            if p == "." { continue }
            if p == ".." { _ = parts.popLast(); continue }
            parts.append(p)
        }
        path = "/" + parts.joined(separator: "/")
    }

    /// The URL path of an `sftp://` address: `""` or `/~` = the login folder, `/~/x` = below it, else absolute.
    public init(urlPath: String, login: RemotePath) throws(CoreError) {
        if urlPath.isEmpty || urlPath == "/~" { self = login }
        else if urlPath.hasPrefix("/~/") { self = try RemotePath(login.path + "/" + urlPath.dropFirst(3)) }
        else { self = try RemotePath(urlPath) }
    }

    public var isRoot: Bool { path == "/" }
    public var name: String { isRoot ? "" : String(path.split(separator: "/").last ?? "") }
    public var parent: RemotePath {
        guard !isRoot, let i = path.lastIndex(of: "/") else { return self }
        return RemotePath(normalized: i == path.startIndex ? "/" : String(path[..<i]))
    }

    /// One child; the name must be a plain name (no `/`, not `.` or `..`, no NUL).
    public func appending(_ name: String) throws(CoreError) -> RemotePath {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.unicodeScalars.contains("\0") else { throw .invalidName(name) }
        return RemotePath(normalized: isRoot ? "/" + name : path + "/" + name)
    }
    public func isInside(_ other: RemotePath) -> Bool { other.isRoot ? !isRoot : path.hasPrefix(other.path + "/") }
    public static func < (a: RemotePath, b: RemotePath) -> Bool { a.path < b.path }
}

extension RemoteServer {
    private var hostText: String { host.contains(":") ? "[\(host)]" : host }
    /// `sftp://user@host:port` (no path).
    public var base: String { "sftp://" + (user.map { $0 + "@" } ?? "") + hostText + (port.map { ":\($0)" } ?? "") }
    /// The pane URL of a path (percent-encoded).
    public func url(_ p: RemotePath) -> URL {
        var allowed = CharacterSet.urlPathAllowed; allowed.remove(charactersIn: "?#%")
        return URL(string: base + (p.path.addingPercentEncoding(withAllowedCharacters: allowed) ?? "/")) ?? URL(string: base + "/")!
    }
    /// The remote path of a pane URL made by `url(_:)`.
    public func path(of url: URL) -> RemotePath? { try? RemotePath(url.path(percentEncoded: false)) }
}

/// Pane rows for one remote folder, like `ZipBrowser` for an archive.
public enum SFTPBrowser {
    public static func entries(_ listing: SFTPListing.Result, at dir: RemotePath, server: RemoteServer, showHidden: Bool) -> [Entry] {
        var out: [Entry] = []
        if !dir.isRoot {
            out.append(Entry(url: server.url(dir.parent), name: "..", kind: .directory, size: nil, modified: Date(timeIntervalSince1970: 0),
                             isHidden: false, isPackage: false, mark: .none))
        }
        for i in listing.items where showHidden || !i.name.hasPrefix(".") {
            guard let child = try? dir.appending(i.name) else { continue }
            let isDir = i.kind == .directory
            out.append(Entry(url: server.url(child), name: i.display, kind: i.kind, size: isDir ? nil : i.size, modified: i.modified,
                             isHidden: i.name.hasPrefix("."), isPackage: false,
                             mark: FileMark(device: 0, inode: 0, size: isDir ? 0 : i.size, modified: i.modified),
                             permissions: i.permissions, owner: i.owner))
        }
        return out
    }
}
