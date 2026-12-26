import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V15PartBCommandTests {
    @Test("V15-AC-43 findDuplicates (/dupes) and gitColumn (/git): unique ids and slash names, no default chord, titles, menu and part B keys in en and cs")
    func commands() throws {
        let all = CommandRegistry.all
        for (id, slash) in [("findDuplicates", "dupes"), ("gitColumn", "git")] {
            let c = try #require(all.first { $0.id == id })
            #expect(c.slash == slash && c.shortcut == nil && CommandRegistry.bySlash(slash)?.id == id)
        }
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let chords = all.compactMap(\.shortcut)
        #expect(Set(chords).count == chords.count)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        var keys = ["cmd.findDuplicates", "cmd.gitColumn", "menu.findDuplicates", "menu.gitColumn", "col.git", "git.timedOut", "search.duplicates",
                    "dupes.title", "dupes.back", "dupes.sameName", "dupes.scan", "dupes.cancel", "dupes.markNewest", "dupes.markOldest", "dupes.clear",
                    "dupes.trash", "dupes.group", "dupes.hint", "dupes.running", "dupes.status", "dupes.limit", "error.corruptStatus", "error.wouldDeleteAllCopies"]
        keys += GitFileState.allCases.map(\.localizationKey)
        keys += ["one", "few", "many"].map { "dupes.groups." + $0 }
        for k in keys { #expect(en.contains(k) && cs.contains(k), "\(k)") }
    }

    @Test("V15-AC-43 the Git column setting defaults to on, survives a round trip and an old workspace file without it")
    func workspace() throws {
        var s = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        #expect(s.gitColumn)
        s.gitColumn = false
        let back = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(s))
        #expect(!back.gitColumn)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json.removeValue(forKey: "gitColumn")
        #expect(try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: json)).gitColumn)
    }

    @Test("V15-AC-43 app sources: git only through Core's argv (no shell, never /usr/bin/git), duplicate deletion only through the planner")
    func boundaries() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/KryCommander")
        let git = try String(contentsOf: root.appendingPathComponent("GitBadges.swift"), encoding: .utf8)
        #expect(!git.contains("/usr/bin/git") && !git.contains("/bin/sh") && !git.contains("/bin/zsh"))
        let pane = try String(contentsOf: root.appendingPathComponent("PaneViewController.swift"), encoding: .utf8)
        #expect(git.contains("invalidate(folder:") && pane.contains("self?.folderChanged()"), "the folder watcher marks the folder stale before the reload")
        let dupes = try String(contentsOf: root.appendingPathComponent("DuplicatesView.swift"), encoding: .utf8)
        #expect(dupes.contains("trashPlan(marked:") && dupes.contains("markAllBut(") && !dupes.contains("Executor(") && !dupes.contains("removeItem") && !dupes.contains("trashItem"))
    }
}
