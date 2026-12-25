import Testing
import Foundation
@testable import KryCommanderCore

/// Gaps found in the 1.3 review and QA, closed before the 1.4 work.
@Suite struct V14CarryoverTests {
    @Test("a case-fold twin row of a folder and a file keeps the real subtree totals on both sides")
    func twinTotals() async throws {
        let t = try TempDir.make(["L/A/x": .file("12"), "L/A/y": .file("345"), "R/a": .file("z")])
        let r = try await FolderCompare.compare(left: t.path("L"), right: t.path("R"), options: CompareOptions(), isPlaceholder: { _ in false })
        #expect(r.rows.count == 1 && r.rows[0].status == .typeConflict)
        #expect(r.rows[0].left?.items == 2 && r.rows[0].left?.size == 5 && r.rows[0].right?.items == 1)
    }

    @Test("SafeExtract resolves the staging root: a staging path reached through a symlink is accepted, links inside are not")
    func stagingThroughSymlink() throws {
        let t = try TempDir.make(["real/s/d/a.txt": .file("A")])
        try FileManager.default.createSymbolicLink(atPath: t.path("link").path, withDestinationPath: t.path("real").path)
        #expect(throws: Never.self) { try SafeExtract.validate(staging: t.path("link/s"), outputs: ["d"]) }
        try FileManager.default.createSymbolicLink(atPath: t.path("real/s/d/esc").path, withDestinationPath: "/")
        #expect(throws: CoreError.self) { try SafeExtract.validate(staging: t.path("link/s"), outputs: []) }
    }

    @Test("the favorites migration keeps a lowercase /volumes entry (the volume folder is /Volumes)")
    func lowercaseVolumes() {
        var p = Places()
        p.add(URL(fileURLWithPath: "/volumes/X", isDirectory: true)); p.add(URL(fileURLWithPath: "/Volumes/Y", isDirectory: true))
        p.dropUntouchedVolumes()
        #expect(p.items.map(\.name) == ["X"])
    }
}

@Suite struct V14PlanDecodeTests {
    @Test("m6: a plan JSON without isBranch decodes as a flat plan; a branch plan round-trips")
    func isBranchOptional() throws {
        let t = try TempDir.make(["a.txt": .file("1"), "d/": .folder])
        let plan = try Planner().copy([t.path("a.txt")], into: t.path("d"), policy: .skip)
        let enc = JSONEncoder(), dec = JSONDecoder()
        var obj = try JSONSerialization.jsonObject(with: enc.encode(plan)) as! [String: Any]
        #expect(obj["isBranch"] as? Bool == false)
        obj.removeValue(forKey: "isBranch")
        let old = try dec.decode(OperationPlan.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.isBranch == false && old.id == plan.id && old.nodes == plan.nodes)
        obj["isBranch"] = true
        #expect(try dec.decode(OperationPlan.self, from: JSONSerialization.data(withJSONObject: obj)).isBranch)
    }
}
