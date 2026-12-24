import AppKit
import KryCommanderCore

/// Text field whose Tab key completes the folder name (completion list comes from Core `PathInput`).
final class GoToField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.keyCode == 48, let editor = currentEditor() else { return super.performKeyEquivalent(with: event) }
        let c = PathInput.completions(for: editor.string, home: FileManager.default.homeDirectoryForCurrentUser)
        guard let first = c.first else { return true }
        var common = first                                   // common prefix of all candidates
        for s in c.dropFirst() { while !s.hasPrefix(common) { common.removeLast() } }
        stringValue = c.count == 1 ? common + "/" : common   // a single hit gets a trailing slash
        return true
    }
}
