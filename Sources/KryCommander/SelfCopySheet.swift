import SwiftUI
import AppKit
import KryCommanderCore

/// M1-AC-34: copy into the source's own folder under stopOnConflict. Overwrite is not offered (it would trash the source).
/// Core decides everything (`Planner.copy(_:intoItsFolderAs:)` validates the name); this only collects a name.
struct SelfCopySheet: View {
    @State var name: String
    let rename: (String) -> Void
    let cancel: () -> Void
    @State private var armed = false   // same held-Return guard as ReviewSheet (M1-AC-21)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("selfcopy.title")).font(.headline).foregroundStyle(Color(nsColor: Theme.text))
            Text(L("selfcopy.text")).foregroundStyle(Color(nsColor: Theme.secondary)).fixedSize(horizontal: false, vertical: true)
            TextField("", text: $name).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("selfcopy.rename")) { rename(name) }.keyboardShortcut(.defaultAction).disabled(!armed)
            }
        }
        .padding(16).frame(width: 420)
        .background(Color(nsColor: Theme.paneBg))
        .onAppear {
            let returnDown = CGEventSource.keyState(.combinedSessionState, key: 36) || CGEventSource.keyState(.combinedSessionState, key: 76)
            if !returnDown { armed = true; return }
            var monitor: Any?
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyUp, .keyDown]) { e in
                if e.type == .keyDown, e.isARepeat, e.keyCode == 36 || e.keyCode == 76 { return nil }
                if e.type == .keyUp, e.keyCode == 36 || e.keyCode == 76 {
                    armed = true; if let m = monitor { NSEvent.removeMonitor(m) }
                }
                return e
            }
        }
    }
}
