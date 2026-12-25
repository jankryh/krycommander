import Foundation

public enum AutomationPane: String, Sendable, Equatable { case left, right }

/// What a `krycommander://` URL (or a Shortcuts action) asks for. Built only by `AutomationURL.parse` / `AutomationRequest.checked`.
public enum AutomationRequest: Sendable, Equatable {
    case open(path: String, pane: AutomationPane?)
    case reveal(path: String, pane: AutomationPane?)
    case command(id: String)
}

/// Registry commands a URL or Shortcut may run: only ones that change no files, start no process and open no review sheet (so no
/// confirmation is needed). An explicit allow-list, never "any registry id".
public enum AutomationWhitelist {
    public static let commands: [String] = [
        "newTab", "refresh", "hidden", "back", "forward", "home", "goTo", "search", "findInFiles", "findDuplicates", "sizes",
        "togglePreview", "toggleRail", "jobs", "viewBrief", "viewFull", "viewTree", "viewThumbnails", "branchView", "gitColumn",
        "zoomIn", "zoomOut", "zoomReset",
    ]
    public static func check(_ id: String) throws(CoreError) {
        guard commands.contains(id) else { throw .automationNotAllowed(id) }
    }
}

public enum AutomationURL {
    public static let maxPathBytes = 4_096
    /// The whole URL, before decoding (a path of 4,096 bytes can grow threefold when percent-encoded).
    public static let maxURLBytes = 3 * maxPathBytes + 256

    /// `home` replaces a leading `~/`. Every refusal is `CoreError.invalidAutomationURL(reason)` or `.automationNotAllowed(id)`.
    public static func parse(_ text: String, home: String = NSHomeDirectory()) throws(CoreError) -> AutomationRequest {
        guard text.utf8.count <= maxURLBytes else { throw bad("too long") }
        guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { throw bad("control character") }
        let prefix = "krycommander://"
        guard text.count > prefix.count, text.prefix(prefix.count).lowercased() == prefix else { throw bad("scheme") }
        var rest = Substring(text.dropFirst(prefix.count))
        guard !rest.contains("#") else { throw bad("fragment") }
        var query = Substring("")
        if let q = rest.firstIndex(of: "?") { query = rest[rest.index(after: q)...]; rest = rest[..<q] }
        let action = rest.lowercased()   // no user, port or path: anything but letters is refused by the switch below
        guard ["open", "reveal", "command"].contains(action) else { throw bad("action") }

        var values: [String: String] = [:]
        if !query.isEmpty {
            for pair in query.split(separator: "&", omittingEmptySubsequences: false) {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2, ["path", "pane", "id"].contains(String(kv[0])) else { throw bad("key") }
                guard values[String(kv[0])] == nil else { throw bad("repeated key") }
                guard let v = decode(String(kv[1])) else { throw bad("encoding") }
                values[String(kv[0])] = v
            }
        }
        var pane: AutomationPane?
        if let p = values["pane"] {
            guard action != "command", let v = AutomationPane(rawValue: p.lowercased()) else { throw bad("pane") }
            pane = v
        }
        if action == "command" {
            guard values["path"] == nil, let id = values["id"] else { throw bad("id") }
            try AutomationWhitelist.check(id)
            return .command(id: id)
        }
        guard values["id"] == nil, let raw = values["path"] else { throw bad("path") }
        let path = try validatePath(raw, home: home)
        return action == "open" ? .open(path: path, pane: pane) : .reveal(path: path, pane: pane)
    }

    /// For App Intents: the same checks as a URL's `path`.
    public static func validatePath(_ raw: String, home: String) throws(CoreError) -> String {
        guard raw.utf8.count <= maxPathBytes else { throw bad("path too long") }
        // a second decode that still changes the text is double encoding: the result must pass the same checks
        var candidates = [raw]
        if let twice = decode(raw), twice != raw { candidates.append(twice) }
        for c in candidates { try checkPath(c) }
        var p = raw
        if p == "~" || p.hasPrefix("~/") { p = home + p.dropFirst() }
        guard p.hasPrefix("/") else { throw bad("relative path") }
        return p
    }

    private static func checkPath(_ p: String) throws(CoreError) {
        guard !p.isEmpty else { throw bad("empty path") }
        guard !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { throw bad("control character") }
        guard !p.lowercased().contains("://") else { throw bad("URL inside path") }
        guard p.hasPrefix("/") || p.hasPrefix("~/") || p == "~" else { throw bad("relative path") }
        if p.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == "." || $0 == ".." }) { throw bad("dot component") }
    }

    /// Percent-decoding exactly once; nil on a malformed escape or bytes that are not UTF-8. `+` stays a plus.
    static func decode(_ s: String) -> String? {
        var bytes: [UInt8] = [], it = Array(s.utf8), i = 0
        while i < it.count {
            if it[i] == UInt8(ascii: "%") {
                guard i + 2 < it.count, let h = hex(it[i + 1]), let l = hex(it[i + 2]) else { return nil }
                bytes.append(h << 4 | l); i += 3
            } else { bytes.append(it[i]); i += 1 }
        }
        return String(bytes: bytes, encoding: .utf8)
    }
    private static func hex(_ b: UInt8) -> UInt8? {
        switch b { case 48...57: b - 48; case 65...70: b - 55; case 97...102: b - 87; default: nil }
    }
    private static func bad(_ why: String) -> CoreError { .invalidAutomationURL(why) }
}

/// At most 5 requests per 2 s; the rest are dropped (a web page cannot flood the app).
public struct AutomationThrottle: Sendable {
    public static let limit = 5, window: TimeInterval = 2
    private var times: [Date] = []
    public init() {}
    public mutating func allow(at now: Date) -> Bool {
        times.removeAll { now.timeIntervalSince($0) >= Self.window }
        guard times.count < Self.limit else { return false }
        times.append(now); return true
    }
}

public enum AutomationPathKind: Sendable { case file, directory }

/// What the app does with a validated request.
public enum AutomationAction: Sendable, Equatable {
    case navigate(folder: String, pane: AutomationPane?)
    /// Open `folder` and put the cursor on `name`.
    case reveal(folder: String, name: String, pane: AutomationPane?)
    case command(id: String)
}

public enum AutomationResolver {
    /// `facts` answers "what is at this path" (nil = nothing); the app passes an `lstat` + symlink-following check.
    public static func resolve(_ r: AutomationRequest, facts: (String) -> AutomationPathKind?) throws(CoreError) -> AutomationAction {
        switch r {
        case .command(let id):
            try AutomationWhitelist.check(id)
            return .command(id: id)
        case .open(let path, let pane):
            switch facts(path) {
            case .directory: return .navigate(folder: path, pane: pane)
            case .file: return reveal(path, pane)
            case nil: throw .notFound(path)
            }
        case .reveal(let path, let pane):
            guard facts(path) != nil else { throw .notFound(path) }
            return reveal(path, pane)
        }
    }

    private static func reveal(_ path: String, _ pane: AutomationPane?) -> AutomationAction {
        let u = URL(fileURLWithPath: path)
        return .reveal(folder: u.deletingLastPathComponent().path, name: u.lastPathComponent, pane: pane)
    }
}
