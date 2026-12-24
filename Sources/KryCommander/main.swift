import AppKit

/// Reports every action sent from a menu item, key equivalent or button (usage log, X-AC-01).
final class KryApplication: NSApplication {
    nonisolated(unsafe) static var onAction: (@MainActor (Selector, Any?) -> Void)?   // set once at launch, read on the main thread
    override func sendAction(_ action: Selector, to target: Any?, from sender: Any?) -> Bool {
        let ok = super.sendAction(action, to: target, from: sender)
        if ok { MainActor.assumeIsolated { Self.onAction?(action, sender) } }
        return ok
    }
}

let app = KryApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.run()
