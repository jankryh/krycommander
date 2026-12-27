import Testing
import Foundation
@testable import KryCommanderCore

/// V16-AC-25: the sheet and window rules, read from the sources (the AppKit glue cannot be built here).
@Suite struct V16SheetStyleTests {
    static let sheets = ["SyncWindow.swift", "MultiRenameSheet.swift", "ConnectServerSheet.swift", "SearchSheet.swift", "DuplicatesView.swift",
        "MainWindow+Checksum.swift", "MainWindow+Split.swift", "HostKeySheet.swift", "RemoteDeleteSheet.swift", "RemoteReviewSheet.swift",
        "ShortcutsSettings.swift", "ColorRulesSettings.swift"]
    static let confirming = ["SyncWindow.swift", "MultiRenameSheet.swift", "ConnectServerSheet.swift", "MainWindow+Checksum.swift", "MainWindow+Split.swift",
        "HostKeySheet.swift", "RemoteDeleteSheet.swift", "RemoteReviewSheet.swift", "ShortcutsSettings.swift", "ColorRulesSettings.swift"]

    @Test("V16-AC-25 every sheet uses sheetChrome; no 14 / 20 pt padding, no Color.accentColor in the inventory")
    func chrome() throws {
        for f in Self.sheets {
            let t = try V15AppSourceTests.text(f)
            #expect(t.contains(".sheetChrome("), "\(f)")
            #expect(!t.contains(".padding(14)") && !t.contains(".padding(20)"), "\(f) padding")
        }
        for f in Self.sheets + ["DiffWindow.swift", "SyncWindow.swift", "CommandLineBar.swift"] { #expect(!(try V15AppSourceTests.text(f)).contains("Color.accentColor"), "\(f)") }
    }

    @Test("V16-AC-25 every confirming sheet has its buttons in SheetButtons; no hand-written Cancel button remains")
    func buttons() throws {
        for f in Self.confirming {
            let t = try V15AppSourceTests.text(f)
            #expect(t.contains("SheetButtons("), "\(f)")
            #expect(!t.contains("Button(L(\"review.cancel\""), "\(f) builds its own Cancel")
        }
    }

    @Test("V16-AC-25 windows keep 12 pt padding and the app tint")
    func windows() throws {
        #expect(try V15AppSourceTests.text("SyncWindow.swift").contains(".padding(12)"))
        #expect(try V15AppSourceTests.text("DiffWindow.swift").contains("toolbar.padding(12)"))
        #expect(try V15AppSourceTests.text("MainWindow+Compare.swift").contains("DiffView(model: model).appTint()"))
    }

    @Test("V16-AC-25 .orange only on the documented warning lines")
    func orange() throws {
        let allowed: [String: Int] = ["SyncWindow.swift": 2, "RemoteDeleteSheet.swift": 1, "RemoteReviewSheet.swift": 2, "DiffWindow.swift": 1,
            "ConnectServerSheet.swift": 1, "MainWindow+Checksum.swift": 2, "ShortcutsSettings.swift": 1]
        for f in Self.sheets + ["DiffWindow.swift"] {
            let n = try V15AppSourceTests.text(f).components(separatedBy: ".orange").count - 1
            #expect(n == allowed[f, default: 0], "\(f): \(n) uses of .orange")
        }
    }

    @Test("V16-AC-25 the destructive sheets pass destructive: true; SheetButtons gives Return to Cancel then, and to the primary otherwise")
    func destructive() throws {
        for (f, key) in [("RemoteDeleteSheet.swift", "sftp.delete.confirm"), ("HostKeySheet.swift", "sftp.hostKey.trust")] {
            let line = try #require(try V15AppSourceTests.text(f).split(separator: "\n").first { $0.contains(key) }, "\(f)")
            #expect(line.contains("SheetButtons(") && line.contains("destructive: true") && !line.contains("defaultAction"), "\(f)")
        }
        #expect(try V15AppSourceTests.text("RemoteReviewSheet.swift").contains("destructive: plan.isPermanent"))
        let s = try V15AppSourceTests.text("SheetStyle.swift")
        #expect(s.contains("if destructive { Button(L(\"review.cancel\"), action: cancel).keyboardShortcut(.defaultAction) }"))
        #expect(s.contains("Button(primaryTitle, role: .destructive, action: primary).disabled(disabled)"))
        #expect(s.contains("Button(primaryTitle, action: primary).keyboardShortcut(.defaultAction).disabled(disabled)"))
        #expect(s.contains("role: .cancel, action: cancel).keyboardShortcut(.cancelAction)"))
    }

    @Test("V16-AC-25 widths are 460 / 560 / 720 and the padding is 16")
    func constants() throws {
        let s = try V15AppSourceTests.text("SheetStyle.swift")
        #expect(s.contains("case s = 460, m = 560, l = 720") && s.contains("padding(16)"))
    }
}
