import Foundation

/// One line of an `sftp -b -` batch. Remote arguments are absolute paths; no `-r`, no `-p`, no `!` (ADR 0009).
public enum SFTPCommand: Sendable, Equatable {
    case ls(String), pwd
    case get(remote: String, local: String), put(local: String, remote: String)
    case rename(String, String), mkdir(String), rm(String), rmdir(String)
}

/// Escaping for sftp's own argument parser: a double-quoted word in which only `\` and `"` are backslash-escaped. Captured
/// against real OpenSSH sftp (10.2 and 10.6): escaping `* ? [ ]` as well makes sftp look for a file with the backslashes in its
/// name, while the plain double-quoted form addresses names with glob characters literally and never touched a glob-matching
/// sibling (probe: `rm`, `get`, `rename` of a missing `b?.txt` next to `bb.txt`). macOS sftp must be re-checked on a Mac.
public enum SFTPBatch {
    /// `"…"`; throws `unaddressableName` for a newline, CR or NUL (the batch is line based) and `invalidRemotePath` unless absolute.
    public static func quote(_ path: String) throws(CoreError) -> String {
        guard path.hasPrefix("/") else { throw .invalidRemotePath(path) }
        var out = "\""
        for u in path.unicodeScalars {
            switch u {
            case "\n", "\r", "\0": throw .unaddressableName(String(path.unicodeScalars.map { $0.value < 0x20 ? "?" : Character($0) }))
            case "\\", "\"": out += "\\" + String(u)
            default: out.unicodeScalars.append(u)
            }
        }
        return out + "\""
    }

    public static func command(_ c: SFTPCommand) throws(CoreError) -> String {
        switch c {
        case .pwd: "pwd"
        case .ls(let p): "ls -lan " + (try quote(p))
        case .get(let r, let l): "get " + (try quote(r)) + " " + (try quote(l))
        case .put(let l, let r): "put " + (try quote(l)) + " " + (try quote(r))
        case .rename(let a, let b): "rename " + (try quote(a)) + " " + (try quote(b))
        case .mkdir(let p): "mkdir " + (try quote(p))
        case .rm(let p): "rm " + (try quote(p))
        case .rmdir(let p): "rmdir " + (try quote(p))
        }
    }

    /// The whole batch (each line ends with `\n`).
    public static func script(_ cs: [SFTPCommand]) throws(CoreError) -> String {
        var s = ""
        for c in cs { s += try command(c) + "\n" }
        return s
    }
}
