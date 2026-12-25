import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14CommandTests {
    @Test("V14-AC-57 (part A) findInFiles and compareFiles are registered with unique slash names and chords; keys exist in en and cs; executors are built only by the queue adapter")
    func commands() throws {
        let f = try #require(CommandRegistry.byID("findInFiles")), c = try #require(CommandRegistry.byID("compareFiles"))
        #expect(f.slash == "grep" && f.shortcut == "⌥⌘F" && c.slash == "diff" && c.shortcut == nil)
        let all = CommandRegistry.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        #expect(all.filter { $0.shortcut == "⌥⌘F" }.count == 1 && all.filter { $0.shortcut == "⇧⌘F" }.map(\.id) == ["search"])
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for k in [f.titleKey, c.titleKey, "menu.findInFiles", "menu.compareFiles", "ctx.compareFiles", "error.invalidPattern", "error.compareTargets"] {
            #expect(en.contains(k) && cs.contains(k), "missing \(k)")
        }
        // Czech and English plural forms exist for every counted noun the new windows use
        for base in ["search.files", "search.matches", "search.skipped", "diff.changes"] {
            for form in ["one", "few", "many"] { #expect(en.contains("\(base).\(form)") && cs.contains("\(base).\(form)"), "\(base).\(form)") }
        }
        // Executors in the app are constructed only by the queue adapter (OperationsController).
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/KryCommander")
        for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) where file.hasSuffix(".swift") && file != "OperationsController.swift" {
            let text = try String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)
            for k in ["Executor(", "ZipExecutor(", "UndoExecutor("] { #expect(!text.contains(k), "\(file) builds \(k)") }
        }
    }
}
