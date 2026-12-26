import Foundation

/// A user-authored shell command (ADR 0012). `template` is the user's own shell code with `%` placeholders.
public struct UserCommand: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var template: String
    public var runInTerminal: Bool
    public init(id: UUID = UUID(), name: String, template: String, runInTerminal: Bool = false) {
        self.id = id; self.name = name; self.template = template; self.runInTerminal = runInTerminal
    }
    /// Registry / shortcut id.
    public var commandID: String { "user.\(id.uuidString)" }

    /// `Make Backup!` → `make-backup` (no spaces: the palette splits slash commands at whitespace).
    static func slug(_ name: String) -> String {
        var out = "", dash = false
        for ch in FileInfo.fold(name) {
            if ch.isLetter || ch.isNumber { out.append(ch); dash = false }
            else if !dash, !out.isEmpty { out.append("-"); dash = true }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "command" : out
    }
}

/// What the placeholders stand for. File names only ever arrive here as values, never as template text.
public struct ExpandContext: Sendable, Equatable {
    public var cursor: URL?, marked: [URL], folder: URL, otherFolder: URL?
    public init(cursor: URL?, marked: [URL] = [], folder: URL, otherFolder: URL? = nil) {
        self.cursor = cursor; self.marked = marked; self.folder = folder; self.otherFolder = otherFolder
    }
}

extension ExpandContext {
    /// The context for the active pane. `cursor` and `targets` come from the pane's own mode (Tree: its folder rows).
    /// An archive pane (virtual URLs) is no target for a shell command; an archive or remote other pane gives no `%o`.
    public static func forPanes(cursor: Entry?, targets: [Entry], hasMarks: Bool, folder: URL, activeIsArchive: Bool,
                                activeIsRemote: Bool = false, otherFolder: URL?, otherIsLocal: Bool) throws(CoreError) -> ExpandContext {
        guard !activeIsArchive else { throw .noTarget("archive") }
        guard !activeIsRemote else { throw .noTarget("sftp") }
        return ExpandContext(cursor: cursor?.url, marked: hasMarks ? targets.map(\.url) : [], folder: folder,
                             otherFolder: otherIsLocal ? otherFolder : nil)
    }
}

/// What runs: `script` is the user's template with every placeholder replaced by a reference to a positional parameter,
/// `values` are those parameters (`$1…`). A file name is never part of the script text (ADR 0014).
public struct Expansion: Sendable, Equatable {
    public let script: String
    public let values: [String]
}

extension UserCommand {
    /// `unknown`: user commands reject an unknown `%x`; the command line keeps it literally (`date +%Y`).
    public enum UnknownPlaceholder: Sendable { case error, literal }

    /// Owner questions 17 and 18, one constant each: names with these characters are refused (they reach arithmetic,
    /// `[[ -eq ]]`, `typeset -i`); all values together stay under this many UTF-8 bytes (macOS ARG_MAX is 1 MiB with the environment).
    static let unsafeScalars: Set<Unicode.Scalar> = ["$", "`", "="]
    /// zsh arithmetic assigns without `=` through `++`/`--` (`(( PATH++ ))`): names containing these are refused too.
    static let unsafeSubstrings = ["++", "--"]
    static let maxValueBytes = 262_144

