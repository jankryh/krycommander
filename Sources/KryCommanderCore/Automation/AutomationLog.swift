import Foundation

/// What happened to one `krycommander://` request, for the log line.
public enum AutomationOutcome: Sendable {
    case accepted(AutomationAction)
    case throttled, sheetOpen
    case refused(CoreError)
}

/// One redacted log line per request (V16-AC-15). Foundation only; the app passes the result to `os.Logger`.
/// Free text never reaches the line except the last path component (sanitised, 64 characters at most).
/// No query value is logged: `pane` is `left` / `right`, `id` is a registry id or `?`.
public enum AutomationLog {
    public static let maxTarget = 64

    public static func line(url: String, outcome: AutomationOutcome) -> String {
        let q = Raw(url)
        var action = q.action
        var reason: String?
        let result: String
        switch outcome {
        case .accepted(let a):
            result = "accepted"
            switch a {
            case .navigate: action = "open"
            case .reveal: action = "reveal"
            case .command: action = "command"
            }
        case .throttled: result = "refused"; reason = "throttled"
        case .sheetOpen: result = "refused"; reason = "sheetOpen"
        case .refused(let e):
            result = "refused"
            switch e {
            case .invalidAutomationURL(let why): reason = "invalid:" + clean(why, limit: 40)
            case .automationNotAllowed: reason = "notAllowed"
            case .notFound: reason = "notFound"
            default: reason = "error"
            }
        }
        var parts = ["result=\(result)", "action=\(action)"]
        if let p = q.pane { parts.append("pane=\(p)") }
        if let t = q.target { parts.append("target=\(t)") }
        if let i = q.id { parts.append("id=\(i)") }
        if let r = reason { parts.append("reason=\(r)") }
        return parts.joined(separator: " ")
    }

    /// The last non-empty path component (nested path, trailing slash and root handled); nil for `/` or empty.
    public static func lastComponent(_ path: String) -> String? {
        path.split(separator: "/").last.map { clean(String($0), limit: maxTarget) }
    }

    /// Control, bidi, `%`, whitespace and `=` become `?`; cut to `limit` characters.
    static func clean(_ s: String, limit: Int) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { sc -> Unicode.Scalar in
            let v = sc.value
            let bad = v < 0x20 || (0x7F...0x9F).contains(v) || v == 0x200E || v == 0x200F || (0x202A...0x202E).contains(v)
                || (0x2066...0x2069).contains(v) || v == 0x25 || v == 0x3D || sc.properties.isWhitespace
            return bad ? "?" : sc
        }).prefix(limit))
    }

    /// Lenient reading of the raw URL, only to pick the few fields the line may show. Never throws.
    private struct Raw {
        var action = "unknown", pane: String?, target: String?, id: String?
        init(_ url: String) {
            let prefix = "krycommander://"
            guard url.lowercased().hasPrefix(prefix) else { return }
            var rest = Substring(url.dropFirst(prefix.count))
            var query = Substring("")
            if let q = rest.firstIndex(of: "?") { query = rest[rest.index(after: q)...]; rest = rest[..<q] }
            let a = rest.lowercased()
            if ["open", "reveal", "command"].contains(a) { action = a }
            for pair in query.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard kv.count == 2 else { continue }
                let v = String(kv[1])
                switch kv[0] {
                case "path": target = AutomationLog.lastComponent(AutomationURL.decode(v) ?? v)
                case "pane": if ["left", "right"].contains(v.lowercased()) { pane = v.lowercased() }
                case "id": id = CommandRegistry.byID(v) != nil ? v : "?"
                default: break
                }
            }
        }
    }
}
