import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct CommandTests {
    @Test("M2-AC-20 ids and slash names are unique; every title key exists in en and cs")
    func registry() throws {
        let all = CommandRegistry.all
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for c in all { #expect(en.contains(c.titleKey) && cs.contains(c.titleKey), "missing \(c.titleKey)") }
    }

    @Test("M2-AC-20 match ranks prefix > word start > substring, diacritics ignored")
    func ranking() {
        let titles = ["copy": "Copy to other pane", "move": "Move to other pane", "trash": "Move to Trash"]
        let t: (CommandSpec) -> String = { titles[$0.id] ?? $0.id }
        let r = CommandRegistry().match("tra", title: t).map(\.id)
        #expect(r.first == "trash")                          // "Trash" word start / slash prefix beats substring hits
        let m = CommandRegistry().match("OTHER", title: t).map(\.id)
        #expect(m.prefix(2) == ["copy", "move"])             // registry order inside one rank
        #expect(CommandRegistry().match("zzzz", title: t).isEmpty)
        let cz = CommandRegistry().match("ŘENAME", title: { _ in "x" }).map(\.id)
        #expect(cz == ["rename"] || cz.first == "rename")
        // prefix beats word start: "move" slash prefix of "move", word start in "Move to Trash"
        let p = CommandRegistry().match("move", title: t).map(\.id)
        #expect(p.firstIndex(of: "move")! < p.firstIndex(of: "trash")!)
        // rank must decide, not registry order: "trash" comes AFTER "copy"/"move" in the table, yet prefix "tr" puts it
        // before "copy" whose title only contains "tr" as a substring ("... pane" has none, so use a custom title)
        let ranked = CommandRegistry().match("zq", title: { $0.id == "trash" ? "Xzqa" : $0.id == "copy" ? "Zqa it" : "zzz" }).map(\.id)
        #expect(ranked.prefix(2) == ["copy", "trash"])      // "Zqa" = prefix (0), "Xzqa" = substring (2), regardless of table order
        let ranked2 = CommandRegistry().match("zq", title: { $0.id == "copy" ? "Xzqa" : $0.id == "trash" ? "Zqa it" : "zzz" }).map(\.id)
        #expect(ranked2.prefix(2) == ["trash", "copy"])     // swap: table order says copy first, rank says trash first
    }

    @Test("M2-AC-20 SlashParser splits command and argument string")
    func slash() {
        #expect(SlashParser.parse("/rename new name.txt") == SlashCommand(name: "rename", argument: "new name.txt"))
        #expect(SlashParser.parse("  /sizes ") == SlashCommand(name: "sizes", argument: ""))
        #expect(SlashParser.parse("rename x") == nil && SlashParser.parse("/") == nil)
    }
}
