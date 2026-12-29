import Testing
import Foundation
@testable import KryCommanderCore

/// The AppKit glue cannot be built here, so these read the sources (V17-AC-08).
@Suite struct V17BarSourceTests {
    static let files = ["ButtonBarView.swift", "MainWindow+ButtonBar.swift", "ToolbarSettings.swift"]

    @Test("V17-AC-08 bar files: size budget, no shell, no system accent")
    func ac08() throws {
        for f in Self.files {
            let t = try V15AppSourceTests.text(f)
            #expect(t.split(separator: "\n", omittingEmptySubsequences: false).count <= 300, "\(f) is over 300 lines")
            for banned in ["/bin/zsh", "sh -c", "Process(", "controlAccentColor", "systemBlue"] { #expect(!t.contains(banned), "\(f) contains \(banned)") }
        }
        let v = try V15AppSourceTests.text("ButtonBarView.swift")
        #expect(v.contains("refusesFirstResponder = true") && v.contains("setAccessibilityLabel") && v.contains("Theme.accent"))
        let m = try V15AppSourceTests.text("MainWindow+ButtonBar.swift")
        #expect(m.contains("run(command:") && m.contains("via: .mouse"))
        // the launcher hands URLs to the system, and the existence check stays off main
        #expect(m.contains("NSWorkspace.shared.open(targets, withApplicationAt:") && m.contains("Task.detached"))
        #expect(!m.contains("userCommand:"), "bar buttons must reach user commands through run(command:), not the runner directly")
    }

    @Test("V17-AC-08 the bar is wired: menu toggle, palette dispatch, Settings button, accent refresh")
    func wiring() throws {
        #expect(try V15AppSourceTests.text("MainWindow+UserCommands.swift").contains("case \"toggleButtonBar\": toggleButtonBar()"))
        #expect(try V15AppSourceTests.text("AppDelegate.swift").contains("menu.toggleButtonBar"))
        #expect(try V15AppSourceTests.text("SettingsView.swift").contains("settings.toolbar"))
        #expect(try V15AppSourceTests.text("MainWindowController.swift").contains("buttonBar.refreshAccent()"))
        #expect(try V15AppSourceTests.text("MainWindow+SFTP.swift").contains("workspace.buttonBar.visible"))
    }
}
