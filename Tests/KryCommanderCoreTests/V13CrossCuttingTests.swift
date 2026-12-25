import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V13CrossCuttingTests {
    @Test("V13-AC-72 part A: jobs command is registered with unique id/slash and localized; executors are built only by the queue adapter")
    func commandsAndAdapter() throws {
        let jobs = try #require(CommandRegistry.byID("jobs"))
        #expect(jobs.slash == "jobs" && jobs.shortcut == "⌥⌘J" && CommandRegistry.bySlash("jobs")?.id == "jobs")
        let all = CommandRegistry.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        #expect(en.contains(jobs.titleKey) && cs.contains(jobs.titleKey))
        #expect(Set(en) == Set(cs))

        // grep check from the plan: Executor( / ZipExecutor( / UndoExecutor( only in OperationsController.swift
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/KryCommander")
        var offenders: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: app.path) where name.hasSuffix(".swift") && name != "OperationsController.swift" {
            let text = try String(contentsOf: app.appendingPathComponent(name), encoding: .utf8)
            if text.contains("Executor(") { offenders.append(name) }
        }
        #expect(offenders.isEmpty, "\(offenders)")
    }
}

@Suite struct V13PartBCommandTests {
    @Test("V13-AC-72 part B: multiRename and sync commands are registered with unique ids and slashes and are localized")
    func commands() throws {
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for (id, slash) in [("multiRename", "multirename"), ("sync", "sync")] {
            let c = try #require(CommandRegistry.byID(id))
            #expect(c.slash == slash && CommandRegistry.bySlash(slash)?.id == id && en.contains(c.titleKey) && cs.contains(c.titleKey))
        }
        let all = CommandRegistry.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count && Set(en) == Set(cs))
    }
}
