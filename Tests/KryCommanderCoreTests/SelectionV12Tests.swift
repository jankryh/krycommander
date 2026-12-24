import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct SelectionV12Tests {
    static func entry(_ n: String, _ k: EntryKind = .file) -> Entry {
        Entry(url: URL(fileURLWithPath: "/p/\(n)"), name: n, kind: k, size: 1, modified: tOld,
              isHidden: false, isPackage: false, mark: FileMark(device: 1, inode: 1, size: 1, modified: tOld))
    }
    /// Folder `/p` has a parent, so row 0 is `..`; rows 1… are the names in name order.
    func pane(_ names: [String], dirs: [String] = []) -> PaneState {
        var p = PaneState(folder: URL(fileURLWithPath: "/p"))
        p.load(names.map { Self.entry($0) } + dirs.map { Self.entry($0, .directory) }); return p
    }
    func names(_ p: PaneState) -> [String] { p.visible.map(\.name) }

    @Test("V12-AC-17 click moves the cursor, keeps marks, sets the anchor; none on ..")
    func click() {
        var p = pane(["a", "b", "c", "d"]); p.toggleMark(row: 1)
        p.click(row: 3)
        #expect(p.cursor == 3 && p.selection == ["a"])
        p.markRange(toRow: 4); #expect(p.selection == ["a", "c", "d"])   // anchor was c
        p.click(row: 0); #expect(p.cursor == 0 && p.selection == ["a", "c", "d"])
        p.markRange(toRow: 2)                                            // anchor kept at c (click on .. sets none)
        #expect(p.selection == ["a", "b", "c", "d"])
        var q = pane(["a", "b", "c", "d"]); q.click(row: 3); q.click(row: 0)
        q.markRange(toRow: 4); #expect(q.selection == ["c", "d"])        // an anchor on .. would mark a, b too
    }

    @Test("V12-AC-19 Shift+click pivots on the anchor, not on the cursor")
    func rangePivot() {
        var p = pane(["a", "b", "c", "d", "e"])
        p.click(row: 3); p.move(.up); p.move(.up)           // anchor c, cursor a
        p.markRange(toRow: 5); #expect(p.selection == ["c", "d", "e"])
        p.markRange(toRow: 1); #expect(p.selection == ["a", "b", "c", "d", "e"] && p.cursor == 1)
    }

    @Test("V12-AC-21 select-by-pattern skips symlinks to folders, marks symlinks to files")
    func selectSkipsFolderLinks() throws {
        let t = try TempDir.make(["dir/": .folder, "f.txt": .file("x"), "lf.txt": .symlink("f.txt"), "ld.txt": .symlink("dir")])
        var p = PaneState(folder: t.url)
        p.load(try DirectoryLister().list(t.url, showHidden: false))
        p.markMatching("*.txt", select: true)
        #expect(p.selection == ["f.txt", "lf.txt"])
    }

    @Test("V12-AC-18 Cmd+click toggles, sets cursor and anchor; .. only moves the cursor")
    func toggle() {
        var p = pane(["a", "b"])
        p.toggleMark(row: 2); #expect(p.selection == ["b"] && p.cursor == 2)
        p.toggleMark(row: 2); #expect(p.selection.isEmpty)
        p.toggleMark(row: 0); #expect(p.selection.isEmpty && p.cursor == 0)
        p.toggleMark(row: 99); #expect(p.cursor == 0)
    }

    @Test("V12-AC-19 Shift+click marks anchor..row inclusive, keeps other marks, pivots on the anchor, never marks ..")
    func range() {
        var p = pane(["a", "b", "c", "d", "e"])
        p.toggleMark(row: 5)                                // e marked, anchor e
        p.click(row: 2)                                     // anchor b
        p.markRange(toRow: 4); #expect(p.selection == ["b", "c", "d", "e"])
        p.markRange(toRow: 0); #expect(!p.selection.contains(".."))
        #expect(p.selection == ["a", "b", "c", "d", "e"] && p.cursor == 0)   // range b…row 0 covers a, skips ..
        var q = pane(["a", "b", "c"]); q.move(.down); q.move(.down)    // cursor row 2, no anchor
        q.markRange(toRow: 3); #expect(q.selection == ["b", "c"] && q.cursor == 3)
    }

    @Test("V12-AC-19 an anchor that was filtered away falls back to the cursor")
    func filteredAnchor() {
        var p = pane(["a1", "b1", "a2"])
        p.click(row: 2)                                     // anchor b1
        p.filter = "a"                                      // rows: a1, a2
        p.click(row: 0); p.markRange(toRow: 1)
        #expect(p.selection == ["a1", "a2"])
    }

    @Test("V12-AC-06 contextTargets: unmarked row → only it; marked row → all marked; .. or bad row → []")
    func contextTargets() {
        var p = pane(["a", "b", "c"]); p.toggleMark(row: 1); p.toggleMark(row: 2)
        #expect(p.contextTargets(row: 3).map(\.name) == ["c"] && p.selection == ["a", "b"] && p.cursor == 3)
        #expect(p.contextTargets(row: 2).map(\.name) == ["a", "b"] && p.cursor == 2)
        #expect(p.contextTargets(row: 0).isEmpty && p.contextTargets(row: 42).isEmpty && p.contextTargets(row: -1).isEmpty)
    }

    @Test("V12-AC-21 Glob.anyOf: lists, *.* matches names without extension, case-insensitive, bad → nil")
    func glob() {
        let m = Glob.anyOf("*.jpg; *.PNG")!
        #expect(m("a.JPG") && m("b.png") && !m("c.gif"))
        let all = Glob.anyOf("*.*")!
        #expect(all("README") && all("a.b") && all(".hidden"))
        #expect(Glob.anyOf("") == nil && Glob.anyOf(" ; ") == nil)
        #expect(Glob.matcher("*.txt")!("A.TXT") && !Glob.matcher("*.txt")!("d/a.txt"))
    }

    @Test("V12-AC-22 select marks matching files only; deselect also folders; visible rows only; empty = no change")
    func markMatching() {
        var p = pane(["a.txt", "b.TXT", "c.md"], dirs: ["d.txt"])
        p.markMatching("*.txt", select: true)
        #expect(p.selection == ["a.txt", "b.TXT"])
        p.toggleMark(row: p.visible.firstIndex { $0.name == "d.txt" }!)
        #expect(p.selection.contains("d.txt"))
        p.markMatching("*.txt", select: false); #expect(p.selection.isEmpty)
        p.markMatching("", select: true); p.markMatching(";", select: true); #expect(p.selection.isEmpty)
        p.markMatching("*", select: true); #expect(!p.selection.contains("..") && !p.selection.contains("d.txt") && p.selection.count == 3)
        p.deselectAll(); p.filter = "a"; p.markMatching("*.*", select: true); #expect(p.selection == ["a.txt"])
    }

    @Test("V12-AC-23 invertMarks flips visible files only; folders and .. untouched")
    func invert() {
        var p = pane(["a", "b", "c"], dirs: ["d"])
        p.toggleMark(row: p.visible.firstIndex { $0.name == "a" }!); p.toggleMark(row: p.visible.firstIndex { $0.name == "d" }!)
        p.invertMarks()
        #expect(p.selection == ["b", "c", "d"])
        p.invertMarks(); #expect(p.selection == ["a", "d"])
    }

    @Test("V12-AC-24 defaultSelectPattern")
    func defaultPattern() {
        var p = pane(["photo.JPG", "README"], dirs: ["dir.d"])
        p.focus("photo.JPG"); #expect(p.defaultSelectPattern == "*.JPG")
        p.focus("README"); #expect(p.defaultSelectPattern == "*.*")
        p.focus("dir.d"); #expect(p.defaultSelectPattern == "*.*")
        p.focus(".."); #expect(p.defaultSelectPattern == "*.*")
        #expect(PaneState(folder: URL(fileURLWithPath: "/")).defaultSelectPattern == "*.*")
    }
}
