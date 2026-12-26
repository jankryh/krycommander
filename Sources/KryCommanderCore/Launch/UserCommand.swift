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

extension UserCommand {
    /// One left-to-right pass over the template: `%f` `%F` `%s` `%d` `%o` `%%`. Every substituted value is a single
    /// POSIX single-quoted word and is never scanned again, so a `%` inside a file name stays literal.
    /// `unknown`: user commands reject an unknown `%x`; the command line keeps it literally (`date +%Y`).
    public enum UnknownPlaceholder: Sendable { case error, literal }

    public static func expand(_ template: String, context c: ExpandContext,
                              unknown: UnknownPlaceholder = .error) throws(CoreError) -> String {
        func cursorURL(_ token: String) throws(CoreError) -> URL {
            guard let u = c.cursor, u.lastPathComponent != PaneState.parentRowName, !u.lastPathComponent.isEmpty else {
                throw .noTarget(token)
            }
            return u
        }
        var out = "", i = template.startIndex, pos = 0
        // POSIX quote state of the user's own text (`.literal` only): a value is one single-quoted word, so inside the
        // user's quotes, after a backslash or after `$` it would turn the file name into shell code.
        // `quote` is `'`, `"` or `A` (ANSI-C `$'…'`: `\` escapes the next character, only an unescaped `'` closes it).
        // Arithmetic (`$((`, `((`, `$[`), subscripts (`a[`) and `let` evaluate even a single-quoted value as code: refused too.
        var quote: Character?, escaped = false, afterDollar = false
        var arith = 0, subscripts = 0, letArgs = false, word = "", prev: Character = " "
        while i < template.endIndex {
            let ch = template[i]
            guard ch == "%" else {
                let plain = quote == nil && !escaped, opensANSI = afterDollar
                if escaped { escaped = false }
                else if quote == "A" { if ch == "\\" { escaped = true } else if ch == "'" { quote = nil } }
                else if quote == "'" { if ch == "'" { quote = nil } }
                else if ch == "\\" { escaped = true }
                else if quote == "\"" { if ch == "\"" { quote = nil } }
                else if ch == "'" { quote = opensANSI ? "A" : "'" }
                else if ch == "\"" { quote = ch }
                afterDollar = quote == nil && !escaped && ch == "$"
                if plain {
                    switch ch {
                    case "(": if prev == "(" { arith += 1 }
                    case ")": if arith > 0, prev == ")" { arith -= 1 }
                    case "[": if prev == "$" || prev == "_" || prev.isLetter || prev.isNumber { subscripts += 1 }
                    case "]": if subscripts > 0 { subscripts -= 1 }
                    case ";", "&", "|", "\n": letArgs = false; word = ""
                    case " ", "\t": if word == "let" { letArgs = true }; word = ""
                    default: word.append(ch)
                    }
                    prev = ch
                }
                out.append(ch); i = template.index(after: i); pos += 1; continue
            }
            let wasQuoted = quote != nil || escaped || afterDollar || arith > 0 || subscripts > 0 || letArgs
            escaped = false; afterDollar = false; prev = "x"
            let next = template.index(after: i)
            guard next < template.endIndex else {
                if unknown == .literal { out.append(ch); break }   // a trailing `%` (`50%`)
                throw .invalidPlaceholder("%@\(pos + 1)")
            }
            let tok = template[next]
            switch tok {
            case "%": out += "%"
            case _ where wasQuoted && unknown == .literal && "fFsdo".contains(tok): throw .placeholderQuoted("%\(tok)")
            case "f": out += LaunchCommand.shellQuote(try cursorURL("%f").path)
            case "F": out += LaunchCommand.shellQuote(try cursorURL("%F").lastPathComponent)   // a leading `-` stays: the user writes `--`
            case "s":
                let items = c.marked.isEmpty ? [try cursorURL("%s")] : c.marked
                out += items.map { LaunchCommand.shellQuote($0.path) }.joined(separator: " ")
            case "d": out += LaunchCommand.shellQuote(c.folder.path)
            case "o":
                guard let o = c.otherFolder else { throw .noTarget("%o") }
                out += LaunchCommand.shellQuote(o.path)
            default:
                guard unknown == .literal else { throw .invalidPlaceholder("%\(tok)@\(pos + 1)") }
                out.append(ch); i = next; pos += 1; continue   // `%` stays, the next character is read normally
            }
            i = template.index(after: next); pos += 2
        }
        return out
    }

    public static func argv(_ expanded: String) -> [String] { ["/bin/zsh", "-lc", expanded] }

    /// A `.command` script for "Run in Terminal". Folders with control characters are refused, as for the launchers.
    public static func terminalScript(_ expanded: String, cwd: URL) throws(CoreError) -> String {
        let p = cwd.path
        guard !p.isEmpty, !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw CoreError.invalidName(p.debugDescription)
        }
        return "#!/bin/bash\ncd \(LaunchCommand.shellQuote(p)) || exit 1\n\(expanded)\n"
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
