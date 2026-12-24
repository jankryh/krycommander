import Foundation

public enum CommandVia: String, Sendable, Codable, CaseIterable { case shortcut, menu, palette, mouse }

/// Typed usage events (X-AC-01). There is deliberately no free-form payload: file names and file
/// contents cannot be logged. The one text field is the AI prompt (recording it can be turned off).
public enum UsageEvent: Sendable, Equatable {
    case appStart
    case command(id: String, via: CommandVia)
    case unhandledKey(String)           // e.g. "⌘J"
    case error(key: String)             // localization key of a CoreError
    case aiPrompt(String)

    var record: UsageRecord {
        switch self {
        case .appStart: UsageRecord(k: "start")
        case .command(let id, let via): UsageRecord(k: "cmd", cmd: id, via: via.rawValue)
        case .unhandledKey(let key): UsageRecord(k: "key", key: key)
        case .error(let key): UsageRecord(k: "err", err: key)
        case .aiPrompt(let p): UsageRecord(k: "ai", prompt: p)
        }
    }
}

/// One JSONL line. Field names are stable (read back by `UsageReport`).
public struct UsageRecord: Codable, Sendable, Equatable {
    public var t: String = ""
    public var k: String
    public var cmd: String?, via: String?, key: String?, err: String?, prompt: String?
}

/// Daily JSONL writer (X-AC-01): `YYYY-MM-DD.jsonl` per local day, 90-day retention, 20 MB/day cap.
public actor UsageLogWriter {
    public static let retentionDays = 90
    public static let dayCap = 20 * 1024 * 1024

    public nonisolated let directory: URL
    private let clock: any Clock
    private let timeZone: TimeZone
    private let cap: Int
    public var enabled: Bool
    public var recordPrompts: Bool
    private var capped: Set<String> = []

    public init(directory: URL, clock: any Clock = SystemClock(), timeZone: TimeZone = .current,
                enabled: Bool = true, recordPrompts: Bool = true, cap: Int = UsageLogWriter.dayCap) {
        self.directory = directory; self.clock = clock; self.timeZone = timeZone
        self.enabled = enabled; self.recordPrompts = recordPrompts; self.cap = cap
    }

    public func configure(enabled: Bool, recordPrompts: Bool) { self.enabled = enabled; self.recordPrompts = recordPrompts }

    private func dayName(_ d: Date) -> String {
        var c = Calendar(identifier: .gregorian); c.timeZone = timeZone
        let p = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }

    public func log(_ event: UsageEvent) {
        guard enabled else { return }
        if case .aiPrompt = event, !recordPrompts { return }
        append(event.record)
    }

    private func append(_ rec: UsageRecord) {
        let now = clock.now(), day = dayName(now)
        var r = rec
        r.t = ISO8601DateFormatter().string(from: now)
        guard !capped.contains(day), let line = Self.line(r) else { return }
        let file = directory.appendingPathComponent("\(day).jsonl")
        let fm = FileManager()
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)   // prompts live here: owner only
        let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        var data = line
        if size + data.count > cap {
            capped.insert(day)
            // `capped` is memory only: after a restart the marker may already be on disk (X-AC-01: one line).
            if Self.tailHasMarker(file) { return }
            data = Self.line(UsageRecord(t: r.t, k: "cap_reached")) ?? Data()
        }
        if !fm.fileExists(atPath: file.path) { _ = fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)   // a file from an older build may be 0644
        guard let h = try? FileHandle(forWritingTo: file) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd(); try? h.write(contentsOf: data)
    }

    private static func tailHasMarker(_ file: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? h.close() }
        guard let end = try? h.seekToEnd() else { return false }
        try? h.seek(toOffset: end > 256 ? end - 256 : 0)
        let tail = (try? h.readToEnd()) ?? Data()
        return String(decoding: tail, as: UTF8.self).contains("\"k\":\"cap_reached\"")
    }

    private static func line(_ r: UsageRecord) -> Data? {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        guard let d = try? e.encode(r) else { return nil }
        return d + Data("\n".utf8)
    }

    /// Deletes day files older than the retention window. Call at start.
    @discardableResult
    public func prune() -> [String] {
        let fm = FileManager()
        let cutoff = dayName(clock.now().addingTimeInterval(-Double(Self.retentionDays) * 86_400))
        let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter { Self.isDayFile($0) && String($0.dropLast(6)) < cutoff }
        for n in names { unlink(directory.appendingPathComponent(n).path) }
        return names.sorted()
    }

    /// Settings → Delete usage data. Removes only day files.
    public func deleteAll() {
        let fm = FileManager()
        for n in ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []) where Self.isDayFile(n) {
            unlink(directory.appendingPathComponent(n).path)
        }
        capped = []
    }

    static func isDayFile(_ n: String) -> Bool {
        n.count == 16 && n.hasSuffix(".jsonl") && n.prefix(10).enumerated().allSatisfy { i, c in i == 4 || i == 7 ? c == "-" : c.isNumber }
    }
}
