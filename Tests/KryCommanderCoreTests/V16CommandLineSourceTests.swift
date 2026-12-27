import Testing
import Foundation
@testable import KryCommanderCore

/// The AppKit glue cannot be built here, so these read the sources (pattern of V15AppSourceTests).
@Suite struct V16CommandLineSourceTests {
    @Test("V16-AC-08 the command line runs through the user-command runner without expansion: no own spawn, shell or quoting")
    func reuse() throws {
        let t = try V15AppSourceTests.text("MainWindow+CommandLine.swift")
        #expect(t.contains("CommandLineParser.argv(") && t.contains("ops.run(userCommand:"))
        #expect(!t.contains("expand"), "no expansion on the command line")
        #expect(t.contains("CommandLineParser.parse("))
        for banned in ["posix_spawn", "Process(", "/bin/sh", "shellQuote", "NSTask"] { #expect(!t.contains(banned), "\(banned)") }
        let bar = try V15AppSourceTests.text("CommandLineBar.swift")
        for banned in ["posix_spawn", "Process(", "CommandLineParser", "UserCommand"] { #expect(!bar.contains(banned), "bar: \(banned)") }
    }

    @Test("V16-AC-27 palette dispatch reaches focusCommandLine and toggleCommandLine")
    func paletteDispatch() throws {
        let t = try V15AppSourceTests.text("MainWindow+UserCommands.swift")
        #expect(t.contains("case \"commandLine\": focusCommandLine()"))
        #expect(t.contains("case \"toggleCommandLine\": toggleCommandLine()"))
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
        #expect(try V15AppSourceTests.text("MainWindowController.swift").contains("commandLineVeto(sel, from: sender)"))
        #expect(t.contains("!(sender is NSButton)"))   // action-bar clicks act on the files even while the field has focus
        #expect(try V15AppSourceTests.text("main.swift").contains("Self.veto?(action, sender)"))
        #expect(t.contains("editor.deleteToBeginningOfParagraph"))
    }

    @Test("V16-AC-09 the prompt follows tab changes, ZIP and SFTP navigation of the active pane")
    func promptFollows() throws {
        let w = try V15AppSourceTests.text("MainWindowController.swift")
        #expect(w.contains("p.onTabsChanged = { [weak self] in self?.persist(); self?.updateCommandLinePrompt() }"))
        // every folder change that skips onNavigate fires onTabsChanged: tab switch, remote go, ZIP enter, mode change
        #expect(try V15AppSourceTests.text("PaneViewController.swift").contains("updateTabBar(); onTabsChanged?()"))
        #expect(try V15AppSourceTests.text("ZipPane.swift").contains("reload(focus: name); onTabsChanged?()"))
        #expect(try V15AppSourceTests.text("SFTPPane.swift").contains("reloadRemote(focus: name); onTabsChanged?()"))
        #expect(try V15AppSourceTests.text("ZipPane.swift").contains("reloadZip(); onTabsChanged?()"))
    }

    @Test("V16-AC-27 MainWindowController.swift does not grow; new files stay under 600 lines")
    func sizes() throws {
        func lines(_ f: String) throws -> Int { try V15AppSourceTests.text(f).split(separator: "\n", omittingEmptySubsequences: false).count - 1 }
        #expect(try lines("MainWindowController.swift") <= 630)
        for f in ["CommandLineBar.swift", "MainWindow+CommandLine.swift"] { #expect(try lines(f) <= 600) }
    }
}
