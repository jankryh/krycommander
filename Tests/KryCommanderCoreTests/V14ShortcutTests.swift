import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V14ShortcutTests {
    @Test("V14-AC-18 KeyChord parses, normalises, round-trips and rejects garbage")
    func chords() throws {
        for (text, shown) in [("⌥⌘F", "⌥⌘F"), ("⇧⌘.", "⇧⌘."), ("⌘⌫", "⌘⌫"), ("F4", "F4"), ("⌃⌘1", "⌃⌘1"), ("⌘⌥F", "⌥⌘F"), ("⌘⇧⌃⌥X", "⌃⌥⇧⌘X")] {
            #expect(try #require(KeyChord.parse(text)).description == shown, "\(text)")
        }
        #expect(KeyChord.parse("^⌘T") == KeyChord.parse("⌃⌘T"))
        #expect(KeyChord.parse("⇧⌘r") == KeyChord.parse("⇧⌘R"))
        for bad in ["", "⌘", "⌘⌥", "F13", "F0", "AB", "⌘ ⌘A", "⌘\n", "⌘F1x"] { #expect(KeyChord.parse(bad) == nil, "\(bad.debugDescription)") }
        let c = try #require(KeyChord.parse("⌥⌘F"))
        let data = try JSONEncoder().encode([c])
        #expect(String(decoding: data, as: UTF8.self) == "[\"⌥⌘F\"]")
        #expect(try JSONDecoder().decode([KeyChord].self, from: data) == [c])
        #expect(throws: (any Error).self) { try JSONDecoder().decode([KeyChord].self, from: Data("[\"zz\"]".utf8)) }
    }

    @Test("V14-AC-19 ShortcutMap: default, override, none, inverse, reset; default chords are unique")
    func map() throws {
        var m = ShortcutMap()
        #expect(m.chord(for: "findInFiles")?.description == "⌥⌘F" && m.command(for: KeyChord.parse("⌥⌘F")!) == "findInFiles")
        m.assign(KeyChord.parse("⌥⌘G")!, to: "findInFiles")
        #expect(m.chord(for: "findInFiles")?.description == "⌥⌘G" && m.command(for: KeyChord.parse("⌥⌘F")!) == nil)
        m.clear("findInFiles")
        #expect(m.chord(for: "findInFiles") == nil && m.overrides["findInFiles"] == "")
        m.reset("findInFiles"); #expect(m.chord(for: "findInFiles")?.description == "⌥⌘F" && m.overrides.isEmpty)
        m.clear("copy"); m.assign(KeyChord.parse("⌥⌘G")!, to: "move"); m.resetAll(); #expect(m.overrides.isEmpty)
        let chords = CommandRegistry.all.compactMap { c in c.shortcut.map { (c.id, $0) } }
        #expect(chords.allSatisfy { KeyChord.parse($0.1)?.description == $0.1 || $0.1 == "^⌘T" }, "every default chord parses")
        let dup = Dictionary(grouping: chords.map { (KeyChord.parse($0.1)!.description, $0.0) }, by: \.0).filter { $0.value.count > 1 }
        #expect(dup.isEmpty, "duplicate default chords: \(dup)")
        #expect(chords.allSatisfy { ShortcutMap.reserved.contains(KeyChord.parse($0.1)!.description) == false }, "no default is a system chord")
    }

    @Test("V14-AC-20 validate: ok, conflict (incl. user commands), reserved, needs modifier; replacing unbinds the other")
    func validation() throws {
        var m = ShortcutMap()
        func chord(_ s: String) -> KeyChord { KeyChord.parse(s)! }
        #expect(m.validate(chord("⌥⌘B"), for: "copy") == .ok)
        #expect(m.validate(chord("⇧⌘M"), for: "copy") == .conflict("move"))
        #expect(m.validate(chord("⇧⌘M"), for: "move") == .ok, "its own chord is not a conflict")
        for r in ["⌘Q", "⌘H", "⌥⌘H", "⌘M", "⌘⇥", "⌘Space", "⌃Space", "⌘`", "⇧⌘3", "⇧⌘4", "⇧⌘5", "⌥⌘D", "⌥⌘⎋", "⌃←", "⌃→", "⌃↑", "⌃↓"] {
            #expect(m.validate(chord(r), for: "copy") == .reserved, "\(r)")
        }
        for p in ["A", "5", "Space", "⇥", "↩", "⎋", "←", "⌫", "⇧A", "⌥A"] { #expect(m.validate(chord(p), for: "copy") == .needsModifier, "\(p)") }
        #expect(m.validate(chord("F5"), for: "copy") == .ok && m.validate(chord("F12"), for: "copy") == .ok)
        #expect(m.assign(chord("⇧⌘M"), to: "copy") == .conflict("move") && m.overrides.isEmpty, "refused without replacing")
        #expect(m.assign(chord("⇧⌘M"), to: "copy", replacing: true) == .ok)
        #expect(m.chord(for: "copy")?.description == "⇧⌘M" && m.chord(for: "move") == nil)
        let u = UserCommand(name: "x", template: "ls")
        var m2 = ShortcutMap(registry: CommandRegistry(user: [u]).commands)
        #expect(m2.assign(chord("⇧⌘C"), to: u.commandID) == .conflict("copy"))
        #expect(m2.assign(chord("⌥⌘B"), to: u.commandID) == .ok && m2.command(for: chord("⌥⌘B")) == u.commandID)
        #expect(ShortcutMap.reserved.allSatisfy { KeyChord.parse($0) != nil })
    }

    @Test("V14-AC-21 WorkspaceState: shortcuts and user commands round-trip; a 1.3 file decodes empty; unknown ids and garbage are dropped")
    func persistence() throws {
        let home = URL(fileURLWithPath: "/tmp/h")
        var s = WorkspaceState(home: home)
        let u = UserCommand(name: "List", template: "ls -la %s")
        s.userCommands = [u]; s.shortcuts = ["copy": "⌥⌘G", u.commandID: "⌥⌘B", "move": ""]
        let back = try JSONDecoder().decode(WorkspaceState.self, from: try s.encoded())
        #expect(back.userCommands == [u] && back.shortcuts == s.shortcuts)
        // 1.3 file: neither key present
        var obj = try #require(JSONSerialization.jsonObject(with: try s.encoded()) as? [String: Any])
        obj["shortcuts"] = nil; obj["userCommands"] = nil
        let old = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.shortcuts.isEmpty && old.userCommands.isEmpty)
        // bad data: unknown id, unparsable chord, wrong type, one broken user command
        obj["shortcuts"] = ["copy": "⌥⌘G", "nope": "⌥⌘B", "move": "garbage", "trash": ""]
        obj["userCommands"] = [["id": "not-a-uuid"], ["id": u.id.uuidString, "name": "List", "template": "ls", "runInTerminal": false]]
        let tol = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(tol.shortcuts == ["copy": "⌥⌘G", "trash": ""] && tol.userCommands.map(\.name) == ["List"])
        obj["shortcuts"] = 42; obj["userCommands"] = "x"
        let worst = try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(worst.shortcuts.isEmpty && worst.userCommands.isEmpty)
        // deleting a user command drops its binding
        s.removeUserCommand(id: u.id)
        #expect(s.userCommands.isEmpty && s.shortcuts[u.commandID] == nil && s.shortcuts["copy"] == "⌥⌘G")
    }

    @Test("V14-AC-57 (part B) menu commands are registered with unique ids, slashes and chords; keys exist in en and cs")
    func registry() throws {
        let all = CommandRegistry.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for id in ["shortcutsSettings", "settings", "save", "selectAll", "palette", "nextTab", "prevTab", "sortSize", "parent", "enterPackage"] {
            let c = try #require(CommandRegistry.byID(id))
            #expect(en.contains(c.titleKey) && cs.contains(c.titleKey), "\(c.titleKey)")
        }
        #expect(CommandRegistry.byID("shortcutsSettings")?.slash == "shortcuts")
    }

    @Test("V14-AC-57 (part C) branchView, checksum and verifyChecksum are registered with their slash names and chords; keys and summary strings exist in en and cs")
    func partC() throws {
        let want = ["branchView": ("branch", "⌘B"), "checksum": ("checksum", nil), "verifyChecksum": ("verify", nil)] as [String: (String, String?)]
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for (id, (slash, chord)) in want {
            let c = try #require(CommandRegistry.byID(id))
            #expect(c.slash == slash && c.shortcut == chord && en.contains(c.titleKey) && cs.contains(c.titleKey))
            #expect(en.contains("menu." + id) && cs.contains("menu." + id))
        }
        for base in ["pass", "fail", "missing", "notDownloaded", "unsafe", "malformed"] {
            for f in ["one", "few", "many"] { #expect(en.contains("checksum.sum.\(base).\(f)") && cs.contains("checksum.sum.\(base).\(f)")) }
        }
        #expect(ShortcutMap().command(for: KeyChord.parse("⌘B")!) == "branchView")
    }

    @Test("V14-AC-57 (part B) every default chord parses and is unique; Open and Open with are rebindable registry commands")
    func defaultChords() throws {
        let chords = CommandRegistry.all.compactMap { c in c.shortcut.map { (c.id, KeyChord.parse($0)) } }
        for (id, c) in chords { #expect(c != nil, "\(id)") }
        #expect(Set(chords.compactMap { $0.1 }).count == chords.count)
        let m = ShortcutMap()
        #expect(m.chord(for: "open")?.description == "↩" && m.chord(for: "openWith")?.description == "⇧↩")
    }
}
