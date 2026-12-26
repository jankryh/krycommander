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
                  "cmdline.multiline", "cmdline.cdUnsupported", "cmdline.placeholder", "cmdline.notFolder"] {
            #expect(en.contains(k) && cs.contains(k), "\(k)")
        }
        for r in [CommandLineRefusal.multiline, .cdUnsupported] { #expect(en.contains(r.messageKey) && cs.contains(r.messageKey)) }
    }
}
