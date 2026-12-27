import AppKit

/// Reports every action sent from a menu item, key equivalent or button (usage log, X-AC-01).
final class KryApplication: NSApplication {
    nonisolated(unsafe) static var onAction: (@MainActor (Selector, Any?) -> Void)?   // set once at launch, read on the main thread
    /// Returns true to swallow an action (the window uses it for commands a server pane does not support); set once at launch.
    nonisolated(unsafe) static var veto: (@MainActor (Selector, Any?) -> Bool)?
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        if MainActor.assumeIsolated({ Self.veto?(action, sender) ?? false }) { return true }
        let ok = super.sendAction(action, to: target, from: sender)
        if ok { MainActor.assumeIsolated { Self.onAction?(action, sender) } }
        return ok
    }
}

let app = KryApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
