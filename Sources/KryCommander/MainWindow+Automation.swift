import AppKit
import KryCommanderCore

/// `krycommander://` requests (V15-AC-35). Core validates and resolves; this only navigates or changes the view.
extension MainWindowController {
    func handleAutomation(_ url: URL) {
        NSApp.activate()
        guard automationThrottle.allow(at: Date()) else { return }
        guard window?.attachedSheet == nil, NSApp.modalWindow == nil else { say(L("automation.busy")); return }
        do {
            let request = try AutomationURL.parse(url.absoluteString)
            let facts: (String) -> AutomationPathKind? = { p in
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { return nil }
                return isDir.boolValue ? .directory : .file
            }
            switch try AutomationResolver.resolve(request, facts: facts) {
            case .command(let id): run(command: id, argument: "")
            case .navigate(let folder, let pane): target(pane).go(to: URL(fileURLWithPath: folder))
            case .reveal(let folder, let name, let pane): target(pane).go(to: URL(fileURLWithPath: folder), focus: name)
            }
        } catch let e as CoreError { say(message(for: e)) } catch { say(error.localizedDescription) }
    }

    private func target(_ pane: AutomationPane?) -> PaneViewController {
        guard let pane else { return active }
        let p = pane == .left ? left : right
        activate(p)
        return p
    }

    /// Status bar message of the active pane.
    private func say(_ text: String) { active.footerLabel.stringValue = text }
}
