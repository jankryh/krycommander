import Testing
import Foundation
@testable import KryCommanderCore

@Suite struct V16CommandLineRegistryTests {
    @Test("V16-AC-07 commandLine (/cmdline, ⌥⌘K) and toggleCommandLine (/cmdbar): unique, bindable, not automatable, localized")
    func registry() throws {
        let all = CommandRegistry.all
        let cl = try #require(all.first { $0.id == "commandLine" }), tg = try #require(all.first { $0.id == "toggleCommandLine" })
        #expect(cl.slash == "cmdline" && cl.shortcut == "⌥⌘K" && tg.slash == "cmdbar" && tg.shortcut == nil)
        #expect(Set(all.map(\.id)).count == all.count && Set(all.map(\.slash)).count == all.count)
        let chords = all.compactMap(\.shortcut)
        #expect(Set(chords).count == chords.count)
        #expect(ShortcutMap().validate(try #require(KeyChord.parse("⌥⌘K")), for: "commandLine") == .ok)
        #expect(!AutomationWhitelist.commands.contains("commandLine") && !AutomationWhitelist.commands.contains("toggleCommandLine"))
        let en = try LocalizationTests.keys("en"), cs = try LocalizationTests.keys("cs")
        for k in ["cmd.commandLine", "cmd.toggleCommandLine", "menu.commandLine", "menu.toggleCommandLine", "error.commandLineNotLocal",
                  "cmdline.multiline", "cmdline.cdUnsupported", "cmdline.placeholder", "cmd.insertName", "menu.insertName"] {
            #expect(en.contains(k) && cs.contains(k), "\(k)")
        }
        for r in [CommandLineRefusal.multiline, .cdUnsupported] { #expect(en.contains(r.messageKey) && cs.contains(r.messageKey)) }
    }

    @Test("V16 owner request: ⌘↩ inserts the cursor name; plain names stay bare, others are single-quoted; caret and spacing")
    func insertName() throws {
        let ins = try #require(CommandRegistry.all.first { $0.id == "insertName" })
        #expect(ins.slash == "insertname" && ins.shortcut == "⌘↩" && !AutomationWhitelist.commands.contains("insertName"))
        #expect(CommandLineParser.insertion(name: "report.pdf") == "report.pdf ")
        #expect(CommandLineParser.insertion(name: "žluťoučký-kůň_2.txt") == "žluťoučký-kůň_2.txt ")
        #expect(CommandLineParser.insertion(name: "a b.txt") == "'a b.txt' ")
        #expect(CommandLineParser.insertion(name: "it's $HOME;`x`") == #"'it'\''s $HOME;`x`' "#)
        #expect(CommandLineParser.insertion(name: "*.jpg") == "'*.jpg' " && CommandLineParser.insertion(name: "") == "'' ")
        #expect(CommandLineParser.insert("a.txt ", into: "", selection: 0..<0) == ("a.txt ", 6))
        #expect(CommandLineParser.insert("a.txt ", into: "ls", selection: 2..<2) == ("ls a.txt ", 9))
        #expect(CommandLineParser.insert("a.txt ", into: "ls -l ", selection: 6..<6) == ("ls -l a.txt ", 12))
        #expect(CommandLineParser.insert("b ", into: "cp X y", selection: 3..<4) == ("cp b  y", 5))
        #expect(CommandLineParser.insert("b ", into: "ab", selection: 9..<12) == ("ab b ", 5))
    }
}
