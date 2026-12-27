import Testing
import Foundation
@testable import KryCommanderCore

/// Synthetic fixtures for the large-folder checks (no committed blobs).
enum PerfFixture {
    /// Mixed case, Czech diacritics, numbers (`file 2` / `file 10`), 10 % folders.
    static func entries(_ n: Int) -> [Entry] {
        let words = ["file", "File", "čaj", "Čaj", "caj", "a-b", "a b", "Zebra", "žába", "report", "Report", "img"]
        let exts = ["txt", "jpg", "pdf", "md", "swift", ""]
        let base = URL(fileURLWithPath: "/perf")
        var out: [Entry] = []
        out.reserveCapacity(n)
        for i in 0..<n {
            let w = words[i % words.count]
            let isDir = i % 10 == 0
            let ext = exts[(i / 7) % exts.count]
            let name = "\(w) \((i * 7919) % n)" + (isDir || ext.isEmpty ? "" : ".\(ext)")
            out.append(Entry(url: base.appendingPathComponent(name), name: name, kind: isDir ? .directory : .file, size: isDir ? nil : Int64((i * 31) % 100_000),
                             modified: Date(timeIntervalSince1970: 1_700_000_000 + Double((i * 104_729) % 1_000_000)), isHidden: false, isPackage: false,
                             mark: FileMark(device: 1, inode: UInt64(i + 1), size: 1, modified: Date(timeIntervalSince1970: 0))))
        }
        return out
    }

    /// Best of `runs`, in milliseconds.
    static func best(_ runs: Int = 3, _ body: () throws -> Void) rethrows -> Double {
        var b = Double.infinity
        for _ in 0..<runs {
            let t = ContinuousClock().measure { try? body() }
            b = min(b, Double(t.components.seconds) * 1000 + Double(t.components.attoseconds) / 1e15)
        }
        return b
    }
}

/// `KC_PERF=1 swift test --filter PerfBaselineTests`: prints the table of the plan (operation, n, ms). Skipped in CI.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["KC_PERF"] == "1")) struct PerfBaselineTests {
    @Test("perf baseline P1-P6")
    func table() throws {
        var rows: [(String, Int, Double)] = []
        func row(_ op: String, _ n: Int, _ ms: Double) { rows.append((op, n, ms)); print(String(format: "PERF %-34@ n=%-7d %10.1f ms", op as NSString, n, ms)) }
        let e = PerfFixture.entries(100_000)
        var p = PaneState(folder: URL(fileURLWithPath: "/perf"))
        // P1/P2 time a fresh, unsorted `prepare` (what a load or a sort-key change does off the main thread), never a toggle of a sorted list.
        var rng = SystemRandomNumberGenerator()
        let shuffled = e.shuffled(using: &rng)
        for k in [SortKey.name, .date, .size, .ext] {
            let spec = SortSpec(key: k)
            row("P1 prepare \(k.rawValue) 100k fresh", e.count, PerfFixture.best { _ = PaneState.prepare(e, sort: spec) })
            row("P2 prepare \(k.rawValue) 100k shuffled", e.count, PerfFixture.best { _ = PaneState.prepare(shuffled, sort: spec) })
        }
        let presorted = PaneState.prepare(e, sort: SortSpec(key: .name)).entries
        row("P2 prepare name 100k presorted", e.count, PerfFixture.best { _ = PaneState.prepare(presorted, sort: SortSpec(key: .name)) })
        row("P1 load(prepared) 100k", e.count, PerfFixture.best { p.load(PaneState.prepare(e, sort: p.sort)) })
        let prepared = PaneState.prepare(e, sort: p.sort)
        row("P1 load(prepared) only", e.count, PerfFixture.best { p.load(prepared) })
        row("P2 prepare name 10k", 10_000, PerfFixture.best { _ = PaneState.prepare(Array(e.prefix(10_000)), sort: SortSpec(key: .name)) })
        row("P2 prepare name 40k", 40_000, PerfFixture.best { _ = PaneState.prepare(Array(e.prefix(40_000)), sort: SortSpec(key: .name)) })
        p.load(prepared)
        var typed = ["f", "fi", "fil", "file 1", "file 12"]
        row("P3 filter keystroke (avg of 5)", e.count, PerfFixture.best { for f in typed { p.filter = f }; p.filter = "" } / 6)
        typed = []
        row("P4 cursor 20000 moves", e.count, PerfFixture.best { for _ in 0..<10_000 { p.move(.down) }; for _ in 0..<10_000 { p.move(.up) } })
        let ids = p.visible.prefix(1000).map(\.id)
        row("P4 focus x1000", e.count, PerfFixture.best { for i in ids { p.focus(i) } })
        // P6: branch walk
        let t = try TempDir.make()
        for d in 0..<1_000 {
            var dir = t.url
            for lvl in 0..<(d % 8) { dir = dir.appendingPathComponent("l\(lvl)_\(d % 13)") }
            dir = dir.appendingPathComponent("d\(d)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for f in 0..<10 { FileManager.default.createFile(atPath: dir.appendingPathComponent("f\(f).txt").path, contents: nil) }
        }
        var res: BranchResult?
        row("P6 branch walk 10k files/1k folders", 10_000, try PerfFixture.best { res = try BranchListing.list(root: t.url, showHidden: true) })
        row("P6 branch load (sort)", res?.entries.count ?? 0, PerfFixture.best { var q = PaneState(folder: t.url); q.load(res?.entries ?? []) })
        // thumbnails (core side)
        var tr = ThumbnailRequests()
        let g = GridLayout(width: 1200, cell: 120, spacing: 8, count: 100_000)
        row("P5 thumbnails update 100k/60 visible", 100_000, PerfFixture.best { tr = ThumbnailRequests(); _ = tr.update(visible: g.visibleRange(offset: 5_000_000, viewportHeight: 800), eligible: { _ in true }) })
        _ = rows
    }
}
