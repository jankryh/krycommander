import Foundation

/// Markdown usage report from the day files (X-AC-02). Malformed lines are skipped and counted.
public enum UsageReport {
    public static func render(directory: URL, shortcuts: [String: String] = Dictionary(uniqueKeysWithValues: CommandRegistry.all.compactMap { c in c.shortcut.map { (c.id, $0) } })) -> String {
        let fm = FileManager()
        let files = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter(UsageLogWriter.isDayFile).sorted()
        var byCmd: [String: [String: Int]] = [:], keys: [String: Int] = [:], errs: [String: Int] = [:]
        var bad = 0, events = 0, prompts = 0
        let dec = JSONDecoder()
        for f in files {
            guard let text = try? String(contentsOf: directory.appendingPathComponent(f), encoding: .utf8) else { continue }
            for l in text.split(separator: "\n", omittingEmptySubsequences: true) {
                guard let r = try? dec.decode(UsageRecord.self, from: Data(l.utf8)) else { bad += 1; continue }
                events += 1
                switch r.k {
                case "cmd": if let c = r.cmd, let v = r.via { byCmd[c, default: [:]][v, default: 0] += 1 } else { bad += 1; events -= 1 }
                case "key": keys[r.key ?? "?", default: 0] += 1
                case "err": errs[r.err ?? "?", default: 0] += 1
                case "ai": prompts += 1
                default: break
                }
            }
        }
        func table(_ d: [String: Int]) -> String {
            d.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "| \($0.key) | \($0.value) |" }.joined(separator: "\n")
        }
        var md = "# KryCommander usage report\n\n"
        md += "Days: \(files.count) · events: \(events) · AI prompts: \(prompts) · malformed lines skipped: \(bad)\n\n"
        md += "## Commands by how they were started\n\n| command | " + CommandVia.allCases.map(\.rawValue).joined(separator: " | ") + " | total |\n|---|---|---|---|---|---|\n"
        for (c, v) in byCmd.sorted(by: { ($0.value.values.reduce(0, +), $1.key) > ($1.value.values.reduce(0, +), $0.key) }) {
            md += "| \(c) | " + CommandVia.allCases.map { String(v[$0.rawValue] ?? 0) }.joined(separator: " | ") + " | \(v.values.reduce(0, +)) |\n"
        }
        md += "\n## Used by mouse although a shortcut exists\n\n| command | shortcut | mouse uses |\n|---|---|---|\n"
        for (c, v) in byCmd.sorted(by: { $0.key < $1.key }) {
            if let m = v["mouse"], m > 0, let s = shortcuts[c] { md += "| \(c) | \(s) | \(m) |\n" }
        }
        md += "\n## Unhandled keys\n\n| key | count |\n|---|---|\n\(table(keys))\n"
        md += "\n## Errors\n\n| error | count |\n|---|---|\n\(table(errs))\n"
        return md
    }
}
