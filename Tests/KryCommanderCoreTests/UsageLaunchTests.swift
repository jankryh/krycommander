import Testing
import Foundation
@testable import KryCommanderCore

final class FakeClock: Clock, @unchecked Sendable {      // test double, single-threaded use
    var date: Date
    init(_ d: Date) { date = d }
    func now() -> Date { date }
}

@Suite struct UsageTests {
    let utc = TimeZone(identifier: "UTC")!
    func day(_ s: String) -> Date { ISO8601DateFormatter().date(from: s + "T12:00:00Z")! }
    func lines(_ dir: TempDir, _ f: String) throws -> [String] {
        try String(contentsOf: dir.url.appendingPathComponent(f), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @Test("X-AC-01 one file per local day with stable field names")
    func writes() async throws {
        let dir = try TempDir(); let c = FakeClock(day("2026-12-23"))
        let w = UsageLogWriter(directory: dir.url, clock: c, timeZone: utc)
        await w.log(.command(id: "copy", via: .shortcut))
        c.date = day("2026-12-24")
        await w.log(.unhandledKey("⌘J"))
        #expect(try FileManager().contentsOfDirectory(atPath: dir.url.path).sorted() == ["2026-12-23.jsonl", "2026-12-24.jsonl"])
        let l = try lines(dir, "2026-12-23.jsonl")
        #expect(l.count == 1 && l[0].contains("\"cmd\":\"copy\"") && l[0].contains("\"k\":\"cmd\"")
                && l[0].contains("\"via\":\"shortcut\"") && l[0].contains("\"t\":\"2026-12-23T12:00:00Z\""))
    }

    @Test("X-AC-01 local day, not UTC day")
    func localDay() async throws {
        let dir = try TempDir()
        let c = FakeClock(ISO8601DateFormatter().date(from: "2026-12-23T23:30:00Z")!)
        let w = UsageLogWriter(directory: dir.url, clock: c, timeZone: TimeZone(identifier: "Europe/Prague")!)
        await w.log(.appStart)
        #expect(try FileManager().contentsOfDirectory(atPath: dir.url.path) == ["2026-12-24.jsonl"])
    }

    @Test("X-AC-01 retention deletes day files older than 90 days, only day files")
    func retention() async throws {
        let dir = try TempDir(); let c = FakeClock(day("2026-12-23"))
        for n in ["2026-09-24.jsonl", "2026-09-25.jsonl", "2026-01-01.jsonl", "notes.txt", "2026-01-01.jsonl.bak"] {
            try Data("{}\n".utf8).write(to: dir.url.appendingPathComponent(n))
        }
        let w = UsageLogWriter(directory: dir.url, clock: c, timeZone: utc)
        #expect(await w.prune() == ["2026-01-01.jsonl"])                 // the cutoff day 2026-09-24 itself is kept
        let left = try FileManager().contentsOfDirectory(atPath: dir.url.path).sorted()
        #expect(left == ["2026-01-01.jsonl.bak", "2026-09-24.jsonl", "2026-09-25.jsonl", "notes.txt"])
    }

    @Test("X-AC-01 day cap writes one cap_reached line and then stops")
    func cap() async throws {
        let dir = try TempDir(); let c = FakeClock(day("2026-12-23"))
        let w = UsageLogWriter(directory: dir.url, clock: c, timeZone: utc, cap: 300)
        for _ in 0..<20 { await w.log(.command(id: "copy", via: .menu)) }
        let l = try lines(dir, "2026-12-23.jsonl")
        #expect(l.filter { $0.contains("cap_reached") }.count == 1 && l.last!.contains("cap_reached"))
        #expect(l.count < 20)
        let w2 = UsageLogWriter(directory: dir.url, clock: c, timeZone: utc, cap: 300)   // "app restart"
        for _ in 0..<5 { await w2.log(.command(id: "copy", via: .menu)) }
        #expect(try lines(dir, "2026-12-23.jsonl").filter { $0.contains("cap_reached") }.count == 1)
        c.date = day("2026-12-24"); await w.log(.appStart)
        #expect(try lines(dir, "2026-12-24.jsonl").count == 1)             // next day writes again
    }

    @Test("X-AC-01 disabled writes nothing; prompts follow their own switch")
    func switches() async throws {
        let dir = try TempDir(); let c = FakeClock(day("2026-12-23"))
        let w = UsageLogWriter(directory: dir.url, clock: c, timeZone: utc, enabled: false)
        await w.log(.appStart)
        #expect(((try? FileManager().contentsOfDirectory(atPath: dir.url.path)) ?? []).isEmpty)
        await w.configure(enabled: true, recordPrompts: true)
        await w.log(.aiPrompt("find invoices"))
        #expect(try lines(dir, "2026-12-23.jsonl")[0].contains("\"prompt\":\"find invoices\""))
        await w.configure(enabled: true, recordPrompts: false)
        await w.log(.aiPrompt("secret plan"))
        await w.log(.appStart)
        let ls = try lines(dir, "2026-12-23.jsonl"), all = ls.joined()
        #expect(!all.contains("secret plan") && ls.count == 2)
        await w.deleteAll()
        #expect(((try? FileManager().contentsOfDirectory(atPath: dir.url.path)) ?? ["x"]).isEmpty)
    }

    @Test("X-AC-01 default AI prompt recording is on")
    func defaultOn() async throws {
        let dir = try TempDir()
        let w = UsageLogWriter(directory: dir.url, clock: FakeClock(day("2026-12-23")), timeZone: utc)
        #expect(await w.recordPrompts)
        await w.log(.aiPrompt("p"))
        #expect(try lines(dir, "2026-12-23.jsonl").count == 1)
    }

    @Test("X-AC-02 report counts by via, mouse-with-shortcut, keys, errors; malformed skipped")
    func report() throws {
        let dir = try TempDir()
        let f = """
        {"k":"cmd","cmd":"copy","t":"x","via":"shortcut"}
        {"k":"cmd","cmd":"copy","t":"x","via":"mouse"}
        {"k":"cmd","cmd":"copy","t":"x","via":"mouse"}
        {"k":"cmd","cmd":"hidden","t":"x","via":"palette"}
        {"k":"cmd","cmd":"about","t":"x","via":"mouse"}
        {"k":"key","key":"⌘J","t":"x"}
        {"k":"key","key":"⌘J","t":"x"}
        {"k":"err","err":"error.notFound","t":"x"}
        not json
        {"k":"cmd","t":"x"}

        """
        try Data(f.utf8).write(to: dir.url.appendingPathComponent("2026-12-23.jsonl"))
        let md = UsageReport.render(directory: dir.url)
        #expect(md.contains("| copy | 1 | 0 | 0 | 2 | 3 |"))
        #expect(md.contains("| hidden | 0 | 0 | 1 | 0 | 1 |"))
        #expect(md.contains("| copy | ⇧⌘C | 2 |"))
        let mouseSection = md.components(separatedBy: "## Used by mouse").last!.components(separatedBy: "## Unhandled").first!
        #expect(!mouseSection.contains("about"))                           // no shortcut → not listed
        #expect(md.contains("| ⌘J | 2 |") && md.contains("| error.notFound | 1 |"))
        #expect(md.contains("malformed lines skipped: 2"))
    }
}

@Suite struct LaunchTests {
    @Test("X-AC-04 script cds with POSIX quoting and execs the tool")
    func script() throws {
        let s = try LaunchCommand.terminalScript(tool: .claude, folder: URL(fileURLWithPath: "/tmp/a b/it's $HOME `x` \"q\""))
        #expect(s == "#!/bin/bash\ncd '/tmp/a b/it'\\''s $HOME `x` \"q\"' || exit 1\nexec claude\n")
        #expect(try LaunchCommand.terminalScript(tool: .codex, folder: URL(fileURLWithPath: "/tmp")).hasSuffix("exec codex\n"))
    }

    @Test("X-AC-04 newline and other control characters in the folder are refused")
    func refuse() {
        for p in ["/tmp/a\nb", "/tmp/a\rb", "/tmp/a\u{7}b", "/tmp/a\u{7F}b"] {
            #expect(throws: CoreError.self) { try LaunchCommand.terminalScript(tool: .codex, folder: URL(fileURLWithPath: p)) }
        }
    }

    @Test("X-AC-04 shell actually runs the script and lands in the folder")
    func real() throws {
        let dir = try TempDir(); let nasty = dir.url.appendingPathComponent("a b'c$d`e")
        try FileManager().createDirectory(at: nasty, withIntermediateDirectories: true)
        let body = try LaunchCommand.terminalScript(tool: .claude, folder: nasty).replacingOccurrences(of: "exec claude", with: "pwd -P")
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", body]
        let out = Pipe(); p.standardOutput = out; try p.run(); p.waitUntilExit()
        let got = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .newlines)
        // realpath: macOS /var -> /private/var; resolvingSymlinksInPath strips /private instead
        #expect(got == (realpath(nasty.path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? ""))
    }
}
