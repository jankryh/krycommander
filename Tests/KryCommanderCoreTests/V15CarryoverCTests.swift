import Testing
import Foundation
@testable import KryCommanderCore

/// Review carry-overs from part B, closed before the part C work.
@Suite struct V15CarryoverCTests {
    @Test("runner timeout kills the whole process group: a wrapper's sleep ends too")
    func groupKill() async throws {
        let marker = "kc-grp-\(UUID().uuidString.prefix(8))"
        let spec = LaunchSpec(executable: "/bin/sh", arguments: ["-c", "sleep 30 # \(marker)\nwait"], environment: [:])
        let start = Date()
        let r = try await ProcessSSHRunner().run(spec, timeout: 1)
        #expect(r.timedOut && Date().timeIntervalSince(start) < 3.5)
        try await Task.sleep(nanoseconds: 300_000_000)
        let ps = Process(); ps.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep"); ps.arguments = ["-f", marker]
        let pipe = Pipe(); ps.standardOutput = pipe; try ps.run(); ps.waitUntilExit()
        #expect(ps.terminationStatus == 1, "no orphaned sleep may remain")
    }

    @Test("m3 trashPlan refuses when every kept member has vanished since the scan")
    func keptMemberGone() throws {
        let t = try TempDir.make(["a": .file("same"), "b": .file("same")])
        let g = try V15DuplicateTests.scan(t).groups
        _ = try g.trashPlan(marked: [t.path("b")], planner: Planner())
        #expect(throws: CoreError.wouldDeleteAllCopies("a")) {
            _ = try g.trashPlan(marked: [t.path("b")], planner: Planner(), exists: { $0 != t.path("a") })
        }
    }

    @Test("m6 entries with a '..' segment are skipped")
    func dotdot() throws {
        let s = try GitStatus.parse(["? ../x/y", "? ok/z"].joined(separator: "\0") + "\0")
        #expect(s.states(in: "") == ["ok": .untracked])
    }
}
