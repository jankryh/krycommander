import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14TreeCursorTests {
    static let tree = ["/r": ["a", "b"], "/r/a": ["a1"], "/r/a/a1": ["deep"], "/r/ab": []]
    static func make() -> TreeState {
        TreeState(root: URL(fileURLWithPath: "/r"), children: { u in
            (tree[u.path] ?? []).map { n in
                Entry(url: u.appendingPathComponent(n), name: n, kind: .directory, size: nil,
                      modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false, mark: .none)
            }
        })
    }

    @Test("V14-AC-48 the cursor stays on its folder after a filter change and refresh, and moves to the nearest visible ancestor when its branch collapses")
    func cursorStays() {
        var t = Self.make()
        t.right(); t.right(); t.right(); t.move(.down)
        #expect(t.cursorRow?.name == "deep")
        t.filter = "deep"; #expect(t.cursorRow?.name == "deep")
        t.filter = ""; t.refresh(); #expect(t.cursorRow?.name == "deep")
        t.move(.up); t.move(.up); #expect(t.cursorRow?.name == "a")
        t.left()                                                          // collapse a
        #expect(t.rows.map(\.name) == ["a", "b"] && t.cursorRow?.name == "a")
    }

    @Test("V14-AC-48 a cursor whose branch is filtered or collapsed away lands on the deepest visible ancestor, not the first row")
    func ancestor() {
        var t = Self.make()
        t.right(); t.right(); t.right(); t.move(.down)                    // cursor deep
        t.filter = "a1"                                                   // deep filtered out, a1 matches
        #expect(t.cursorRow?.name == "a1")
    }

    @Test("V14-AC-48 cursor, cursorRow and move do not scan the rows")
    func noScan() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/KryCommanderCore/Pane/TreeState.swift")
        let text = try String(contentsOf: src, encoding: .utf8)
        #expect(!text.contains("firstIndex"))
    }
}

extension V14TreeCursorTests {
    @Test("V14-AC-48 the ancestor walk climbs more than one level to the nearest visible folder")
    func ancestorTwoLevels() {
        let tree = ["/r": ["ab", "zab"], "/r/zab": ["x1"], "/r/zab/x1": ["deep"], "/r/ab": []]
        var t = TreeState(root: URL(fileURLWithPath: "/r"), children: { u in
            (tree[u.path] ?? []).map { n in
                Entry(url: u.appendingPathComponent(n), name: n, kind: .directory, size: nil,
                      modified: Date(timeIntervalSince1970: 0), isHidden: false, isPackage: false, mark: .none)
            }
        })
        t.move(.down); t.right(); t.right(); t.right(); t.move(.down)    // first row ab is off the path
        #expect(t.cursorRow?.name == "deep")
        t.filter = "ab"                                                   // x1 and deep drop out, ab and zab stay: two levels up, not the first row
        #expect(t.rows.map(\.name) == ["ab", "zab"] && t.cursorRow?.name == "zab")
    }
}
