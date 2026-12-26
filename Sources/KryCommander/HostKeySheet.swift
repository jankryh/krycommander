import SwiftUI
import KryCommanderCore

/// First connect to a server whose key is not known (V15-AC-18, ADR 0009). It only shows what Core scanned (`SFTPSession` state
/// `needsHostKey`); Trust writes exactly those lines to the app's own known_hosts. A CHANGED key never reaches this sheet.
struct HostKeySheet: View {
    let server: String
    let keys: [HostKey]
    let trust: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("sftp.hostKey.title")).font(.headline)
            Text(L("sftp.hostKey.text", server))
            ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                Text(k.fingerprint).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            }
            Text(L("sftp.hostKey.note")).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(L("review.cancel"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(L("sftp.hostKey.trust"), action: trust)   // no default button: Return never trusts a key
            }
        }
        .padding(16).frame(width: 520)
    }
}
