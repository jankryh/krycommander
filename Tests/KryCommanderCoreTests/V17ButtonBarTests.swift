import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V17ButtonBarTests {
    private func item(_ n: Int, _ a: ButtonBarAction = .command("refresh")) -> ButtonBarItem {
        ButtonBarItem(id: UUID(uuidString: String(format: "10000000-0000-0000-0000-%012d", n))!, symbol: "star", label: "b\(n)", action: a)
    }
    private func ids(_ b: ButtonBar) -> [String] { b.items.map(\.label) }

    @Test("V17-AC-01 round trip; a 1.6 workspace (no buttonBar key) decodes unchanged with the default bar")
    func ac01() throws {
        var b = ButtonBar.defaults; b.visible = false
        b.add(item(1, .open(path: "/Applications/Preview.app", kind: .app)))
        #expect(try JSONDecoder().decode(ButtonBar.self, from: JSONEncoder().encode(b)) == b)

        var s = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        s.mode = .light; s.railVisible = false; s.commandLineVisible = false; s.shortcuts = [:]
        s.userCommands = [UserCommand(name: "Make", template: "make")]
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json.removeValue(forKey: "buttonBar")
        let old = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: json))
        var want = s; want.buttonBar = .defaults
        #expect(old == want)
        #expect(old.buttonBar.visible && old.buttonBar.items.count == 5 && old.buttonBar.items.allSatisfy { $0.label.isEmpty })
        #expect(old.buttonBar.items.map(\.action) == ["refresh", "sync", "sizes", "openTerminal", "search"].map { .command($0) })
    }

    @Test("V17-AC-02 lossy items, sanitized, 40 cap; a broken bar never drops other workspace keys")
    func ac02() throws {
        let json = #"{"visible": true, "items": [{"nope": 1}, 7, {"id": "10000000-0000-0000-0000-000000000001", "symbol": "star", "label": "ok", "action": {"command": {"_0": "refresh"}}}, {"id": "10000000-0000-0000-0000-000000000002", "symbol": "doc", "label": "rel", "action": {"open": {"path": "relative/x", "kind": "file"}}}]}"#
        let b = try JSONDecoder().decode(ButtonBar.self, from: Data(json.utf8))
        #expect(ids(b) == ["ok"])

        var long = item(1); long.label = "  " + String(repeating: "x", count: 40) + "  "; long.symbol = String(repeating: "a", count: 90)
        let s = try #require(ButtonBar.sanitized(long))
        #expect(s.label.count == 24 && s.symbol.count == 64)
        var empty = item(1); empty.symbol = "  "
        #expect(ButtonBar.sanitized(empty)?.symbol == "questionmark.square")
        var uni = item(1); uni.symbol = "arrow.é清"
        #expect(ButtonBar.sanitized(uni)?.symbol == "arrow.")
        #expect(ButtonBar.sanitized(item(1, .open(path: "rel", kind: .file))) == nil)
        #expect(ButtonBar.sanitized(item(1, .open(path: " /ok ", kind: .file)))?.action == .open(path: "/ok", kind: .file))

        let many = (0..<60).map { #"{"id": "\#(UUID().uuidString)", "symbol": "star", "label": "i\#($0)", "action": {"command": {"_0": "refresh"}}}"# }.joined(separator: ",")
        let big = try JSONDecoder().decode(ButtonBar.self, from: Data(#"{"items": [\#(many)]}"#.utf8))
        #expect(big.items.count == 40 && big.items.first?.label == "i0")

        // workspace: a corrupt bar (wrong type) falls back to the default bar, every other key survives
        var w = WorkspaceState(home: URL(fileURLWithPath: "/h")); w.mode = .light; w.railVisible = false
        for bad in [#""garbage""#, "42", #"{"items": "x", "visible": []}"#] {
            var o = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(w)) as? [String: Any])
            o["buttonBar"] = try JSONSerialization.jsonObject(with: Data(bad.utf8), options: .fragmentsAllowed)
            let d = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: o))
            #expect(d.mode == .light && !d.railVisible && d.left == w.left, "\(bad)")
            #expect(d.buttonBar.items.count == 5 || d.buttonBar == ButtonBar(items: ButtonBar.defaults.items, visible: true), "\(bad)")
        }
    }

    @Test("V17-AC-03 add, remove, move (same as Array.move), update")
    func ac03() {
        var b = ButtonBar(items: (1...5).map { item($0) })
        b.add(item(9)); #expect(ids(b).last == "b9")
        b.add(item(8), at: 0); #expect(ids(b).first == "b8")
        b.add(item(7), at: 99); #expect(ids(b).last == "b7")
        b.remove(id: item(8).id); #expect(!ids(b).contains("b8"))
        b.remove(id: UUID()); #expect(b.items.count == 7)

        var full = ButtonBar(items: (0..<40).map { item($0 + 100) }); full.add(item(1)); #expect(full.items.count == 40)

        let base = ButtonBar(items: (1...6).map { item($0) })
        for (from, to) in [(IndexSet(integer: 0), 6), (IndexSet(integer: 5), 0), (IndexSet([1, 2]), 5), (IndexSet([4, 5]), 1), (IndexSet(integer: 2), 3), (IndexSet([0, 3]), 6)] {
            var b = base; b.move(fromOffsets: from, toOffset: to)
            // reference (SwiftUI onMove): the moved block lands just before the item that was at `to`, or at the end
            var a: [ButtonBarItem] = []
            for (i, x) in base.items.enumerated() {
                if i == to { a += from.map { base.items[$0] } }
                if !from.contains(i) { a.append(x) }
            }
            if to >= base.items.count { a += from.map { base.items[$0] } }
            #expect(b.items == a, "\(Array(from)) → \(to)")
        }

        var u = item(3); u.label = "new"
        b.update(u); #expect(b.items.contains { $0.id == u.id && $0.label == "new" })
        let before = b; var ghost = item(77); ghost.label = "ghost"; b.update(ghost); #expect(b == before)
    }

    @Test("V17-AC-04 dropped URLs map to app, file and folder buttons; a non-file URL maps to nothing")
    func ac04() throws {
        let app = try #require(ButtonBar.item(forDropped: URL(fileURLWithPath: "/Applications/Preview.app"), kind: .app))
        #expect(app.symbol == "app" && app.label == "Preview" && app.action == .open(path: "/Applications/Preview.app", kind: .app))
        let f = try #require(ButtonBar.item(forDropped: URL(fileURLWithPath: "/tmp/a b.txt"), kind: .file))
        #expect(f.symbol == "doc" && f.label == "a b.txt" && f.action == .open(path: "/tmp/a b.txt", kind: .file))
        let d = try #require(ButtonBar.item(forDropped: URL(fileURLWithPath: "/tmp/Docs"), kind: .folder))
        #expect(d.symbol == "folder" && d.label == "Docs" && d.action == .open(path: "/tmp/Docs", kind: .folder))
        #expect(ButtonBar.item(forDropped: URL(string: "https://example.com/x")!, kind: .file) == nil)
    }

    @Test("V17-AC-05 deleting a user command removes its buttons; the defaults only name real commands")
    func ac05() throws {
        let u = UserCommand(name: "Make", template: "make"), v = UserCommand(name: "Other", template: "ls")
        var w = WorkspaceState(home: URL(fileURLWithPath: "/h"))
        w.userCommands = [u, v]
        w.buttonBar = ButtonBar(items: [item(1, .command(u.commandID)), item(2, .command(v.commandID)), item(3, .command("refresh")),
                                        item(4, .open(path: "/tmp", kind: .folder))])
        w.removeUserCommand(id: u.id)
        #expect(ids(w.buttonBar) == ["b2", "b3", "b4"])
        let known = Set(CommandRegistry.all.map(\.id))
        for i in ButtonBar.defaults.items { if case .command(let c) = i.action { #expect(known.contains(c), "\(c)") } }
    }

    @Test("V17-AC-06 open targets: app gets the pane targets (local pane only), file its path, folder nothing")
    func ac06() {
        let t = [URL(fileURLWithPath: "/p/a"), URL(fileURLWithPath: "/p/b")]
        #expect(ButtonBar.openURLs(.app, path: "/Applications/X.app", targets: t, paneIsLocal: true) == t)
        #expect(ButtonBar.openURLs(.app, path: "/Applications/X.app", targets: t, paneIsLocal: false).isEmpty)
        #expect(ButtonBar.openURLs(.app, path: "/Applications/X.app", targets: [], paneIsLocal: true).isEmpty)
        #expect(ButtonBar.openURLs(.file, path: "/p/f.txt", targets: t, paneIsLocal: true) == [URL(fileURLWithPath: "/p/f.txt")])
        #expect(ButtonBar.openURLs(.folder, path: "/p", targets: t, paneIsLocal: true).isEmpty)
    }

    @Test("V17-AC-06 canary names stay one URL each: no shell text, nothing split, nothing evaluated")
    func canaries() {
        let names = ["$(touch x)", "a'b\"c", "-rf", "line\nbreak", "`id`", "a;b", "sp ace"]
        let t = names.map { URL(fileURLWithPath: "/p").appendingPathComponent($0) }
        let out = ButtonBar.openURLs(.app, path: "/Applications/X.app", targets: t, paneIsLocal: true)
        #expect(out == t && out.map { $0.lastPathComponent } == names)
        #expect(ButtonBar.openURLs(.file, path: "/p/$(touch x)", targets: t, paneIsLocal: true).first?.path == "/p/$(touch x)")
    }

    @Test("V17-AC-07 toggleButtonBar: /buttonbar, no chord, not automatable, unique, localized")
    func ac07() throws {
        let all = CommandRegistry.all
        let c = try #require(all.first { $0.id == "toggleButtonBar" })
        #expect(c.slash == "buttonbar" && c.shortcut == nil && !AutomationWhitelist.commands.contains("toggleButtonBar"))
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for k in ["cmd.toggleButtonBar", "menu.toggleButtonBar", "settings.toolbar", "toolbar.title", "toolbar.add", "toolbar.remove", "toolbar.symbol",
                  "toolbar.symbolCustom", "toolbar.label", "toolbar.action", "toolbar.choose", "toolbar.kind.app", "toolbar.kind.file", "toolbar.kind.folder",
                  "bar.edit", "bar.remove", "bar.unknown"] {
            #expect(en.contains(k) && cs.contains(k), "\(k)")
        }
    }
}
