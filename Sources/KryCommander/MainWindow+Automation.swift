import AppKit
import os
import KryCommanderCore

/// `krycommander://` requests (V15-AC-35). Core validates and resolves; this only navigates or changes the view.
extension MainWindowController {
    func handleAutomation(_ url: URL) {
        NSApp.activate()
        let text = url.absoluteString
        guard automationThrottle.allow(at: Date()) else { logAutomation(text, .throttled); return }
        guard window?.attachedSheet == nil, NSApp.modalWindow == nil else { logAutomation(text, .sheetOpen); say(L("automation.busy")); return }
        let request: AutomationRequest
        do { request = try AutomationURL.parse(text) } catch { logAutomation(text, .refused(error)); say(message(for: error)); return }   // parse throws(CoreError)
        // the existence probe can block on a stuck network share: ask off the main thread, then resolve and act here
        let path: String? = switch request { case .open(let p, _), .reveal(let p, _): p; case .command: nil }
        Task { @MainActor in
            let kind: AutomationPathKind? = if let path { await Task.detached { Self.pathKind(path) }.value } else { nil }
            do {
                let action = try AutomationResolver.resolve(request, facts: { _ in kind })
                logAutomation(text, .accepted(action))
                switch action {
                case .command(let id): run(command: id, argument: "")
                case .navigate(let folder, let pane): target(pane).go(to: URL(fileURLWithPath: folder))
                case .reveal(let folder, let name, let pane): target(pane).go(to: URL(fileURLWithPath: folder), focus: name)
                }
            } catch { logAutomation(text, .refused(error)); say(message(for: error)) }   // resolve throws(CoreError)
        }
    }

    nonisolated private static func pathKind(_ p: String) -> AutomationPathKind? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { return nil }
        return isDir.boolValue ? .directory : .file
    }

    /// The line is redacted in Core (last path component, no query values), so it is safe to mark public.
    private func logAutomation(_ url: String, _ outcome: AutomationOutcome) {
        let line = AutomationLog.line(url: url, outcome: outcome)
        if case .accepted = outcome { Self.automationLogger.info("\(line, privacy: .public)") } else { Self.automationLogger.notice("\(line, privacy: .public)") }
    }
    private static let automationLogger = Logger(subsystem: "dev.kryhut.KryCommander", category: "automation")

    private func target(_ pane: AutomationPane?) -> PaneViewController {
        guard let pane else { return active }
        let p = pane == .left ? left : right
        activate(p)
        return p
    }

    /// Status bar message of the active pane.
    private func say(_ text: String) { active.footerLabel.stringValue = text }
}
