import Testing
import Foundation
@testable import KryCommanderCore

/// The AppKit glue cannot be built here, so these read the sources (pattern of V15AppSourceTests).
@Suite struct V16CommandLineSourceTests {
    @Test("V16-AC-08 the command line reuses the user-command runner and expander: no own spawn, shell or quoting")
    func reuse() throws {
        let t = try V15AppSourceTests.text("MainWindow+CommandLine.swift")
        #expect(t.contains("UserCommand.expand(") && t.contains("unknown: .literal") && t.contains("ops.run(userCommand:"))
        #expect(t.contains("CommandLineParser.parse("))
        for banned in ["posix_spawn", "Process(", "/bin/sh", "shellQuote", "NSTask"] { #expect(!t.contains(banned), "\(banned)") }
        let bar = try V15AppSourceTests.text("CommandLineBar.swift")
        for banned in ["posix_spawn", "Process(", "CommandLineParser", "UserCommand"] { #expect(!bar.contains(banned), "bar: \(banned)") }
    }

    @Test("V16-AC-08 validateMenuItem consults the command-line focus for the item-acting selectors; ⌘⌫ is forwarded as a text edit")
    func menuGuard() throws {
        let v = try V15AppSourceTests.text("MainWindow+SFTP.swift")
        #expect(v.contains("commandLineFocused, Self.itemActing.contains(a)"))
        let t = try V15AppSourceTests.text("MainWindow+CommandLine.swift")
        for sel in ["trashTargets", "copyToOther", "moveToOther", "rename", "open", "openWith", "quickLook", "copyPB", "paste", "pasteMove",
                    "selectAll", "deselectAll", "undoLast"] {
            #expect(t.contains("MainWindowController.\(sel)"), "\(sel)")
        }
        #expect(try V15AppSourceTests.text("MainWindowController.swift").contains("commandLineVeto(sel)"))
        #expect(t.contains("editor.deleteToBeginningOfParagraph"))
    }

    @Test("V16-AC-27 MainWindowController.swift does not grow; new files stay under 600 lines")
    func sizes() throws {
        func lines(_ f: String) throws -> Int { try V15AppSourceTests.text(f).split(separator: "\n", omittingEmptySubsequences: false).count - 1 }
        #expect(try lines("MainWindowController.swift") <= 630)
        for f in ["CommandLineBar.swift", "MainWindow+CommandLine.swift"] { #expect(try lines(f) <= 600) }
    }
}
