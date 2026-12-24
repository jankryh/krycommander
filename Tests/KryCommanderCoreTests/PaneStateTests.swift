import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct PaneStateTests {
    static func entry(_ n: String) -> Entry {
        let m = FileMark(device: 1, inode: 1, size: 1, modified: tOld)
        return Entry(url: URL(fileURLWithPath: "/p/\(n)"), name: n, kind: .file, size: 1, modified: tOld,
                     isHidden: false, isPackage: false, mark: m)
    }
    /// Default folder `/` has no parent, so these tests see no `..` row.
    func pane(_ names: [String], folder: String = "/") -> PaneState {
        var p = PaneState(folder: URL(fileURLWithPath: folder))
        p.load(names.map(Self.entry)); return p
    }

    @Test("M1-AC-05 toggle, range, select all/none, targets, reload keeps selection by name")
    func selection() {
        var p = pane(["a", "b", "c", "d"])
        #expect(p.targets.map(\.name) == ["a"])                 // cursor when nothing selected
        p.toggleMark(advance: true)                             // marks a, cursor -> b
        #expect(p.selection == ["a"] && p.cursor == 1)
        p.toggleMark(advance: false); p.toggleMark(advance: false)
        #expect(p.selection == ["a"])
        p.deselectAll(); p.move(.home)
        p.extend(.down); p.extend(.down)
        #expect(p.selection == ["a", "b", "c"])
        #expect(p.targets.map(\.name) == ["a", "b", "c"])
        p.load(["b", "c", "z"].map(Self.entry))
        #expect(p.selection == ["b", "c"])
        p.selectAll(); #expect(p.selection.count == 3)
        p.deselectAll(); #expect(p.selection.isEmpty)
    }

    @Test("M1-AC-05 the parent row is never a target: PaneState has no `..` entry at /")
    func noParentRow() {
        var p = pane(["a"]); p.selectAll()
        #expect(!p.targets.contains { $0.name == ".." } && !p.visible.contains { $0.name == ".." })
    }

    @Test("M1-AC-31 `..` row: first below root, cursor starts on it, never marked or targeted, hidden while filtering")
    func parentRow() {
        var p = pane(["b", "a"], folder: "/p")
        #expect(p.visible.map(\.name) == ["..", "a", "b"])
        #expect(p.visible[0].url.path == "/" && p.visible[0].kind == .directory)
        #expect(p.isOnParentRow && p.cursorEntry == nil && p.targets.isEmpty)
        p.toggleMark(advance: true)                          // no mark on `..`, cursor moves to a
        #expect(p.selection.isEmpty && p.cursorEntry?.name == "a")
        p.move(.home); p.extend(.down); p.extend(.down)
        #expect(p.selection == ["a", "b"])
        p.selectAll(); #expect(p.selection == ["a", "b"])
        p.sort = p.sort.toggled(.name)                        // descending: `..` stays first
        #expect(p.visible.first?.name == "..")
        p.filter = "a"; #expect(!p.visible.contains { $0.name == ".." })
        p.filter = ""; #expect(p.visible.first?.name == "..")
    }

    @Test("M1-AC-06 cursor moves clamp; empty list gives nil")
    func cursor() {
        var p = pane(["a", "b", "c", "d", "e"])
        p.move(.up); #expect(p.cursor == 0)
        p.move(.pageDown(3)); #expect(p.cursor == 3)
        p.move(.pageDown(3)); #expect(p.cursor == 4)
        p.move(.pageUp(2)); #expect(p.cursor == 2)
        p.move(.end); #expect(p.cursor == 4)
        p.move(.home); #expect(p.cursor == 0)
        p.load([]); #expect(p.cursor == nil)
        p.move(.down); #expect(p.cursor == nil && p.targets.isEmpty)
    }

    @Test("M1-AC-06 filter change keeps the cursor entry if visible, else first visible")
    func cursorFilter() {
        var p = pane(["apple", "banana", "avocado"])
        p.move(.end)                                   // avocado? sorted: apple, avocado, banana
        let name = p.visible[p.cursor!].name
        p.filter = "a"; #expect(p.visible[p.cursor!].name == name)
        p.filter = "app"; #expect(p.visible[p.cursor!].name == "apple")
        p.filter = "zzz"; #expect(p.cursor == nil)
        p.filter = ""; #expect(p.cursor == 0)
    }

    @Test("M1-AC-07 parent() and enter() reset")
    func parent() {
        var p = pane(["a", "b"], folder: "/p")
        p.move(.down); p.toggleMark(advance: false); p.filter = "a"
        let up = p.parent(); #expect(up?.folder.path == "/" && up?.focus == "p")
        #expect(PaneState(folder: URL(fileURLWithPath: "/")).parent() == nil)
        p.enter(URL(fileURLWithPath: "/p/a"))
        #expect(p.filter.isEmpty && p.selection.isEmpty && p.visible.map(\.name) == [".."] && p.folder.path == "/p/a")
    }
}
