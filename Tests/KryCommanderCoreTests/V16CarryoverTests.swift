import Testing
import Foundation
@testable import KryCommanderCore

/// Source pins for load/sort and automation-log rules that nothing else would notice losing (V16-AC-16, 30).
@Suite struct V16CarryoverTests {
    @Test("V16-AC-30 settle's default prepare runs in Task.detached")
    func settleDetached() throws {
        let url = V15AppSourceTests.dir.deletingLastPathComponent().appendingPathComponent("KryCommanderCore/Pane/ListingSync.swift")
        #expect(try String(contentsOf: url, encoding: .utf8).contains("await Task.detached { i.prepare(e) }.value"))
    }

    @Test("V16-AC-30 a new pane resets its sync to the tab's sort; syncTab saves the sort the user asked for")
    func tabSort() throws {
        let t = try V15AppSourceTests.text("PaneViewController.swift")
        #expect(t.contains("super.init(nibName: nil, bundle: nil); sync.reset(sort: tabs.current.sort)"))
        #expect(t.contains("func syncTab() { tabs.current.sort = sync.want;"))
    }

    @Test("V16-AC-30 toggling an extra column re-sorts through sortTo, not by writing the state")
    func columnToggle() throws {
        let t = try V15AppSourceTests.text("PaneViewController+Columns.swift")
        #expect(t.contains("if tabs.current.sort != sync.want { sortTo(tabs.current.sort) }"))
    }

    @Test("V16-AC-16 the throttle refusal logs on its own line; an accepted request logs exactly once")
    func logOnce() throws {
        let t = try V15AppSourceTests.text("MainWindow+Automation.swift")
        let g = try #require(t.split(separator: "\n").first { $0.contains("automationThrottle.allow") })
        #expect(g.contains("logAutomation(text, .throttled); return"))
        #expect(t.components(separatedBy: "logAutomation(text, .accepted(").count == 2)
    }
}
