import Foundation

public enum RemoteNameSafety: Sendable, Equatable {
    /// Can be addressed in a batch.
    case ok
    /// Contains a backslash (sftp does not escape it, so the listed text may differ from the real name) or is not unique.
    case ambiguous
    /// Has control characters (newline, CR, tab, …): a batch line cannot address it.
    case unaddressable
    /// A FIFO, socket or device: listed, but no plan touches it.
    case special
}

public struct RemoteItem: Sendable, Equatable {
    public var name: String
    public var kind: EntryKind
    public var size: Int64
    public var modified: Date
    public var owner: String, group: String
    public var permissions: UInt16
    public var safety: RemoteNameSafety
    /// The name with control characters written out (`\n`, `\001`), for lists and messages.
    public var display: String { RemoteName.escaped(name) }
}

public enum RemoteName {
    /// Names a server must not send: empty, `.` / `..`, with `/` or NUL.
    public static func isDroppable(_ n: String) -> Bool { n.isEmpty || n == "." || n == ".." || n.contains("/") || n.unicodeScalars.contains("\0") }
    public static func escaped(_ n: String) -> String {
        var s = ""
        for u in n.unicodeScalars {
            switch u {
            case "\n": s += "\\n"
            case "\r": s += "\\r"
            case "\t": s += "\\t"
            default: if u.value < 0x20 || u.value == 0x7F { s += String(format: "\\%03o", u.value) } else { s.unicodeScalars.append(u) }
            }
        }
        return s
    }
    public static func safety(_ n: String) -> RemoteNameSafety {
        if n.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return .unaddressable }
        return n.contains("\\") ? .ambiguous : .ok
    }
}

/// Parses `sftp> ls -lan` output (client-formatted, `LC_ALL=C`). Fails closed: a line that is not an entry and does not
/// follow one is `corruptListing`. ADR 0009.
public enum SFTPListing {
    public struct Result: Sendable, Equatable {
        public var items: [RemoteItem]
        /// Rows dropped because the name is unusable (empty, `/` or NUL inside).
        public var unsafeDropped: Int
    }

    // type, mode, links, uid, gid, size, month, day, time or year, name
    private static let line = try! NSRegularExpression(pattern:
        #"^([-dlpcbsD?])([-rwxsStTlL?]{9})[+@.]?\s+(\d+|\?)\s+(\S+)\s+(\S+)\s+(\d+)\s+(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\s+(\d{1,2})\s+(\d{2}:\d{2}|\d{4})\s(.*)$"#)

    /// `directory`: the folder that was listed. OpenSSH 9+ prints every name with the listed path in front
    /// (`/srv/data/a.txt`, captured against a real sftp-server); older clients print the bare name. Both are accepted.
    public static func parse(_ text: String, referenceYear: Int, today: Date? = nil, timeZone: TimeZone = .current,
                             directory: RemotePath? = nil) throws(CoreError) -> Result {
        let prefix = directory.map { $0.isRoot ? "/" : $0.path + "/" }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        var rows: [(item: RemoteItem, glued: Bool, special: Bool)] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = String(rawLine)
            if l.hasPrefix("sftp> ") { continue }
            if l.isEmpty { if rows.isEmpty || !rows[rows.count - 1].glued { continue } }   // blank lines between entries; inside a glued name they stay
            let ns = l as NSString
            if let m = line.firstMatch(in: l, range: NSRange(location: 0, length: ns.length)) {
                func g(_ i: Int) -> String { ns.substring(with: m.range(at: i)) }
                guard let size = Int64(g(6)),
                      let date = TarListing.date(month: g(7), day: g(8), timeOrYear: g(9), ref: referenceYear, today: today, cal: cal) else { throw .corruptListing(l) }
                let special = !["-", "d", "l"].contains(g(1))   // devices, FIFOs, sockets: shown, never transferred
                let kind: EntryKind = g(1) == "d" ? .directory : g(1) == "l" ? .symlink : .file
                rows.append((RemoteItem(name: g(10), kind: kind, size: size, modified: date, owner: g(4), group: g(5),
                                        permissions: permissions(g(2)), safety: .ok), false, special))
            } else {
                // Not an entry: it continues the previous name (a raw newline in the name).
                guard !rows.isEmpty else { throw .corruptListing(l) }
                rows[rows.count - 1].item.name += "\n" + l
                rows[rows.count - 1].glued = true
            }
        }
        var items: [RemoteItem] = [], dropped = 0
        for var r in rows {
            r.item.name = decode(r.item.name)
            if let prefix, r.item.name.hasPrefix(prefix) { r.item.name.removeFirst(prefix.count) }   // after decoding: sftp escapes the folder part too
            if r.item.name == "." || r.item.name == ".." { continue }
            if RemoteName.isDroppable(r.item.name) { dropped += 1; continue }
            r.item.safety = r.special ? .special : r.glued ? .unaddressable : RemoteName.safety(r.item.name)
            items.append(r.item)
        }
        // A forged "entry" inside a newline name could shadow a real one: a name that appears twice is not addressable.
        var seen: [String: Int] = [:]
        for i in items { seen[i.name, default: 0] += 1 }
        for k in items.indices where seen[items[k].name]! > 1 && items[k].safety == .ok { items[k].safety = .ambiguous }
        return Result(items: items, unsafeDropped: dropped)
    }

    /// `\ooo` (three octal digits) becomes that byte; everything else, a lone `\` included, stays as is.
    /// Bytes that are not UTF-8 are replaced.
    static func decode(_ s: String) -> String {
        guard s.contains("\\") else { return s }
        let u = Array(s.utf8)
        var bytes: [UInt8] = [], i = 0
        func octal(_ k: Int) -> Int? { k < u.count && (0x30...0x37).contains(u[k]) ? Int(u[k]) - 0x30 : nil }
        while i < u.count {
            if u[i] == 0x5C, let a = octal(i + 1), let b = octal(i + 2), let c = octal(i + 3), a * 64 + b * 8 + c < 256 {
                bytes.append(UInt8(a * 64 + b * 8 + c)); i += 4; continue
            }
            bytes.append(u[i]); i += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func permissions(_ s: String) -> UInt16 {
        var v: UInt16 = 0
        for (k, c) in s.enumerated() where c == "r" || c == "w" || c == "x" || (k == 8 && c == "t") || (k % 3 == 2 && c == "s") {
            v |= UInt16(1) << UInt16(8 - k)
        }
        return v
    }
}