    /// One left-to-right pass: `%f` `%F` `%s` `%d` `%o` `%%`. The user's own quote state decides how a reference is written
    /// (`"${x}"`, or bare inside `"…"`) and where a placeholder is refused or kept literal.
    public static func expand(_ template: String, context c: ExpandContext,
                              unknown: UnknownPlaceholder = .error) throws(CoreError) -> Expansion {
        func cursorURL(_ token: String) throws(CoreError) -> URL {
            guard let u = c.cursor, u.lastPathComponent != PaneState.parentRowName, !u.lastPathComponent.isEmpty else {
                throw .noTarget(token)
            }
            return u
        }
        var out = "", i = template.startIndex, pos = 0
        var d = "", o = "", f = "", F = "", s: [String] = []   // a slot holds its value only when the template uses it
        // quote: `'`, `"` or `A` (ANSI-C `$'…'`: `\` escapes the next character); braces: open `${`.
        var quote: Character?, escaped = false, afterDollar = false, braces = 0
        while i < template.endIndex {
            let ch = template[i]
            guard ch == "%" else {
                let opensBrace = afterDollar, opensANSI = afterDollar && quote == nil
                if escaped { escaped = false }
                else if quote == "A" { if ch == "\\" { escaped = true } else if ch == "'" { quote = nil } }
                else if quote == "'" { if ch == "'" { quote = nil } }
                else if ch == "\\" { escaped = true }
                else if quote == "\"" { if ch == "\"" { quote = nil } }
                else if ch == "'" { quote = opensANSI ? "A" : "'" }
                else if ch == "\"" { quote = ch }
                if quote != "'" && quote != "A" && !escaped {
                    if ch == "{" && opensBrace { braces += 1 } else if ch == "}" && braces > 0 { braces -= 1 }
                }
                afterDollar = (quote == nil || quote == "\"") && !escaped && ch == "$"
                out.append(ch); i = template.index(after: i); pos += 1; continue
            }
            let wasEscaped = escaped, wasDollar = afterDollar, inQuote = quote
            escaped = false; afterDollar = false
            let next = template.index(after: i)
            guard next < template.endIndex else {
                if unknown == .literal { out.append(ch); break }   // a trailing `%` (`50%`)
                throw .invalidPlaceholder("%@\(pos + 1)")
            }
            let tok = template[next]
            if tok == "%" { out += "%" }
            else if "fFsdo".contains(tok) {
                if wasEscaped || wasDollar || braces > 0 { throw .placeholderQuoted("%\(tok)") }
                if inQuote == "'" || inQuote == "A" {   // nothing expands in there: keep the text, or say so
                    guard unknown == .literal else { throw .placeholderQuoted("%\(tok)") }
                    out += "%\(tok)"; i = template.index(after: next); pos += 2; continue
                }
                let ref: String
                switch tok {
                case "f": f = try cursorURL("%f").path; ref = "${_kc_f}"
                case "F": F = try cursorURL("%F").lastPathComponent; ref = "${_kc_F}"   // a leading `-` stays: the user writes `--`
                case "s": s = (c.marked.isEmpty ? [try cursorURL("%s")] : c.marked).map(\.path); ref = "${_kc_s[@]}"
                case "d": d = c.folder.path; ref = "${_kc_d}"
                default:
                    guard let u = c.otherFolder else { throw .noTarget("%o") }
                    o = u.path; ref = "${_kc_o}"
                }
                out += inQuote == nil ? "\"\(ref)\"" : ref
            } else {
                guard unknown == .literal else { throw .invalidPlaceholder("%\(tok)@\(pos + 1)") }
                out.append(ch); i = next; pos += 1; continue   // `%` stays, the next character is read normally
            }
            i = template.index(after: next); pos += 2
        }
        let values = [d, o, f, F] + s
        if let bad = values.first(where: { $0.unicodeScalars.contains(where: unsafeScalars.contains) || unsafeSubstrings.contains(where: $0.contains) }) {
            throw .unsafeName((bad as NSString).lastPathComponent)
        }
        guard values.reduce(0, { $0 + $1.utf8.count }) <= maxValueBytes else { throw .tooManyTargets(s.count) }
        return Expansion(script: "_kc_d=$1 _kc_o=$2 _kc_f=$3 _kc_F=$4; shift 4; _kc_s=(\"$@\")\n" + out, values: values)
    }

    /// `$0` is "zsh" so that `$1…` are the values.
    public static func argv(_ e: Expansion) -> [String] { ["/bin/zsh", "-lc", e.script, "zsh"] + e.values }

    /// A `.command` script for "Run in Terminal". Folders with control characters are refused, as for the launchers.
    public static func terminalScript(_ e: Expansion, cwd: URL) throws(CoreError) -> String {
        let p = cwd.path
        guard !p.isEmpty, !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw CoreError.invalidName(p.debugDescription)
        }
        let set = e.values.map(LaunchCommand.shellQuote).joined(separator: " ")
        return "#!/bin/bash\ncd \(LaunchCommand.shellQuote(p)) || exit 1\nset -- \(set)\n\(e.script)\n"
    }
}

/// stdout + stderr of a user command: keeps the first `limit` bytes (default 1 MiB), then only counts.
public final class OutputBuffer: @unchecked Sendable {   // lock-guarded
    public static let limit = 1 << 20
    private let lock = NSLock(), cap: Int
    private var data = Data(), dropped = 0
    public init(limit: Int = OutputBuffer.limit) { cap = max(limit, 0) }

    public func append(_ d: Data) {
        lock.withLock {
            let room = cap - data.count
            if d.count <= room { data.append(d) } else { data.append(d.prefix(max(room, 0))); dropped += d.count - max(room, 0) }
        }
    }
    public var isTruncated: Bool { lock.withLock { dropped > 0 } }
    /// Output as text (invalid UTF-8 replaced); `notice` is appended when bytes were dropped.
    public func text(notice: String = "\n… output truncated") -> String {
        lock.withLock { String(decoding: data, as: UTF8.self) + (dropped > 0 ? notice : "") }
    }
}

public struct UserCommandResult: Sendable, Equatable {
    public let exitStatus: Int32, output: String, truncated: Bool
}

/// Runs `argv` in `cwd`, feeds stdout + stderr to the sink and returns the exit status. The app implements it with
/// `Process`; cancellation arrives as task cancellation (the app terminates the process group).
public typealias UserCommandRunner = @Sendable (_ argv: [String], _ cwd: URL, _ sink: @escaping @Sendable (Data) -> Void) async -> Int32

extension Job {
    /// A user command as a queue job. Outside planner and journal by design (ADR 0012): the job ends `completed`
    /// with the exit status in `report`, or `cancelled` when the queue cancelled it.
    public static func userCommand(_ argv: [String], cwd: URL, title: String, run: @escaping UserCommandRunner,
                                   report: @escaping @Sendable (UserCommandResult) -> Void) -> Job {
        Job(title: title) { gate, progress in
            gate.waitIfPaused()
            progress(OperationProgress(totalItems: 1, totalBytes: 0, started: Date()))
            let buf = OutputBuffer()
            let status = await run(argv, cwd) { buf.append($0) }
            report(UserCommandResult(exitStatus: status, output: buf.text(), truncated: buf.isTruncated))
            return Outcome(planID: UUID(), status: Task.isCancelled ? .cancelled : .completed)
        }
    }
}
