import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15PartCCommandTests {
    @Test("V15-AC-43 splitFile (/split), joinFiles (/join), colorSettings (/colors): unique ids and slash names, no default chord, strings in en and cs; none is whitelisted")
    func commands() throws {
        let all = CommandRegistry.all
        for (id, slash) in [("splitFile", "split"), ("joinFiles", "join"), ("colorSettings", "colors")] {
            let c = try #require(all.first { $0.id == id })
            #expect(c.slash == slash && c.shortcut == nil && CommandRegistry.bySlash(slash)?.id == id)
            #expect(!AutomationWhitelist.commands.contains(id))
        }
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        var keys = ["cmd.splitFile", "cmd.joinFiles", "cmd.colorSettings", "menu.splitFile", "menu.joinFiles", "settings.colors", "split.title", "split.size", "split.custom",
                    "split.destination", "split.summary", "split.conflict", "split.badSize", "split.job", "join.title", "join.summary", "join.sums", "join.noSums", "join.job",
                    "join.verified", "join.mismatch", "join.notVerified", "colors.title", "colors.hint", "colors.pattern", "colors.files", "colors.folders", "colors.both",
                    "colors.add", "colors.remove", "colors.up", "colors.down", "automation.busy"]
        keys += SplitPreset.allCases.map(\.localizationKey)
        keys += ["one", "few", "many"].map { "split.parts." + $0 }
        for k in keys { #expect(en.contains(k) && cs.contains(k), "\(k)") }
    }

    @Test("V15-AC-43 app sources: executors are built only by the queue adapter; no shell outside the user command runner")
    func appSources() throws {
        let dir = V15AppSourceTests.dir
        var shell: [String] = []   // files that name a shell
        for f in try FileManager.default.contentsOfDirectory(atPath: dir.path) where f.hasSuffix(".swift") {
            let t = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8)
            if t.contains("\"/bin/sh\"") || t.contains("\"/bin/zsh\"") { shell.append(f) }
        }
        #expect(!shell.contains("MainWindow+Split.swift") && !shell.contains("MainWindow+Automation.swift") && !shell.contains("ColorRulesSettings.swift"))
        for f in ["MainWindow+Split.swift", "ColorRulesSettings.swift", "MainWindow+Automation.swift"] {
            let t = try V15AppSourceTests.text(f)
            #expect(!t.contains("Executor(") && !t.contains("FileSplit.run") && !t.contains("FileJoin.run"), "\(f) must go through the queue adapter")
        }
        #expect(try V15AppSourceTests.text("OperationsController.swift").contains(".split(plan") && V15AppSourceTests.text("OperationsController.swift").contains(".join(plan"))
    }
}
